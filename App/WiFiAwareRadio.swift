import Foundation
import Network
import SwiftUI

#if canImport(WiFiAware) && canImport(DeviceDiscoveryUI) && PHOM_ENABLE_AWARE
import WiFiAware
import DeviceDiscoveryUI

@available(iOS 26.0, *)
private let awareService = "_phomaware2._tcp"

// Wi-Fi Aware is an OS-paired device data path. QR is application admission,
// not a replacement for DeviceDiscoveryUI system pairing.
@available(iOS 26.0, *)
final class WiFiAwareRadio: RadioLink, @unchecked Sendable {
  private final class Pipe: @unchecked Sendable {
    let stream: AsyncStream<Data>
    let writer: AsyncStream<Data>.Continuation
    init() {
      let pair = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(64))
      stream = pair.stream; writer = pair.continuation
    }
  }
  private let queue: DispatchQueue
  private let event: (LinkEvent) -> Void
  private var browserTask: Task<Void, Never>?
  private var listenerTask: Task<Void, Never>?
  private var connections: [String: Task<Void, Never>] = [:]
  private var endpoints: [String: WAEndpoint] = [:]
  private var pipes: [String: Pipe] = [:]
  private var stopped = false
  init(_ queue: DispatchQueue, _ event: @escaping (LinkEvent) -> Void) {
    self.queue = queue; self.event = event
  }
  func start() {
    guard !stopped, browserTask == nil, WACapabilities.supportedFeatures.contains(.wifiAware),
          let service = WASubscribableService.allServices[awareService] else { return }
    browserTask = Task { [weak self] in
      do {
        let _: Void = try await NetworkBrowser(for: .wifiAware(.connecting(to: .allPairedDevices, from: service)))
          .run { endpoints in
            let result = Dictionary(endpoints.map { ("aware:" + String(describing: $0.device.id), $0) },
                                    uniquingKeysWith: { first,_ in first })
            self?.queue.async { [weak self] in
              guard let self, !self.stopped else { return }
              let previous = self.endpoints
              self.endpoints = result
              for id in previous.keys where result[id] == nil { self.event(.lost(id)) }
              for id in result.keys { self.event(.found(id, "aware-paired")) }
            }
            return .continue
          }
      } catch {
        self?.queue.async { [weak self] in
          guard let self, !self.stopped else { return }
          self.browserTask = nil
          self.event(.error("Wi-Fi Aware: " + error.localizedDescription))
          self.queue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.start() }
        }
      }
    }
  }
  func advertise(_ name: String) {
    guard !stopped, listenerTask == nil, WACapabilities.supportedFeatures.contains(.wifiAware),
          let service = WAPublishableService.allServices[awareService] else { return }
    listenerTask = Task { [weak self] in
      do {
        try await NetworkListener(for: .wifiAware(.connecting(to: service, from: .allPairedDevices))) { TCP() }
          .run { connection in
            guard let self else { return }
            let id = "in:" + UUID().uuidString
            await self.run(connection, id: id)
          }
      } catch {
        self?.queue.async { [weak self] in
          guard let self, !self.stopped else { return }
          self.listenerTask = nil
          self.event(.error("Wi-Fi Aware: " + error.localizedDescription))
          self.queue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.advertise(name) }
        }
      }
    }
  }
  func connect(_ id: String) {
    guard !stopped, pipes[id] == nil, connections[id] == nil, let endpoint = endpoints[id] else { return }
    connections[id] = Task { [weak self] in
      guard let self else { return }
      let connection = NetworkConnection(to: endpoint) { TCP() }
      await self.run(connection, id: id)
    }
  }
  private func run(_ connection: NetworkConnection<TCP>, id: String) async {
    let pipe = Pipe()
    let accepted: Bool = await withCheckedContinuation { resume in
      queue.async {
        guard !self.stopped, self.pipes.count < 24, self.pipes[id] == nil else {
          resume.resume(returning: false); return
        }
        self.pipes[id] = pipe; self.event(.connected(id))
        resume.resume(returning: true)
      }
    }
    guard accepted else { return }
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        do {
          for await bytes in pipe.stream { try await connection.send(bytes) }
        } catch {}
      }
      group.addTask { [weak self] in
        do {
          while !Task.isCancelled {
            let bytes = try await connection.receive(atLeast: 1, atMost: 65536).content
            if bytes.isEmpty { break }
            self?.queue.async { [weak self] in
              guard let self, self.pipes[id] === pipe else { return }
              self.event(.bytes(id,bytes))
            }
          }
        } catch {}
      }
      _ = await group.next()
      group.cancelAll()
      pipe.writer.finish()
    }
    queue.async { [weak self] in
      guard let self, self.pipes[id] === pipe else { return }
      self.disconnect(id)
    }
  }
  func write(_ data: Data, to id: String) throws {
    guard let pipe = pipes[id] else { throw Fault.peer }
    switch pipe.writer.yield(data) {
    case .enqueued: return
    case .dropped, .terminated: throw Fault.peer
    @unknown default: throw Fault.peer
    }
  }
  func disconnect(_ id: String) {
    let pipe = pipes.removeValue(forKey: id)
    pipe?.writer.finish()
    connections.removeValue(forKey: id)?.cancel()
    if pipe != nil && !stopped { event(.closed(id)) }
  }
  func stop() {
    stopped = true; browserTask?.cancel(); listenerTask?.cancel()
    for id in Array(pipes.keys) { disconnect(id) }
    for task in connections.values { task.cancel() }
    connections.removeAll(); endpoints.removeAll()
  }
}
#endif

func makeAwareRadio(_ queue: DispatchQueue, _ event: @escaping (LinkEvent) -> Void) -> RadioLink? {
  #if canImport(WiFiAware) && canImport(DeviceDiscoveryUI) && PHOM_ENABLE_AWARE
  if #available(iOS 26.0, *), WACapabilities.supportedFeatures.contains(.wifiAware) {
    return WiFiAwareRadio(queue,event)
  }
  #endif
  return nil
}

struct AwarePairingControls: View {
  var body: some View {
    #if canImport(WiFiAware) && canImport(DeviceDiscoveryUI) && PHOM_ENABLE_AWARE
    if #available(iOS 26.0, *), WACapabilities.supportedFeatures.contains(.wifiAware),
       let pub = WAPublishableService.allServices[awareService],
       let sub = WASubscribableService.allServices[awareService] {
      VStack(alignment: .leading, spacing: 8) {
        Text("Ghép đôi Wi-Fi Aware (tùy chọn)").font(.subheadline.bold())
        Text("QR xác thực phòng; iOS vẫn yêu cầu ghép đôi thiết bị qua giao diện hệ thống.")
          .font(.caption).foregroundStyle(Color.mist)
        DevicePairingView(.wifiAware(.connecting(to: pub, from: .userSpecifiedDevices))) {
          Label("Cho thiết bị khác ghép đôi", systemImage: "antenna.radiowaves.left.and.right")
        } fallback: { Text("Không thể quảng bá ghép đôi") }
        DevicePicker(.wifiAware(.connecting(to: .userSpecifiedDevices, from: sub))) { _ in
          // RoomNetwork observes newly paired endpoints in the browser.
        } label: {
          Label("Chọn thiết bị Wi-Fi Aware", systemImage: "wifi")
        } fallback: { Text("Wi-Fi Aware không khả dụng") }
      }.panel()
    }
    #endif
  }
}
