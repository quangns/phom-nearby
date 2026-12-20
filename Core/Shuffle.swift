import Clibsodium
import Dispatch
import Foundation

struct Cipher {
  let a: Bytes
  let b: Bytes
  var wire: Bytes { a + b }
  static let deck: [Cipher] = (1...52).map { i in
    var x = R.zero
    x[0] = UInt8(i)
    return Cipher(a: R.zero, b: R.base(x))
  }
  func remask(_ s: Bytes, key: Bytes) -> Cipher {
    Cipher(a: R.add(a, R.base(s)), b: R.add(b, R.times(s, key)))
  }
}

// A proof commits to independent shadow decks. Challenge bits choose which
// endpoint is opened to each shadow. Never reuse a shadow or its randomness.
enum Shuffle {
  static let rounds = 128
  static let size = 52 * 64 + rounds / 8 + rounds * 52 * 33
  struct Mask {
    let source: Int
    let scalar: Bytes
  }
  static func randomMask() -> [Mask] {
    var p = Array(0..<52)
    for i in (1..<52).reversed() {
      p.swapAt(i, Int(randombytes_uniform(UInt32(i + 1))))
    }
    return p.map { Mask(source: $0, scalar: R.scalar()) }
  }
  static func apply(_ mask: [Mask], to deck: [Cipher], key: Bytes) -> [Cipher] {
    mask.map { deck[$0.source].remask($0.scalar, key: key) }
  }
  static func digest(_ deck: [Cipher]) -> Bytes { R.hash(deck.flatMap { $0.wire }) }
  static func bit(_ bits: Bytes, _ i: Int) -> Bool { bits[i / 8] & (1 << (i % 8)) != 0 }
  static func challenge(
    _ from: [Cipher], _ to: [Cipher], _ key: Bytes,
    _ context: Bytes, _ shadows: [Bytes]
  ) -> Bytes {
    let prefix = Bytes("PHOM-MIX-v1".utf8) + context + key
    let endpoints = digest(from) + digest(to)
    return Bytes(R.hash(prefix + endpoints + shadows.flatMap { $0 }).prefix(rounds / 8))
  }
  static func commitments(
    _ masks: [[Mask]], _ from: [Cipher], _ to: [Cipher],
    _ key: Bytes, _ bits: Bytes
  ) -> [Bytes] {
    let lock = NSLock()
    var hashes = Array(repeating: Bytes(), count: rounds)
    DispatchQueue.concurrentPerform(iterations: rounds) { j in
      let deck = bit(bits, j) ? to : from
      let hash = digest(apply(masks[j], to: deck, key: key))
      lock.lock()
      hashes[j] = hash
      lock.unlock()
    }
    return hashes
  }
  static func make(_ deck: [Cipher], _ key: Bytes, _ context: Bytes) -> Bytes {
    let real = randomMask()
    let output = apply(real, to: deck, key: key)
    var inverse = Array(repeating: 0, count: 52)
    for (i, m) in real.enumerated() { inverse[m.source] = i }
    let masks = (0..<rounds).map { _ in randomMask() }
    let hashes = commitments(masks, deck, output, key, R.zero)
    let bits = challenge(deck, output, key, context, hashes)
    var result = output.flatMap { $0.wire } + bits
    result.reserveCapacity(size)
    for j in 0..<rounds {
      for m in masks[j] {
        if bit(bits, j) {
          let k = inverse[m.source]
          result.append(UInt8(k))
          result += R.minus(m.scalar, real[k].scalar)
        } else {
          result.append(UInt8(m.source))
          result += m.scalar
        }
      }
    }
    return result
  }
  static func verify(_ proof: Bytes, _ deck: [Cipher], _ key: Bytes, _ context: Bytes) throws
    -> [Cipher]
  {
    try check(proof.count == size)
    var input = Reader(proof)
    let output = try (0..<52).map { _ in try Cipher(a: input.point(), b: input.point()) }
    try check(Set(output.map { $0.a }).count == 52)
    let bits = try input.take(rounds / 8)
    let masks = try (0..<rounds).map { _ -> [Mask] in
      let row = try (0..<52).map { _ in try Mask(source: input.byte(), scalar: input.scalar()) }
      try check(row.map { $0.source }.sorted() == Array(0..<52))
      return row
    }
    try input.end()
    let hashes = commitments(masks, deck, output, key, bits)
    try check(bits == challenge(deck, output, key, context, hashes))
    return output
  }
}
