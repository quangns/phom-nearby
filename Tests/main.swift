import Foundation

func rejects(_ name: String, _ block: () throws -> Void) {
  do {
    try block()
    fatalError("Accepted: \(name)")
  } catch {}
}
func test(_ n: Int) throws {
  let ids = (0..<n).map { Identity(name: "Người \($0 + 1)") }
  let roster = ids.map(\.entry)
  rejects("duplicate seat") { _ = try Table(ids[0], roster: [roster[0], roster[0]]) }
  var bad = roster[1]
  bad[bad.count - 1] ^= 1
  rejects("bad key proof") { _ = try Player(bad) }
  let tables = try ids.map { try Table($0, roster: roster) }
  let a = tables[0]
  let adversaryTest = try Table(ids[1], roster: roster)
  var frames = 0
  var draws = 0
  var eats = 0
  while a.phase != .done {
    precondition(a.step < 100)
    precondition(Set(tables.map(\.chain)).count == 1)
    let old = a.phase
    var messages: [Bytes] = []
    for i in a.expected {
      let t = tables[i]
      let action: Action
      if t.phase == .choose && n == 4 {
        action = .draw
      } else if case .discard(let id, _) = t.botAction() {
        action = .discard(id, win: false)
      } else {
        action = t.botAction()!
      }
      if case .eat = action { eats += 1 }
      let packet = try t.message(action)
      if t.phase == .confirm {
        var forged = packet
        forged[0] ^= 1
        rejects("signature") { try a.receive(forged) }
      }
      if t.phase == .mix(0) {
        var proof = Bytes(packet.dropFirst(130))
        proof[52 * 64] ^= 1
        rejects("shuffle challenge") { _ = try Shuffle.verify(proof, t.deck, t.key, t.chain) }
        proof[52 * 64 + 16] = 255
        rejects("permutation") { _ = try Shuffle.verify(proof, t.deck, t.key, t.chain) }
      }
      if t.phase == .play {
        rejects("invalid owner") { _ = try t.message(.discard(52, win: false)) }
        rejects("out of turn") { _ = try tables[(i + 1) % n].message(.draw) }
      }
      if t.phase == .draw { precondition(packet.count == 226) }
      messages.append(packet)
    }
    if old == .draw { draws += 1 }
    if adversaryTest.phase != .play { for p in messages { try adversaryTest.receive(p) } }
    for t in tables {
      for p in messages.shuffled() { try t.receive(p) }
      rejects("replay") { try t.receive(messages[0]) }
    }
    frames += messages.count
    if old == .deal {
      let cards = tables.flatMap { $0.hand.map(\.face) }
      precondition(cards.count == n * 9 + 1 && Set(cards).count == cards.count)
      precondition(a.hand.count == 10 && tables[1].hand.count == 9)
      let packet = try a.message(.discard(a.hand[0].id, win: false))
      var fake = Bytes(packet.dropFirst(64))
      fake[66] = UInt8(a.hand[1].id)
      let injected = ids[0].sign(fake)
      rejects("swapped card proof") { try adversaryTest.receive(injected) }
    }
  }
  precondition(Set(tables.map(\.chain)).count == 1)
  for t in tables {
    precondition(t.rows.count == n && t.rows.map(\.seat) == a.rows.map(\.seat))
    let cards = t.rows.flatMap { $0.groups.flatMap { $0 } + $0.rest } + t.discards
    precondition(cards.count == t.next && Set(cards.map(\.face)).count == cards.count)
  }
  print("PASS \(n) seats, \(frames) signed messages, \(draws) draws, \(eats) captures")
}
let example = [0, 1, 2, 13, 26, 39, 9, 10, 11].map { Card(id: $0, face: $0) }
precondition(ResultRow.best(example).points == 0)
precondition(!Card.meld([example[0], example[2], example[6]]))
precondition(!Card.meld([example[0], example[0], example[0]]))
if ProcessInfo.processInfo.environment["V2_ONLY"] == nil { for n in 2...4 { try test(n) } }

final class Bus {
  var peers: [Coordinator] = []
  var screens: [Int: Screen] = [:]
  var events: [(Int, LinkEvent)] = []
  func flush() {
    var index = 0
    while index < events.count {
      let (i, e) = events[index]
      index += 1
      peers[i].event(e)
    }
    events.removeAll()
  }
  func snap(_ i: Int) -> Snapshot {
    guard case .table(let s) = screens[i] else { fatalError("No table") }
    return s
  }
  func play(_ count: Int) {
    for i in 0..<count {
      let p = Coordinator(name: "Người \(i)", host: i == 0, solo: count == 1) {
        [unowned self] screen in
        if case .failed(let msg) = screen { fatalError(msg) }
        self.screens[i] = screen
      }
      peers.append(p)
      if count > 1 { p.link = TestLink(self, i) }
      p.start()
    }
    if count > 1 {
      for i in 1..<count {
        peers[i].event(.connected("0"))
        peers[0].event(.connected(String(i)))
      }
      flush()
      peers[0].begin()
      flush()
      for i in 0..<count {
        precondition(snap(i).code == snap(0).code)
        peers[i].act(.approve, step: 0)
      }
      flush()
    }
    var loops = 0
    while snap(0).phase != .done {
      loops += 1
      precondition(loops < 40)
      let i = snap(0).turn
      let s = snap(i)
      for j in 0..<count { precondition(snap(j).step == s.step) }
      switch s.phase {
      case .play: peers[i].act(.discard(s.hand[0].id, win: false), step: s.step)
      case .choose: peers[i].act(.draw, step: s.step)
      default: fatalError("stalled \(s.phase)")
      }
      flush()
      if s.phase == .choose && count > 1 { precondition(snap(i).drawMS != nil) }
    }
    for j in 0..<count { precondition(snap(j).rows.map(\.seat) == snap(0).rows.map(\.seat)) }
    print("PASS room with \(count) device(s), \(loops) manual actions")
  }
}
final class TestLink: Link {
  unowned let bus: Bus
  let seat: Int
  init(_ b: Bus, _ i: Int) {
    bus = b
    seat = i
  }
  func start(host: Bool, name: String) {}
  func join(_ id: String) {}
  func closeLobby() {}
  func stop() {}
  func write(_ data: Data, to id: String) throws {
    var rest = data
    while !rest.isEmpty {
      let chunk = rest.prefix(Int.random(in: 1...256))
      bus.events.append((Int(id)!, .bytes(String(seat), Data(chunk))))
      rest.removeFirst(chunk.count)
    }
  }
}
var stream = Framer()
rejects("oversized frame") { _ = try stream.append(Data([255, 255, 255, 255])) }
let alice = Identity(name: "A")
let bob = Identity(name: "B")
let ab = try Box(local: alice, remote: Player(bob.entry).key)
let ba = try Box(local: bob, remote: Player(alice.entry).key)
var sealed = try ab.encrypt([7, 11])
let clean = try ba.decrypt(sealed)
precondition(clean == [7, 11])
sealed[25] ^= 1
rejects("damaged ciphertext") { _ = try ba.decrypt(sealed) }
if ProcessInfo.processInfo.environment["V2_ONLY"] == nil { for n in [1, 2, 3, 4] { Bus().play(n) } }

// Multi-radio in-memory harness: physical stream fragmentation, direct edge
// inspection, transport loss, delayed acknowledgments and reconnect.
final class RadioBus {
  struct Address: Hashable { let device: Int; let kind: RadioKind; let raw: String }
  var devices: [RoomNetwork] = []
  var games: [NetworkGame] = []
  var screens: [Int: Screen] = [:]
  var radios: [Int: [RadioKind: FakeRadio]] = [:]
  var adverts: [Int: [RadioKind: String]] = [:]
  var edges: [Address: Address] = [:]
  var events: [(Int, RadioKind, LinkEvent)] = []
  var disabled = Set<RadioKind>()
  var now: UInt64 = 10_000
  var dropNext: RadioKind?
  var writeCounts: [RadioKind: Int] = [:]
  func register(_ radio: FakeRadio) {
    radios[radio.device,default: [:]][radio.kind] = radio
    for (other,values) in adverts where other != radio.device {
      if let name = values[radio.kind], !disabled.contains(radio.kind) {
        events.append((radio.device,radio.kind,.found("peer:\(other)",name)))
      }
    }
  }
  func advertise(_ device: Int, _ kind: RadioKind, _ name: String) {
    adverts[device,default: [:]][kind] = name
    guard !disabled.contains(kind) else { return }
    for (other, values) in radios where other != device && values[kind] != nil {
      events.append((other,kind,.found("peer:\(device)",name)))
    }
  }
  func connect(_ device: Int, _ kind: RadioKind, _ id: String) {
    guard !disabled.contains(kind), let other = Int(id.dropFirst(5)), other != device,
          radios[other]?[kind] != nil, adverts[other]?[kind] != nil else { return }
    let a = Address(device: device, kind: kind, raw: id)
    let b = Address(device: other, kind: kind, raw: "incoming:\(device)")
    guard edges[a] == nil && edges[b] == nil else { return }
    edges[a] = b; edges[b] = a
    events.append((device,kind,.connected(a.raw)))
    events.append((other,kind,.connected(b.raw)))
  }
  func disconnect(_ a: Address) {
    guard let b = edges.removeValue(forKey: a) else { return }
    edges[b] = nil
    events.append((a.device,a.kind,.closed(a.raw)))
    events.append((b.device,b.kind,.closed(b.raw)))
  }
  func fail(_ kind: RadioKind) {
    disabled.insert(kind)
    for a in Array(edges.keys) where a.kind == kind { disconnect(a) }
    for (from, values) in radios where values[kind] != nil {
      for to in adverts.keys where to != from { events.append((from,kind,.lost("peer:\(to)"))) }
    }
  }
  func recover(_ kind: RadioKind) {
    disabled.remove(kind)
    for (from, values) in radios where values[kind] != nil {
      for (to, info) in adverts where to != from {
        if let name = info[kind] { events.append((from,kind,.found("peer:\(to)",name))) }
      }
    }
  }
  func write(_ a: Address, _ data: Data) throws {
    guard !disabled.contains(a.kind), let b = edges[a] else { throw Fault.peer }
    writeCounts[a.kind,default: 0] += 1
    if dropNext == a.kind { dropNext = nil; return }
    // Chunk sizes simulate varying ATT MTUs and TCP segmentation.
    var rest = data
    while !rest.isEmpty {
      let chunk = rest.prefix(min(1711, rest.count))
      events.append((b.device,b.kind,.bytes(b.raw,Data(chunk))))
      rest.removeFirst(chunk.count)
    }
  }
  func drain() {
    var i = 0
    while i < events.count {
      precondition(i < 500_000, "runaway event loop")
      let (d,k,e) = events[i]; i += 1
      devices[d].event(k,e)
    }
    events.removeAll()
  }
  func advance(_ ms: UInt64 = 5000) {
    now += ms
    for g in games { g.tick() }
    drain()
  }
  func add(host: Bool, topology: Topology, privateRoom: Bool, invite: RoomInvite? = nil) {
    let i = devices.count
    let network = RoomNetwork(identity: Identity(name: "P\(i)"), host: host, topology: topology,
                              isPrivate: privateRoom, joiningInvite: invite, clock: { [unowned self] in self.now })
    let game = NetworkGame(network: network) { [weak self] screen in
      guard let self else { return }
      if case .failed(let reason) = screen { print("Peer \(i) ended: \(reason)"); }
      self.screens[i] = screen
    }
    devices.append(network); games.append(game)
    for kind: RadioKind in [.lan,.ble] {
      let r = FakeRadio(bus: self, device: i, kind: kind)
      network.addRadio(kind,r)
    }
    game.start()
    drain()
  }
  func snap(_ i: Int) -> Snapshot {
    guard case .table(let s) = screens[i] else {
      fatalError("peer \(i) not playing; \(String(describing: screens[i]))")
    }
    return s
  }
  func links(_ kind: RadioKind) -> Int { edges.keys.filter { $0.kind == kind }.count / 2 }
}
final class FakeRadio: RadioLink {
  unowned let bus: RadioBus
  let device: Int
  let kind: RadioKind
  init(bus: RadioBus, device: Int, kind: RadioKind) {
    self.bus = bus; self.device = device; self.kind = kind
  }
  func start() { bus.register(self) }
  func advertise(_ name: String) { bus.advertise(device,kind,name) }
  func connect(_ id: String) { bus.connect(device,kind,id) }
  func disconnect(_ id: String) { bus.disconnect(.init(device: device,kind: kind,raw: id)) }
  func write(_ data: Data, to id: String) throws { try bus.write(.init(device: device,kind: kind,raw: id),data) }
  func stop() {
    for address in Array(bus.edges.keys) where address.device == device && address.kind == kind {
      bus.disconnect(address)
    }
  }
}

func testNewRoom(_ n: Int, _ topology: Topology, privateRoom: Bool, loseWiFi: Bool) throws {
  let bus = RadioBus()
  bus.add(host: true, topology: topology, privateRoom: privateRoom)
  let ticket = bus.devices[0].invite!
  let parsed = try RoomInvite.parse(ticket.code); precondition(parsed == ticket)
  rejects("expired QR") { _ = try RoomInvite.parse(ticket.code, now: Date(timeIntervalSince1970: Double(ticket.expires + 1))) }
  for i in 1..<n {
    bus.add(host: false, topology: .star, privateRoom: false, invite: privateRoom ? ticket : nil)
    if !privateRoom {
      precondition(bus.devices[i].rooms.count == 1)
      bus.games[i].join(bus.devices[i].rooms[0].id); bus.drain()
    } else { precondition(bus.devices[i].rooms.isEmpty) }
    bus.advance()
  }
  precondition(bus.devices[0].admitted.isEmpty, "must require approval")
  precondition(bus.devices[0].pending.count == n - 1)
  for request in bus.devices[0].pending { bus.games[0].approve(request.id,allow: true) }
  bus.drain()
  for i in 1..<n { precondition(bus.devices[i].accepted) }
  bus.games[0].begin()
  bus.drain()
  for _ in 0..<5 { bus.advance() }
  let expected = topology == .mesh ? n * (n-1) / 2 : n-1
  precondition(bus.links(.lan) == expected, "expected \(expected) direct links, got \(bus.links(.lan))")
  precondition(bus.links(.ble) == expected)
  for i in 0..<n { precondition(bus.snap(i).phase == .confirm) }
  for i in 0..<n { bus.games[i].act(.approve,step: bus.snap(i).step) }
  bus.drain()
  for _ in 0..<4 { bus.advance() }
  let dealt = bus.screens.count
  precondition(dealt == n && bus.snap(0).phase == .play)
  let startChain = bus.snap(0).step
  if loseWiFi {
    // Lose a complete action before its ACK, then remove LAN. The same signed
    // packet must be retransmitted on BLE, not recomputed.
    let i = (0..<n).first { bus.snap($0).me == bus.snap(0).turn }!
    let s = bus.snap(i)
    bus.dropNext = .lan
    bus.games[i].act(.discard(s.hand[0].id,win: false),step: s.step)
    bus.fail(.lan); bus.drain()
    for _ in 0..<4 { bus.advance() }
    precondition(bus.snap(0).step > startChain)
    precondition(bus.devices.allSatisfy { $0.metrics.allSatisfy { $0.path == "BLE" } })
    // All paths down temporarily: retain the same Table, keys and sequence.
    let pausedStep = bus.snap(0).step
    bus.fail(.ble); bus.drain(); bus.advance(10000)
    precondition(bus.snap(0).step == pausedStep)
    precondition(bus.devices.allSatisfy { $0.metrics.allSatisfy { !$0.ready } })
    // Restore Wi-Fi while the logical session is in progress.
    bus.recover(.lan); bus.drain()
    for _ in 0..<4 { bus.advance() }
    precondition(bus.links(.lan) == expected)
    precondition(bus.devices.allSatisfy { $0.metrics.allSatisfy { $0.path == "LAN" } })
  }
  var steps = 0
  while bus.snap(0).phase != .done {
    steps += 1
    if steps >= 60 {
      print("TIMEOUT",n,topology)
      for k in 0..<n { print("peer",k,"phase",bus.snap(k).phase,"step",bus.snap(k).step,"turn",bus.snap(k).turn,"waiting",bus.snap(k).waiting,"metrics",bus.devices[k].metrics) }
      fatalError("timeout")
    }
    let i = (0..<n).first { bus.snap($0).me == bus.snap(0).turn }!
    let s = bus.snap(i)
    switch s.phase {
    case .choose: bus.games[i].act(.draw,step: s.step)
    case .play: bus.games[i].act(.discard(s.hand[0].id,win: false),step: s.step)
    default: fatalError("stalled: \(s.phase)")
    }
    bus.drain()
    for _ in 0..<2 { bus.advance() }
    for j in 0..<n {
      if bus.snap(j).step != bus.snap(0).step {
        print("DIVERGENCE \(n) \(topology) at action \(steps), steps " + (0..<n).map { String(bus.snap($0).step) }.joined(separator: ","))
        for k in 0..<n { print("peer \(k) phase=\(bus.snap(k).phase) waiting=\(bus.snap(k).waiting) metrics=\(bus.devices[k].metrics)") }
        fatalError("mismatched step")
      }
    }
  }
  for i in 0..<n { precondition(bus.snap(i).rows.map(\.seat) == bus.snap(0).rows.map(\.seat)) }
  print("PASS v2 \(n) \(topology.rawValue), private=\(privateRoom), direct edges=\(expected), failover=\(loseWiFi)")
  for game in bus.games { game.stop() }
}
func testAdmission() {
  let bus = RadioBus()
  bus.add(host: true, topology: .mesh, privateRoom: true)
  let t = bus.devices[0].invite!
  let fake = RoomInvite(version: 2, room: t.room, hostKey: t.hostKey, token: Data(randomBytes(32)),
                        expires: t.expires, topology: t.topology)
  bus.add(host: false, topology: .mesh, privateRoom: false, invite: fake)
  bus.advance()
  precondition(bus.devices[0].pending.isEmpty)
  bus.add(host: false, topology: .mesh, privateRoom: false, invite: t)
  bus.advance()
  precondition(bus.devices[0].pending.count == 1)
  bus.games[0].approve(bus.devices[0].pending[0].id,allow: false)
  bus.drain(); bus.advance()
  precondition(bus.devices[0].admitted.isEmpty)
  print("PASS v2 wrong room token / host rejection")
  for game in bus.games { game.stop() }
}
testAdmission()
for n in (ProcessInfo.processInfo.environment["N_ONLY"].flatMap(Int.init).map { [$0] } ?? [2,3,4]) {
  try testNewRoom(n,.star,privateRoom: false,loseWiFi: true)
  try testNewRoom(n,.mesh,privateRoom: true,loseWiFi: true)
}

// Closer to the real iOS adapters than RadioBus:
// - Bonjour-style raw IDs contain the advertised name, so a host renaming its
//   advert (public -> hidden when the roster locks) shows up as lost + found;
// - several radios run at once (LAN, Apple P2P, BLE) and every dial creates a
//   separate socket, including both directions of the same pair;
// - events of different sockets interleave in a random order (per-socket order
//   is preserved), like callbacks from Network.framework and CoreBluetooth.
final class RealisticBus {
  struct Sock: Hashable { let device: Int; let kind: RadioKind; let raw: String }
  var rng = SystemRandomNumberGenerator()
  var devices: [RoomNetwork] = []
  var games: [NetworkGame] = []
  var screens: [Int: Screen] = [:]
  var adverts: [Int: [RadioKind: String]] = [:]
  var links: [Sock: Sock] = [:]
  // One FIFO per receiving socket (or per discovery stream): order inside a
  // socket is preserved, different sockets interleave randomly.
  var queues: [String: [(Int, RadioKind, LinkEvent)]] = [:]
  var now: UInt64 = 10_000
  var counter = 0
  func rawID(_ device: Int, _ name: String) -> String { "svc:\(device):\(name)" }
  func lane(_ e: (Int, RadioKind, LinkEvent)) -> String {
    switch e.2 {
    case .connected(let r), .bytes(let r, _), .closed(let r): return "\(e.0)/\(e.1.rawValue)/\(r)"
    default: return "\(e.0)/\(e.1.rawValue)/discovery"
    }
  }
  func post(_ e: (Int, RadioKind, LinkEvent)) { queues[lane(e), default: []].append(e) }
  func post(stream: [(Int, RadioKind, LinkEvent)]) { for e in stream { post(e) } }
  func advertise(_ device: Int, _ kind: RadioKind, _ name: String) {
    let old = adverts[device]?[kind]
    adverts[device, default: [:]][kind] = name
    for other in devices.indices where other != device {
      if let old { post((other, kind, .lost(rawID(device, old)))) }
      post((other, kind, .found(rawID(device, name), name)))
    }
  }
  func connect(_ device: Int, _ kind: RadioKind, _ raw: String) {
    let parts = raw.split(separator: ":", maxSplits: 2)
    guard parts.count == 3, let other = Int(parts[1]), adverts[other]?[kind] == String(parts[2]) else {
      post((device, kind, .closed(raw))); return
    }
    counter += 1
    let a = Sock(device: device, kind: kind, raw: raw)
    let b = Sock(device: other, kind: kind, raw: "in:\(counter)")
    links[a] = b; links[b] = a
    post((other, kind, .connected(b.raw)))
    post((device, kind, .connected(a.raw)))
  }
  func write(_ s: Sock, _ data: Data) throws {
    guard let peer = links[s] else { throw Fault.peer }
    var parts: [(Int, RadioKind, LinkEvent)] = []
    var rest = data
    while !rest.isEmpty {
      let n = min(rest.count, s.kind == .ble ? 182 : 1400)
      parts.append((peer.device, peer.kind, .bytes(peer.raw, Data(rest.prefix(n)))))
      rest.removeFirst(n)
    }
    post(stream: parts)
  }
  func disconnect(_ s: Sock) {
    guard let peer = links.removeValue(forKey: s) else { return }
    links[peer] = nil
    post((peer.device, peer.kind, .closed(peer.raw)))
    post((s.device, s.kind, .closed(s.raw)))
  }
  func drain() {
    var steps = 0
    while !queues.isEmpty {
      steps += 1; precondition(steps < 400_000, "runaway")
      let k = queues.keys.randomElement(using: &rng)!
      let e = queues[k]!.removeFirst()
      if queues[k]!.isEmpty { queues[k] = nil }
      devices[e.0].event(e.1, e.2)
    }
  }
  func advance(_ ms: UInt64 = 1000) { now += ms; for g in games { g.tick() }; drain() }
  func add(host: Bool, topology: Topology) {
    let i = devices.count
    let network = RoomNetwork(identity: Identity(name: "R\(i)"), host: host, topology: topology,
                              isPrivate: false, clock: { [unowned self] in self.now })
    let game = NetworkGame(network: network) { [weak self] s in self?.screens[i] = s }
    devices.append(network); games.append(game)
    for kind: RadioKind in [.lan, .appleP2P, .ble] {
      network.addRadio(kind, RealisticRadio(bus: self, device: i, kind: kind))
    }
    game.start(); drain()
    // Late joiners see already advertised hosts.
    for (other, values) in adverts where other != i {
      for (kind, name) in values { post((i, kind, .found(rawID(other, name), name))) }
    }
    drain()
  }
  func table(_ i: Int) -> Snapshot? { if case .table(let s) = screens[i] { return s }; return nil }
}
final class RealisticRadio: RadioLink {
  unowned let bus: RealisticBus
  let device: Int, kind: RadioKind
  init(bus: RealisticBus, device: Int, kind: RadioKind) { self.bus = bus; self.device = device; self.kind = kind }
  func start() {}
  func advertise(_ name: String) { bus.advertise(device, kind, name) }
  func connect(_ id: String) { bus.connect(device, kind, id) }
  func disconnect(_ id: String) { bus.disconnect(.init(device: device, kind: kind, raw: id)) }
  func write(_ data: Data, to id: String) throws { try bus.write(.init(device: device, kind: kind, raw: id), data) }
  func stop() { for s in Array(bus.links.keys) where s.device == device && s.kind == kind { bus.disconnect(s) } }
}
func testRealistic(_ n: Int, _ topology: Topology, round: Int) {
  let bus = RealisticBus()
  bus.add(host: true, topology: topology)
  for i in 1..<n {
    bus.add(host: false, topology: .mesh)
    precondition(bus.devices[i].rooms.count == 1, "guest \(i) sees \(bus.devices[i].rooms.count) rooms")
    bus.games[i].join(bus.devices[i].rooms[0].id); bus.drain()
    for _ in 0..<3 { bus.advance() }
  }
  for _ in 0..<5 { bus.advance() }
  if bus.devices[0].pending.count != n - 1 {
    for k in 0..<n { print("--- device \(k) host=\(bus.devices[k].host) count=\(bus.devices[k].journal.count) disc=\(bus.devices[k].rooms) status=\(bus.devices[k].status)"); print(bus.devices[k].journal.joined(separator: "\n")) }
    fatalError("pending \(bus.devices[0].pending.count) n=\(n) \(topology)")
  }
  for r in bus.devices[0].pending { bus.games[0].approve(r.id, allow: true) }
  bus.drain()
  for _ in 0..<3 { bus.advance() }
  for i in 1..<n { precondition(bus.devices[i].accepted, "guest \(i) not accepted") }
  bus.games[0].begin(); bus.drain()
  for _ in 0..<15 { bus.advance() }
  for i in 0..<n {
    guard let s = bus.table(i), s.phase == .confirm else {
      fatalError("device \(i) not at confirm: \(String(describing: bus.screens[i]))\n" + bus.devices[i].journal.joined(separator: "\n"))
    }
  }
  for i in 0..<n { bus.games[i].act(.approve, step: bus.table(i)!.step) }
  bus.drain()
  var guardSteps = 0
  while bus.table(0)!.phase != .done {
    guardSteps += 1; precondition(guardSteps < 400, "stalled in \(bus.table(0)!.phase)")
    bus.advance()
    guard let s0 = bus.table(0), case .play = s0.phase else {
      if let s0 = bus.table(0), s0.phase == .choose, let i = (0..<n).first(where: { bus.table($0)!.me == s0.turn }) {
        let s = bus.table(i)!; if s.waiting.contains(s.me) { bus.games[i].act(.draw, step: s.step) }
      }
      continue
    }
    if let i = (0..<n).first(where: { bus.table($0)!.me == s0.turn }) {
      let s = bus.table(i)!
      if s.phase == .play, s.waiting.contains(s.me) { bus.games[i].act(.discard(s.hand[0].id, win: false), step: s.step) }
    }
  }
  for _ in 0..<10 { bus.advance() }
  for i in 0..<n where bus.table(i)!.rows.map(\.seat) != bus.table(0)!.rows.map(\.seat) {
    for k in 0..<n { let s = bus.table(k)!; print("dev \(k) phase=\(s.phase) step=\(s.step) rows=\(s.rows.map(\.seat)) metrics=\(bus.devices[k].metrics.map { "\($0.path) ready=\($0.ready)" })") }
    print(bus.devices[i].journal.joined(separator: "\n"))
    fatalError("result mismatch on device \(i), n=\(n) \(topology)")
  }
  if round == 0 { print("PASS realistic \(n) \(topology.rawValue): renamed adverts, 3 radios, shuffled callbacks") }
  for g in bus.games { g.stop() }
}
for n in [2, 3, 4] { for t in [Topology.star, .mesh] { for r in 0..<5 { testRealistic(n, t, round: r) } } }
