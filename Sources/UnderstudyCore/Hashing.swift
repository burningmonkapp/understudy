// Checksums. xxHash (XXH64, XXH3-64, XXH128) comes from the official C library (BSD-2).
// MD5, SHA-1 and SHA-512 use CommonCrypto on Apple platforms and a plain Swift
// implementation elsewhere (so the engine and its tests also run on Linux).
// Digest strings match the ASC MHL reference tool: lowercase hex, xxHash in canonical
// (big-endian) form, C4 as the 90-character base58 C4 ID.
import CXXHash
import Foundation

#if canImport(CommonCrypto)
import CommonCrypto
#endif

public enum HashKind: String, CaseIterable, Codable, Sendable {
    case xxh64, xxh3, xxh128, md5, sha1, c4

    /// The label shown in the app and in reports.
    public var label: String {
        switch self {
        case .xxh64: return "xxHash64"
        case .xxh3: return "XXH3-64"
        case .xxh128: return "XXH128"
        case .md5: return "MD5"
        case .sha1: return "SHA-1"
        case .c4: return "C4"
        }
    }
}

public protocol Digester: AnyObject {
    func update(_ p: UnsafeRawBufferPointer)
    /// Finishes and returns the digest string. Call once.
    func finish() -> String
}

public extension Digester {
    func update(_ data: Data) { data.withUnsafeBytes { update($0) } }
    func update(_ bytes: [UInt8]) { bytes.withUnsafeBytes { update($0) } }
}

public enum Hashing {
    public static func digester(_ kind: HashKind) -> Digester {
        switch kind {
        case .xxh64: return XXH64Digester()
        case .xxh3: return XXH3Digester()
        case .xxh128: return XXH128Digester()
        case .md5: return MD5Digester()
        case .sha1: return SHA1Digester()
        case .c4: return C4Digester()
        }
    }

    public static func hash(_ data: Data, _ kind: HashKind) -> String {
        let d = digester(kind)
        d.update(data)
        return d.finish()
    }

    /// The bytes a digest string stands for (hex, or decoded C4).
    public static func bytes(of digest: String, _ kind: HashKind) -> [UInt8] {
        if kind == .c4 { return C4.decode(digest) }
        var out = [UInt8]()
        out.reserveCapacity(digest.count / 2)
        var it = digest.utf8.makeIterator()
        func nib(_ c: UInt8) -> UInt8 {
            switch c {
            case 48...57: return c - 48
            case 97...102: return c - 87
            case 65...70: return c - 55
            default: return 0
            }
        }
        while let a = it.next(), let b = it.next() { out.append(nib(a) << 4 | nib(b)) }
        return out
    }

    public static func hex(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var s = [UInt8]()
        s.reserveCapacity(bytes.count * 2)
        for b in bytes {
            s.append(digits[Int(b >> 4)])
            s.append(digits[Int(b & 15)])
        }
        return String(decoding: s, as: UTF8.self)
    }
}

/// Several digests fed from one stream of bytes.
public final class MultiDigester {
    public let kinds: [HashKind]
    private let ds: [Digester]
    public init(_ kinds: [HashKind]) {
        self.kinds = kinds
        ds = kinds.map { Hashing.digester($0) }
    }
    public func update(_ p: UnsafeRawBufferPointer) { for d in ds { d.update(p) } }
    public func finish() -> [HashKind: String] {
        var out = [HashKind: String]()
        for (k, d) in zip(kinds, ds) { out[k] = d.finish() }
        return out
    }
}

// MARK: xxHash

final class XXH64Digester: Digester {
    private let st: OpaquePointer
    init() { st = XXH64_createState(); XXH64_reset(st, 0) }
    deinit { XXH64_freeState(st) }
    func update(_ p: UnsafeRawBufferPointer) { if p.count > 0 { XXH64_update(st, p.baseAddress, p.count) } }
    func finish() -> String { String(format: "%016llx", XXH64_digest(st)) }
}

final class XXH3Digester: Digester {
    private let st: OpaquePointer
    init() { st = XXH3_createState(); XXH3_64bits_reset(st) }
    deinit { XXH3_freeState(st) }
    func update(_ p: UnsafeRawBufferPointer) { if p.count > 0 { XXH3_64bits_update(st, p.baseAddress, p.count) } }
    func finish() -> String { String(format: "%016llx", XXH3_64bits_digest(st)) }
}

final class XXH128Digester: Digester {
    private let st: OpaquePointer
    init() { st = XXH3_createState(); XXH3_128bits_reset(st) }
    deinit { XXH3_freeState(st) }
    func update(_ p: UnsafeRawBufferPointer) { if p.count > 0 { XXH3_128bits_update(st, p.baseAddress, p.count) } }
    func finish() -> String {
        let h = XXH3_128bits_digest(st)
        return String(format: "%016llx%016llx", h.high64, h.low64)
    }
}

// MARK: MD5 / SHA-1 / SHA-512

#if canImport(CommonCrypto)

final class MD5Digester: Digester {
    private var ctx = CC_MD5_CTX()
    init() { CC_MD5_Init(&ctx) }
    func update(_ p: UnsafeRawBufferPointer) {
        guard var base = p.baseAddress else { return }
        var left = p.count
        while left > 0 {
            let n = min(left, Int(UInt32.max))
            CC_MD5_Update(&ctx, base, CC_LONG(n))
            base += n; left -= n
        }
    }
    func finish() -> String {
        var out = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        CC_MD5_Final(&out, &ctx)
        return Hashing.hex(out)
    }
}

final class SHA1Digester: Digester {
    private var ctx = CC_SHA1_CTX()
    init() { CC_SHA1_Init(&ctx) }
    func update(_ p: UnsafeRawBufferPointer) {
        guard var base = p.baseAddress else { return }
        var left = p.count
        while left > 0 {
            let n = min(left, Int(UInt32.max))
            CC_SHA1_Update(&ctx, base, CC_LONG(n))
            base += n; left -= n
        }
    }
    func finish() -> String {
        var out = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        CC_SHA1_Final(&out, &ctx)
        return Hashing.hex(out)
    }
}

final class SHA512Raw {
    private var ctx = CC_SHA512_CTX()
    init() { CC_SHA512_Init(&ctx) }
    func update(_ p: UnsafeRawBufferPointer) {
        guard var base = p.baseAddress else { return }
        var left = p.count
        while left > 0 {
            let n = min(left, Int(UInt32.max))
            CC_SHA512_Update(&ctx, base, CC_LONG(n))
            base += n; left -= n
        }
    }
    func finish() -> [UInt8] {
        var out = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
        CC_SHA512_Final(&out, &ctx)
        return out
    }
}

#else

final class MD5Digester: Digester {
    private let core = BlockHasher(blockSize: 64, bigEndianLength: false, lengthBytes: 8, compress: MD5Digester.compress)
    private var s: [UInt32] = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476]
    private static let K: [UInt32] = (0..<64).map { UInt32(truncatingIfNeeded: Int64(abs(sin(Double($0 + 1))) * 4294967296.0)) }
    private static let R: [UInt32] = [7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
                                      5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
                                      4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
                                      6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21]
    private static func compress(_ st: inout [UInt32], _ b: UnsafePointer<UInt8>) {
        var m = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 {
            m[i] = UInt32(b[i * 4]) | UInt32(b[i * 4 + 1]) << 8 | UInt32(b[i * 4 + 2]) << 16 | UInt32(b[i * 4 + 3]) << 24
        }
        var a = st[0], bb = st[1], c = st[2], d = st[3]
        for i in 0..<64 {
            var f: UInt32
            var g: Int
            switch i {
            case 0..<16: f = (bb & c) | (~bb & d); g = i
            case 16..<32: f = (d & bb) | (~d & c); g = (5 * i + 1) % 16
            case 32..<48: f = bb ^ c ^ d; g = (3 * i + 5) % 16
            default: f = c ^ (bb | ~d); g = (7 * i) % 16
            }
            f = f &+ a &+ K[i] &+ m[g]
            a = d; d = c; c = bb
            bb = bb &+ ((f << R[i]) | (f >> (32 - R[i])))
        }
        st[0] = st[0] &+ a; st[1] = st[1] &+ bb; st[2] = st[2] &+ c; st[3] = st[3] &+ d
    }
    func update(_ p: UnsafeRawBufferPointer) { core.update(p, &s) }
    func finish() -> String {
        core.finish(&s)
        var out = [UInt8]()
        for w in s { for k in 0..<4 { out.append(UInt8(truncatingIfNeeded: w >> (8 * UInt32(k)))) } }
        return Hashing.hex(out)
    }
}

final class SHA1Digester: Digester {
    private let core = BlockHasher(blockSize: 64, bigEndianLength: true, lengthBytes: 8, compress: SHA1Digester.compress)
    private var s: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
    private static func compress(_ st: inout [UInt32], _ b: UnsafePointer<UInt8>) {
        var w = [UInt32](repeating: 0, count: 80)
        for i in 0..<16 {
            w[i] = UInt32(b[i * 4]) << 24 | UInt32(b[i * 4 + 1]) << 16 | UInt32(b[i * 4 + 2]) << 8 | UInt32(b[i * 4 + 3])
        }
        for i in 16..<80 { let x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]; w[i] = x << 1 | x >> 31 }
        var a = st[0], bb = st[1], c = st[2], d = st[3], e = st[4]
        for i in 0..<80 {
            let f: UInt32, k: UInt32
            switch i {
            case 0..<20: f = (bb & c) | (~bb & d); k = 0x5A827999
            case 20..<40: f = bb ^ c ^ d; k = 0x6ED9EBA1
            case 40..<60: f = (bb & c) | (bb & d) | (c & d); k = 0x8F1BBCDC
            default: f = bb ^ c ^ d; k = 0xCA62C1D6
            }
            let t = (a << 5 | a >> 27) &+ f &+ e &+ k &+ w[i]
            e = d; d = c; c = bb << 30 | bb >> 2; bb = a; a = t
        }
        st[0] = st[0] &+ a; st[1] = st[1] &+ bb; st[2] = st[2] &+ c; st[3] = st[3] &+ d; st[4] = st[4] &+ e
    }
    func update(_ p: UnsafeRawBufferPointer) { core.update(p, &s) }
    func finish() -> String {
        core.finish(&s)
        var out = [UInt8]()
        for w in s { for k in (0..<4).reversed() { out.append(UInt8(truncatingIfNeeded: w >> (8 * UInt32(k)))) } }
        return Hashing.hex(out)
    }
}

/// Shared Merkle–Damgård buffering for the 32-bit-word hashes above.
final class BlockHasher {
    let blockSize: Int
    let bigEndianLength: Bool
    let lengthBytes: Int
    let compress: (inout [UInt32], UnsafePointer<UInt8>) -> Void
    private var buf: [UInt8]
    private var used = 0
    private var total: UInt64 = 0
    init(blockSize: Int, bigEndianLength: Bool, lengthBytes: Int, compress: @escaping (inout [UInt32], UnsafePointer<UInt8>) -> Void) {
        self.blockSize = blockSize
        self.bigEndianLength = bigEndianLength
        self.lengthBytes = lengthBytes
        self.compress = compress
        buf = [UInt8](repeating: 0, count: blockSize)
    }
    func update(_ p: UnsafeRawBufferPointer, _ st: inout [UInt32]) {
        guard let base = p.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        total &+= UInt64(p.count)
        var i = 0
        let n = p.count
        if used > 0 {
            let take = min(blockSize - used, n)
            for k in 0..<take { buf[used + k] = base[k] }
            used += take; i = take
            if used == blockSize { buf.withUnsafeBufferPointer { compress(&st, $0.baseAddress!) }; used = 0 }
        }
        while n - i >= blockSize { compress(&st, base + i); i += blockSize }
        while i < n { buf[used] = base[i]; used += 1; i += 1 }
    }
    func finish(_ st: inout [UInt32]) {
        let bits = total &* 8
        var pad: [UInt8] = [0x80]
        while (used + pad.count) % blockSize != blockSize - lengthBytes { pad.append(0) }
        var len = [UInt8](repeating: 0, count: lengthBytes)
        for k in 0..<8 {
            let byte = UInt8(truncatingIfNeeded: bits >> (8 * UInt64(k)))
            if bigEndianLength { len[lengthBytes - 1 - k] = byte } else { len[k] = byte }
        }
        let tail = pad + len
        let savedTotal = total
        tail.withUnsafeBytes { update($0, &st) }
        total = savedTotal
    }
}

/// SHA-512 (used for C4 IDs).
final class SHA512Raw {
    private var h: [UInt64] = [0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
                               0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179]
    private static let K: [UInt64] = [
        0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc, 0x3956c25bf348b538, 0x59f111f1b605d019,
        0x923f82a4af194f9b, 0xab1c5ed5da6d8118, 0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2,
        0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694, 0xe49b69c19ef14ad2, 0xefbe4786384f25e3,
        0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65, 0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
        0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4, 0xc6e00bf33da88fc2, 0xd5a79147930aa725,
        0x06ca6351e003826f, 0x142929670a0e6e70, 0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df,
        0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b, 0xa2bfe8a14cf10364, 0xa81a664bbc423001,
        0xc24b8b70d0f89791, 0xc76c51a30654be30, 0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
        0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8, 0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb,
        0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3, 0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
        0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b, 0xca273eceea26619c, 0xd186b8c721c0c207,
        0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178, 0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
        0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c, 0x4cc5d4becb3e42b6, 0x597f299cfc657e2a,
        0x5fcb6fab3ad6faec, 0x6c44198c4a475817]
    private var buf = [UInt8](repeating: 0, count: 128)
    private var used = 0
    private var total: UInt64 = 0

    private func compress(_ b: UnsafePointer<UInt8>) {
        var w = [UInt64](repeating: 0, count: 80)
        for i in 0..<16 {
            var x: UInt64 = 0
            for k in 0..<8 { x = x << 8 | UInt64(b[i * 8 + k]) }
            w[i] = x
        }
        func rotr(_ x: UInt64, _ n: UInt64) -> UInt64 { x >> n | x << (64 - n) }
        for i in 16..<80 {
            let s0 = rotr(w[i - 15], 1) ^ rotr(w[i - 15], 8) ^ (w[i - 15] >> 7)
            let s1 = rotr(w[i - 2], 19) ^ rotr(w[i - 2], 61) ^ (w[i - 2] >> 6)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var a = h[0], bb = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
        for i in 0..<80 {
            let S1 = rotr(e, 14) ^ rotr(e, 18) ^ rotr(e, 41)
            let ch = (e & f) ^ (~e & g)
            let t1 = hh &+ S1 &+ ch &+ SHA512Raw.K[i] &+ w[i]
            let S0 = rotr(a, 28) ^ rotr(a, 34) ^ rotr(a, 39)
            let maj = (a & bb) ^ (a & c) ^ (bb & c)
            let t2 = S0 &+ maj
            hh = g; g = f; f = e; e = d &+ t1; d = c; c = bb; bb = a; a = t1 &+ t2
        }
        h[0] = h[0] &+ a; h[1] = h[1] &+ bb; h[2] = h[2] &+ c; h[3] = h[3] &+ d
        h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
    }

    func update(_ p: UnsafeRawBufferPointer) {
        guard let base = p.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        total &+= UInt64(p.count)
        var i = 0
        let n = p.count
        if used > 0 {
            let take = min(128 - used, n)
            for k in 0..<take { buf[used + k] = base[k] }
            used += take; i = take
            if used == 128 { buf.withUnsafeBufferPointer { compress($0.baseAddress!) }; used = 0 }
        }
        while n - i >= 128 { compress(base + i); i += 128 }
        while i < n { buf[used] = base[i]; used += 1; i += 1 }
    }

    func finish() -> [UInt8] {
        let bits = total &* 8
        var pad: [UInt8] = [0x80]
        while (used + pad.count) % 128 != 112 { pad.append(0) }
        pad += [UInt8](repeating: 0, count: 8)
        for k in (0..<8).reversed() { pad.append(UInt8(truncatingIfNeeded: bits >> (8 * UInt64(k)))) }
        pad.withUnsafeBytes { update($0) }
        var out = [UInt8]()
        for x in h { for k in (0..<8).reversed() { out.append(UInt8(truncatingIfNeeded: x >> (8 * UInt64(k)))) } }
        return out
    }
}

#endif

// MARK: C4 (SHA-512, base58)

final class C4Digester: Digester {
    private let sha = SHA512Raw()
    func update(_ p: UnsafeRawBufferPointer) { sha.update(p) }
    func finish() -> String { C4.encode(sha.finish()) }
}

enum C4 {
    static let charset = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".utf8)

    /// 64 bytes of SHA-512 -> "c4" + 88 base58 characters, left padded with "1".
    static func encode(_ digest: [UInt8]) -> String {
        var n = digest  // big-endian big number, divided in place
        var chars = [UInt8]()
        while n.contains(where: { $0 != 0 }) {
            var rem = 0
            for i in 0..<n.count {
                let acc = rem * 256 + Int(n[i])
                n[i] = UInt8(acc / 58)
                rem = acc % 58
            }
            chars.append(charset[rem])
        }
        while chars.count < 88 { chars.append(UInt8(ascii: "1")) }
        return "c4" + String(decoding: chars.reversed(), as: UTF8.self)
    }

    static func decode(_ s: String) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 64)
        for ch in s.utf8.dropFirst(2) {
            guard let v = charset.firstIndex(of: ch) else { continue }
            var carry = v
            for i in (0..<64).reversed() {
                let acc = Int(out[i]) * 58 + carry
                out[i] = UInt8(acc & 0xff)
                carry = acc >> 8
            }
        }
        return out
    }
}

// MARK: Files

public enum FileHasher {
    /// Reads a whole file (to end of file, never trusting the listed size) and hashes it.
    public static func hash(_ url: URL, kinds: [HashKind], noCache: Bool = true, progress: ((Int) -> Void)? = nil) throws -> (digests: [HashKind: String], bytes: UInt64) {
        let fd = try RawFile.openRead(url.path, noCache: noCache)
        defer { close(fd) }
        let md = MultiDigester(kinds)
        let size = 8 << 20
        let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 4096)
        defer { buf.deallocate() }
        var total: UInt64 = 0
        while true {
            let n = try RawFile.read(fd, buf, size, path: url.path)
            if n == 0 { break }
            md.update(UnsafeRawBufferPointer(start: buf, count: n))
            total += UInt64(n)
            progress?(n)
        }
        return (md.finish(), total)
    }
}
