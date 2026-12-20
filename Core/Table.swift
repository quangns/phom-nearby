import Foundation

enum Phase: Equatable {
  case confirm
  case mix(Int)
  case deal, choose, draw, play, finish, done
}
enum Action {
  case approve, automatic, draw
  case eat([Int])
  case discard(Int, win: Bool)
}

// Each instance owns exactly one identity. No trusted host or shared shuffle seed.
final class Table {
  let players: [Player]
  let me: Int
  let key: Bytes
  private let identity: Identity
  private(set) var chain: Bytes
  private(set) var phase = Phase.confirm
  private(set) var step = 0
  private(set) var turn = 0
  private(set) var next: Int
  private(set) var discards: [Card] = []
  private(set) var hands: [[Int]]
  private(set) var fixed: [[[Card]]]
  private(set) var rows: [ResultRow] = []
  private(set) var deck = Cipher.deck
  private var face: [Int: Card] = [:]
  private var cache: [Bytes] = []
  private var shares: [[Int: Bytes]]
  private var pending: [Int: Bytes] = [:]
  private var future: [Int: [Int: Bytes]] = [:]
  private var dealt: Int { players.count * 9 + 1 }
  private var plays = 0
  private var all: [Int] { Array(players.indices) }
  private var context: Bytes = []
  var hand: [Card] { hands[me].compactMap { face[$0] } }
  var remaining: Int { 52 - next }
  var round: Int { min(4, plays / players.count + 1) }
  var myTurn: Bool { turn == me && (phase == .choose || phase == .play) }
  var expected: [Int] {
    switch phase {
    case .confirm, .deal, .finish: return all
    case .mix(let i): return [i]
    case .choose, .play: return [turn]
    case .draw: return all.filter { $0 != turn }
    case .done: return []
    }
  }
  var waiting: [Int] { expected.filter { pending[$0] == nil } }
  var needsAuto: Bool {
    switch phase {
    case .mix, .deal, .finish, .draw: return waiting.contains(me)
    default: return false
    }
  }
  var code: String { chain.prefix(5).map { String(format: "%02X", $0) }.joined() }
  init(_ identity: Identity, roster: [Bytes]) throws {
    let n = roster.count
    try check((2...4).contains(n))
    let list = try roster.map(Player.init)
    try check(Set(list.map(\.key)).count == n && Set(list.map(\.y)).count == n)
    guard let pos = roster.firstIndex(of: identity.entry) else { throw Fault.invalid }
    let joint = list.map(\.y).reduce(R.zero, R.add)
    try check(R.valid(joint))
    self.identity = identity
    players = list
    key = joint
    me = pos
    chain = R.hash(Bytes("PHOM-TABLE-v1".utf8) + roster.flatMap { $0 })
    hands = Array(repeating: [], count: n)
    fixed = Array(repeating: [], count: n)
    shares = Array(repeating: [:], count: 52)
    next = n * 9 + 1
  }
  func canEat(_ ids: [Int]) -> Bool {
    guard phase == .choose, turn == me, let last = discards.last, ids.count == 2,
      ids.allSatisfy(hands[me].contains), Set(ids).count == 2
    else { return false }
    return Card.meld(ids.compactMap { face[$0] } + [last])
  }
  func canWin(_ id: Int) -> Bool {
    guard myTurn, phase == .play, hands[me].contains(id), hand.count == hands[me].count else {
      return false
    }
    return ResultRow.best(hand.filter { $0.id != id }, fixed: fixed[me]).points == 0
  }
  private func initial(_ seat: Int) -> [Int] {
    (0..<dealt).filter { $0 % players.count == seat }
  }
  private func included(_ seat: Int) -> [Int] {
    switch phase {
    case .deal: return (0..<dealt).filter { $0 % players.count != seat }
    case .draw: return [next]
    case .finish: return hands[seat]
    default: return []
    }
  }
  private func proofs(_ ids: [Int]) -> Bytes { ids.flatMap { cache[$0] } }
  func message(_ action: Action) throws -> Bytes {
    try check(waiting.contains(me))
    var body: Bytes = []
    switch (phase, action) {
    case (.confirm, .approve): break
    case (.mix, .automatic): body = Shuffle.make(deck, key, chain)
    case (.deal, .automatic), (.draw, .automatic), (.finish, .automatic):
      body = proofs(included(me))
    case (.choose, .draw): body = [0]
    case (.choose, .eat(let ids)):
      try check(canEat(ids))
      body = [1] + ids.map { UInt8($0) } + proofs(ids)
    case (.play, .discard(let id, let win)):
      try check(hands[me].contains(id) && (!win || canWin(id)))
      body = [UInt8(id), win ? 1 : 0] + proofs(win ? hands[me] : [id])
    default: throw Fault.state
    }
    return identity.sign([UInt8(step), UInt8(me)] + chain + body)
  }

  // Per-sender signatures cover the entire previous batch. Allow one future
  // bounded set of future steps, e.g. when peers on mesh links overtake one another.
  func receive(_ packet: Bytes) throws {
    try check(packet.count >= 130 && packet.count <= 130 + Shuffle.size)
    let seq = Int(packet[64])
    let seat = Int(packet[65])
    try check(players.indices.contains(seat) && (step...step + 8).contains(seq))
    try players[seat].validate(Bytes(packet.prefix(64)), Bytes(packet.dropFirst(64)))
    if seq > step {
      try check(future[seq]?[seat] == nil)
      future[seq, default: [:]][seat] = packet
      return
    }
    try check(waiting.contains(seat) && Bytes(packet[66..<130]) == chain)
    pending[seat] = packet
    if !waiting.isEmpty { return }
    let batch = expected.map { pending[$0]! }
    try advance()
    chain = R.hash(chain + batch.flatMap { R.hash($0) })
    pending.removeAll()
    step += 1
    let queued = Array(future.removeValue(forKey: step)?.values ?? Dictionary<Int, Bytes>().values)
    for p in queued { try receive(p) }
  }
  private func payload(_ seat: Int) -> Bytes { Bytes(pending[seat]!.dropFirst(130)) }
  private func prepare() {
    context = R.hash(chain + Shuffle.digest(deck))
    cache = deck.indices.map {
      EqualityProof.prove(identity.secret, players[me].y, deck[$0].a, context + [UInt8($0)])
    }
  }
  private func accept(_ reader: inout Reader, _ seat: Int, _ ids: [Int]) throws {
    for id in ids {
      try check(shares[id][seat] == nil)
      let part = try EqualityProof.verify(
        &reader, players[seat].y, deck[id].a, context + [UInt8(id)])
      shares[id][seat] = part
    }
  }
  private func open(_ id: Int, privateCard: Bool) throws -> Card {
    var point = deck[id].b
    for seat in all {
      if privateCard && seat == me {
        point = R.sub(point, Bytes(cache[id].prefix(32)))
      } else if let part = shares[id][seat] {
        point = R.sub(point, part)
      } else {
        throw Fault.state
      }
    }
    guard let value = Cipher.deck.firstIndex(where: { $0.b == point }) else { throw Fault.invalid }
    let card = Card(id: id, face: value)
    face[id] = card
    return card
  }
  private func advance() throws {
    switch phase {
    case .confirm:
      for i in all { try check(payload(i).isEmpty) }
      phase = .mix(0)
    case .mix(let i):
      deck = try Shuffle.verify(payload(i), deck, key, chain)
      if i + 1 < players.count {
        phase = .mix(i + 1)
      } else {
        prepare()
        phase = .deal
      }
    case .deal, .draw, .finish:
      for i in expected {
        var reader = Reader(payload(i))
        try accept(&reader, i, included(i))
        try reader.end()
      }
      if phase == .deal {
        hands = all.map(initial)
        for id in hands[me] { _ = try open(id, privateCard: true) }
        phase = .play
      } else if phase == .draw {
        if turn == me { _ = try open(next, privateCard: true) }
        hands[turn].append(next)
        next += 1
        phase = .play
      } else {
        for i in all {
          for id in hands[i] { _ = try open(id, privateCard: false) }
        }
        score()
      }
    case .choose:
      var reader = Reader(payload(turn))
      let choice = try reader.byte()
      if choice == 0 {
        try check(next < 52)
        phase = .draw
      } else {
        let ids = [try reader.byte(), try reader.byte()]
        try check(choice == 1 && Set(ids).count == 2 && ids.allSatisfy(hands[turn].contains))
        try accept(&reader, turn, ids)
        guard let last = discards.last else { throw Fault.state }
        let group = try ids.map { try open($0, privateCard: false) } + [last]
        try check(Card.meld(group))
        fixed[turn].append(group.sorted { $0.face < $1.face })
        hands[turn].removeAll { ids.contains($0) }
        discards.removeLast()
        phase = .play
      }
      try reader.end()
    case .play:
      var reader = Reader(payload(turn))
      let id = try reader.byte()
      let win = try reader.byte()
      try check(win <= 1 && hands[turn].contains(id))
      let ids = win == 1 ? hands[turn] : [id]
      try accept(&reader, turn, ids)
      try reader.end()
      for i in ids { _ = try open(i, privateCard: false) }
      discards.append(face[id]!)
      hands[turn].removeAll { $0 == id }
      plays += 1
      if win == 1 {
        let row = result(turn)
        try check(row.points == 0)
        rows = [row]
        phase = .done
      } else if plays == 4 * players.count {
        phase = .finish
      } else {
        turn = (turn + 1) % players.count
        phase = .choose
      }
    case .done: throw Fault.state
    }
  }
  private func result(_ i: Int) -> ResultRow {
    ResultRow.best(hands[i].map { face[$0]! }, fixed: fixed[i], seat: i)
  }
  private func score() {
    rows = all.map(result).sorted { ($0.order, $0.seat) < ($1.order, $1.seat) }
    phase = .done
  }
  func botAction() -> Action? {
    if phase == .confirm && waiting.contains(me) { return .approve }
    if needsAuto { return .automatic }
    guard myTurn else { return nil }
    if phase == .choose {
      for a in hand {
        for b in hand where canEat([a.id, b.id]) { return .eat([a.id, b.id]) }
      }
      return .draw
    }
    let options = hand.map { c in
      (c, ResultRow.best(hand.filter { $0.id != c.id }, fixed: fixed[me]).points)
    }
    guard let best = options.min(by: { ($0.1, -$0.0.rank) < ($1.1, -$1.0.rank) }) else {
      return nil
    }
    return .discard(best.0.id, win: best.1 == 0)
  }
}
