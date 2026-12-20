import Foundation

// Single serial executor; the radio callbacks must arrive on the same executor.
// Physical paths are disposable. Identity, admission and stream counters survive.
final class RoomNetwork {
  private final class Path {
    let kind: RadioKind
    let raw: String
    let opened: UInt64
    let nonce = randomBytes(24)
    var framing = WireFrame()
    var remoteNonce: Bytes?
    var remoteEntry: Bytes?
    var box: Box?
    var peer: String?
    var lastSeen: UInt64
    var lastProbe: UInt64 = 0
    var probe: UInt64?
    var rtt: Double?
    var jitter: Double?
    var probes = 0
    var missed = 0
    init(_ kind: RadioKind, _ raw: String, now: UInt64) {
      self.kind = kind; self.raw = raw; opened = now; lastSeen = now
    }
  }
  private struct Discovery {
    let kind: RadioKind
    let raw: String
    let advert: Advert?
  }
  let identity: Identity
  let host: Bool
  let isPrivate: Bool
  private(set) var topology: Topology
  private(set) var invite: RoomInvite?
  private(set) var room: String?
  private(set) var hostID: String?
  private var hostTag: String?
  private var joiningInvite: RoomInvite?
  private(set) var accepted = false
  private(set) var locked = false
  private(set) var admitted: [String] = []
  private var allowed: [String: Bytes] = [:]
  private var rejected = Set<String>()
  private var peers: [String: ReliablePeer] = [:]
  private var paths: [String: Path] = [:]
  private var discovery: [String: Discovery] = [:]
  private var attempts: [String: UInt64] = [:]
  private var radios: [RadioKind: RadioLink] = [:]
  private var errors: [RadioKind: String] = [:]
  // Short, human-readable connection journal shown in the lobby so a failed
  // pairing on real devices can be diagnosed without Xcode attached.
  private(set) var journal: [String] = []
  private var journalStart: UInt64?
  private let clock: () -> UInt64
  private var stopped = false
  private var lastChange: UInt64 = 0
  var onChange: () -> Void = {}
  var onPayload: (String, Bytes) -> Void = { _,_ in }
  var onFailure: (String) -> Void = { _ in }
  var localID: String { peerID(identity.entry) }
  var localTag: String { peerTag(identity.entry) }
  var localName: String { (try? Player(identity.entry).name) ?? "Bạn" }
  init(identity: Identity, host: Bool, topology: Topology, isPrivate: Bool,
       joiningInvite: RoomInvite? = nil,
       clock: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds / 1_000_000 }) {
    self.identity = identity; self.host = host; self.topology = topology
    self.isPrivate = isPrivate; self.clock = clock; self.joiningInvite = joiningInvite
    if host {
      let ticket = RoomInvite.make(host: identity, topology: topology)
      invite = ticket; room = ticket.room; hostID = localID; hostTag = localTag; accepted = true
    } else if let ticket = joiningInvite {
      room = ticket.room; hostID = ticket.hostKey; hostTag = String(ticket.hostKey.prefix(12))
      self.topology = ticket.topology
    }
  }
  func addRadio(_ kind: RadioKind, _ radio: RadioLink) {
    guard !stopped else { return }
    radios[kind] = radio
  }
  func start() {
    for radio in radios.values { radio.start() }
    advertise()
    changed()
  }
  private func advertise() {
    guard let room else { return }
    // Hidden rooms do not expose user name; radio presence itself is not invisible.
    let ad = Advert(host: host, room: room, tag: localTag,
                    visible: host && !isPrivate && !locked,
                    label: host && !isPrivate && !locked ? localName : "")
    for radio in radios.values { radio.advertise(ad.wire) }
  }
  func refreshInvite() {
    guard host, !locked, let old = invite else { return }
    invite = RoomInvite(version: 2, room: old.room, hostKey: old.hostKey,
                        token: Data(randomBytes(32)), expires: Int64(Date().timeIntervalSince1970) + 600,
                        topology: topology)
    changed()
  }
  var rooms: [DiscoveredRoom] {
    var map: [String: (String, Set<String>)] = [:]
    for x in discovery.values {
      guard let a = x.advert, a.host, a.visible else { continue }
      let key = a.room + "." + a.tag
      var v = map[key] ?? (a.label.isEmpty ? "Bàn " + a.room : a.label, [])
      v.1.insert(x.kind.label); map[key] = v
    }
    return map.map { DiscoveredRoom(id: $0.key, name: $0.value.0, paths: $0.value.1.sorted()) }
      .sorted { $0.name < $1.name }
  }
  func join(_ id: String) {
    guard !host, room == nil, let item = discovery.values.first(where: {
      guard let a = $0.advert else { return false }
      return a.host && a.visible && a.room + "." + a.tag == id
    }), let ad = item.advert else { return }
    room = ad.room; hostTag = ad.tag
    advertise()
    connectWanted()
    changed()
  }
  var pending: [JoinRequest] {
    guard host && !locked else { return [] }
    return peers.filter { !admitted.contains($0.key) && !rejected.contains($0.key)
      && active($0.key) }.map { JoinRequest(id: $0.key, name: $0.value.player.name) }
      .sorted { $0.id < $1.id }
  }
  func approve(_ id: String, allow: Bool) {
    guard host, !locked, pending.contains(where: { $0.id == id }) else { return }
    if !allow {
      rejected.insert(id)
      // Send an authenticated refusal immediately; no logical admission.
      for (k,p) in paths where p.peer == id {
        try? sendEncrypted([6], path: p)
        // Delay actual closure until the next tick to give the refusal time.
        attempts[k] = clock()
      }
    } else if admitted.count < 3, let p = peers[id] {
      admitted.append(id); allowed[id] = p.entry
      do { try send([0x10, topology == .mesh ? 1 : 0], to: id) }
      catch { onFailure(error.localizedDescription) }
    }
    changed()
  }
  var roster: [Bytes] { [identity.entry] + admitted.compactMap { peers[$0]?.entry } }
  func entry(_ id: String) -> Bytes? { allowed[id] ?? peers[id]?.entry }
  private func peerName(_ id: String) -> String {
    peers[id]?.player.name ?? (allowed[id].flatMap { try? Player($0).name }) ?? String(id.prefix(6)).uppercased()
  }
  var peerIDs: [String] { allowed.keys.sorted() }
  func lockRoster(_ entries: [Bytes]) throws {
    try check(!locked && (2...4).contains(entries.count) && entries.contains(identity.entry))
    let ids = entries.map(peerID)
    try check(Set(ids).count == entries.count && ids.first == hostID)
    if host { try check(entries == roster) }
    for e in entries { _ = try Player(e) }
    allowed = Dictionary(uniqueKeysWithValues: entries.filter { $0 != identity.entry }.map { (peerID($0), $0) })
    locked = true
    advertise()
    connectWanted()
    changed()
  }
  func requiredPeers() -> [String] {
    if host || topology == .mesh && locked { return peerIDs }
    return hostID.map { [$0] } ?? []
  }
  var meshReady: Bool { locked && requiredPeers().allSatisfy(active) }
  func active(_ id: String) -> Bool { paths.values.contains { $0.peer == id } }
  private func best(_ id: String) -> (String, Path)? {
    paths.filter { $0.value.peer == id }.sorted {
      let lhs = $0.value, rhs = $1.value
      if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
      if (lhs.rtt ?? 1000) != (rhs.rtt ?? 1000) { return (lhs.rtt ?? 1000) < (rhs.rtt ?? 1000) }
      return $0.key < $1.key
    }.first
  }
  var metrics: [PeerMetrics] {
    let ids = host || locked ? requiredPeers() : (hostID.map { [$0] } ?? [])
    return ids.map { id in
      let p = best(id)?.1
      let name = peers[id]?.player.name ?? (allowed[id].flatMap { try? Player($0).name }) ?? String(id.prefix(8))
      return PeerMetrics(id: id, name: name, path: p?.kind.label ?? "Đang nối lại",
                         latency: p?.rtt.map { Int($0.rounded()) }, jitter: p?.jitter.map { Int($0.rounded()) },
                         resent: peers[id]?.resends ?? 0, probes: p?.probes ?? 0,
                         missed: p?.missed ?? 0, ready: p != nil)
    }
  }
  var status: String {
    if host {
      if locked { return "Đang thiết lập các kết nối đã xác thực…" }
      return admitted.isEmpty && pending.isEmpty
        ? "Chờ yêu cầu tham gia. Máy kia bấm “Tìm bàn” (không bấm “Tạo bàn”) hoặc quét QR."
        : "Chờ yêu cầu tham gia."
    }
    if room == nil {
      return rooms.isEmpty
        ? "Đang tìm bàn công khai… Chỉ một máy tạo bàn; hai máy chọn cùng kiểu kết nối. Bàn riêng thì quét QR."
        : "Chọn một bàn."
    }
    if accepted { return locked ? "Đang đồng bộ kết nối…" : "Đã được duyệt. Chờ chủ phòng." }
    return "Đang kết nối / chờ chủ phòng duyệt."
  }
  private func key(_ kind: RadioKind, _ raw: String) -> String { "\(kind.rawValue):\(raw)" }
  /// Radio problems reported by the platform adapters (permission, power, policy).
  var notices: [String] {
    errors.sorted { $0.key.rawValue < $1.key.rawValue }.map { $0.key.label + ": " + $0.value }
  }
  private func note(_ kind: RadioKind, _ text: String) {
    let now = clock()
    let start = journalStart ?? now
    journalStart = start
    let seconds = (now >= start ? now - start : 0) / 1000
    journal.append(String(format: "%4llus  ", seconds) + kind.label + "  " + text)
    if journal.count > 40 { journal.removeFirst(journal.count - 40) }
  }
  private func describe(_ advert: Advert?) -> String {
    guard let a = advert else { return "thiết bị (không có thông tin phòng)" }
    if !a.host { return "khách " + a.tag.prefix(6).uppercased() }
    return (a.visible ? "bàn " : "bàn ẩn ") + (a.label.isEmpty ? a.room : a.label)
  }
  private func changed() { if !stopped { onChange() } }
  func event(_ kind: RadioKind, _ event: LinkEvent) {
    guard !stopped else { return }
    switch event {
    case .found(let raw, let label):
      let k = key(kind, raw)
      let parsed = Advert.parse(label)
      let old = discovery[k]
      discovery[k] = Discovery(kind: kind, raw: raw, advert: parsed)
      if old == nil || old?.advert != parsed { note(kind, "thấy " + describe(parsed)) }
      // A successful discovery proves the radio and its permission work.
      if errors[kind] != nil { errors[kind] = nil; changed() }
      if room != nil { connectWanted() }
      if old == nil || old?.advert != parsed { changed() }
    case .lost(let raw):
      if let old = discovery.removeValue(forKey: key(kind,raw)) { note(kind, "mất " + describe(old.advert)) }
      changed()
    case .connected(let raw):
      let k = key(kind,raw)
      guard room != nil, paths[k] == nil, paths.count < 32 else {
        radios[kind]?.disconnect(raw); return
      }
      let p = Path(kind, raw, now: clock())
      paths[k] = p
      errors[kind] = nil
      note(kind, "mở kết nối, đang bắt tay")
      do {
        let hello = PhysicalHello(version: 2, room: room!, entry: Data(identity.entry), nonce: Data(p.nonce))
        try write([1] + Bytes(JSONEncoder().encode(hello)), path: p)
      } catch { close(k) }
    case .bytes(let raw, let data):
      let k = key(kind,raw)
      guard let p = paths[k] else { return }
      do {
        let messages = try p.framing.append(data)
        for message in messages {
          guard paths[k] != nil else { break }
          try handle(message, path: p)
        }
      } catch {
        note(kind, p.peer == nil ? "bắt tay bị từ chối (khác phòng, khác phiên bản hoặc mã mời sai)"
                                 : "gói tin không hợp lệ, đóng đường truyền")
        close(k)
      }
    case .closed(let raw):
      let k = key(kind,raw)
      let removed = paths.removeValue(forKey: k)
      let id = removed?.peer
      if let removed { note(kind, removed.peer == nil ? "đóng trước khi xác thực" : "mất kết nối tới " + peerName(removed.peer!)) }
      attempts[k] = clock()
      if let id { flush(id) }
      changed()
    case .error(let message):
      // An empty message means the adapter recovered (e.g. permission granted).
      if message.isEmpty {
        if errors.removeValue(forKey: kind) != nil { note(kind, "đã hoạt động lại"); changed() }
        return
      }
      if errors[kind] != message { note(kind, "lỗi: " + message) }
      errors[kind] = message
      changed()
    }
  }
  private func connectWanted() {
    guard let room, !stopped else { return }
    let now = clock()
    for (k,d) in discovery {
      guard paths[k] == nil, attempts[k].map({ now - $0 >= 4_000 }) ?? true else { continue }
      var want = false
      if let a = d.advert, a.room == room, a.tag != localTag {
        if !host, a.host, a.tag == hostTag { want = true }
        if locked, topology == .mesh, !a.host,
           allowed.keys.contains(where: { $0.hasPrefix(a.tag) }), localTag < a.tag { want = true }
        // Host accepts incoming; guests initiate host paths.
        if host { want = false }
      } else if d.kind == .aware, !host, d.advert == nil {
        // Wi-Fi Aware discovers OS-paired device endpoints, not room metadata.
        // The cryptographic handshake rejects non-room devices.
        want = true
      }
      if want {
        if attempts[k] == nil { note(d.kind, "gọi tới " + describe(d.advert)) }
        attempts[k] = now; radios[d.kind]?.connect(d.raw)
      }
    }
  }
  private func write(_ data: Bytes, path: Path) throws {
    guard let radio = radios[path.kind] else { throw Fault.peer }
    try radio.write(WireFrame.wrap(data), to: path.raw)
  }
  private func sendEncrypted(_ data: Bytes, path: Path) throws {
    guard let box = path.box else { throw Fault.peer }
    try write([2] + box.encrypt(data), path: path)
  }
  private func handle(_ raw: Bytes, path p: Path) throws {
    guard let first = raw.first else { throw Fault.invalid }
    if first == 1 {
      try check(p.remoteEntry == nil && raw.count < 1500)
      let hello = try JSONDecoder().decode(PhysicalHello.self, from: Data(raw.dropFirst()))
      try check(hello.version == 2 && hello.room == room && hello.nonce.count == 24)
      let entry = Bytes(hello.entry)
      let player = try Player(entry)
      let id = peerID(entry)
      try check(id != localID && !rejected.contains(id))
      if host {
        try check(!locked || allowed[id] == entry)
        try check(peers[id] == nil || peers[id]?.entry == entry)
      } else {
        let isHost = hostID == id || (hostID == nil && String(id.prefix(12)) == hostTag)
        try check(isHost || (locked && topology == .mesh && allowed[id] == entry))
        if isHost, let pinned = joiningInvite?.hostKey { try check(id == pinned) }
      }
      p.remoteEntry = entry; p.remoteNonce = Bytes(hello.nonce)
      p.box = try Box(local: identity, remote: player.key)
      // Prove possession of the identity key and bind both fresh challenges.
      // Invite token is sent only to the pinned host, inside crypto_box.
      let token = !host && joiningInvite?.hostKey == id ? Bytes(joiningInvite!.token) : []
      try sendEncrypted([5] + Bytes(hello.nonce) + p.nonce + token, path: p)
      return
    }
    try check(first == 2)
    guard let box = p.box, let entry = p.remoteEntry, let nonce = p.remoteNonce else { throw Fault.invalid }
    let b = try box.decrypt(Bytes(raw.dropFirst()))
    guard let tag = b.first else { throw Fault.invalid }
    let id = peerID(entry)
    if tag == 5 {
      try check(p.peer == nil && (b.count == 49 || b.count == 81))
      try check(Bytes(b[1..<25]) == p.nonce && Bytes(b[25..<49]) == nonce)
      if host && !admitted.contains(id) {
        try check(!locked && !rejected.contains(id))
        if isPrivate {
          guard let ticket = invite else { throw Fault.invalid }
          try check(ticket.expires >= Int64(Date().timeIntervalSince1970)
                    && Bytes(b.dropFirst(49)) == Bytes(ticket.token))
        }
        try check(peers[id] != nil || peers.count < 16)
      }
      if !host && (hostID == id || hostID == nil) {
        hostID = id; allowed[id] = entry
      }
      if let existing = peers[id] { try check(existing.entry == entry) }
      else { peers[id] = try ReliablePeer(local: identity, entry: entry) }
      p.peer = id; p.lastSeen = clock()
      note(p.kind, "đã xác thực với " + peerName(id))
      flush(id); changed()
      return
    }
    try check(p.peer == id)
    p.lastSeen = clock()
    guard let peer = peers[id] else { throw Fault.peer }
    switch tag {
    case 0:
      try check(b.count > 9)
      let seq = read64(Bytes(b[1..<9]))
      let payload = try peer.receive(seq, Bytes(b.dropFirst(9)))
      // Commit and deliver before ACK; a failed ACK write must not silently
      // discard data that already advanced the receive counter.
      if let payload {
        if payload.first == 0x10 {
          try check(!host && id == hostID && payload.count == 2 && payload[1] <= 1)
          if let ticket = joiningInvite { try check((payload[1] == 1) == (ticket.topology == .mesh)) }
          topology = payload[1] == 1 ? .mesh : .star
          accepted = true; changed()
        } else if allowed[id] != nil && (host || accepted) {
          onPayload(id, payload)
        }
      }
      if !stopped { try sendEncrypted([1] + u64(peer.nextReceive - 1), path: p) }
    case 1:
      try check(b.count == 9)
      try peer.acknowledge(read64(Bytes(b.dropFirst())))
      flush(id)
    case 2:
      try check(b.count == 9)
      try sendEncrypted([3] + Bytes(b.dropFirst()), path: p)
    case 3:
      try check(b.count == 9)
      let value = read64(Bytes(b.dropFirst()))
      if p.probe == value {
        let sample = Double(clock() - value)
        if let old = p.rtt { p.jitter = (p.jitter ?? 0) * 0.75 + abs(sample-old) * 0.25 }
        p.rtt = p.rtt.map { $0 * 0.75 + sample * 0.25 } ?? sample
        p.probe = nil
      }
    case 6:
      try check(!host && id == hostID && !accepted && b.count == 1)
      onFailure("Chủ phòng đã từ chối yêu cầu.")
    default: throw Fault.invalid
    }
  }
  func send(_ data: Bytes, to id: String) throws {
    guard allowed[id] != nil else { throw Fault.peer }
    if peers[id] == nil, let entry = allowed[id] { peers[id] = try ReliablePeer(local: identity, entry: entry) }
    guard let peer = peers[id] else { throw Fault.peer }
    try peer.enqueue(data)
    flush(id)
  }
  private func flush(_ id: String) {
    guard let peer = peers[id], let (key,p) = best(id) else { return }
    let messages = peer.due(path: key, now: clock(), slow: p.kind == .ble)
    for (sequence, data) in messages {
      do { try sendEncrypted([0] + u64(sequence) + data, path: p) }
      catch { close(key); break }
    }
  }
  private func close(_ k: String) {
    guard let p = paths.removeValue(forKey: k) else { return }
    attempts[k] = clock()
    radios[p.kind]?.disconnect(p.raw)
    if let id = p.peer { flush(id) }
    changed()
  }
  func tick() {
    guard !stopped else { return }
    let now = clock()
    connectWanted()
    for (k,p) in Array(paths) {
      if let id = p.peer {
        if rejected.contains(id) { close(k); continue }
        let slow = p.kind == .ble
        // BLE shuffle payloads can take time. Never treat missing heartbeat as
        // proof of cheating; just retire the radio path and retry.
        let deadline: UInt64 = slow ? 120_000 : 18_000
        if now - p.lastSeen > deadline { close(k); continue }
        if now - p.lastProbe >= (slow ? 15_000 : 3_000) {
          if p.probe != nil { p.missed += 1 }
          p.probe = now; p.probes += 1; p.lastProbe = now
          do { try sendEncrypted([2] + u64(now), path: p) } catch { close(k) }
        }
      } else if now - p.opened > 20_000 { close(k) }
    }
    for id in peers.keys { flush(id) }
    if now - lastChange >= 1000 { lastChange = now; changed() }
  }
  func stop() {
    stopped = true
    for r in radios.values { r.stop() }
    radios.removeAll(); paths.removeAll(); peers.removeAll(); allowed.removeAll()
  }
}
