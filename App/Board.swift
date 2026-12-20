import SwiftUI

struct Board: View {
  let s: Snapshot
  let store: Store
  @State private var selected: [Int] = []
  @State private var byRank = true
  @State private var history = false
  private var active: Bool { s.turn == s.me && !s.metrics.contains(where: { !$0.ready }) }
  private var cards: [Card] {
    s.hand.sorted { a, b in byRank ? (a.rank, a.suit) < (b.rank, b.suit) : a.face < b.face }
  }
  private var eat: Bool {
    guard selected.count == 2, let last = s.discards.last else { return false }
    return Card.meld(s.hand.filter { selected.contains($0.id) } + [last])
  }
  private var prompt: String {
    if s.phase == .finish { return "Đang kiểm chứng điểm cuối ván…" }
    if s.phase == .draw { return "Đang mở lá bài cho " + s.names[s.turn] + "…" }
    if !active { return "Lượt của " + s.names[s.turn] }
    if s.phase == .play { return selected.isEmpty ? "Chọn một lá để đánh" : "Đánh lá đã chọn" }
    return eat ? "Đã đủ phỏm để ăn" : "Bốc nọc hoặc chọn hai lá để ăn"
  }
  var body: some View {
    VStack(spacing: 14) {
      HStack {
        Kicker("Vòng \(s.round) / 4")
        if let ms = s.drawMS {
          Text("Bốc \(ms) ms").font(.caption2.monospacedDigit()).foregroundStyle(Color.mist)
        }
        Spacer()
        Button {
          history = true
        } label: {
          Label("Bài đã mở", systemImage: "square.stack")
        }.font(.footnote)
      }
      HStack(spacing: 6) {
        ForEach(s.names.indices, id: \.self) { i in
          VStack(spacing: 6) {
            Text(i == s.me ? "Bạn" : s.names[i]).font(.subheadline.bold()).lineLimit(1)
              .minimumScaleFactor(0.66)
            Text("\(s.counts[i]) lá • \(s.fixed[i].count)P").font(.caption2).foregroundStyle(
              Color.mist)
          }.padding(.vertical, 10).frame(maxWidth: .infinity)
            .background(
              i == s.turn ? Color.gold.opacity(0.14) : .black.opacity(0.15),
              in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 12).stroke(i == s.turn ? Color.gold : Color.clear))
        }
      }
      HStack(spacing: 48) {
        VStack(spacing: 10) {
          Button {
            play(.draw)
          } label: {
            ZStack {
              PlayingCard(card: nil, width: 70).offset(x: -4, y: 3)
              PlayingCard(card: nil, width: 70)
            }
          }.buttonStyle(.plain).disabled(!active || s.phase != .choose)
          Text("Nọc • \(s.remaining)").font(.caption.bold())
        }
        VStack(spacing: 10) {
          if let last = s.discards.last {
            PlayingCard(card: last, width: 70)
          } else {
            RoundedRectangle(cornerRadius: 10).stroke(
              Color.mist.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4])
            )
            .frame(width: 70, height: 96.6)
          }
          Text("Vừa đánh").font(.caption.bold())
        }
      }.padding(.vertical, 10).frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.09), in: RoundedRectangle(cornerRadius: 28))
      Text(prompt).font(.headline).foregroundStyle(Color.gold).multilineTextAlignment(.center)
      controls
      ConnectionMetricsView(metrics: s.metrics)
      HStack {
        Kicker("Bài của bạn")
        Spacer()
        Button {
          byRank.toggle()
        } label: {
          Label(byRank ? "Xếp theo chất" : "Xếp theo số", systemImage: "arrow.up.arrow.down")
        }.font(.footnote)
      }
      GeometryReader { proxy in
        let size = min(67, (proxy.size.width - 24) / 5)
        let cols = Array(repeating: GridItem(.fixed(size), spacing: 6), count: 5)
        LazyVGrid(columns: cols, spacing: 12) {
          ForEach(cards) { c in
            let chosen = selected.contains(c.id)
            Button {
              select(c.id)
            } label: {
              PlayingCard(card: c, width: size, chosen: chosen).offset(y: chosen ? -6 : 0)
            }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
          }
        }.frame(maxWidth: .infinity)
      }.frame(height: cards.count > 5 ? 202 : 98)
      ForEach(s.fixed[s.me].indices, id: \.self) { i in
        Text("Phỏm   " + s.fixed[s.me][i].map(\.title).joined(separator: "   ")).font(.headline)
      }
    }
    .onChange(of: s.step) { _, _ in selected = [] }
    .sheet(isPresented: $history) {
      NavigationStack {
        List {
          Section("Bài chưa ăn") {
            Text(s.discards.map(\.title).joined(separator: "   ")).font(.title3)
          }
          ForEach(s.names.indices, id: \.self) { i in
            Section(s.names[i]) {
              if s.fixed[i].isEmpty { Text("Chưa ăn lá nào") }
              ForEach(s.fixed[i].indices, id: \.self) { j in
                Text(s.fixed[i][j].map(\.title).joined(separator: "   "))
              }
            }
          }
        }.navigationTitle("Bài đã mở").toolbar {
          Button("Đóng") { history = false }
        }
      }
    }
  }
  @ViewBuilder private var controls: some View {
    if active && s.phase == .choose {
      HStack {
        Button("Bốc nọc") { play(.draw) }.buttonStyle(ActionStyle())
        Button("Ăn bài") { play(.eat(selected)) }.buttonStyle(ActionStyle(primary: false)).disabled(
          !eat)
      }
    } else if active && s.phase == .play {
      HStack {
        Button("Đánh bài") {
          if let id = selected.first { play(.discard(id, win: false)) }
        }.buttonStyle(ActionStyle()).disabled(selected.count != 1)
        if let id = selected.first, s.winning.contains(id) {
          Button("Đánh và ù") { play(.discard(id, win: true)) }.buttonStyle(ActionStyle())
        }
      }
    } else {
      HStack {
        ProgressView().tint(Color.gold)
        Text("Chờ " + s.waiting.map { s.names[$0] }.joined(separator: ", ")).lineLimit(1)
      }.font(.subheadline).frame(height: 50)
    }
  }
  private func play(_ action: Action) { store.act(action, step: s.step) }
  private func select(_ id: Int) {
    guard active, s.phase == .choose || s.phase == .play else { return }
    withAnimation(.easeOut(duration: 0.13)) {
      if selected.contains(id) {
        selected.removeAll { $0 == id }
      } else {
        if selected.count >= (s.phase == .choose ? 2 : 1) { selected.removeFirst() }
        selected.append(id)
      }
    }
  }
}

struct Help: View {
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      List {
        Section("Vào bàn") {
          Text(
            "Chọn Tự động để dùng LAN, Wi-Fi Aware nếu hỗ trợ, Apple P2P và BLE. Chủ bàn tạo phòng công khai hoặc riêng, duyệt từng yêu cầu vào phòng rồi bắt đầu."
          )
          Text(
            "Chỉ xác nhận nếu mã và danh sách trên tất cả máy giống nhau. Mỗi máy giữ một phần khóa. Mất đường truyền: giữ app mở để tự nối lại; thoát app hoặc mất khóa sẽ cần tạo ván mới."
          )
        }
        Section("Phỏm nhanh • 4 vòng") {
          Text(
            "Chủ bàn có 10 lá, mỗi người khác có 9. Chủ bàn đánh trước. Mỗi người đánh tổng cộng 4 lần nếu chưa có ai ù."
          )
          Text(
            "Đến lượt, bốc nọc hoặc chọn 2 lá trên tay để ăn lá vừa đánh. Ba lá phải cùng số hoặc liên tiếp đồng chất. Phỏm ăn được lật và khóa ngay. P là số phỏm đã khóa."
          )
          Text(
            "Chọn một lá rác rồi bấm Đánh bài. Nếu các lá còn lại đều xếp được vào phỏm, chọn Đánh và ù để thắng ngay."
          )
        }
        Section("Tính điểm") {
          Text(
            "A tính 1, J 11, Q 12, K 13. A đứng trước 2. Sau vòng 4, máy tự tìm cách xếp có tổng điểm rác nhỏ nhất. Người móm xếp sau người có phỏm. Hòa thì ưu tiên ghế đầu theo thứ tự chia."
          )
          Text(
            "Bản rút gọn không gửi bài, không tái, không đền. Bài chưa bốc không được mở khi kết thúc."
          )
        }
        Section("Bản thử nghiệm") {
          Text(
            "Không dùng cho cá cược. Chơi thử với máy chạy cả hai người chơi trên cùng thiết bị. Kết nối nhiều máy cần giữ app ở phía trước."
          )
        }
      }.navigationTitle("Cách chơi").toolbar { Button("Xong") { dismiss() } }
    }
  }
}
