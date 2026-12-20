import Foundation
import Network

// Separate LAN-only and peer-to-peer-enabled candidates. The latter is not
// a forced AWDL path; iOS may choose a usable infrastructure path.
final class WiFi: RadioLink {
  private let kind: RadioKind
  private let queue: DispatchQueue
  private let event: (LinkEvent) -> Void
  private var listener: NWListener?
  private var browser: NWBrowser?
  private var endpoints: [String: NWEndpoint] = [:]
  private var sockets: [String: NWConnection] = [:]
  private var stopped = false
  private var advertised: String?
  init(_ kind: RadioKind, _ queue: DispatchQueue, _ event: @escaping (LinkEvent) -> Void) {
    self.kind = kind; self.queue = queue; self.event = event
  }
  private var type: String { kind == .lan ? "_phomlan2._tcp" : "_phomp2p2._tcp" }
  private var parameters: NWParameters {
    let p = NWParameters.tcp
    p.includePeerToPeer = kind == .appleP2P
    if let tcp = p.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options { tcp.noDelay = true }
    return p
  }
  func start() {
    guard !stopped, browser == nil else { return }
    let b = NWBrowser(for: .bonjour(type: type, domain: nil), using: parameters)
    browser = b
    b.stateUpdateHandler = { [weak self] state in
      guard let self, !self.stopped else { return }
      // iOS reports a denied Local Network permission (or no usable Wi-Fi) as
      // .waiting, not .failed. Surface it instead of searching silently forever.
      if case .waiting(let error) = state { self.event(.error(Self.explain(error))) }
      if case .ready = state { self.event(.error(""))  }
      if case .failed(let error) = state {
        self.event(.error(Self.explain(error))); self.browser?.cancel(); self.browser = nil
        for id in self.endpoints.keys { self.event(.lost(id)) }
        self.endpoints.removeAll()
        self.queue.asyncAfter(deadline: .now() + 3) { [weak self] in self?.start() }
      }
    }
    b.browseResultsChangedHandler = { [weak self] results,_ in
      guard let self, !self.stopped else { return }
      var next: [String: NWEndpoint] = [:]
      for item in results {
        guard case .service(let label, _, _, _) = item.endpoint, label != self.advertised else { continue }
        let id = String(describing: item.endpoint)
        next[id] = item.endpoint
      }
      let old = self.endpoints
      self.endpoints = next
      for id in old.keys where next[id] == nil { self.event(.lost(id)) }
      // A found callback can initiate connect immediately; repeat after endpoints are installed.
      for (id,e) in next where old[id] == nil {
        if case .service(let label, _, _, _) = e { self.event(.found(id, label)) }
      }
    }
    b.start(queue: queue)
  }
  func advertise(_ name: String) {
    guard !stopped, advertised != name || listener == nil else { return }
    advertised = name
    if let l = listener { l.service = NWListener.Service(name: name, type: type); return }
    do {
      let l = try NWListener(using: parameters)
      listener = l
      l.service = NWListener.Service(name: name, type: type)
      l.newConnectionHandler = { [weak self] c in
        guard let self, !self.stopped, self.sockets.count < 24 else { c.cancel(); return }
        self.open(c, id: "in:" + UUID().uuidString)
      }
      l.stateUpdateHandler = { [weak self] state in
        guard let self, !self.stopped else { return }
        if case .waiting(let error) = state { self.event(.error(Self.explain(error))) }
        if case .failed(let error) = state {
          self.event(.error(Self.explain(error))); self.listener?.cancel(); self.listener = nil
          self.queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            if let self, let name = self.advertised { self.advertise(name) }
          }
        }
      }
      l.start(queue: queue)
    } catch {
      event(.error(error.localizedDescription))
      queue.asyncAfter(deadline: .now() + 3) { [weak self] in
        if let self, let name = self.advertised { self.advertise(name) }
      }
    }
  }
  /// Plain-language reason for the most common real-device failures.
  static func explain(_ error: NWError) -> String {
    if case .dns(let code) = error, code == -65570 /* kDNSServiceErr_PolicyDenied */ {
      return "iPhone chặn quyền Mạng cục bộ. Vào Cài đặt > Quyền riêng tư & Bảo mật > Mạng cục bộ, bật Phỏm, rồi mở lại bàn."
    }
    if case .posix(let code) = error, code == .ENETDOWN || code == .ENETUNREACH {
      return "Chưa có Wi-Fi. Bật Wi-Fi (không cần Internet) trên cả hai máy."
    }
    return error.localizedDescription
  }
  func connect(_ id: String) {
    guard !stopped, sockets[id] == nil, let endpoint = endpoints[id], sockets.count < 24 else { return }
    open(NWConnection(to: endpoint, using: parameters), id: id)
  }
  private func open(_ c: NWConnection, id: String) {
    sockets[id] = c
    c.stateUpdateHandler = { [weak self, weak c] state in
      guard let self, let c, self.sockets[id] === c else { return }
      switch state {
      case .ready: self.event(.connected(id)); self.read(id)
      case .failed, .cancelled: self.disconnect(id)
      default: break
      }
    }
    c.start(queue: queue)
    queue.asyncAfter(deadline: .now() + 18) { [weak self, weak c] in
      guard let self, let c, self.sockets[id] === c else { return }
      if case .ready = c.state { return }
      self.disconnect(id)
    }
  }
  private func read(_ id: String) {
    sockets[id]?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] bytes,_,done,error in
      guard let self, self.sockets[id] != nil else { return }
      if let bytes, !bytes.isEmpty { self.event(.bytes(id, bytes)) }
      if done || error != nil { self.disconnect(id) } else { self.read(id) }
    }
  }
  func write(_ data: Data, to id: String) throws {
    guard let c = sockets[id] else { throw Fault.peer }
    c.send(content: data, completion: .contentProcessed { [weak self] error in
      if error != nil { self?.disconnect(id) }
    })
  }
  func disconnect(_ id: String) {
    guard let c = sockets.removeValue(forKey: id) else { return }
    c.cancel(); if !stopped { event(.closed(id)) }
  }
  func stop() {
    stopped = true
    browser?.cancel(); listener?.cancel()
    let values = sockets.values; sockets.removeAll()
    for c in values { c.cancel() }
  }
}
