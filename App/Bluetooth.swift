import Foundation
import CoreBluetooth

// Dual-role BLE radio: every peer may publish and scan. Metadata is read from
// GATT, rather than relying on the very small BLE advertisement payload.
final class Bluetooth: NSObject, RadioLink, CBPeripheralManagerDelegate, CBCentralManagerDelegate,
  CBPeripheralDelegate {
  private let serviceID = CBUUID(string: "267AC4D3-B69F-4F5A-81EB-46A3B7989DE2")
  private let channelID = CBUUID(string: "C8BB4960-30E6-4997-A338-59828427126D")
  private let metadataID = CBUUID(string: "C8BB4961-30E6-4997-A338-59828427126D")
  private let queue: DispatchQueue
  private let event: (LinkEvent) -> Void
  private var server: CBPeripheralManager?
  private var client: CBCentralManager?
  private var pipe: CBMutableCharacteristic?
  private var label: String?
  private var stopped = false
  private var added = false
  private var nearby: [String: CBPeripheral] = [:]
  private var metadata: [String: String] = [:]
  private var channels: [String: CBCharacteristic] = [:]
  private var want = Set<String>()
  private var ready = Set<String>()
  private var attempting = Set<String>()
  private var subscribers: [String: CBCentral] = [:]
  private var outgoing: [String: Data] = [:]
  private var inspectedAt: [String: Date] = [:]
  // Notifications that arrive before didUpdateNotificationStateFor fires.
  private var early: [String: [Data]] = [:]
  init(_ queue: DispatchQueue, _ event: @escaping (LinkEvent) -> Void) {
    self.queue = queue; self.event = event; super.init()
  }
  private func cid(_ p: CBPeripheral) -> String { "c:" + p.identifier.uuidString }
  private func explain(_ state: CBManagerState) -> String {
    switch state {
    case .unauthorized:
      return "Phỏm chưa được cấp quyền Bluetooth. Vào Cài đặt > Phỏm, bật Bluetooth, rồi mở lại bàn."
    case .poweredOff:
      return "Bluetooth đang tắt. Bật Bluetooth trong Trung tâm điều khiển hoặc Cài đặt."
    case .unsupported: return "Máy này không hỗ trợ Bluetooth LE."
    default: return "Bluetooth tạm thời không khả dụng."
    }
  }
  private func sid(_ p: CBCentral) -> String { "s:" + p.identifier.uuidString }
  func start() {
    guard !stopped, client == nil else { return }
    client = CBCentralManager(delegate: self, queue: queue)
    server = CBPeripheralManager(delegate: self, queue: queue)
  }
  func advertise(_ name: String) {
    guard !stopped else { return }
    label = name
    beginAdvertising()
  }
  private func beginAdvertising() {
    guard let server, server.state == .poweredOn, added, label != nil, !server.isAdvertising else { return }
    server.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceID]])
  }
  func peripheralManagerDidUpdateState(_ p: CBPeripheralManager) {
    guard !stopped else { return }
    if p.state == .poweredOn {
      event(.error(""))
      if added { beginAdvertising(); return }
      let service = CBMutableService(type: serviceID, primary: true)
      let channel = CBMutableCharacteristic(type: channelID, properties: [.notify,.writeWithoutResponse],
                                            value: nil, permissions: [.writeable])
      let info = CBMutableCharacteristic(type: metadataID, properties: [.read], value: nil, permissions: [.readable])
      pipe = channel; service.characteristics = [channel,info]; p.add(service)
    } else if p.state != .unknown {
      added = false
      let ids = Array(subscribers.keys); subscribers.removeAll()
      for id in ids { outgoing[id] = nil; event(.closed(id)) }
      event(.error(explain(p.state)))
    }
  }
  func peripheralManager(_ p: CBPeripheralManager, didAdd service: CBService, error: Error?) {
    guard !stopped else { return }
    if let error { event(.error(error.localizedDescription)); return }
    added = true; beginAdvertising()
  }
  func peripheralManagerDidStartAdvertising(_ p: CBPeripheralManager, error: Error?) {
    if let error { event(.error(error.localizedDescription)) }
  }
  func peripheralManager(_ p: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
    guard request.characteristic.uuid == metadataID, let label else {
      p.respond(to: request, withResult: .readNotPermitted); return
    }
    let data = Data(label.utf8)
    guard request.offset <= data.count else { p.respond(to: request, withResult: .invalidOffset); return }
    request.value = Data(data.dropFirst(request.offset))
    p.respond(to: request, withResult: .success)
  }
  func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
    guard !stopped, label != nil, subscribers.count < 12 else { return }
    let id = sid(central)
    guard subscribers[id] == nil else { return }
    subscribers[id] = central; event(.connected(id))
  }
  func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
    let id = sid(central)
    if subscribers.removeValue(forKey: id) != nil {
      outgoing[id] = nil; if !stopped { event(.closed(id)) }
    }
  }
  func peripheralManager(_ p: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
    for r in requests where r.characteristic.uuid == channelID {
      let id = sid(r.central)
      if subscribers[id] != nil, let data = r.value { event(.bytes(id,data)) }
    }
  }
  func peripheralManagerIsReady(toUpdateSubscribers p: CBPeripheralManager) { flush() }
  func centralManagerDidUpdateState(_ c: CBCentralManager) {
    guard !stopped else { return }
    if c.state == .poweredOn {
      event(.error(""))
      c.scanForPeripherals(withServices: [serviceID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    } else if c.state != .unknown {
      let ids = Array(ready); ready.removeAll(); channels.removeAll(); attempting.removeAll()
      for id in ids { outgoing[id] = nil; event(.closed(id)) }
      early.removeAll()
      event(.error(explain(c.state)))
    }
  }
  func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                      advertisementData: [String: Any], rssi RSSI: NSNumber) {
    guard !stopped else { return }
    let id = cid(p)
    nearby[id] = p
    if let name = metadata[id] { event(.found(id,name)) }
    // Read metadata even if advertisement contains no device name.
    guard !attempting.contains(id), !ready.contains(id), attempting.count + ready.count < 12,
          inspectedAt[id].map({ Date().timeIntervalSince($0) > 12 }) ?? true else { return }
    if p.state == .disconnected { open(p) }
  }
  private func open(_ p: CBPeripheral) {
    let id = cid(p)
    guard let client, !attempting.contains(id), p.state == .disconnected else { return }
    attempting.insert(id); inspectedAt[id] = Date(); p.delegate = self
    client.connect(p)
    queue.asyncAfter(deadline: .now() + 15) { [weak self,weak p] in
      guard let self, let p, self.attempting.contains(id) else { return }
      self.client?.cancelPeripheralConnection(p)
    }
  }
  func connect(_ id: String) {
    guard !stopped, let p = nearby[id] else { return }
    want.insert(id)
    if ready.contains(id) { return }
    if let channel = channels[id], p.state == .connected { p.setNotifyValue(true, for: channel) }
    else if p.state == .disconnected { open(p) }
  }
  func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { p.discoverServices([serviceID]) }
  func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { ended(p) }
  func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) { ended(p) }
  private func ended(_ p: CBPeripheral) {
    let id = cid(p)
    attempting.remove(id); channels[id] = nil; outgoing[id] = nil; early[id] = nil
    if ready.remove(id) != nil && !stopped { event(.closed(id)) }
    want.remove(id)
  }
  func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
    guard let service = p.services?.first(where: { $0.uuid == serviceID }) else { disconnect(cid(p)); return }
    p.discoverCharacteristics([channelID,metadataID], for: service)
  }
  func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    guard let chars = service.characteristics,
          let info = chars.first(where: { $0.uuid == metadataID }),
          let channel = chars.first(where: { $0.uuid == channelID }) else { disconnect(cid(p)); return }
    channels[cid(p)] = channel; p.readValue(for: info)
  }
  func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
    let id = cid(p)
    guard let data = c.value, error == nil else { disconnect(id); return }
    if c.uuid == metadataID {
      guard let name = String(data: data, encoding: .utf8), Advert.parse(name) != nil else { disconnect(id); return }
      metadata[id] = name; event(.found(id,name))
      if want.contains(id), let channel = channels[id] { p.setNotifyValue(true, for: channel) }
      else {
        queue.asyncAfter(deadline: .now() + 2) { [weak self, weak p] in
          guard let self, let p, !self.want.contains(id) else { return }
          self.client?.cancelPeripheralConnection(p)
        }
      }
    } else if c.uuid == channelID {
      if ready.contains(id) { event(.bytes(id,data)) }
      else if want.contains(id) {
        // The host writes its hello as soon as it sees our subscription; that
        // notification can be delivered before the subscribe confirmation.
        // Dropping it would make every BLE handshake time out.
        if (early[id]?.count ?? 0) < 128 { early[id, default: []].append(data) } else { disconnect(id) }
      }
    }
  }
  func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
    let id = cid(p)
    guard c.isNotifying, error == nil else { disconnect(id); return }
    attempting.remove(id)
    if ready.insert(id).inserted {
      event(.connected(id))
      for data in early.removeValue(forKey: id) ?? [] where ready.contains(id) { event(.bytes(id,data)) }
    }
  }
  func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) { flush() }
  func write(_ data: Data, to id: String) throws {
    guard ready.contains(id) || subscribers[id] != nil else { throw Fault.peer }
    try check((outgoing[id]?.count ?? 0) + data.count <= 2_000_000)
    outgoing[id,default: Data()].append(data); flush()
  }
  private func flush() {
    for id in Array(ready) {
      guard let p = nearby[id], let c = channels[id] else { continue }
      let limit = p.maximumWriteValueLength(for: .withoutResponse)
      while limit > 0, p.canSendWriteWithoutResponse, let bytes = outgoing[id], !bytes.isEmpty {
        let part = Data(bytes.prefix(limit)); p.writeValue(part, for: c, type: .withoutResponse)
        outgoing[id]?.removeFirst(part.count)
      }
    }
    if let server, let pipe {
      for (id,sub) in subscribers {
        while let bytes = outgoing[id], !bytes.isEmpty {
          let part = Data(bytes.prefix(sub.maximumUpdateValueLength))
          guard !part.isEmpty, server.updateValue(part, for: pipe, onSubscribedCentrals: [sub]) else { return }
          outgoing[id]?.removeFirst(part.count)
        }
      }
    }
  }
  func disconnect(_ id: String) {
    outgoing[id] = nil
    if let p = nearby[id] { client?.cancelPeripheralConnection(p); ended(p) }
    else if subscribers.removeValue(forKey: id) != nil && !stopped { event(.closed(id)) }
  }
  func stop() {
    stopped = true
    client?.stopScan()
    for p in nearby.values where p.state != .disconnected { client?.cancelPeripheralConnection(p) }
    server?.stopAdvertising(); server?.removeAllServices()
    client?.delegate = nil; server?.delegate = nil
    outgoing.removeAll(); ready.removeAll(); subscribers.removeAll()
  }
}
