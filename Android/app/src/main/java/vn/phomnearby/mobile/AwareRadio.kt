package vn.phomnearby.mobile

import android.content.Context
import android.net.*
import android.net.wifi.aware.*
import android.os.Handler
import android.os.HandlerThread
import android.util.Base64
import java.net.ServerSocket
import java.security.SecureRandom
import java.util.concurrent.Executors

// Android NAN data path. Android-to-Android service discovery uses its own
// service name and PSK bootstrap. Apple OS pairing is a different flow.
internal class AwareRadio(context: Context, private val emit: Emit): Radio {
    private val manager=context.getSystemService(WifiAwareManager::class.java)
    private val connectivity=context.getSystemService(ConnectivityManager::class.java)
    private val thread=HandlerThread("PhomAware").apply { start() }
    private val h=Handler(thread.looper)
    private val workers=Executors.newCachedThreadPool()
    private val pipes=TcpPipes(emit)
    private val service="phom-aware-v2"
    private var session: WifiAwareSession?=null
    private var pub: PublishDiscoverySession?=null
    private var sub: SubscribeDiscoverySession?=null
    private var label: String?=null
    private var closed=false
    private val peers=mutableMapOf<String,PeerHandle>()
    private val pending=mutableMapOf<String,String>()
    private val callbacks=mutableMapOf<String,ConnectivityManager.NetworkCallback>()
    private val servers=mutableMapOf<String,ServerSocket>()
    private var messageId=1
    private fun packet(s:String)=s.toByteArray()
    override fun start() { h.post {
        try {
            if(closed || manager==null || !manager.isAvailable) { emit.error("Android Wi-Fi Aware unavailable"); return@post }
            manager.attach(object:AttachCallback() {
                override fun onAttached(s:WifiAwareSession) {
                    if(closed) { s.close(); return }
                    session=s; subscribe(); publish()
                }
                override fun onAttachFailed() { emit.error("NAN attach failed") }
            },h)
        } catch(e:Exception){emit.error(e.toString())}
    } }
    private fun subscribe(){
        val s=session ?: return
        s.subscribe(SubscribeConfig.Builder().setServiceName(service).build(),
            object:DiscoverySessionCallback(){
                override fun onSubscribeStarted(d:SubscribeDiscoverySession){sub=d}
                override fun onServiceDiscovered(peer:PeerHandle, info:ByteArray?, filters:List<ByteArray>?) {
                    val id="aware:"+peer.hashCode()
                    val name=info?.toString(Charsets.UTF_8) ?: return
                    peers[id]=peer; emit.found(id,name)
                }
                override fun onMessageReceived(peer:PeerHandle, message:ByteArray){
                    val id="aware:"+peer.hashCode(); val pass=pending.remove(id) ?: return
                    if(message.toString(Charsets.UTF_8)=="A") requestClient(id,peer,pass)
                }
                override fun onSessionTerminated() { sub=null; emit.error("NAN subscribe ended") }
            },h)
    }
    override fun advertise(name:String){h.post{label=name; publish()}}
    private fun publish(){
        val s=session ?: return; val name=label ?: return
        val config=PublishConfig.Builder().setServiceName(service).setServiceSpecificInfo(packet(name)).build()
        pub?.let { it.updatePublish(config); return }
        s.publish(config,object:DiscoverySessionCallback(){
            override fun onPublishStarted(d:PublishDiscoverySession){pub=d}
            override fun onMessageReceived(peer:PeerHandle, message:ByteArray){
                val text=message.toString(Charsets.UTF_8)
                if(!text.startsWith("C:") || text.length != 26) return
                val pass=text.substring(2); if(!pass.matches(Regex("[A-Za-z0-9_-]{24}")))return
                requestServer("in:"+peer.hashCode(),peer,pass)
            }
            override fun onSessionTerminated(){pub=null; emit.error("NAN publish ended")}
        },h)
    }
    override fun connect(id:String){h.post{
        val d=sub ?: return@post; val peer=peers[id] ?: return@post
        if(closed || pending.containsKey(id) || callbacks.containsKey(id) || pipes.contains(id))return@post
        val bytes=ByteArray(18).also { SecureRandom().nextBytes(it) }
        val pass=Base64.encodeToString(bytes,Base64.NO_WRAP or Base64.URL_SAFE or Base64.NO_PADDING)
        pending[id]=pass
        try { d.sendMessage(peer,messageId++,packet("C:"+pass)) } catch(e:Exception){pending.remove(id);emit.error(e.toString())}
        h.postDelayed({pending.remove(id)},15000)
    }}
    private fun requestServer(id:String, peer:PeerHandle, pass:String){
        val d=pub ?: return
        if(callbacks.containsKey(id))return
        try{
            val ss=ServerSocket(0); ss.soTimeout=20000; servers[id]=ss
            val spec=WifiAwareNetworkSpecifier.Builder(d,peer).setPskPassphrase(pass).setPort(ss.localPort).build()
            val callback=object:ConnectivityManager.NetworkCallback(){
                override fun onLost(n:Network){disconnect(id)}
                override fun onUnavailable(){disconnect(id)}
            }
            callbacks[id]=callback
            connectivity.requestNetwork(NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI_AWARE)
                .setNetworkSpecifier(spec).build(),callback,h)
            d.sendMessage(peer,messageId++,packet("A"))
            workers.execute{
                try{pipes.attach(id,ss.accept())}catch(_:Exception){disconnect(id)}finally{runCatching{ss.close()}}
            }
        }catch(e:Exception){emit.error(e.toString());disconnect(id)}
    }
    private fun requestClient(id:String,peer:PeerHandle,pass:String){
        val d=sub ?: return
        if(callbacks.containsKey(id))return
        try{
            val spec=WifiAwareNetworkSpecifier.Builder(d,peer).setPskPassphrase(pass).build()
            var connecting=false
            val callback=object:ConnectivityManager.NetworkCallback(){
                override fun onCapabilitiesChanged(network:Network,caps:NetworkCapabilities){
                    val info=caps.transportInfo as? WifiAwareNetworkInfo ?: return
                    val address=info.peerIpv6Addr ?: return
                    if(info.port<=0 || connecting)return
                    connecting=true
                    workers.execute{
                        try{pipes.attach(id,network.socketFactory.createSocket(address,info.port))}
                        catch(_:Exception){disconnect(id)}
                    }
                }
                override fun onLost(n:Network){disconnect(id)}
                override fun onUnavailable(){disconnect(id)}
            }
            callbacks[id]=callback
            connectivity.requestNetwork(NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI_AWARE)
                .setNetworkSpecifier(spec).build(),callback,h)
        }catch(e:Exception){emit.error(e.toString());disconnect(id)}
    }
    override fun write(id:String,bytes:ByteArray)=pipes.write(id,bytes)
    override fun disconnect(id:String){h.post{closePath(id)}}
    private fun closePath(id:String){
        pending.remove(id); pipes.disconnect(id); runCatching{servers.remove(id)?.close()}
        callbacks.remove(id)?.let{runCatching{connectivity.unregisterNetworkCallback(it)}}
        emit.closed(id)
    }
    override fun stop(){h.post{
        closed=true;callbacks.keys.toList().forEach(::closePath)
        pub?.close();sub?.close();session?.close();pipes.stop();workers.shutdownNow();thread.quitSafely()
    }}
}
