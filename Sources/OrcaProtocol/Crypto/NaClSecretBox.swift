import CryptoKit
import Foundation

/// Pure-Swift NaCl primitives (HSalsa20, XSalsa20, Poly1305, secretbox, box.before)
/// bit-for-bit compatible with TweetNaCl / libsodium for Orca's E2EE v2 protocol.
public enum NaClSecretBox {
  public static let keyLength = 32
  public static let nonceLength = 24
  public static let macLength = 16

  private static let sigma: [UInt8] = Array("expand 32-byte k".utf8)

  public static func deriveBoxSharedKey(
    ourSecretKey: Data,
    peerPublicKey: Data
  ) throws -> Data {
    let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: ourSecretKey)
    let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublicKey)
    let rawShared = try privateKey.sharedSecretFromKeyAgreement(with: publicKey)
    let rawBytes = rawShared.withUnsafeBytes { Array($0) }
    let zeroNonce = [UInt8](repeating: 0, count: 16)
    return Data(hsalsa20(input: zeroNonce, key: rawBytes, constant: sigma))
  }

  public static func generateKeyPair() -> (publicKey: Data, secretKey: Data) {
    let privateKey = Curve25519.KeyAgreement.PrivateKey()
    return (privateKey.publicKey.rawRepresentation, privateKey.rawRepresentation)
  }

  /// Returns `tag (16 bytes) || ciphertext (message.count bytes)` matching `nacl.secretbox`.
  public static func seal(message: Data, nonce: Data, key: Data) -> Data {
    precondition(nonce.count == nonceLength, "NaCl secretbox nonce must be 24 bytes")
    precondition(key.count == keyLength, "NaCl secretbox key must be 32 bytes")

    let keyBytes = Array(key)
    let nonceBytes = Array(nonce)
    let subkey = hsalsa20(input: Array(nonceBytes[0..<16]), key: keyBytes, constant: sigma)
    let streamNonce = Array(nonceBytes[16..<24])

    let msgBytes = Array(message)
    var buffer = [UInt8](repeating: 0, count: 32 + msgBytes.count)
    if !msgBytes.isEmpty {
      buffer.replaceSubrange(32..<(32 + msgBytes.count), with: msgBytes)
    }

    salsa20XORInPlace(buffer: &buffer, nonce8: streamNonce, key32: subkey)

    let polyKey = Array(buffer[0..<32])
    let ciphertext = Array(buffer[32..<buffer.count])
    let tag = poly1305MAC(message: ciphertext, key32: polyKey)

    var out = Data(capacity: macLength + ciphertext.count)
    out.append(contentsOf: tag)
    out.append(contentsOf: ciphertext)
    return out
  }

  /// Verifies and opens `tag (16 bytes) || ciphertext` matching `nacl.secretbox.open`.
  public static func open(box: Data, nonce: Data, key: Data) -> Data? {
    guard nonce.count == nonceLength, key.count == keyLength, box.count >= macLength else {
      return nil
    }

    let keyBytes = Array(key)
    let nonceBytes = Array(nonce)
    let subkey = hsalsa20(input: Array(nonceBytes[0..<16]), key: keyBytes, constant: sigma)
    let streamNonce = Array(nonceBytes[16..<24])

    let boxBytes = Array(box)
    let providedTag = Array(boxBytes[0..<macLength])
    let ciphertext = Array(boxBytes[macLength..<boxBytes.count])

    var keyBlock = [UInt8](repeating: 0, count: 32)
    salsa20XORInPlace(buffer: &keyBlock, nonce8: streamNonce, key32: subkey)
    let expectedTag = poly1305MAC(message: ciphertext, key32: keyBlock)

    guard constantTimeEquals(providedTag, expectedTag) else {
      return nil
    }

    var buffer = [UInt8](repeating: 0, count: 32 + ciphertext.count)
    if !ciphertext.isEmpty {
      buffer.replaceSubrange(32..<(32 + ciphertext.count), with: ciphertext)
    }
    salsa20XORInPlace(buffer: &buffer, nonce8: streamNonce, key32: subkey)
    return Data(buffer[32..<buffer.count])
  }

  // MARK: - Salsa20 / HSalsa20 Core

  @inline(__always)
  private static func loadLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | (UInt32(bytes[offset + 1]) << 8)
      | (UInt32(bytes[offset + 2]) << 16)
      | (UInt32(bytes[offset + 3]) << 24)
  }

  @inline(__always)
  private static func storeLE32(_ value: UInt32, into out: inout [UInt8], at offset: Int) {
    out[offset] = UInt8(value & 0xff)
    out[offset + 1] = UInt8((value >> 8) & 0xff)
    out[offset + 2] = UInt8((value >> 16) & 0xff)
    out[offset + 3] = UInt8((value >> 24) & 0xff)
  }

  @inline(__always)
  private static func rotl32(_ x: UInt32, _ shift: UInt32) -> UInt32 {
    (x << shift) | (x >> (32 - shift))
  }

  private static func salsa20Core(
    input16: [UInt8],
    key32: [UInt8],
    constant16: [UInt8],
    hsalsa: Bool
  ) -> [UInt8] {
    var w = [UInt32](repeating: 0, count: 16)
    w[0] = loadLE32(constant16, 0)
    w[1] = loadLE32(key32, 0)
    w[2] = loadLE32(key32, 4)
    w[3] = loadLE32(key32, 8)
    w[4] = loadLE32(key32, 12)
    w[5] = loadLE32(constant16, 4)
    w[6] = loadLE32(input16, 0)
    w[7] = loadLE32(input16, 4)
    w[8] = loadLE32(input16, 8)
    w[9] = loadLE32(input16, 12)
    w[10] = loadLE32(constant16, 8)
    w[11] = loadLE32(key32, 16)
    w[12] = loadLE32(key32, 20)
    w[13] = loadLE32(key32, 24)
    w[14] = loadLE32(key32, 28)
    w[15] = loadLE32(constant16, 12)

    var x = w
    for _ in 0..<10 {
      // Column rounds
      x[4] ^= rotl32(x[0] &+ x[12], 7)
      x[8] ^= rotl32(x[4] &+ x[0], 9)
      x[12] ^= rotl32(x[8] &+ x[4], 13)
      x[0] ^= rotl32(x[12] &+ x[8], 18)

      x[9] ^= rotl32(x[5] &+ x[1], 7)
      x[13] ^= rotl32(x[9] &+ x[5], 9)
      x[1] ^= rotl32(x[13] &+ x[9], 13)
      x[5] ^= rotl32(x[1] &+ x[13], 18)

      x[14] ^= rotl32(x[10] &+ x[6], 7)
      x[2] ^= rotl32(x[14] &+ x[10], 9)
      x[6] ^= rotl32(x[2] &+ x[14], 13)
      x[10] ^= rotl32(x[6] &+ x[2], 18)

      x[3] ^= rotl32(x[15] &+ x[11], 7)
      x[7] ^= rotl32(x[3] &+ x[15], 9)
      x[11] ^= rotl32(x[7] &+ x[3], 13)
      x[15] ^= rotl32(x[11] &+ x[7], 18)

      // Row rounds
      x[1] ^= rotl32(x[0] &+ x[3], 7)
      x[2] ^= rotl32(x[1] &+ x[0], 9)
      x[3] ^= rotl32(x[2] &+ x[1], 13)
      x[0] ^= rotl32(x[3] &+ x[2], 18)

      x[6] ^= rotl32(x[5] &+ x[4], 7)
      x[7] ^= rotl32(x[6] &+ x[5], 9)
      x[4] ^= rotl32(x[7] &+ x[6], 13)
      x[5] ^= rotl32(x[4] &+ x[7], 18)

      x[11] ^= rotl32(x[10] &+ x[9], 7)
      x[8] ^= rotl32(x[11] &+ x[10], 9)
      x[9] ^= rotl32(x[8] &+ x[11], 13)
      x[10] ^= rotl32(x[9] &+ x[8], 18)

      x[12] ^= rotl32(x[15] &+ x[14], 7)
      x[13] ^= rotl32(x[12] &+ x[15], 9)
      x[14] ^= rotl32(x[13] &+ x[12], 13)
      x[15] ^= rotl32(x[14] &+ x[13], 18)
    }

    if hsalsa {
      var out = [UInt8](repeating: 0, count: 32)
      storeLE32(x[0], into: &out, at: 0)
      storeLE32(x[5], into: &out, at: 4)
      storeLE32(x[10], into: &out, at: 8)
      storeLE32(x[15], into: &out, at: 12)
      storeLE32(x[6], into: &out, at: 16)
      storeLE32(x[7], into: &out, at: 20)
      storeLE32(x[8], into: &out, at: 24)
      storeLE32(x[9], into: &out, at: 28)
      return out
    }

    var out = [UInt8](repeating: 0, count: 64)
    for i in 0..<16 {
      storeLE32(x[i] &+ w[i], into: &out, at: i * 4)
    }
    return out
  }

  private static func hsalsa20(input: [UInt8], key: [UInt8], constant: [UInt8]) -> [UInt8] {
    salsa20Core(input16: input, key32: key, constant16: constant, hsalsa: true)
  }

  private static func salsa20XORInPlace(buffer: inout [UInt8], nonce8: [UInt8], key32: [UInt8]) {
    var input = [UInt8](repeating: 0, count: 16)
    for i in 0..<8 {
      input[i] = nonce8[i]
    }
    var offset = 0
    while offset < buffer.count {
      let block = salsa20Core(input16: input, key32: key32, constant16: sigma, hsalsa: false)
      let take = min(64, buffer.count - offset)
      for i in 0..<take {
        buffer[offset + i] ^= block[i]
      }
      offset += take

      // Increment 64-bit little-endian block counter in bytes 8..<16.
      var carry: UInt16 = 1
      for i in 8..<16 {
        carry += UInt16(input[i])
        input[i] = UInt8(carry & 0xff)
        carry >>= 8
        if carry == 0 { break }
      }
    }
  }

  // MARK: - Poly1305 (5 x 26-bit limb Donna implementation)

  private static func poly1305MAC(message: [UInt8], key32: [UInt8]) -> [UInt8] {
    let t0 = loadLE32(key32, 0)
    let t1 = loadLE32(key32, 4)
    let t2 = loadLE32(key32, 8)
    let t3 = loadLE32(key32, 12)

    // Clamp r per RFC 7539 / NaCl.
    let r0 = UInt64(t0 & 0x03ff_ffff)
    let r1 = UInt64(((t0 >> 26) | (t1 << 6)) & 0x03ff_ff03)
    let r2 = UInt64(((t1 >> 20) | (t2 << 12)) & 0x03ff_c0ff)
    let r3 = UInt64(((t2 >> 14) | (t3 << 18)) & 0x03f0_3fff)
    let r4 = UInt64((t3 >> 8) & 0x000f_ffff)

    let s1 = r1 * 5
    let s2 = r2 * 5
    let s3 = r3 * 5
    let s4 = r4 * 5

    var h0: UInt64 = 0
    var h1: UInt64 = 0
    var h2: UInt64 = 0
    var h3: UInt64 = 0
    var h4: UInt64 = 0

    var offset = 0
    while offset < message.count {
      let remaining = message.count - offset
      var block = [UInt8](repeating: 0, count: 16)
      let take = min(16, remaining)
      for i in 0..<take {
        block[i] = message[offset + i]
      }
      let hibit: UInt64
      if remaining < 16 {
        block[remaining] = 1
        hibit = 0
      } else {
        hibit = 1 << 24
      }

      let m0 = UInt64(loadLE32(block, 0))
      let m1 = UInt64(loadLE32(block, 4))
      let m2 = UInt64(loadLE32(block, 8))
      let m3 = UInt64(loadLE32(block, 12))

      h0 += m0 & 0x03ff_ffff
      h1 += ((m0 >> 26) | (m1 << 6)) & 0x03ff_ffff
      h2 += ((m1 >> 20) | (m2 << 12)) & 0x03ff_ffff
      h3 += ((m2 >> 14) | (m3 << 18)) & 0x03ff_ffff
      h4 += (m3 >> 8) | hibit

      let d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1
      var d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2
      var d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3
      var d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4
      var d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0

      var c = d0 >> 26
      h0 = d0 & 0x03ff_ffff
      d1 += c
      c = d1 >> 26
      h1 = d1 & 0x03ff_ffff
      d2 += c
      c = d2 >> 26
      h2 = d2 & 0x03ff_ffff
      d3 += c
      c = d3 >> 26
      h3 = d3 & 0x03ff_ffff
      d4 += c
      c = d4 >> 26
      h4 = d4 & 0x03ff_ffff
      h0 += c * 5
      c = h0 >> 26
      h0 &= 0x03ff_ffff
      h1 += c

      offset += take
    }

    // Final reduction mod 2^130 - 5.
    var c = h1 >> 26
    h1 &= 0x03ff_ffff
    h2 += c
    c = h2 >> 26
    h2 &= 0x03ff_ffff
    h3 += c
    c = h3 >> 26
    h3 &= 0x03ff_ffff
    h4 += c
    c = h4 >> 26
    h4 &= 0x03ff_ffff
    h0 += c * 5
    c = h0 >> 26
    h0 &= 0x03ff_ffff
    h1 += c

    var g0 = h0 &+ 5
    c = g0 >> 26
    g0 &= 0x03ff_ffff
    var g1 = h1 &+ c
    c = g1 >> 26
    g1 &= 0x03ff_ffff
    var g2 = h2 &+ c
    c = g2 >> 26
    g2 &= 0x03ff_ffff
    var g3 = h3 &+ c
    c = g3 >> 26
    g3 &= 0x03ff_ffff
    let g4 = h4 &+ c &- (1 << 26)

    let mask = (g4 >> 63) &- 1
    g0 &= mask
    g1 &= mask
    g2 &= mask
    g3 &= mask
    let nmask = ~mask
    h0 = (h0 & nmask) | g0
    h1 = (h1 & nmask) | g1
    h2 = (h2 & nmask) | g2
    h3 = (h3 & nmask) | g3
    h4 = (h4 & nmask) | (g4 & mask)

    // Reassemble 128 bits and add s = key[16..<32].
    var f0 = ((h0) | (h1 << 26)) & 0xffff_ffff
    var f1 = ((h1 >> 6) | (h2 << 20)) & 0xffff_ffff
    var f2 = ((h2 >> 12) | (h3 << 14)) & 0xffff_ffff
    var f3 = ((h3 >> 18) | (h4 << 8)) & 0xffff_ffff

    f0 += UInt64(loadLE32(key32, 16))
    f1 += UInt64(loadLE32(key32, 20)) + (f0 >> 32)
    f2 += UInt64(loadLE32(key32, 24)) + (f1 >> 32)
    f3 += UInt64(loadLE32(key32, 28)) + (f2 >> 32)

    var tag = [UInt8](repeating: 0, count: 16)
    storeLE32(UInt32(f0 & 0xffff_ffff), into: &tag, at: 0)
    storeLE32(UInt32(f1 & 0xffff_ffff), into: &tag, at: 4)
    storeLE32(UInt32(f2 & 0xffff_ffff), into: &tag, at: 8)
    storeLE32(UInt32(f3 & 0xffff_ffff), into: &tag, at: 12)
    return tag
  }

  public static func constantTimeEquals(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<a.count {
      diff |= a[i] ^ b[i]
    }
    return diff == 0
  }
}
