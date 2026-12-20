import Foundation

// Per-peer reliable ordered stream. State is independent of radio or socket.
// Cumulative ACKs, bounded queues and replay suppression across path changes.
final class ReliablePeer {
  struct Pending {
    let sequence: UInt64
    let data: Bytes
    var lastSent: UInt64 = 0
    var path: String = ""
    var attempts: Int = 0
  }
  let entry: Bytes
  let player: Player
  let box: Box
  var nextSend: UInt64 = 1
  var nextReceive: UInt64 = 1
  var pending: [Pending] = []
  private var size = 0
  private(set) var resends = 0
  init(local: Identity, entry: Bytes) throws {
    self.entry = entry
    player = try Player(entry)
    box = try Box(local: local, remote: player.key)
  }
  func enqueue(_ data: Bytes) throws {
    try check(!data.isEmpty && data.count <= WireFrame.limit - 100 && size + data.count <= 8 * 1024 * 1024
              && pending.count < 512 && nextSend < UInt64.max)
    pending.append(Pending(sequence: nextSend, data: data))
    size += data.count
    nextSend += 1
  }
  func acknowledge(_ sequence: UInt64) throws {
    try check(sequence < nextSend)
    while let first = pending.first, first.sequence <= sequence {
      size -= first.data.count
      pending.removeFirst()
    }
  }
  // Deliver only the next frame. Later frames get a cumulative ACK and are retried.
  func receive(_ sequence: UInt64, _ data: Bytes) throws -> Bytes? {
    try check(sequence > 0 && !data.isEmpty && data.count <= WireFrame.limit - 100)
    guard sequence == nextReceive else { return nil }
    nextReceive += 1
    return data
  }
  func due(path: String, now: UInt64, slow: Bool) -> [(UInt64, Bytes)] {
    var output: [(UInt64, Bytes)] = []
    // Stop-and-wait on BLE, bounded in-flight window on Wi-Fi.
    let limit = slow ? 1 : 8
    for i in pending.indices.prefix(limit) {
      let delay: UInt64 = slow ? 60_000 : 3_000
      let p = pending[i]
      if p.attempts == 0 || p.path != path || now - p.lastSent >= delay {
        if p.attempts > 0 { resends += 1 }
        pending[i].attempts += 1
        pending[i].lastSent = now
        pending[i].path = path
        output.append((p.sequence, p.data))
      }
    }
    return output
  }
}
