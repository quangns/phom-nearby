import Foundation

// Game adapter: all room negotiation, routing and retransmission live in
// RoomNetwork. The same transport can carry other games' opaque payloads.
final class NetworkGame {
  let network: RoomNetwork
  private let publish: (Screen) -> Void
  private var table: Table?
  private var started = false
  private var readySent = false
  private var readyPeers = Set<String>()
  private var stopped = false
  private var drawStarted: ContinuousClock.Instant?
  private var drawMS: Int?
  init(network: RoomNetwork, publish: @escaping (Screen) -> Void) {
    self.network = network; self.publish = publish
    network.onChange = { [weak self] in self?.update() }
    network.onPayload = { [weak self] id, data in self?.run { try self?.receive(id, data) } }
    network.onFailure = { [weak self] error in self?.fail(error) }
  }
  func start() { network.start() }
  func tick() { network.tick() }
  func join(_ id: String) { network.join(id) }
  func approve(_ id: String, allow: Bool) { network.approve(id, allow: allow) }
  func refreshInvite() { network.refreshInvite() }
  func begin() {
    guard network.host, table == nil, !network.admitted.isEmpty,
          network.admitted.allSatisfy(network.active) else { return }
    run {
      let roster = network.roster
      table = try Table(network.identity, roster: roster)
      try network.lockRoster(roster)
      let message = [UInt8(0x20)] + roster.flatMap { [UInt8($0.count)] + $0 }
      for id in network.admitted { try network.send(message, to: id) }
      try readiness()
    }
  }
  func act(_ action: Action, step: Int) {
    guard started, let t = table, t.step == step, t.waiting.contains(t.me),
          network.requiredPeers().allSatisfy(network.active) else { return }
    if case .draw = action { drawStarted = ContinuousClock.now }
    run { try deliver(action); try pump() }
  }
  private func update() {
    run {
      try readiness()
      refresh()
    }
  }
  private func refresh() {
    guard !stopped else { return }
    if let t = table, started {
      if let start = drawStarted, t.phase == .play, t.me == t.turn {
        let time = start.duration(to: ContinuousClock.now).components
        drawMS = Int(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000)
        drawStarted = nil
      }
      publish(.table(Snapshot(t, drawMS: drawMS, metrics: network.metrics)))
    } else {
      let names: [String]
      if network.host { names = network.roster.compactMap { try? Player($0).name } }
      else if let t = table { names = t.players.map(\.name) }
      else { names = [network.localName] }
      publish(.multiplayer(RoomLobby(host: network.host, localFingerprint: network.localTag.uppercased(), topology: network.topology,
           rooms: network.room == nil ? network.rooms : [], members: names, pending: network.pending,
           invite: network.locked ? nil : network.invite, status: network.status,
           canStart: network.host && table == nil && !network.admitted.isEmpty &&
             network.admitted.allSatisfy(network.active), metrics: network.metrics,
           notices: network.notices, journal: network.journal)))
    }
  }
  private func readiness() throws {
    guard table != nil, network.meshReady, !started else { return }
    if network.host {
      if Set(network.admitted) == readyPeers {
        // Set the flag before publishing/sending (callbacks can re-enter).
        started = true
        for id in network.admitted { try network.send([0x22], to: id) }
      }
    } else if !readySent, let h = network.hostID {
      readySent = true
      try network.send([0x21], to: h)
    }
  }
  private func receive(_ id: String, _ data: Bytes) throws {
    guard let tag = data.first else { throw Fault.invalid }
    switch tag {
    case 0x20:
      try check(!network.host && id == network.hostID && table == nil && network.accepted)
      var reader = Reader(Bytes(data.dropFirst()))
      var roster: [Bytes] = []
      while reader.offset < reader.bytes.count {
        try check(roster.count < 4)
        let size = try reader.byte()
        roster.append(try reader.take(size))
      }
      table = try Table(network.identity, roster: roster)
      try network.lockRoster(roster)
      try readiness()
    case 0x21:
      try check(network.host && table != nil && network.admitted.contains(id) && data.count == 1)
      readyPeers.insert(id)
      try readiness()
    case 0x22:
      try check(!network.host && id == network.hostID && table != nil && readySent && data.count == 1)
      started = true
      try pump()
    case 0x23:
      guard let t = table else { throw Fault.state }
      let packet = Bytes(data.dropFirst())
      try check(packet.count >= 130)
      let seat = Int(packet[65])
      try check(t.players.indices.contains(seat) && seat != t.me)
      let sender = peerID(t.players[seat].entry)
      if network.topology == .mesh || network.host { try check(sender == id) }
      else { try check(id == network.hostID) }
      // Transport reliability prevents duplicate messages on different paths.
      // Signatures and the hash chain still verify independent of transport.
      try t.receive(packet)
      if network.topology == .star && network.host {
        for target in network.admitted where target != id { try network.send(data, to: target) }
      }
      if started { try pump() }
    default: throw Fault.invalid
    }
    refresh()
  }
  private func deliver(_ action: Action) throws {
    guard let t = table else { throw Fault.state }
    let packet = try t.message(action)
    try t.receive(packet)
    for id in network.requiredPeers() { try network.send([0x23] + packet, to: id) }
  }
  private func pump() throws {
    guard started, let t = table else { return }
    while t.needsAuto { try deliver(.automatic) }
    refresh()
  }
  private func run(_ f: () throws -> Void) {
    guard !stopped else { return }
    do { try f() } catch { fail(error.localizedDescription) }
  }
  private func fail(_ message: String) {
    guard !stopped else { return }
    publish(.failed(message))
    stop()
  }
  func stop() { stopped = true; network.stop(); table = nil }
}
