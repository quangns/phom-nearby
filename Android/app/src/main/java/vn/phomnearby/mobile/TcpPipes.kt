package vn.phomnearby.mobile
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ArrayBlockingQueue

internal class TcpPipes(private val emit: Emit) {
    private data class Pipe(val socket: Socket, val outgoing: ArrayBlockingQueue<ByteArray> = ArrayBlockingQueue(64))
    private val pipes = ConcurrentHashMap<String,Pipe>()
    private val workers = Executors.newCachedThreadPool()
    fun attach(id: String, socket: Socket) {
        socket.tcpNoDelay = true
        val pipe = Pipe(socket)
        if(pipes.putIfAbsent(id,pipe) != null) { socket.close(); return }
        emit(2,id,byteArrayOf())
        workers.execute {
            try {
                val input = socket.getInputStream(); val buf = ByteArray(65536)
                while(true) { val n = input.read(buf); if(n < 0) break; if(n > 0) emit(3,id,buf.copyOf(n)) }
            } catch(_: Exception) {} finally { closeIf(id,pipe) }
        }
        workers.execute {
            try {
                val out = socket.getOutputStream()
                while(!socket.isClosed) {
                    val data = pipe.outgoing.poll(1,java.util.concurrent.TimeUnit.SECONDS) ?: continue
                    out.write(data); out.flush()
                }
            } catch(_: Exception) {} finally { closeIf(id,pipe) }
        }
    }
    fun contains(id: String) = pipes.containsKey(id)
    fun write(id: String, data: ByteArray) {
        val pipe = pipes[id] ?: return emit.closed(id)
        if(!pipe.outgoing.offer(data)) closeIf(id,pipe)
    }
    private fun closeIf(id: String, pipe: Pipe) {
        if(pipes.remove(id,pipe)) { runCatching { pipe.socket.close() }; emit.closed(id) }
    }
    fun disconnect(id: String) { pipes[id]?.let { closeIf(id,it) } }
    fun stop() { pipes.keys.toList().forEach(::disconnect); workers.shutdownNow() }
}
