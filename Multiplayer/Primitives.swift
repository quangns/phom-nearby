import Clibsodium
import Foundation

typealias Bytes = [UInt8]

enum Fault: Error, LocalizedError {
  case invalid, state, peer
  var errorDescription: String? {
    switch self {
    case .invalid: return "Dữ liệu hoặc bằng chứng không hợp lệ. Đã dừng ván."
    case .state: return "Hai máy lệch trạng thái. Hãy tạo ván mới."
    case .peer: return "Mất kết nối hoặc thay đổi người chơi. Ván đã dừng."
    }
  }
}
func check(_ ok: Bool) throws { if !ok { throw Fault.invalid } }

struct Reader {
  let bytes: Bytes
  var offset = 0
  init(_ bytes: Bytes) { self.bytes = bytes }
  mutating func take(_ n: Int) throws -> Bytes {
    try check(n >= 0 && n <= bytes.count - offset)
    defer { offset += n }
    return Array(bytes[offset..<(offset + n)])
  }
  mutating func byte() throws -> Int { Int(try take(1)[0]) }
  func end() throws { try check(offset == bytes.count) }
}

enum Math255 {
  static let ready: Void = { precondition(sodium_init() >= 0) }()
  static let zero = Bytes(repeating: 0, count: 32)
  static let one = [UInt8(1)] + Bytes(repeating: 0, count: 31)
  static func hash(_ b: Bytes) -> Bytes {
    var out = Bytes(repeating: 0, count: 64)
    crypto_hash_sha512(&out, b, UInt64(b.count))
    return out
  }
  static func reduce(_ b: Bytes) -> Bytes {
    var x = zero
    crypto_core_ristretto255_scalar_reduce(&x, b)
    return x
  }
  static func scalar() -> Bytes {
    _ = ready
    var x = zero
    repeat { crypto_core_ristretto255_scalar_random(&x) } while x == zero
    return x
  }
  static func valid(_ p: Bytes) -> Bool {
    p.count == 32 && p != zero && crypto_core_ristretto255_is_valid_point(p) == 1
  }
  static func base(_ s: Bytes) -> Bytes {
    var p = zero
    if s != zero { precondition(crypto_scalarmult_ristretto255_base(&p, s) == 0) }
    return p
  }
  static func times(_ s: Bytes, _ point: Bytes) -> Bytes {
    var p = zero
    if s != zero && point != zero {
      precondition(crypto_scalarmult_ristretto255(&p, s, point) == 0)
    }
    return p
  }
  static func add(_ a: Bytes, _ b: Bytes) -> Bytes {
    var p = zero
    precondition(crypto_core_ristretto255_add(&p, a, b) == 0)
    return p
  }
  static func sub(_ a: Bytes, _ b: Bytes) -> Bytes {
    var p = zero
    precondition(crypto_core_ristretto255_sub(&p, a, b) == 0)
    return p
  }
  static func minus(_ a: Bytes, _ b: Bytes) -> Bytes {
    var s = zero
    crypto_core_ristretto255_scalar_sub(&s, a, b)
    return s
  }
  static func mul(_ a: Bytes, _ b: Bytes) -> Bytes {
    var s = zero
    crypto_core_ristretto255_scalar_mul(&s, a, b)
    return s
  }
}
typealias R = Math255
extension Reader {
  mutating func point() throws -> Bytes {
    let p = try take(32)
    try check(R.valid(p))
    return p
  }
  mutating func scalar() throws -> Bytes {
    let s = try take(32)
    try check(s == R.reduce(s + R.zero))
    return s
  }
}

// Fiat-Shamir Chaum-Pedersen. Prove log_G(Y) == log_H(D) without publishing x.
enum EqualityProof {
  static func challenge(
    _ context: Bytes, _ y: Bytes, _ h: Bytes, _ d: Bytes,
    _ u: Bytes, _ v: Bytes
  ) -> Bytes {
    let transcript = Bytes("PHOM-DLEQ-v1".utf8) + R.hash(context) + y + h + d
    return R.reduce(R.hash(transcript + u + v))
  }
  static func prove(_ x: Bytes, _ y: Bytes, _ h: Bytes, _ context: Bytes) -> Bytes {
    let d = R.times(x, h)
    let nonce = R.scalar()
    let c = challenge(context, y, h, d, R.base(nonce), R.times(nonce, h))
    return d + c + R.minus(nonce, R.mul(c, x))
  }
  static func verify(_ input: inout Reader, _ y: Bytes, _ h: Bytes, _ context: Bytes) throws
    -> Bytes
  {
    let d = try input.point()
    let c = try input.scalar()
    let z = try input.scalar()
    let u = R.add(R.base(z), R.times(c, y))
    let v = R.add(R.times(z, h), R.times(c, d))
    try check(c == challenge(context, y, h, d, u, v))
    return d
  }
}

struct Identity {
  let secret: Bytes
  let signing: Bytes
  let entry: Bytes
  init(name: String) {
    _ = R.ready
    var publicKey = R.zero
    var sk = R.zero + R.zero
    precondition(crypto_sign_keypair(&publicKey, &sk) == 0)
    let x = R.scalar()
    let y = R.base(x)
    let label = Bytes(String(name.prefix(12)).utf8.prefix(60))
    let header = publicKey + y + [UInt8(label.count)] + label
    let proof = EqualityProof.prove(x, y, R.base(R.one), header)
    entry = header + proof
    secret = x
    signing = sk
  }
  func sign(_ b: Bytes) -> Bytes {
    var sig = R.zero + R.zero
    precondition(crypto_sign_detached(&sig, nil, b, UInt64(b.count), signing) == 0)
    return sig + b
  }
}

struct Player {
  let key: Bytes
  let y: Bytes
  let name: String
  let entry: Bytes
  init(_ bytes: Bytes) throws {
    var reader = Reader(bytes)
    key = try reader.take(32)
    y = try reader.point()
    let count = try reader.byte()
    try check((1...60).contains(count))
    let label = try reader.take(count)
    guard let text = String(bytes: label, encoding: .utf8),
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      text.count <= 12, text.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw Fault.invalid }
    name = text
    let header = Bytes(bytes.prefix(reader.offset))
    let d = try EqualityProof.verify(&reader, y, R.base(R.one), header)
    try check(d == y)
    try reader.end()
    entry = bytes
  }
  func validate(_ sig: Bytes, _ b: Bytes) throws {
    try check(sig.count == 64 && crypto_sign_verify_detached(sig, b, UInt64(b.count), key) == 0)
  }
}
