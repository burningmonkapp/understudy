import Foundation
import XCTest
@testable import UnderstudyCore

final class OffloadTests: XCTestCase {
    var tmp: URL!

    override func setUp() {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("understudy-tests-" + UUID().uuidString)
        try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: tmp) }

    func dir(_ name: String) -> URL {
        let u = tmp.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func write(_ u: URL, bytes: Int, seed: UInt8 = 1) {
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        var d = Data(count: bytes)
        var x = UInt32(seed) &* 2654435761 &+ UInt32(bytes)
        for i in 0..<bytes { x = x &* 1664525 &+ 1013904223; d[i] = UInt8(truncatingIfNeeded: x >> 24) }
        try! d.write(to: u)
    }

    /// A camera card with a few clips, a sidecar and Finder junk.
    func makeCard(_ name: String = "A001") -> URL {
        let card = dir(name)
        write(card.appendingPathComponent("Clips/\(name)C001.mxf"), bytes: 9_000_000, seed: 1)
        write(card.appendingPathComponent("Clips/\(name)C002.mxf"), bytes: 1_234_567, seed: 2)
        write(card.appendingPathComponent("\(name).xml"), bytes: 900, seed: 3)
        write(card.appendingPathComponent(".DS_Store"), bytes: 10, seed: 4)
        write(card.appendingPathComponent("Clips/._\(name)C001.mxf"), bytes: 10, seed: 5)
        return card
    }

    func offload(_ cards: [URL], _ dests: [Destination], configure: (inout OffloadSpec) -> Void = { _ in }) -> OffloadRecord {
        var spec = OffloadSpec(sources: cards, destinations: dests)
        spec.hashes = [.xxh64, .md5]
        configure(&spec)
        let job = OffloadJob(spec: spec)
        job.chunkSize = 1 << 20
        return job.run { _ in }
    }

    func testOffloadToTwoDrivesVerifiesAndWritesMHL() {
        let card = makeCard()
        let m = Destination(name: "MASTER", root: dir("MASTER"), role: .master)
        let c = Destination(name: "CLIENT", root: dir("CLIENT"), role: .client)
        let r = offload([card], [m, c])
        XCTAssertTrue(r.ok, "\(r.failedFiles)")
        XCTAssertEqual(r.files.count, 3, "junk files are not copied")
        for d in [m, c] {
            for f in r.files {
                XCTAssertEqual(f.destinations[d.id.uuidString]?.status, .verified)
                let a = try! Data(contentsOf: card.appendingPathComponent(f.relativePath))
                let b = try! Data(contentsOf: d.root.appendingPathComponent(f.destinationPath))
                XCTAssertEqual(a, b)
            }
            let h = MHLHistory.load(d.root.appendingPathComponent("A001"))
            XCTAssertNotNil(h)
            XCTAssertEqual(h?.entries.count, 3)
            XCTAssertEqual(h?.entries["Clips/A001C001.mxf"]?.hash, r.files.first { $0.relativePath == "Clips/A001C001.mxf" }?.hashes["xxh64"])
        }
        XCTAssertEqual(r.mirrorAfter?.isMirrored, true)
        // No temp files left behind.
        let leftovers = Scanner.files(under: m.root, includeMHL: true).filter { $0.relativePath.contains("understudy-part") }
        XCTAssertTrue(leftovers.isEmpty)
        // Modification dates carried over.
        let srcDate = (try! FileManager.default.attributesOfItem(atPath: card.appendingPathComponent("A001.xml").path))[.modificationDate] as! Date
        let dstDate = (try! FileManager.default.attributesOfItem(atPath: m.root.appendingPathComponent("A001/A001.xml").path))[.modificationDate] as! Date
        XCTAssertEqual(srcDate.timeIntervalSince1970, dstDate.timeIntervalSince1970, accuracy: 0.01)
        // Report renders.
        let html = Report.offloadHTML(r)
        XCTAssertTrue(html.contains("All verified"))
        XCTAssertTrue(html.contains("A001C001.mxf"))
    }

    /// Davo, Nov 2026: sound rushes copied by hand onto the client drive instead of the master.
    /// Every Understudy offload still reached both drives, so nothing looked wrong. Mirror check must flag it.
    func testStrayAudioOnClientDriveIsFlaggedAndRepaired() {
        let card = makeCard()
        let m = Destination(name: "MASTER", root: dir("MASTER"), role: .master)
        let c = Destination(name: "CLIENT_1", root: dir("CLIENT_1"), role: .client)
        XCTAssertTrue(offload([card], [m, c]).ok)

        for i in 1...4 { write(c.root.appendingPathComponent("SOUND/DAY03/T00\(i).WAV"), bytes: 300_000 + i, seed: UInt8(10 + i)) }

        let members = [MirrorMember(name: "MASTER", root: m.root, role: .master), MirrorMember(name: "CLIENT_1", root: c.root)]
        let rep = MirrorCheck.run(members: members, deep: false)
        XCTAssertFalse(rep.isMirrored)
        XCTAssertEqual(rep.breaks.count, 1, "one grouped issue for the folder")
        let iss = rep.breaks[0]
        XCTAssertEqual(iss.kind, .missing)
        XCTAssertTrue(iss.isFolder)
        XCTAssertEqual(iss.path, "SOUND")
        XCTAssertEqual(iss.fileCount, 4)
        XCTAssertEqual(iss.presentOn, ["CLIENT_1"])
        XCTAssertEqual(iss.missingFrom, ["MASTER"])
        XCTAssertEqual(iss.untrackedOn, ["CLIENT_1"], "not written by Understudy")
        XCTAssertTrue(iss.detail.contains("Not written by Understudy"))

        // The next offload's pre-flight check sees it too.
        let card2 = makeCard("A002")
        var asked = false
        var spec = OffloadSpec(sources: [card2], destinations: [m, c])
        spec.hashes = [.xxh64]
        let job = OffloadJob(spec: spec)
        job.onMirrorIssues = { r in asked = !r.isMirrored; return true }
        let r2 = job.run { _ in }
        XCTAssertTrue(asked)
        XCTAssertEqual(r2.mirrorBefore?.isMirrored, false)
        XCTAssertEqual(r2.mirrorAfter?.isMirrored, false)
        XCTAssertTrue(Report.offloadHTML(r2).contains("Not mirrored"))

        // Repair: copy from CLIENT_1 to MASTER, verified and recorded on both.
        let fix = MirrorRepair.copyMissing(iss, from: members[1], to: [members[0]])
        XCTAssertEqual(fix.copied.count, 4)
        XCTAssertTrue(fix.failed.isEmpty)
        let after = MirrorCheck.run(members: members, deep: true)
        XCTAssertTrue(after.isMirrored, after.summaryLine)
        XCTAssertTrue(after.issues.isEmpty, "\(after.issues.map { $0.headline })")
    }

    func testMovedFileIsSuggested() {
        let a = dir("A"), b = dir("B")
        write(a.appendingPathComponent("DAY1/SOUND/T1.WAV"), bytes: 5000, seed: 7)
        write(b.appendingPathComponent("MISC/T1.WAV"), bytes: 5000, seed: 7)
        let rep = MirrorCheck.run(members: [MirrorMember(name: "A", root: a), MirrorMember(name: "B", root: b)], deep: false)
        let onA = rep.breaks.first { $0.presentOn == ["A"] }
        XCTAssertEqual(onA?.alsoFoundAt["B"], "MISC/T1.WAV")
    }

    func testDeepCheckFindsSilentCorruptionAndNamesTheBadDrive() {
        let card = makeCard()
        let m = Destination(name: "MASTER", root: dir("MASTER"), role: .master)
        let c = Destination(name: "CLIENT", root: dir("CLIENT"), role: .client)
        XCTAssertTrue(offload([card], [m, c]).ok)
        let bad = c.root.appendingPathComponent("A001/Clips/A001C002.mxf")
        var d = try! Data(contentsOf: bad)
        d[1000] ^= 0xff
        try! d.write(to: bad)
        let members = [MirrorMember(name: "MASTER", root: m.root), MirrorMember(name: "CLIENT", root: c.root)]
        XCTAssertTrue(MirrorCheck.run(members: members, deep: false).isMirrored, "same size: quick check can't see it")
        let deep = MirrorCheck.run(members: members, deep: true)
        XCTAssertFalse(deep.isMirrored)
        XCTAssertEqual(deep.breaks.first?.kind, .changedSinceOffload)
        XCTAssertTrue(deep.breaks.first?.headline.contains("CLIENT") ?? false)
        XCTAssertFalse(deep.breaks.first?.headline.contains("MASTER") ?? true)
    }

    func testTruncatedCopyIsASizeMismatch() {
        let card = makeCard()
        let m = Destination(name: "MASTER", root: dir("MASTER"), role: .master)
        let c = Destination(name: "CLIENT", root: dir("CLIENT"), role: .client)
        XCTAssertTrue(offload([card], [m, c]).ok)
        let f = c.root.appendingPathComponent("A001/Clips/A001C001.mxf")
        let h = try! FileHandle(forWritingTo: f)
        try! h.truncate(atOffset: 1000)
        try! h.close()
        let rep = MirrorCheck.run(members: [MirrorMember(name: "MASTER", root: m.root), MirrorMember(name: "CLIENT", root: c.root)], deep: false)
        XCTAssertEqual(rep.breaks.first?.kind, .sizeMismatch)
        XCTAssertTrue(rep.breaks.first?.detail.contains("CLIENT") ?? false)
    }

    func testRerunFindsFilesAlreadyThereAndAddsAGeneration() {
        let card = makeCard()
        let m = Destination(name: "MASTER", root: dir("MASTER"), role: .master)
        XCTAssertTrue(offload([card], [m]).ok)
        let r2 = offload([card], [m])
        XCTAssertTrue(r2.ok)
        XCTAssertTrue(r2.files.allSatisfy { $0.destinations[m.id.uuidString]?.status == .alreadyPresent })
        let h = MHLHistory.load(m.root.appendingPathComponent("A001"))!
        XCTAssertEqual(h.generationFiles.count, 2)
        XCTAssertEqual(h.entries.values.filter { $0.action == "verified" }.count, 3)
        let chain = try! String(contentsOf: h.mhlFolder.appendingPathComponent("ascmhl_chain.xml"), encoding: .utf8)
        XCTAssertTrue(chain.contains("sequencenr=\"2\""))
    }

    func testNameClashIsLeftAloneAndReported() {
        let card = makeCard()
        let m = Destination(name: "MASTER", root: dir("MASTER"), role: .master)
        write(m.root.appendingPathComponent("A001/A001.xml"), bytes: 900, seed: 99)  // same size, different content
        let r = offload([card], [m])
        XCTAssertFalse(r.ok)
        let f = r.files.first { $0.relativePath == "A001.xml" }!
        XCTAssertEqual(f.destinations[m.id.uuidString]?.status, .conflict)
        let still = try! Data(contentsOf: m.root.appendingPathComponent("A001/A001.xml"))
        var expect = Data(count: 900)
        var x = UInt32(99) &* 2654435761 &+ 900
        for i in 0..<900 { x = x &* 1664525 &+ 1013904223; expect[i] = UInt8(truncatingIfNeeded: x >> 24) }
        XCTAssertEqual(still, expect, "the existing file was not touched")
    }

    func testUnwritableDestinationFailsAloneOthersComplete() {
        let card = makeCard()
        let m = Destination(name: "MASTER", root: dir("MASTER"), role: .master)
        let missing = Destination(name: "GONE", root: tmp.appendingPathComponent("not-mounted"), role: .client)
        let r = offload([card], [m, missing])
        XCTAssertTrue(r.files.allSatisfy { $0.destinations[m.id.uuidString]?.status == .verified })
        XCTAssertTrue(r.warnings.contains { $0.contains("GONE") })
    }

    func testFolderTemplate() {
        var spec = OffloadSpec(sources: [], destinations: [])
        spec.project = "DONT_CRACK"
        spec.day = 4
        spec.folderTemplate = "{project}/{day}/../{source}/"
        XCTAssertEqual(spec.folder(for: URL(fileURLWithPath: "/Volumes/A001")), "DONT_CRACK/DAY_04/A001")
    }

    func testCodexVFSWaitsAndSkipsControlFile() {
        let card = makeCard("A003")
        write(card.appendingPathComponent(".codexvfs"), bytes: 40, seed: 3)
        let m = Destination(name: "MASTER", root: dir("MASTER"), role: .master)
        var spec = OffloadSpec(sources: [card], destinations: [m])
        spec.hashes = [.xxh64]
        let job = OffloadJob(spec: spec)
        job.codexSettleInterval = 0.05
        job.codexLogDir = dir("codexlogs").path
        try! "12:00:01 CRC ERROR: A003C001.arx\n".write(to: tmp.appendingPathComponent("codexlogs/vfs.log"), atomically: true, encoding: .utf8)
        let r = job.run { _ in }
        XCTAssertTrue(r.ok)
        XCTAssertNotNil(r.sources[0].codex)
        XCTAssertFalse(r.files.contains { $0.relativePath == ".codexvfs" })
        XCTAssertTrue(r.warnings.contains { $0.contains("CRC ERROR") })
    }

    func testWavDetails() {
        var d = Data("RIFF".utf8)
        d.append(Data(count: 4)); d.append(Data("WAVE".utf8))
        func u32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func u16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        d.append(Data("fmt ".utf8)); d.append(u32(16)); d.append(u16(1)); d.append(u16(2))
        d.append(u32(48000)); d.append(u32(48000 * 6)); d.append(u16(6)); d.append(u16(24))
        var bext = Data(count: 602)
        let tr: UInt64 = 48000 * 3600 * 10 + 48000 * 5  // 10:00:05
        bext.replaceSubrange(338..<346, with: withUnsafeBytes(of: tr.littleEndian) { Data($0) })
        d.append(Data("bext".utf8)); d.append(u32(602)); d.append(bext)
        d.append(Data("data".utf8)); d.append(u32(48000 * 6 * 2)); d.append(Data(count: 48000 * 6 * 2))
        let u = tmp.appendingPathComponent("T1.WAV")
        try! d.write(to: u)
        let w = MediaProbe.wav(u)
        XCTAssertEqual(w?.sampleRate, 48000)
        XCTAssertEqual(w?.channels, 2)
        XCTAssertEqual(w?.bitDepth, 24)
        XCTAssertEqual(w?.duration ?? 0, 2.0, accuracy: 0.001)
        XCTAssertEqual(w?.timecode?.hasPrefix("10:00:05"), true)
    }

    func testTwoJobsShareADriveViaLanes() {
        let a = makeCard("A001"), b = makeCard("B001")
        let m = Destination(name: "MASTER", root: dir("MASTER"), role: .master)
        var results = [OffloadRecord?](repeating: nil, count: 2)
        let g = DispatchGroup()
        let lock = NSLock()
        for (i, card) in [a, b].enumerated() {
            DispatchQueue.global().async(group: g) {
                var spec = OffloadSpec(sources: [card], destinations: [m])
                spec.mirrorCheck = false
                let r = OffloadJob(spec: spec).run { _ in }
                lock.lock(); results[i] = r; lock.unlock()
            }
        }
        g.wait()
        XCTAssertTrue(results.allSatisfy { $0?.ok == true })
        XCTAssertEqual(Scanner.files(under: m.root).count, 6)
    }
}
