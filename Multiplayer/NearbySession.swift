import Foundation

// Public source-level interface for a different game engine. All calls and
// radio callbacks must run on one serial executor. No dependency on Core/.
public enum NearbyTopology: String { case star, mesh }
public enum NearbyRadio: Int { case lan = 0, aware = 1, appleP2P = 2, ble = 3 }
public enum NearbyRadioEvent {
  case found(id: String, advertisement: String)
  case lost(id: String)
  case connected(id: String)
  case bytes(id: String, data: Data)
  case closed(id: String)
  case error(String)
}
public protocol NearbyRadioDriver: AnyObject {
  func start()
  func advertise(_ name: String)
  func connect(_ id: String)
  func disconnect(_ id: String)
  func write(_ data: Data, to id: String) throws
  func stop()
}
public struct NearbyRoom {
  public let id: String
  public let name: String
  public let radios: [String]
}
public struct NearbyJoinRequest {
  public let id: String
  public let name: String
  public let fingerprint: String
}
public struct NearbyPeerMetrics {
  public let id: String
  public let name: String
  public let radio: String
  public let rttMS: Int?
  public let jitterMS: Int?
  public let probeTimeoutPercent: Int?
  public let retransmissions: Int
  public let connected: Bool
}
private final class PublicRadioAdapter: RadioLink {
  let driver: NearbyRadioDriver
  init(_ driver: NearbyRadioDriver) { self.driver = driver }
  func start() { driver.start() }
  func advertise(_ name: String) { driver.advertise(name) }
  func connect(_ id: String) { driver.connect(id) }
  func disconnect(_ id: String) { driver.disconnect(id) }
  func write(_ data: Data,to id: String) throws { try driver.write(data,to:id) }
  func stop() { driver.stop() }
}

public final class NearbySession {
  private let network: RoomNetwork
  public var onChange: () -> Void = {}
  public var onMessage: (String, Data) -> Void = { _,_ in }
  public var onError: (String) -> Void = { _ in }
  public init(name: String, host: Bool, topology: NearbyTopology = .mesh,
              privateRoom: Bool = false, inviteCode: String? = nil) throws {
    let clean = String(name.components(separatedBy: .controlCharacters).joined()
      .trimmingCharacters(in: .whitespacesAndNewlines).prefix(12))
    let identity = Identity(name: clean.isEmpty || clean.utf8.count > 60 ? "Player" : clean)
    let invite = try inviteCode.map { try RoomInvite.parse($0) }
    try check(!host || invite == nil)
    network = RoomNetwork(identity:identity,host:host,topology:topology == .mesh ? .mesh : .star,
                          isPrivate:privateRoom,joiningInvite:invite)
    network.onChange = { [weak self] in self?.onChange() }
    network.onFailure = { [weak self] in self?.onError($0) }
    network.onPayload = { [weak self] id, packet in
      guard packet.first == 0x7f else { self?.onError("Unexpected protocol payload"); return }
      self?.onMessage(id,Data(packet.dropFirst()))
    }
  }
  public var localID: String { network.localID }
  public var hostID: String? { network.hostID }
  public var localEntry: Data { Data(network.identity.entry) }
  public var inviteCode: String? { network.invite?.code }
  public var isAccepted: Bool { network.accepted }
  public var isReady: Bool { network.meshReady }
  public var topology: NearbyTopology { network.topology == .mesh ? .mesh : .star }
  public var peerIDs: [String] { network.requiredPeers() }
  public var rosterEntries: [Data] { network.roster.map { Data($0) } }
  public var status: String { network.status }
  public var rooms: [NearbyRoom] { network.rooms.map { NearbyRoom(id:$0.id,name:$0.name,radios:$0.paths) } }
  public var pending: [NearbyJoinRequest] {
    network.pending.map { NearbyJoinRequest(id:$0.id,name:$0.name,fingerprint:$0.fingerprint) }
  }
  public var metrics: [NearbyPeerMetrics] {
    network.metrics.map {
      NearbyPeerMetrics(id:$0.id,name:$0.name,radio:$0.path,rttMS:$0.latency,jitterMS:$0.jitter,
                        probeTimeoutPercent:$0.probeLoss,retransmissions:$0.resent,connected:$0.ready)
    }
  }
  public func addRadio(_ kind: NearbyRadio, driver: NearbyRadioDriver) {
    if let radio = RadioKind(rawValue:kind.rawValue) { network.addRadio(radio,PublicRadioAdapter(driver)) }
  }
  public func receive(_ kind: NearbyRadio, event: NearbyRadioEvent) {
    guard let radio = RadioKind(rawValue:kind.rawValue) else { return }
    switch event {
    case .found(let id,let ad): network.event(radio,.found(id,ad))
    case .lost(let id): network.event(radio,.lost(id))
    case .connected(let id): network.event(radio,.connected(id))
    case .bytes(let id,let data): network.event(radio,.bytes(id,data))
    case .closed(let id): network.event(radio,.closed(id))
    case .error(let s): network.event(radio,.error(s))
    }
  }
  public func start() { network.start() }
  public func tick() { network.tick() }
  public func join(_ id:String) { network.join(id) }
  public func approve(_ id:String, allow:Bool) { network.approve(id,allow:allow) }
  public func refreshInvite() { network.refreshInvite() }
  // Host distributes the same roster object to every admitted client first.
  // The game must agree on it, validate a game-specific roster/session code,
  // and implement its ready barrier before starting gameplay.
  public func lockRoster(_ entries:[Data]) throws { try network.lockRoster(entries.map { Bytes($0) }) }
  public func send(_ data:Data,to id:String) throws {
    try network.send([0x7f]+Bytes(data),to:id)
  }
  public func stop() { network.stop() }
}
