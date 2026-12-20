import Clibsodium
import Foundation

// Both adapters deliver ordered byte streams to a single serial game queue.
protocol Link: AnyObject {
  func start(host: Bool, name: String)
  func join(_ id: String)
  func closeLobby()
  func write(_ data: Data, to id: String) throws
  func stop()
}

struct Framer {
  static let limit = Shuffle.size + 1024
  private var backlog = Data()
  static func wrap(_ body: Bytes) -> Data {
    var size = UInt32(body.count).bigEndian
    var packet = withUnsafeBytes(of: &size) { Data($0) }
    packet.append(contentsOf: body)
    return packet
  }
  mutating func append(_ data: Data) throws -> [Bytes] {
    backlog.append(data)
    var out: [Bytes] = []
    while backlog.count >= 4 {
      let n = backlog.prefix(4).reduce(0) { $0 * 256 + Int($1) }
      try check((1...Self.limit).contains(n))
      guard backlog.count >= n + 4 else { break }
      out.append(Bytes(backlog.dropFirst(4).prefix(n)))
      backlog.removeFirst(4 + n)
    }
    return out
  }
}

struct Snapshot {
  let phase: Phase
  let step, me, turn, remaining, round: Int
  let names: [String]
  let hand, discards: [Card]
  let fixed: [[[Card]]]
  let counts, waiting: [Int]
  let rows: [ResultRow]
  let code: String
  let winning: Set<Int>
  let drawMS: Int?
  let metrics: [PeerMetrics]
  init(_ t: Table, drawMS: Int?, metrics: [PeerMetrics] = []) {
    self.metrics = metrics
    self.drawMS = drawMS
    phase = t.phase
    step = t.step
    me = t.me
    turn = t.turn
    remaining = t.remaining
    round = t.round
    names = t.players.map(\.name)
    hand = t.hand
    discards = t.discards
    fixed = t.fixed
    counts = t.hands.map(\.count)
    waiting = t.waiting
    rows = t.rows
    code = t.code
    winning = Set(t.hand.map(\.id).filter(t.canWin))
  }
}

enum Screen {
  case multiplayer(RoomLobby)
  case lobby(host: Bool, rooms: [String: String], names: [String], status: String)
  case table(Snapshot)
  case failed(String)
}

// Called only on the game queue. The host relays signed envelopes verbatim.
// Clients verify even messages received from the host.
final class Coordinator {
  let identity: Identity
  let host: Bool
  let solo: Bool
  let name: String
  let publish: (Screen) -> Void
  var link: Link?
  private var streams: [String: Framer] = [:]
  private var boxes: [String: Box] = [:]
  private var entries: [String: Bytes] = [:]
  private var peers: [String] = []
  private var rooms: [String: String] = [:]
  private var table: Table?
  private var bots: [Table] = []
  private var status = ""
  private var closed = false
  private var joining: String?
  private var drawStarted: ContinuousClock.Instant?
  private var lastDrawMS: Int?
  init(name: String, host: Bool, solo: Bool = false, publish: @escaping (Screen) -> Void) {
    self.name = name
    self.host = host
    self.solo = solo
    self.publish = publish
    identity = Identity(name: name)
  }
  func start() {
    run {
      if solo {
        let robot = Identity(name: "Mai")
        let roster = [identity.entry, robot.entry]
        table = try Table(identity, roster: roster)
        bots = [try Table(robot, roster: roster)]
        try send(.approve)
      } else {
        status = host ? "Đang chờ bạn vào bàn…" : "Đang tìm bàn ở gần…"
        refresh()
        link?.start(host: host, name: name)
      }
    }
  }
  func join(_ id: String) {
    guard !closed, !host, joining == nil else { return }
    joining = id
    status = "Đang kết nối…"
    rooms.removeAll()
    refresh()
    link?.join(id)
  }
  func begin() {
    guard !closed, host, table == nil, !peers.isEmpty else { return }
    run {
      link?.closeLobby()
      let roster = [identity.entry] + peers.map { entries[$0]! }
      table = try Table(identity, roster: roster)
      let packet = [UInt8(1)] + roster.flatMap { [UInt8($0.count)] + $0 }
      try broadcast(packet)
      refresh()
    }
  }
  func act(_ action: Action, step: Int) {
    guard let t = table, !closed, t.step == step, t.waiting.contains(t.me) else { return }
    if case .draw = action, !solo { drawStarted = ContinuousClock.now }
    run { try send(action) }
  }
  func stop() {
    closed = true
    link?.stop()
    link = nil
    bots.removeAll()
    table = nil
    boxes.removeAll()
  }
  private func run(_ body: () throws -> Void) {
    guard !closed else { return }
    do { try body() } catch { fail(error.localizedDescription) }
  }
  private func fail(_ message: String) {
    if table?.phase != .done { publish(.failed(message)) }
    stop()
  }
  private func refresh() {
    if let t = table {
      if let start = drawStarted, t.phase == .play, t.me == t.turn {
        let time = start.duration(to: ContinuousClock.now).components
        lastDrawMS = Int(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000)
        drawStarted = nil
      }
      publish(.table(Snapshot(t, drawMS: lastDrawMS)))
    } else {
      let names = peers.compactMap { id in entries[id].flatMap { try? Player($0).name } }
      publish(.lobby(host: host, rooms: rooms, names: [name] + names, status: status))
    }
  }
  func event(_ e: LinkEvent) {
    guard !closed, table?.phase != .done else { return }
    run {
      switch e {
      case .found(let id, let label):
        if joining == nil {
          rooms[id] = label
          refresh()
        }
      case .lost(let id):
        rooms[id] = nil
        if joining == nil { refresh() }
      case .connected(let id):
        guard table == nil && streams[id] == nil && streams.count < (host ? 3 : 1) else { return }
        streams[id] = Framer()
        try link?.write(Framer.wrap(identity.entry), to: id)
      case .bytes(let id, let data):
        guard var stream = streams[id] else { return }
        let packets = try stream.append(data)
        streams[id] = stream
        for packet in packets { try handle(packet, from: id) }
      case .closed(let id):
        if table != nil && peers.contains(id) { throw Fault.peer }
        streams[id] = nil
        boxes[id] = nil
        entries[id] = nil
        peers.removeAll { $0 == id }
        if !host { throw Fault.peer }
        refresh()
      case .error(let message): fail(message)
      }
    }
  }
  private func broadcast(_ data: Bytes, except: String? = nil) throws {
    for p in peers where p != except {
      guard let box = boxes[p], let link else { throw Fault.peer }
      try link.write(Framer.wrap(box.encrypt(data)), to: p)
    }
  }
  private func handle(_ bytes: Bytes, from id: String) throws {
    guard let box = boxes[id] else {
      guard table == nil else { return }
      let other = try Player(bytes)
      boxes[id] = try Box(local: identity, remote: other.key)
      entries[id] = bytes
      peers.append(id)
      status = host ? "Có thể bắt đầu hoặc chờ thêm bạn." : "Đã vào bàn. Đang chờ chủ bàn…"
      refresh()
      return
    }
    let plain = try box.decrypt(bytes)
    var reader = Reader(plain)
    switch try reader.byte() {
    case 1:
      try check(!host && table == nil)
      var roster: [Bytes] = []
      while reader.offset < plain.count {
        try check(roster.count < 4)
        let count = try reader.byte()
        roster.append(try reader.take(count))
      }
      try check(roster.first == entries[id])
      table = try Table(identity, roster: roster)
      refresh()
    case 2:
      guard let t = table else { throw Fault.state }
      let packet = Bytes(plain.dropFirst())
      try check(packet.count >= 130 && Int(packet[65]) != t.me)
      if host { try check(Int(packet[65]) == (peers.firstIndex(of: id) ?? -2) + 1) }
      try t.receive(packet)
      if host { try broadcast(plain, except: id) }
      try pump()
    default: throw Fault.invalid
    }
  }
  private func deliver(_ action: Action, by actor: Table) throws {
    guard let t = table else { throw Fault.state }
    let packet = try actor.message(action)
    try t.receive(packet)
    for bot in bots { try bot.receive(packet) }
    if !solo { try broadcast([2] + packet) }
  }
  private func send(_ action: Action) throws {
    guard let t = table else { return }
    try deliver(action, by: t)
    try pump()
  }
  private func pump() throws {
    guard let t = table else { return }
    while true {
      refresh()
      if t.needsAuto {
        try deliver(.automatic, by: t)
      } else if let bot = bots.first, let action = bot.botAction() {
        try deliver(action, by: bot)
      } else {
        return
      }
    }
  }
}
