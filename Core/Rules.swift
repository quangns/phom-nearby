import Foundation

struct Card: Identifiable, Equatable {
  let id: Int  // encrypted slot
  let face: Int  // 0...51
  var rank: Int { face % 13 + 1 }
  var suit: Int { face / 13 }
  var red: Bool { suit >= 2 }
  var symbol: String { ["♠", "♣", "♦", "♥"][suit] }
  var label: String {
    ["A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K"][rank - 1]
  }
  var title: String { label + symbol }
  static func meld(_ cards: [Card]) -> Bool {
    guard cards.count >= 3, Set(cards.map(\.face)).count == cards.count else { return false }
    let ranks = Set(cards.map(\.rank))
    return ranks.count == 1
      || (Set(cards.map(\.suit)).count == 1 && ranks.max()! - ranks.min()! + 1 == cards.count)
  }
}

struct ResultRow {
  let seat: Int
  var groups: [[Card]]
  var rest: [Card]
  var points: Int { rest.reduce(0) { $0 + $1.rank } }
  var order: Int { groups.isEmpty ? 200 : points }
  var label: String { points == 0 ? "Ù" : (groups.isEmpty ? "Móm" : "\(points) điểm") }
  // Enumerate disjoint melds; a lower deadwood sum wins.
  static func best(_ cards: [Card], fixed: [[Card]] = [], seat: Int = 0) -> ResultRow {
    var best = ResultRow(seat: seat, groups: fixed, rest: cards)
    let end = 1 << cards.count
    var melds: [(Int, [Card])] = []
    func subset(_ mask: Int) -> [Card] {
      cards.indices.compactMap { (mask & (1 << $0)) == 0 ? nil : cards[$0] }
    }
    for m in 1..<end where m.nonzeroBitCount >= 3 {
      let group = subset(m)
      if Card.meld(group) { melds.append((m, group.sorted { $0.face < $1.face })) }
    }
    func search(_ left: Int, _ start: Int, _ groups: [[Card]]) {
      for i in start..<melds.count {
        let (mask, group) = melds[i]
        if left & mask != mask { continue }
        let row = ResultRow(seat: seat, groups: groups + [group], rest: subset(left ^ mask))
        if row.points < best.points { best = row }
        search(left ^ mask, i + 1, row.groups)
      }
    }
    search(end - 1, 0, fixed)
    return best
  }
}
