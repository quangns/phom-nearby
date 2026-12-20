package vn.phomnearby.mobile

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import java.net.ServerSocket
import java.net.Socket
import java.net.InetSocketAddress
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

internal class LanRadio(context: Context, private val emit: Emit): Radio {
    private val manager = context.getSystemService(NsdManager::class.java)
    private val workers = Executors.newCachedThreadPool()
    private val pipes = TcpPipes(emit)
    private val endpoints = ConcurrentHashMap<String,NsdServiceInfo>()
    private val connecting = ConcurrentHashMap.newKeySet<String>()
    @Volatile private var stopped = false
    private var server: ServerSocket? = null
    private var registration: NsdManager.RegistrationListener? = null
    private var discovery: NsdManager.DiscoveryListener? = null
    @Volatile private var label = ""
    private val serviceType = "_phomlan2._tcp."
    override fun start() {
        if(discovery != null) return
        val listener = object: NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onStartDiscoveryFailed(type: String, errorCode: Int) { emit.error("NSD start: $errorCode") }
            override fun onStopDiscoveryFailed(type: String, errorCode: Int) {}
            override fun onServiceFound(info: NsdServiceInfo) {
                if(info.serviceName == label || stopped) return
                // Resolve serially (older Android permits one outstanding resolve).
                synchronized(resolves) { resolves.add(info) }
                resolveNext()
            }
            override fun onServiceLost(info: NsdServiceInfo) {
                endpoints.remove(info.serviceName); emit(1,info.serviceName,byteArrayOf())
            }
        }
        discovery = listener; manager.discoverServices(serviceType,NsdManager.PROTOCOL_DNS_SD,listener)
    }
    private val resolves = ArrayDeque<NsdServiceInfo>()
    private var resolving = false
    @Synchronized private fun resolveNext() {
        if(stopped || resolving) return
        val info = synchronized(resolves) { resolves.removeFirstOrNull() } ?: return
        resolving = true
        @Suppress("DEPRECATION")
        manager.resolveService(info,object: NsdManager.ResolveListener {
            override fun onResolveFailed(i: NsdServiceInfo,code: Int) { synchronized(this@LanRadio) { resolving=false }; resolveNext() }
            override fun onServiceResolved(i: NsdServiceInfo) {
                if(!stopped) { endpoints[i.serviceName]=i; emit.found(i.serviceName,i.serviceName) }
                synchronized(this@LanRadio) { resolving=false }; resolveNext()
            }
        })
    }
    override fun advertise(name: String) {
        if(stopped || label == name) return
        label = name
        if(server == null) {
            val ss = ServerSocket(0); server=ss
            workers.execute {
                while(!stopped) try { pipes.attach("in:"+UUID.randomUUID(),ss.accept()) } catch(_:Exception) { break }
            }
        }
        registration?.let { runCatching { manager.unregisterService(it) } }
        val listener = object: NsdManager.RegistrationListener {
            override fun onServiceRegistered(i: NsdServiceInfo) {}
            override fun onRegistrationFailed(i: NsdServiceInfo, code: Int) { emit.error("NSD advertise: $code") }
            override fun onServiceUnregistered(i: NsdServiceInfo) {}
            override fun onUnregistrationFailed(i: NsdServiceInfo, code: Int) {}
        }
        registration=listener
        val info=NsdServiceInfo().apply { serviceName=name; serviceType=this@LanRadio.serviceType; port=server!!.localPort }
        manager.registerService(info,NsdManager.PROTOCOL_DNS_SD,listener)
    }
    override fun connect(id: String) {
        val info=endpoints[id] ?: return
        if(stopped || pipes.contains(id) || !connecting.add(id)) return
        workers.execute {
            try {
                @Suppress("DEPRECATION") val address=info.host
                val socket=Socket(); socket.connect(InetSocketAddress(address,info.port),10000); pipes.attach(id,socket)
            } catch(_:Exception) { emit.closed(id) } finally { connecting.remove(id) }
        }
    }
    override fun disconnect(id: String) = pipes.disconnect(id)
    override fun write(id: String,bytes: ByteArray) = pipes.write(id,bytes)
    override fun stop() {
        stopped=true; discovery?.let { runCatching{manager.stopServiceDiscovery(it)} }
        registration?.let { runCatching{manager.unregisterService(it)} }
        runCatching{server?.close()}; pipes.stop(); workers.shutdownNow()
    }
}
