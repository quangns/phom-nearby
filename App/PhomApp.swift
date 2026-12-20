import SwiftUI
import UIKit

@main
struct PhomApp: App {
  @Environment(\.scenePhase) private var scene
  var body: some Scene {
    WindowGroup {
      Root()
        .preferredColorScheme(.dark)
        .overlay {
          if scene != .active {
            ZStack {
              Color.ink.ignoresSafeArea()
              Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(Color.gold)
            }
          }
        }
    }
  }
}

final class Store: ObservableObject {
  @Published var screen: Screen?
  private let queue = DispatchQueue(label: "vn.phom.game", qos: .userInitiated)
  private var soloGame: Coordinator?
  private var networkGame: NetworkGame?
  private var timer: DispatchSourceTimer?
  private var token = UUID()
  func start(_ label: String, _ mode: ConnectionMode, host: Bool, solo: Bool = false,
             topology: Topology = .mesh, isPrivate: Bool = false, invite: RoomInvite? = nil) {
    guard soloGame == nil && networkGame == nil else { return }
    let id = UUID(); token = id
    let clean = label.components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    let short = String(clean.prefix(12))
    let name = short.isEmpty || short.utf8.count > 60 ? "Bạn" : short
    let publish: (Screen) -> Void = { [weak self] screen in
      DispatchQueue.main.async { [weak self] in
        guard let self, self.token == id else { return }
        self.screen = screen
        if case .failed = screen { UIApplication.shared.isIdleTimerDisabled = false }
        if case .table(let game) = screen, game.phase == .done { UIApplication.shared.isIdleTimerDisabled = false }
      }
    }
    UIApplication.shared.isIdleTimerDisabled = true
    if solo {
      let game = Coordinator(name: name, host: true, solo: true, publish: publish)
      soloGame = game; queue.async { game.start() }; return
    }
    let transport = RoomNetwork(identity: Identity(name: name), host: host,
                                topology: topology, isPrivate: isPrivate, joiningInvite: invite)
    let game = NetworkGame(network: transport, publish: publish)
    networkGame = game
    let timer = DispatchSource.makeTimerSource(queue: queue)
    self.timer = timer
    timer.schedule(deadline: .now() + 1, repeating: .seconds(1))
    timer.setEventHandler { [weak game] in game?.tick() }
    queue.async { [queue] in
      for kind in mode.kinds {
        let event: (LinkEvent) -> Void = { [weak transport] in transport?.event(kind, $0) }
        switch kind {
        case .lan, .appleP2P: transport.addRadio(kind, WiFi(kind,queue,event))
        case .ble: transport.addRadio(kind, Bluetooth(queue,event))
        case .aware:
          if let radio = makeAwareRadio(queue,event) { transport.addRadio(kind,radio) }
        }
      }
      game.start()
    }
    timer.resume()
  }
  func join(_ id: String) { if let g = networkGame { queue.async { g.join(id) } } }
  func approve(_ id: String, allow: Bool) { if let g = networkGame { queue.async { g.approve(id, allow: allow) } } }
  func refreshInvite() { if let g = networkGame { queue.async { g.refreshInvite() } } }
  func begin() { if let g = networkGame { queue.async { g.begin() } } }
  func act(_ a: Action, step: Int) {
    if let g = networkGame { queue.async { g.act(a, step: step) } }
    else if let g = soloGame { queue.async { g.act(a, step: step) } }
  }
  func leave() {
    token = UUID(); timer?.cancel(); timer = nil
    if let g = networkGame { queue.async { g.stop() } }
    if let g = soloGame { queue.async { g.stop() } }
    networkGame = nil; soloGame = nil; screen = nil
    UIApplication.shared.isIdleTimerDisabled = false
  }
}

extension Color {
  static let ink = Color(red: 0.025, green: 0.105, blue: 0.108)
  static let felt = Color(red: 0.055, green: 0.245, blue: 0.214)
  static let gold = Color(red: 0.965, green: 0.806, blue: 0.494)
  static let card = Color(red: 0.997, green: 0.969, blue: 0.889)
  static let ruby = Color(red: 0.77, green: 0.153, blue: 0.202)
  static let mist = Color(red: 0.76, green: 0.84, blue: 0.80)
}
struct ActionStyle: ButtonStyle {
  var primary = true
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.headline).lineLimit(1).minimumScaleFactor(0.75)
      .frame(maxWidth: .infinity, minHeight: 50)
      .foregroundStyle(primary ? Color.ink : Color.card)
      .background(
        primary ? Color.gold : Color.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 16)
      )
      .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(primary ? 0 : 0.18)))
      .scaleEffect(configuration.isPressed ? 0.98 : 1)
      .opacity(enabled ? 1 : 0.38)
  }
}
extension View {
  func panel() -> some View {
    self.padding(16).frame(maxWidth: .infinity)
      .background(Color.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 20))
      .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.12)))
  }
}
struct Kicker: View {
  let text: String
  init(_ s: String) { text = s }
  var body: some View {
    Text(text.uppercased()).font(.system(size: 11, weight: .bold)).tracking(1.65).foregroundStyle(
      Color.gold)
  }
}
struct PlayingCard: View {
  let card: Card?
  var width: CGFloat = 62
  var chosen = false
  var body: some View {
    ZStack {
      if let c = card {
        RoundedRectangle(cornerRadius: width * 0.12).fill(Color.card)
        VStack(spacing: 0) {
          Text(c.label).font(.system(size: width * 0.37, weight: .bold, design: .serif))
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(c.symbol).font(.system(size: width * 0.62))
            .frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(.horizontal, width * 0.11)
          .foregroundStyle(c.red ? Color.ruby : Color.ink)
      } else {
        RoundedRectangle(cornerRadius: width * 0.12).fill(Color.felt)
        ForEach(0..<4, id: \.self) { i in
          RoundedRectangle(cornerRadius: width * 0.09)
            .stroke(Color.gold.opacity(0.7), lineWidth: 1)
            .padding(CGFloat(i) * width * 0.045 + 2)
        }
        Text("♦").font(.system(size: width * 0.52)).foregroundStyle(Color.gold)
      }
    }
    .frame(width: width, height: width * 1.38)
    .overlay(
      RoundedRectangle(cornerRadius: width * 0.12).stroke(
        chosen ? Color.gold : Color.white.opacity(0.3), lineWidth: chosen ? 3 : 1)
    )
    .shadow(color: .black.opacity(0.24), radius: 3, y: 3)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(card?.title ?? "Bài úp")
  }
}

struct Root: View {
  @StateObject private var store = Store()
  @AppStorage("name") private var name = ""
  @State private var mode = ConnectionMode.auto
  @State private var topology = Topology.mesh
  @State private var privateRoom = false
  @State private var inviteSheet = false
  @State private var showQR = false
  @State private var help = false
  @State private var exitAsk = false
  var body: some View {
    ZStack {
      RadialGradient(colors: [.felt, .ink], center: .top, startRadius: 0, endRadius: 760)
        .ignoresSafeArea()
      VStack(spacing: 8) {
        HStack {
          if store.screen != nil {
            Button {
              exitAsk = true
            } label: {
              Label("Rời bàn", systemImage: "chevron.left").font(.subheadline)
            }
          } else {
            Kicker("♦   Bàn bài gần bạn")
          }
          Spacer()
          Button {
            help = true
          } label: {
            Image(systemName: "questionmark.circle").font(.title2).frame(width: 44, height: 44)
          }.accessibilityLabel("Luật chơi")
        }.foregroundStyle(Color.gold)
        ScrollView(showsIndicators: false) {
          content.frame(maxWidth: 500).frame(maxWidth: .infinity).padding(.bottom, 24)
        }.scrollDismissesKeyboard(.immediately)
      }.padding(.horizontal, 18)
    }.foregroundStyle(Color.card)
      .sheet(isPresented: $help) { Help() }
      .sheet(isPresented: $inviteSheet) {
        JoinInviteSheet { ticket in
          store.leave()
          store.start(name, mode, host: false, topology: ticket.topology, invite: ticket)
        }
      }
      .confirmationDialog(
        "Rời bàn sẽ dừng ván trên các máy.", isPresented: $exitAsk, titleVisibility: .visible
      ) {
        Button("Rời bàn", role: .destructive) { store.leave() }
        Button("Ở lại", role: .cancel) {}
      }
  }
  @ViewBuilder private var content: some View {
    switch store.screen {
    case nil: home
    case .lobby(let host, let rooms, let names, let status):
      lobby(host, rooms, names, status)
    case .multiplayer(let room):
      multiplayerLobby(room)
    case .table(let s):
      if s.phase == .done {
        results(s)
      } else if s.phase == .confirm {
        confirm(s)
      } else if s.phase == .deal || isMixing(s) {
        loading(s)
      } else {
        Board(s: s, store: store)
      }
    case .failed(let message):
      VStack(spacing: 24) {
        Image(systemName: "exclamationmark.shield").font(.largeTitle).foregroundStyle(Color.gold)
        Text(message).multilineTextAlignment(.center)
        Button("Về trang đầu") { store.leave() }.buttonStyle(ActionStyle())
      }.padding(.top, 64)
    }
  }
  private var home: some View {
    VStack(spacing: 15) {
      ZStack {
        ForEach(0..<3, id: \.self) { i in
          PlayingCard(card: Card(id: i, face: 39 + [9, 10, 11][i]), width: 76)
            .rotationEffect(.degrees(Double(i - 1) * 16), anchor: .bottom)
            .offset(x: CGFloat(i - 1) * 44, y: i == 1 ? -10 : 4)
        }
      }.frame(height: 138).padding(.top, 10).accessibilityHidden(true)
      Text("Phỏm").font(.system(size: 64, weight: .semibold, design: .serif))
      Kicker("2–4 người   •   4 vòng   •   Ngoại tuyến")
      VStack(spacing: 16) {
        HStack {
          Image(systemName: "person.fill").foregroundStyle(Color.gold)
          TextField("Tên của bạn", text: $name).autocorrectionDisabled().submitLabel(.done)
            .onChange(of: name) { _, value in name = String(value.prefix(12)) }
        }.padding(14).background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
        Picker("Kết nối", selection: $mode) {
          ForEach(ConnectionMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        Text(
          mode == .auto
            ? "Ưu tiên LAN, Wi-Fi Aware, Apple P2P, dự phòng BLE."
            : (mode == .wifi ? "Chỉ dùng các đường truyền Wi-Fi." : "BLE trực tiếp; xáo bài có thể lâu.")
        )
        .font(.footnote).foregroundStyle(Color.mist).multilineTextAlignment(.center)
        Picker("Mô hình", selection: $topology) {
          ForEach(Topology.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        Toggle("Phòng riêng (chỉ QR)", isOn: $privateRoom).tint(Color.gold)
        Button {
          store.start(name, mode, host: true, topology: topology, isPrivate: privateRoom)
        } label: {
          Label("Tạo bàn", systemImage: "plus.circle.fill")
        }
        .buttonStyle(ActionStyle())
        Button {
          store.start(name, mode, host: false)
        } label: {
          Label("Tìm bàn", systemImage: "antenna.radiowaves.left.and.right")
        }
        .buttonStyle(ActionStyle(primary: false))
        Button { inviteSheet = true } label: {
          Label("Quét QR / nhập mã mời", systemImage: "qrcode.viewfinder")
        }.buttonStyle(ActionStyle(primary: false))
        if mode != .bluetooth { AwarePairingControls() }
      }.padding(.top, 12)
      Button("Chơi thử với máy") { store.start(name, mode, host: true, solo: true) }
        .foregroundStyle(Color.gold).padding(8)
    }
  }
  private func multiplayerLobby(_ r: RoomLobby) -> some View {
    VStack(spacing: 16) {
      Kicker(r.topology.rawValue + "  •  " + mode.rawValue)
      Text(r.host ? "Phòng của bạn" : "Phòng gần đây").font(.largeTitle.bold())
      Text(r.status).font(.subheadline).foregroundStyle(Color.mist).multilineTextAlignment(.center)
      Text("Dấu vân tay của bạn: " + r.localFingerprint).font(.caption.monospaced())
        .foregroundStyle(Color.mist).textSelection(.enabled)
      if r.host, let ticket = r.invite {
        Button { showQR.toggle() } label: {
          Label(showQR ? "Ẩn mã mời" : "Hiện mã QR mời bạn", systemImage: "qrcode")
        }.buttonStyle(ActionStyle(primary: false))
        if showQR {
          QRInviteView(invite: ticket)
          Button("Tạo mã mời mới") { store.refreshInvite() }.foregroundStyle(Color.gold)
        }
      }
      if r.host && !r.pending.isEmpty {
        Text("Yêu cầu tham gia").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
        ForEach(r.pending) { request in
          VStack(alignment: .leading, spacing: 10) {
            Text(request.name).font(.headline)
            Text("Dấu vân tay " + request.fingerprint).font(.caption.monospaced())
            HStack {
              Button("Chấp nhận") { store.approve(request.id, allow: true) }
                .buttonStyle(ActionStyle()).disabled(r.members.count >= 4)
              Button("Từ chối") { store.approve(request.id, allow: false) }
                .buttonStyle(ActionStyle(primary: false))
            }
          }.panel()
        }
      }
      if r.host || r.members.count > 1 {
        ForEach(r.members.indices, id: \.self) { i in
          HStack { Image(systemName: "person.fill"); Text(r.members[i]); Spacer() }.panel()
        }
      }
      if r.host {
        Button("Bắt đầu • \(r.members.count)/4") { store.begin() }
          .buttonStyle(ActionStyle()).disabled(!r.canStart)
      } else {
        ForEach(r.rooms) { room in
          Button { store.join(room.id) } label: {
            HStack {
              VStack(alignment: .leading) {
                Text(room.name)
                Text(room.paths.joined(separator: " + ")).font(.caption)
              }
              Spacer(); Image(systemName: "arrow.right")
            }.padding(.horizontal)
          }.buttonStyle(ActionStyle())
        }
        Button { inviteSheet = true } label: { Label("Quét QR / mã mời", systemImage: "qrcode.viewfinder") }
          .buttonStyle(ActionStyle(primary: false))
      }
      ForEach(r.notices, id: \.self) { notice in
        Label(notice, systemImage: "exclamationmark.triangle.fill")
          .font(.footnote).foregroundStyle(.orange)
          .frame(maxWidth: .infinity, alignment: .leading).panel()
      }
      ConnectionMetricsView(metrics: r.metrics)
      ConnectionJournalView(lines: r.journal)
      if mode != .bluetooth { AwarePairingControls() }
      Text("Đối chiếu mã và danh sách người chơi trước khi chia bài. Giữ app mở khi chơi.")
        .foregroundStyle(Color.mist).font(.caption).multilineTextAlignment(.center)
    }.padding(.top, 12)
  }
  private func lobby(_ host: Bool, _ rooms: [String: String], _ names: [String], _ status: String)
    -> some View
  {
    VStack(spacing: 20) {
      Kicker(mode.rawValue)
      Text(host ? "Bàn của bạn" : "Bàn gần đây").font(.largeTitle.bold())
      Text(status).foregroundStyle(Color.mist)
      ForEach(names.indices, id: \.self) { i in
        HStack {
          Image(systemName: "person.fill")
          Text(names[i])
          Spacer()
          if i == 0 { Text("Bạn") }
        }.panel()
      }
      if host {
        Button("Bắt đầu • \(names.count)/4") { store.begin() }
          .buttonStyle(ActionStyle()).disabled(names.count < 2)
      } else {
        ForEach(rooms.keys.sorted(), id: \.self) { id in
          Button {
            store.join(id)
          } label: {
            HStack {
              Text(rooms[id] ?? "Bàn")
              Spacer()
              Image(systemName: "arrow.right")
            }.padding(.horizontal)
          }.buttonStyle(ActionStyle())
        }
        if rooms.isEmpty { ProgressView().tint(Color.gold) }
      }
      Text("Mọi máy cần chọn cùng kiểu kết nối. Giữ ứng dụng mở trong suốt ván.")
        .font(.footnote).foregroundStyle(Color.mist).multilineTextAlignment(.center)
    }.padding(.top, 28)
  }
  private func confirm(_ s: Snapshot) -> some View {
    VStack(spacing: 24) {
      Image(systemName: "lock.shield").font(.largeTitle).foregroundStyle(Color.gold)
      Kicker("Mã xác nhận bàn")
      Text(s.code).font(.system(size: 32, weight: .bold, design: .monospaced)).tracking(2)
      Text("Đối chiếu toàn bộ mã và danh sách người chơi trên mọi máy. Nếu khác nhau, hãy rời bàn.")
        .multilineTextAlignment(.center).foregroundStyle(Color.mist)
      VStack(spacing: 16) {
        ForEach(s.names.indices, id: \.self) { i in
          HStack {
            Text("\(i+1). " + s.names[i] + (i == s.me ? " (bạn)" : ""))
            Spacer()
            Image(systemName: s.waiting.contains(i) ? "clock" : "checkmark.circle.fill")
          }
        }
      }.panel()
      ConnectionMetricsView(metrics: s.metrics)
      Button(s.waiting.contains(s.me) ? "Mã trùng khớp" : "Đang đợi xác nhận…") {
        store.act(.approve, step: s.step)
      }.buttonStyle(ActionStyle()).disabled(!s.waiting.contains(s.me) || s.metrics.contains(where: { !$0.ready }))
    }.padding(.top, 32)
  }
  private func isMixing(_ s: Snapshot) -> Bool {
    if case .mix = s.phase { return true }
    return false
  }
  private func loading(_ s: Snapshot) -> some View {
    VStack(spacing: 28) {
      PlayingCard(card: nil, width: 92)
      if case .mix(let i) = s.phase {
        Kicker("Bước \(i+1) / \(s.names.count)")
        Text("Xáo và kiểm chứng bộ bài").font(.title3.bold())
        Text(s.names[i]).foregroundStyle(Color.mist)
      } else {
        Text("Đang chia bài riêng cho từng máy…")
      }
      ProgressView().tint(Color.gold)
      ConnectionMetricsView(metrics: s.metrics)
      Text("Giữ ứng dụng mở trên mọi máy.").font(.footnote)
    }.padding(.top, 68)
  }
  private func results(_ s: Snapshot) -> some View {
    VStack(spacing: 20) {
      Image(systemName: "crown.fill").font(.largeTitle).foregroundStyle(Color.gold)
      if let first = s.rows.first {
        Kicker(first.points == 0 ? "Ù" : "Về nhất")
        Text(s.names[first.seat]).font(.largeTitle.bold())
      }
      ForEach(s.rows, id: \.seat) { r in
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Text(s.names[r.seat]).bold()
            Spacer()
            Text(r.label).foregroundStyle(Color.gold)
          }
          ForEach(r.groups.indices, id: \.self) { i in
            Text(r.groups[i].map(\.title).joined(separator: "  ")).bold()
          }
          if !r.rest.isEmpty {
            Text("Rác   " + r.rest.map(\.title).joined(separator: "  ")).foregroundStyle(Color.mist)
          }
        }.panel()
      }
      Button("Về trang đầu") { store.leave() }.buttonStyle(ActionStyle())
    }
  }
}

// Lets a player read (and copy) what each radio saw on a real device.
struct ConnectionJournalView: View {
  let lines: [String]
  @State private var open = false
  var body: some View {
    DisclosureGroup(isExpanded: $open) {
      VStack(alignment: .leading, spacing: 4) {
        if lines.isEmpty { Text("Chưa có sự kiện nào.").foregroundStyle(Color.mist) }
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          Text(line).font(.caption2.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
        }
        Button("Sao chép nhật ký") { UIPasteboard.general.string = lines.joined(separator: "\n") }
          .font(.caption.bold()).foregroundStyle(Color.gold).padding(.top, 4)
      }.textSelection(.enabled)
    } label: {
      Text("Nhật ký kết nối (\(lines.count))").font(.caption.bold())
    }.tint(Color.gold).panel()
  }
}

struct ConnectionMetricsView: View {
  let metrics: [PeerMetrics]
  var body: some View {
    if !metrics.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("Kết nối").font(.caption.bold())
          Spacer()
          Text(metrics.contains(where: { !$0.ready }) ? "Đang khôi phục" : "Đã kết nối")
            .font(.caption.bold()).foregroundStyle(metrics.contains(where: { !$0.ready }) ? .orange : .green)
        }
        ForEach(metrics) { peer in
          VStack(alignment: .leading, spacing: 3) {
            HStack {
              Text(peer.name).font(.subheadline.bold())
              Spacer(); Text(peer.path).font(.caption.bold())
            }
            HStack(spacing: 10) {
              Text("RTT " + (peer.latency.map { "\($0) ms" } ?? "—"))
              Text("Jitter " + (peer.jitter.map { "\($0) ms" } ?? "—"))
              Text("Probe " + (peer.probeLoss.map { "\($0)%" } ?? "—"))
              Text("Lại \(peer.resent)")
            }.font(.caption2.monospacedDigit()).foregroundStyle(Color.mist)
          }
        }
        if metrics.contains(where: { !$0.ready }) {
          Text("Tạm chờ đường truyền. Trạng thái và khóa của ván vẫn giữ trong app.")
            .font(.caption).foregroundStyle(.orange)
        }
      }.panel()
    }
  }
}
