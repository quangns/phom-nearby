import Foundation
import Clibsodium

// Platform-neutral multiplayer types. No dependency on cards or the UI.
enum Topology: String, Codable, CaseIterable { case star = "Star", mesh = "Full Mesh" }
enum RadioKind: Int, CaseIterable, Codable {
  case lan = 0, aware = 1, appleP2P = 2, ble = 3
  var label: String {
    switch self {
    case .lan: return "LAN"
    case .aware: return "Wi-Fi Aware"
    case .appleP2P: return "Apple P2P"
    case .ble: return "BLE"
    }
  }
}
enum ConnectionMode: String, CaseIterable {
  case auto = "Tự động", wifi = "Wi-Fi", bluetooth = "Bluetooth"
  var kinds: [RadioKind] {
    switch self {
    case .auto: return RadioKind.allCases
    case .wifi: return [.lan, .aware, .appleP2P]
    case .bluetooth: return [.ble]
    }
  }
}
extension Array where Element == UInt8 {
  var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
func randomBytes(_ count: Int) -> Bytes {
  _ = R.ready
  var result = Bytes(repeating: 0, count: count)
  randombytes_buf(&result, count)
  return result
}
func peerID(_ entry: Bytes) -> String { Bytes(entry.prefix(32)).hexString }
func peerTag(_ entry: Bytes) -> String { String(peerID(entry).prefix(12)) }
func isHex(_ s: String, _ count: Int) -> Bool {
  s.utf8.count == count && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}
struct RoomInvite: Codable, Equatable {
  let version: Int
  let room: String
  let hostKey: String
  let token: Data
  let expires: Int64
  let topology: Topology
  static func make(host: Identity, topology: Topology, now: Date = Date()) -> Self {
    Self(version: 2, room: randomBytes(6).hexString, hostKey: peerID(host.entry),
         token: Data(randomBytes(32)), expires: Int64(now.timeIntervalSince1970) + 600, topology: topology)
  }
  var code: String {
    let data = (try? JSONEncoder().encode(self)) ?? Data()
    return "phom-v2:" + data.base64EncodedString()
  }
  static func parse(_ code: String, now: Date = Date()) throws -> Self {
    let s = code.trimmingCharacters(in: .whitespacesAndNewlines)
    try check(s.hasPrefix("phom-v2:") && s.utf8.count <= 2048)
    guard let data = Data(base64Encoded: String(s.dropFirst(8))) else { throw Fault.invalid }
    let x = try JSONDecoder().decode(Self.self, from: data)
    try check(x.version == 2 && isHex(x.room, 12) && isHex(x.hostKey, 64)
              && x.token.count == 32 && x.expires >= Int64(now.timeIntervalSince1970))
    return x
  }
}
struct Advert: Equatable {
  let host: Bool
  let room: String
  let tag: String
  let visible: Bool
  let label: String
  var wire: String {
    // DNS-SD instance name <= 63 UTF-8 bytes, also read via BLE GATT.
    let short = String(decoding: Bytes(label.utf8.prefix(25)), as: UTF8.self)
    return "p2." + room + "." + tag + "." + (host ? (visible ? "p" : "h") : "g") + "." + short
  }
  static func parse(_ value: String) -> Self? {
    let fields = value.split(separator: ".", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
    guard fields.count == 5, fields[0] == "p2", isHex(fields[1], 12), isHex(fields[2], 12),
          ["p", "h", "g"].contains(fields[3]), fields[4].utf8.count <= 30 else { return nil }
    return Self(host: fields[3] != "g", room: fields[1], tag: fields[2],
                visible: fields[3] == "p", label: fields[4])
  }
}
struct DiscoveredRoom: Identifiable, Equatable {
  let id: String
  let name: String
  let paths: [String]
}
struct JoinRequest: Identifiable, Equatable {
  let id: String
  let name: String
  var fingerprint: String { String(id.prefix(12)).uppercased() }
}
struct PeerMetrics: Identifiable, Equatable {
  let id: String
  let name: String
  let path: String
  let latency: Int?
  let jitter: Int?
  let resent: Int
  let probes: Int
  let missed: Int
  let ready: Bool
  var probeLoss: Int? { probes > 0 ? min(100, missed * 100 / probes) : nil }
}
struct RoomLobby {
  let host: Bool
  let localFingerprint: String
  let topology: Topology
  let rooms: [DiscoveredRoom]
  let members: [String]
  let pending: [JoinRequest]
  let invite: RoomInvite?
  let status: String
  let canStart: Bool
  let metrics: [PeerMetrics]
  var notices: [String] = []
  var journal: [String] = []
}

// A radio emits ordered bytes over transient physical connection IDs.
// The session assigns a stable logical peer identity after authentication.
protocol RadioLink: AnyObject {
  func start()
  func advertise(_ name: String)
  func connect(_ id: String)
  func disconnect(_ id: String)
  func write(_ data: Data, to id: String) throws
  func stop()
}
struct WireFrame {
  static let limit = 512 * 1024
  private var buffer = Data()
  static func wrap(_ bytes: Bytes) -> Data {
    var size = UInt32(bytes.count).bigEndian
    var data = withUnsafeBytes(of: &size) { Data($0) }
    data.append(contentsOf: bytes)
    return data
  }
  mutating func append(_ bytes: Data) throws -> [Bytes] {
    buffer.append(bytes)
    var frames: [Bytes] = []
    while buffer.count >= 4 {
      let length = buffer.prefix(4).reduce(0) { $0 * 256 + Int($1) }
      try check((1...Self.limit).contains(length))
      if buffer.count < length + 4 { break }
      frames.append(Bytes(buffer.dropFirst(4).prefix(length)))
      buffer.removeFirst(length + 4)
    }
    try check(buffer.count <= Self.limit + 4)
    return frames
  }
}
func u64(_ n: UInt64) -> Bytes { (0..<8).reversed().map { UInt8(truncatingIfNeeded: n >> ($0 * 8)) } }
func read64(_ b: Bytes) -> UInt64 { b.reduce(0) { ($0 << 8) | UInt64($1) } }
struct PhysicalHello: Codable {
  let version: Int
  let room: String
  let entry: Data
  let nonce: Data
}
