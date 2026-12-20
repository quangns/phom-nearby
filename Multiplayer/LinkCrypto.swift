import Foundation
import Clibsodium

enum LinkEvent {
  case found(String, String)
  case lost(String)
  case connected(String)
  case bytes(String, Data)
  case closed(String)
  case error(String)
}

// Ephemeral Ed25519 keys are also bound to the code checked in person.
// Each hop uses the peer's converted X25519 key and a fresh 192-bit nonce.
struct Box {
  let pk: Bytes
  let sk: Bytes
  init(local: Identity, remote: Bytes) throws {
    var pub = R.zero
    var sec = R.zero
    try check(remote.count == 32 && crypto_sign_ed25519_pk_to_curve25519(&pub, remote) == 0)
    try check(crypto_sign_ed25519_sk_to_curve25519(&sec, local.signing) == 0)
    pk = pub
    sk = sec
  }
  func encrypt(_ b: Bytes) throws -> Bytes {
    var nonce = Bytes(repeating: 0, count: 24)
    var cipher = Bytes(repeating: 0, count: b.count + 16)
    randombytes_buf(&nonce, 24)
    try check(crypto_box_easy(&cipher, b, UInt64(b.count), nonce, pk, sk) == 0)
    return nonce + cipher
  }
  func decrypt(_ b: Bytes) throws -> Bytes {
    try check(b.count > 40)
    let cipher = Bytes(b.dropFirst(24))
    var plain = Bytes(repeating: 0, count: b.count - 40)
    try check(
      crypto_box_open_easy(&plain, cipher, UInt64(cipher.count), Bytes(b.prefix(24)), pk, sk) == 0)
    return plain
  }
}

