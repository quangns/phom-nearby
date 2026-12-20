import Foundation

// C ABI for Android (or another native radio platform). Call on one serial
// executor, copy callback bytes before returning. UI state is JSON.
public typealias NativeCallback = @convention(c) (UnsafeMutableRawPointer?, Int32, Int32,
  UnsafePointer<UInt8>?, Int32, UnsafePointer<UInt8>?, Int32) -> Void

private final class BridgeRadio: RadioLink {
  let kind: RadioKind
  unowned let owner: NativeRoom
  init(_ kind: RadioKind, _ owner: NativeRoom) { self.kind = kind; self.owner = owner }
  func start() { owner.emit(kind.rawValue,0) }
  func advertise(_ name: String) { owner.emit(kind.rawValue,1,name) }
  func connect(_ id: String) { owner.emit(kind.rawValue,2,id) }
  func disconnect(_ id: String) { owner.emit(kind.rawValue,3,id) }
  func write(_ bytes: Data,to id: String) throws { owner.emit(kind.rawValue,4,id,bytes) }
  func stop() { owner.emit(kind.rawValue,5) }
}
private final class NativeRoom {
  let callback: NativeCallback
  let context: UnsafeMutableRawPointer?
  var game: NetworkGame!
  init(callback: @escaping NativeCallback, context: UnsafeMutableRawPointer?) {
    self.callback = callback; self.context = context
  }
  func emit(_ kind: Int, _ op: Int, _ id: String = "", _ data: Data = Data()) {
    let key = Bytes(id.utf8)
    key.withUnsafeBufferPointer { a in
      data.withUnsafeBytes { b in
        callback(context,Int32(kind),Int32(op),a.baseAddress,Int32(a.count),
                 b.bindMemory(to: UInt8.self).baseAddress,Int32(b.count))
      }
    }
  }
  func state(_ screen: Screen) {
    var obj: [String: Any] = [:]
    func metrics(_ list: [PeerMetrics]) -> [[String:Any]] {
      list.map { p in ["name":p.name,"path":p.path,"ready":p.ready,"rtt":p.latency ?? -1,
                       "jitter":p.jitter ?? -1,"resends":p.resent,"probeLoss":p.probeLoss ?? -1] }
    }
    switch screen {
    case .multiplayer(let r):
      obj = ["screen":"lobby","host":r.host,"topology":r.topology.rawValue,"fingerprint":r.localFingerprint,
             "members":r.members,"status":r.status,"canStart":r.canStart,"invite":r.invite?.code ?? "",
             "rooms":r.rooms.map { ["id":$0.id,"name":$0.name,"paths":$0.paths] },
             "pending":r.pending.map { ["id":$0.id,"name":$0.name,"fingerprint":$0.fingerprint] },
             "metrics":metrics(r.metrics),"notices":r.notices,"journal":r.journal]
    case .table(let s):
      let phase: String
      switch s.phase {
      case .confirm: phase = "confirm"
      case .mix: phase = "mix"
      case .deal: phase = "deal"
      case .choose: phase = "choose"
      case .draw: phase = "draw"
      case .play: phase = "play"
      case .finish: phase = "finish"
      case .done: phase = "done"
      }
      obj = ["screen":"table","phase":phase,"step":s.step,"me":s.me,"turn":s.turn,
             "names":s.names,"remaining":s.remaining,"round":s.round,"code":s.code,"waiting":s.waiting,
             "hand":s.hand.map { ["id":$0.id,"name":$0.title] },
             "discards":s.discards.map(\.title),"counts":s.counts,"winning":Array(s.winning),
             "fixed":s.fixed.map { $0.map { $0.map(\.title) } },
             "rows":s.rows.map { ["seat":$0.seat,"points":$0.points,"label":$0.label,
                                    "groups":$0.groups.map { $0.map(\.title) },"rest":$0.rest.map(\.title)] },
             "metrics":metrics(s.metrics),"drawMS":s.drawMS ?? -1]
    case .failed(let reason): obj = ["screen":"failed","message":reason]
    case .lobby: return
    }
    if let data = try? JSONSerialization.data(withJSONObject:obj) { emit(-1,0,"",data) }
  }
}
private func string(_ bytes: UnsafePointer<UInt8>?, _ length: Int32) -> String {
  guard let bytes, length > 0, length <= 524_288 else { return "" }
  return String(decoding: UnsafeBufferPointer(start: bytes,count:Int(length)),as:UTF8.self)
}
private func instance(_ ptr: UnsafeMutableRawPointer?) -> NativeRoom? {
  ptr.map { Unmanaged<NativeRoom>.fromOpaque($0).takeUnretainedValue() }
}
@_cdecl("phom_create")
public func phomCreate(_ config: UnsafePointer<UInt8>?, _ length: Int32, _ context: UnsafeMutableRawPointer?,
                _ callback: NativeCallback?) -> UnsafeMutableRawPointer? {
  guard let callback,
        let d = string(config,length).data(using:.utf8),
        let c = (try? JSONSerialization.jsonObject(with:d)) as? [String:Any] else { return nil }
  let rawName = String((c["name"] as? String ?? "Bạn").prefix(12)).components(separatedBy:.controlCharacters).joined()
  let name = rawName.trimmingCharacters(in:.whitespacesAndNewlines)
  let identity = Identity(name:name.isEmpty || name.utf8.count > 60 ? "Bạn" : name)
  let host = c["host"] as? Bool ?? false
  let topology = Topology(rawValue:c["topology"] as? String ?? "") ?? .mesh
  let ticket: RoomInvite?
  if let code = c["invite"] as? String, !code.isEmpty {
    guard let value = try? RoomInvite.parse(code), !host else { return nil }
    ticket = value
  } else { ticket = nil }
  let network = RoomNetwork(identity:identity,host:host,topology:topology,
    isPrivate:c["private"] as? Bool ?? false,joiningInvite:ticket)
  let bridge = NativeRoom(callback:callback,context:context)
  bridge.game = NetworkGame(network:network) { [weak bridge] screen in bridge?.state(screen) }
  for value in c["radios"] as? [Int] ?? [0] {
    if let kind = RadioKind(rawValue:value) { network.addRadio(kind,BridgeRadio(kind,bridge)) }
  }
  return Unmanaged.passRetained(bridge).toOpaque()
}
@_cdecl("phom_start") public func phomStart(_ p: UnsafeMutableRawPointer?) { instance(p)?.game.start() }
@_cdecl("phom_tick") public func phomTick(_ p: UnsafeMutableRawPointer?) { instance(p)?.game.tick() }
@_cdecl("phom_event")
public func phomEvent(_ p: UnsafeMutableRawPointer?, _ kind: Int32, _ op: Int32, _ id: UnsafePointer<UInt8>?,
               _ idLength: Int32, _ data: UnsafePointer<UInt8>?, _ length: Int32) {
  guard let room = instance(p), let radio = RadioKind(rawValue:Int(kind)),
        length >= 0, length <= 524_288 else { return }
  let key = string(id,idLength)
  let event: LinkEvent
  switch op {
  case 0: event = .found(key,string(data,length))
  case 1: event = .lost(key)
  case 2: event = .connected(key)
  case 3:
    guard let data else { return }
    event = .bytes(key,Data(bytes:data,count:Int(length)))
  case 4: event = .closed(key)
  case 5: event = .error(string(data,length))
  default: return
  }
  room.game.network.event(radio,event)
}
@_cdecl("phom_command")
public func phomCommand(_ p: UnsafeMutableRawPointer?, _ data: UnsafePointer<UInt8>?, _ length: Int32) {
  guard let room = instance(p), let d = string(data,length).data(using:.utf8),
        let c = (try? JSONSerialization.jsonObject(with:d)) as? [String:Any],
        let action = c["action"] as? String else { return }
  let step = c["step"] as? Int ?? -1
  switch action {
  case "join": if let id = c["id"] as? String { room.game.join(id) }
  case "accept","reject": if let id = c["id"] as? String { room.game.approve(id,allow:action == "accept") }
  case "refresh": room.game.refreshInvite()
  case "begin": room.game.begin()
  case "confirm": room.game.act(.approve,step:step)
  case "draw": room.game.act(.draw,step:step)
  case "eat": room.game.act(.eat(c["ids"] as? [Int] ?? []),step:step)
  case "discard","win": if let id = c["id"] as? Int { room.game.act(.discard(id,win:action == "win"),step:step) }
  default: break
  }
}
@_cdecl("phom_destroy") public func phomDestroy(_ p: UnsafeMutableRawPointer?) {
  guard let p else { return }
  let room = Unmanaged<NativeRoom>.fromOpaque(p).takeRetainedValue()
  room.game.stop()
}
