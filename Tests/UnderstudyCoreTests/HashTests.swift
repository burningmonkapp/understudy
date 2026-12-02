import Foundation
import XCTest
@testable import UnderstudyCore

/// Reference values from Python hashlib, the xxhash package and the ASC MHL reference tool's C4.
final class HashTests: XCTestCase {
    static let inputs: [(String, Data)] = [
        ("empty", Data()),
        ("abc", Data("abc".utf8)),
        ("rep", Data(String(repeating: "understudy ", count: 1000).utf8)),
        ("bytes", Data((0..<300).flatMap { _ in (0..<256).map { UInt8($0) } })),
    ]
    static let expected: [String: [HashKind: String]] = [
        "empty": [.xxh64: "ef46db3751d8e999", .xxh3: "2d06800538d394c2", .xxh128: "99aa06d3014798d86001c324468d497f",
                  .md5: "d41d8cd98f00b204e9800998ecf8427e", .sha1: "da39a3ee5e6b4b0d3255bfef95601890afd80709",
                  .c4: "c459dsjfscH38cYeXXYogktxf4Cd9ibshE3BHUo6a58hBXmRQdZrAkZzsWcbWtDg5oQstpDuni4Hirj75GEmTc1sFT"],
        "abc": [.xxh64: "44bc2cf5ad770999", .xxh3: "78af5f94892f3950", .xxh128: "06b05ab6733a618578af5f94892f3950",
                .md5: "900150983cd24fb0d6963f7d28e17f72", .sha1: "a9993e364706816aba3e25717850c26c9cd0d89d",
                .c4: "c45S4rnaTNWonxss1u8LzsaJdEph1AJhWUF4sh2waXKMsutyfAxg4ybUeuXVWS9HdNcEypmeXn8FZGonD4w1rj9DZp"],
        "rep": [.xxh64: "845756baf9b75917", .xxh3: "c8e5c5f12e85bf6d", .xxh128: "3ff4f39909cdbfdbc8e5c5f12e85bf6d",
                .md5: "d85e67b24d12bfc3b04a0fcf722c46ed", .sha1: "8019594108f4b941099713bedf50e1ea1bfa41f9",
                .c4: "c42BkNfaLrCNga2gbvpnojnLYE7HuMcQCob764oBbiLb5p8ZANTifsakRQSJsgJw9v5mAek6V4ktkZZUFnzJ5vozF4"],
        "bytes": [.xxh64: "238757b0633cadab", .xxh3: "0361c7d73d4dd255", .xxh128: "f114a3317b0a159b0361c7d73d4dd255",
                  .md5: "97ab7d414a0df5138afc887ee74a0aff", .sha1: "a95b7b1b4576c981b236d7dbfc57c0baeeaf04ec",
                  .c4: "c43j3ARV9rJrM6p4VatFtk82Bt9ZyLgiomLP7y528tJQ1uuKuVZC6X76HqekUnJRZP8qJHZVXARbK7RDN4Yxmbc8G8"],
    ]

    func testVectors() {
        for (name, data) in Self.inputs {
            for kind in HashKind.allCases {
                XCTAssertEqual(Hashing.hash(data, kind), Self.expected[name]![kind], "\(kind) of \(name)")
            }
        }
    }

    func testChunkedEqualsWhole() {
        let data = Self.inputs[3].1
        for kind in HashKind.allCases {
            let d = Hashing.digester(kind)
            var i = 0
            var step = 1
            while i < data.count {
                let j = min(data.count, i + step)
                d.update(data.subdata(in: i..<j))
                i = j
                step = step * 3 + 1
            }
            XCTAssertEqual(d.finish(), Self.expected["bytes"]![kind], "chunked \(kind)")
        }
    }

    func testC4RoundTrip() {
        let c4 = Self.expected["abc"]![.c4]!
        XCTAssertEqual(C4.encode(C4.decode(c4)), c4)
    }
}
