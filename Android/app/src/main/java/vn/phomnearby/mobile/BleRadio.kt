package vn.phomnearby.mobile

import android.annotation.SuppressLint
import android.bluetooth.*
import android.bluetooth.le.*
import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.ParcelUuid
import java.util.UUID

// The GATT service, metadata and byte pipe are identical to the iOS BLE radio.
@SuppressLint("MissingPermission")
@Suppress("DEPRECATION")
internal class BleRadio(private val context:Context,private val emit:Emit):Radio{
    private val manager=context.getSystemService(BluetoothManager::class.java)
    private val adapter get()=manager?.adapter
    private val serviceId=UUID.fromString("267AC4D3-B69F-4F5A-81EB-46A3B7989DE2")
    private val pipeId=UUID.fromString("C8BB4960-30E6-4997-A338-59828427126D")
    private val infoId=UUID.fromString("C8BB4961-30E6-4997-A338-59828427126D")
    private val cccId=UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
    private val thread=HandlerThread("PhomBLE").apply{start()}
    private val h=Handler(thread.looper)
    private var closed=false
    private var server:BluetoothGattServer?=null
    private var pipe:BluetoothGattCharacteristic?=null
    private var added=false
    private var advertising=false
    private var label:String?=null
    private val devices=mutableMapOf<String,BluetoothDevice>()
    private val labels=mutableMapOf<String,String>()
    private val wants=mutableSetOf<String>()
    private val inspected=mutableMapOf<String,Long>()
    private data class Client(val gatt:BluetoothGatt,var chunk:Int=20,var ready:Boolean=false,var busy:Boolean=false,
        val queue:ArrayDeque<ByteArray> = ArrayDeque(),var offset:Int=0,val early:ArrayDeque<ByteArray> = ArrayDeque())
    private data class ServerPeer(val device:BluetoothDevice,var chunk:Int=20,val queue:ArrayDeque<ByteArray> = ArrayDeque(),var offset:Int=0)
    private val clients=mutableMapOf<String,Client>()
    private val subscribers=mutableMapOf<String,ServerPeer>()
    private val mtus=mutableMapOf<String,Int>()
    private var notifying:String?=null
    private fun cid(d:BluetoothDevice)="c:"+d.address
    private fun sid(d:BluetoothDevice)="s:"+d.address
    private val adCallback=object:AdvertiseCallback(){
        override fun onStartFailure(errorCode:Int){h.post{advertising=false;emit.error("BLE advertise: $errorCode")}}
    }
    private val scanner=object:ScanCallback(){
        override fun onScanResult(type:Int,result:ScanResult){h.post{
            if(closed)return@post
            val id=cid(result.device);devices[id]=result.device
            labels[id]?.let{emit.found(id,it)}
            val now=android.os.SystemClock.elapsedRealtime()
            if(!clients.containsKey(id)&&clients.size<12&&now-(inspected[id]?:-20000)>12000)open(id)
        }}
        override fun onScanFailed(code:Int){emit.error("BLE scan: $code")}
    }
    override fun start(){h.post{
        try{
            val a=adapter
            if(a==null||!a.isEnabled){emit.error("Bluetooth disabled");return@post}
            server=manager?.openGattServer(context,serverCallback)
            val service=BluetoothGattService(serviceId,BluetoothGattService.SERVICE_TYPE_PRIMARY)
            val channel=BluetoothGattCharacteristic(pipeId,BluetoothGattCharacteristic.PROPERTY_NOTIFY or
                BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE,BluetoothGattCharacteristic.PERMISSION_WRITE)
            channel.addDescriptor(BluetoothGattDescriptor(cccId,BluetoothGattDescriptor.PERMISSION_READ or BluetoothGattDescriptor.PERMISSION_WRITE))
            val info=BluetoothGattCharacteristic(infoId,BluetoothGattCharacteristic.PROPERTY_READ,BluetoothGattCharacteristic.PERMISSION_READ)
            pipe=channel;service.addCharacteristic(channel);service.addCharacteristic(info);server?.addService(service)
            a.bluetoothLeScanner?.startScan(listOf(ScanFilter.Builder().setServiceUuid(ParcelUuid(serviceId)).build()),
                ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(),scanner)
        }catch(e:Exception){emit.error(e.toString())}
    }}
    override fun advertise(name:String){h.post{label=name;advertiseNow()}}
    private fun advertiseNow(){
        if(closed||!added||advertising||label==null)return
        try{
            adapter?.bluetoothLeAdvertiser?.startAdvertising(AdvertiseSettings.Builder()
                .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY).setConnectable(true).build(),
                AdvertiseData.Builder().addServiceUuid(ParcelUuid(serviceId)).build(),adCallback)
            advertising=true
        }catch(e:Exception){emit.error(e.toString())}
    }
    private val serverCallback=object:BluetoothGattServerCallback(){
        override fun onServiceAdded(status:Int,service:BluetoothGattService){h.post{added=status==BluetoothGatt.GATT_SUCCESS;advertiseNow()}}
        override fun onConnectionStateChange(device:BluetoothDevice,status:Int,newState:Int){h.post{
            if(newState==BluetoothProfile.STATE_DISCONNECTED)closeId(sid(device))
        }}
        override fun onMtuChanged(device:BluetoothDevice,mtu:Int){h.post{mtus[sid(device)]=maxOf(20,mtu-3).coerceAtMost(512);subscribers[sid(device)]?.chunk=mtus[sid(device)]!!}}
        override fun onCharacteristicReadRequest(device:BluetoothDevice,requestId:Int,offset:Int,c:BluetoothGattCharacteristic){h.post{
            val data=label?.toByteArray()
            if(c.uuid!=infoId||data==null||offset>data.size)server?.sendResponse(device,requestId,BluetoothGatt.GATT_FAILURE,offset,null)
            else server?.sendResponse(device,requestId,BluetoothGatt.GATT_SUCCESS,offset,data.copyOfRange(offset,data.size))
        }}
        override fun onDescriptorReadRequest(device:BluetoothDevice,requestId:Int,offset:Int,desc:BluetoothGattDescriptor){h.post{
            val value=if(subscribers.containsKey(sid(device))) BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE else BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE
            server?.sendResponse(device,requestId,BluetoothGatt.GATT_SUCCESS,offset,value)
        }}
        override fun onDescriptorWriteRequest(device:BluetoothDevice,requestId:Int,desc:BluetoothGattDescriptor,preparedWrite:Boolean,responseNeeded:Boolean,offset:Int,value:ByteArray){h.post{
            val id=sid(device)
            if(desc.uuid!=cccId||preparedWrite||offset!=0){
                if(responseNeeded)server?.sendResponse(device,requestId,BluetoothGatt.GATT_FAILURE,offset,null)
                return@post
            }
            if(responseNeeded)server?.sendResponse(device,requestId,BluetoothGatt.GATT_SUCCESS,offset,null)
            if(value.contentEquals(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)&&label!=null&&subscribers.size<12){
                if(subscribers.putIfAbsent(id,ServerPeer(device,mtus[id]?:20))==null)emit(2,id,byteArrayOf())
            }else closeId(id)
        }}
        override fun onCharacteristicWriteRequest(device:BluetoothDevice,requestId:Int,c:BluetoothGattCharacteristic,preparedWrite:Boolean,responseNeeded:Boolean,offset:Int,value:ByteArray){h.post{
            val id=sid(device)
            if(c.uuid==pipeId&&!preparedWrite&&offset==0&&subscribers.containsKey(id)){
                emit(3,id,value.copyOf());if(responseNeeded)server?.sendResponse(device,requestId,BluetoothGatt.GATT_SUCCESS,0,null)
            }else if(responseNeeded)server?.sendResponse(device,requestId,BluetoothGatt.GATT_FAILURE,0,null)
        }}
        override fun onNotificationSent(device:BluetoothDevice,status:Int){h.post{
            notifying=null;if(status!=BluetoothGatt.GATT_SUCCESS)closeId(sid(device));flushServer()
        }}
    }
    private fun open(id:String){
        if(closed||clients.containsKey(id))return
        val d=devices[id]?:return
        try{
            inspected[id]=android.os.SystemClock.elapsedRealtime()
            val g=d.connectGatt(context,false,clientCallback,BluetoothDevice.TRANSPORT_LE)
            clients[id]=Client(g)
            h.postDelayed({if(clients[id]?.gatt===g&&clients[id]?.ready!=true)closeId(id)},20000)
        }catch(e:Exception){emit.error(e.toString());emit.closed(id)}
    }
    override fun connect(id:String){h.post{
        wants.add(id)
        if(clients[id]==null)open(id)
        else if(labels[id]!=null)subscribe(id)
    }}
    private fun subscribe(id:String){
        val c=clients[id]?:return;if(c.ready||c.busy)return
        val channel=c.gatt.getService(serviceId)?.getCharacteristic(pipeId)?:return
        val desc=channel.getDescriptor(cccId)?:return
        if(!c.gatt.setCharacteristicNotification(channel,true)){closeId(id);return}
        desc.value=BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
        c.busy=true;if(!c.gatt.writeDescriptor(desc))closeId(id)
    }
    private val clientCallback=object:BluetoothGattCallback(){
        override fun onConnectionStateChange(gatt:BluetoothGatt,status:Int,newState:Int){h.post{
            val id=cid(gatt.device);if(clients[id]?.gatt!==gatt)return@post
            if(status!=BluetoothGatt.GATT_SUCCESS||newState==BluetoothProfile.STATE_DISCONNECTED)closeId(id)
            else if(newState==BluetoothProfile.STATE_CONNECTED){if(!gatt.requestMtu(247))gatt.discoverServices()}
        }}
        override fun onMtuChanged(gatt:BluetoothGatt,mtu:Int,status:Int){h.post{
            clients[cid(gatt.device)]?.chunk=maxOf(20,mtu-3).coerceAtMost(512);gatt.discoverServices()
        }}
        override fun onServicesDiscovered(gatt:BluetoothGatt,status:Int){h.post{
            val info=gatt.getService(serviceId)?.getCharacteristic(infoId)
            if(status!=BluetoothGatt.GATT_SUCCESS||info==null||!gatt.readCharacteristic(info))closeId(cid(gatt.device))
        }}
        override fun onCharacteristicRead(gatt:BluetoothGatt,c:BluetoothGattCharacteristic,status:Int){
            val bytes=c.value?.clone()?:byteArrayOf()
            h.post{
                val id=cid(gatt.device)
                if(status!=BluetoothGatt.GATT_SUCCESS){closeId(id);return@post}
                labels[id]=bytes.toString(Charsets.UTF_8);emit.found(id,labels[id]!!)
                h.postDelayed({if(wants.contains(id))subscribe(id)else closeId(id)},300)
            }
        }
        override fun onDescriptorWrite(gatt:BluetoothGatt,d:BluetoothGattDescriptor,status:Int){h.post{
            val id=cid(gatt.device);val c=clients[id]?:return@post;c.busy=false
            if(status!=BluetoothGatt.GATT_SUCCESS){closeId(id);return@post}
            if(!c.ready){c.ready=true;emit(2,id,byteArrayOf());while(c.early.isNotEmpty())emit(3,id,c.early.removeFirst())}
        }}
        override fun onCharacteristicChanged(gatt:BluetoothGatt,c:BluetoothGattCharacteristic){
            val bytes=c.value?.clone()?:return
            h.post{
                val id=cid(gatt.device);val client=clients[id]?:return@post
                if(client.ready)emit(3,id,bytes)
                else if(client.early.size<128)client.early.add(bytes)else closeId(id)
            }
        }
        override fun onCharacteristicWrite(gatt:BluetoothGatt,c:BluetoothGattCharacteristic,status:Int){h.post{
            val id=cid(gatt.device);clients[id]?.busy=false
            if(status==BluetoothGatt.GATT_SUCCESS)flushClient(id)else closeId(id)
        }}
    }
    override fun write(id:String,bytes:ByteArray){h.post{
        val c=clients[id]; val s=subscribers[id]
        if(c!=null&&c.ready){if(c.queue.sumOf{it.size}+bytes.size>2_000_000)closeId(id)else{c.queue.add(bytes);flushClient(id)}}
        else if(s!=null){if(s.queue.sumOf{it.size}+bytes.size>2_000_000)closeId(id)else{s.queue.add(bytes);flushServer()}}
        else emit.closed(id)
    }}
    private fun flushClient(id:String){
        val c=clients[id]?:return
        if(c.busy||!c.ready||c.queue.isEmpty())return
        val char=c.gatt.getService(serviceId)?.getCharacteristic(pipeId)?:return closeId(id)
        val data=c.queue.first();val end=minOf(c.offset+c.chunk,data.size)
        char.writeType=BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE;char.value=data.copyOfRange(c.offset,end)
        c.busy=true;if(!c.gatt.writeCharacteristic(char)){closeId(id);return}
        c.offset=end;if(end==data.size){c.queue.removeFirst();c.offset=0}
    }
    private fun flushServer(){
        if(notifying!=null)return
        val entry=subscribers.entries.firstOrNull{it.value.queue.isNotEmpty()}?:return
        val (id,s)=entry;val channel=pipe?:return
        val data=s.queue.first();val end=minOf(s.offset+s.chunk,data.size)
        channel.value=data.copyOfRange(s.offset,end)
        notifying=id
        if(server?.notifyCharacteristicChanged(s.device,channel,false)!=true){notifying=null;closeId(id);return}
        s.offset=end;if(end==data.size){s.queue.removeFirst();s.offset=0}
    }
    private fun closeId(id:String){
        wants.remove(id)
        clients.remove(id)?.let{runCatching{it.gatt.disconnect();it.gatt.close()};if(it.ready)emit.closed(id)}
        subscribers.remove(id)?.let{runCatching{server?.cancelConnection(it.device)};emit.closed(id)}
        if(notifying==id)notifying=null
    }
    override fun disconnect(id:String){h.post{closeId(id)}}
    override fun stop(){h.post{
        closed=true;runCatching{adapter?.bluetoothLeScanner?.stopScan(scanner);adapter?.bluetoothLeAdvertiser?.stopAdvertising(adCallback)}
        (clients.keys+subscribers.keys).toList().forEach(::closeId);server?.close();thread.quitSafely()
    }}
}
