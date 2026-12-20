package vn.phomnearby.mobile

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import org.json.JSONObject

internal interface Radio {
    fun start()
    fun advertise(name: String)
    fun connect(id: String)
    fun disconnect(id: String)
    fun write(id: String, bytes: ByteArray)
    fun stop()
}
internal typealias Emit = (Int, String, ByteArray) -> Unit
internal fun Emit.found(id: String, label: String) = invoke(0,id,label.toByteArray())
internal fun Emit.closed(id: String) = invoke(4,id,byteArrayOf())
internal fun Emit.error(message: String) = invoke(5,"",message.toByteArray())
internal class NativeSession(private val context: Context, private val render: (JSONObject) -> Unit) {
    companion object { init { System.loadLibrary("phomjni") } }
    private val thread = HandlerThread("PhomSession").apply { start() }
    private val queue = Handler(thread.looper)
    private var handle = 0L
    private var closed = false
    private fun emitter(kind: Int): Emit = { op,id,bytes ->
        queue.post { if (handle != 0L && !closed) event(handle,kind,op,id.toByteArray(),bytes) }
    }
    private val radios = mutableMapOf<Int,Radio>()
    private fun radioFor(kind: Int): Radio? = radios[kind] ?: when(kind) {
        0 -> LanRadio(context,emitter(0))
        1 -> AwareRadio(context,emitter(1))
        3 -> BleRadio(context,emitter(3))
        else -> null
    }?.also { radios[kind]=it }
    private external fun create(config: ByteArray): Long
    private external fun start(handle: Long)
    private external fun tick(handle: Long)
    private external fun command(handle: Long, data: ByteArray)
    private external fun event(handle: Long, kind: Int, op: Int, id: ByteArray, data: ByteArray)
    private external fun destroy(handle: Long)
    // Called by Swift synchronously on the serial session thread.
    @Suppress("unused")
    fun onNative(kind: Int, op: Int, id: ByteArray, data: ByteArray) {
        if (kind == -1) { render(JSONObject(String(data,Charsets.UTF_8))); return }
        val radio = (if(op==0) radioFor(kind) else radios[kind]) ?: return
        val key = String(id,Charsets.UTF_8)
        try {
            when(op) {
                0 -> radio.start()
                1 -> radio.advertise(key)
                2 -> radio.connect(key)
                3 -> radio.disconnect(key)
                4 -> radio.write(key,data)
                5 -> radio.stop()
            }
        } catch(e: Exception) { emitter(kind).error(e.message ?: "Radio unavailable") }
    }
    fun open(config: JSONObject) {
        queue.post {
            if (closed) return@post
            handle = create(config.toString().toByteArray())
            if (handle == 0L) { render(JSONObject().put("screen","failed").put("message","Mã phòng không hợp lệ.")); return@post }
            start(handle); ticker.run()
        }
    }
    private val ticker = object: Runnable {
        override fun run() {
            if(handle != 0L && !closed) { tick(handle); queue.postDelayed(this,1000) }
        }
    }
    fun send(c: JSONObject) { queue.post { if(handle != 0L && !closed) command(handle,c.toString().toByteArray()) } }
    fun close() { queue.post {
        closed = true; queue.removeCallbacks(ticker)
        if(handle != 0L) { destroy(handle); handle = 0L }
        thread.quitSafely()
    } }
}
