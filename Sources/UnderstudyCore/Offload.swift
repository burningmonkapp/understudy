// The copy engine. Each source file is read once; every chunk is hashed and written to all
// destinations in parallel while the next chunk is read. Files land under a temporary
// ".name.understudy-part" name, are flushed to disk, given the source's modification date and
// renamed into place; then each destination copy is read back from disk and checked.
import Foundation

public struct OffloadProgress: Sendable {
    public var phase = "Ready"
    public var totalBytes: UInt64 = 0
    public var copiedBytes: UInt64 = 0
    public var verifyTotalBytes: UInt64 = 0
    public var verifiedBytes: UInt64 = 0
    public var filesTotal = 0
    public var filesDone = 0
    public var currentFile = ""
    public var bytesPerSecond: Double = 0
    public var etaSeconds: Double?
    public var sizesEstimated = false
    public var failures = 0
    public init() {}

    public var fraction: Double {
        let whole = Double(totalBytes) + Double(verifyTotalBytes)
        guard whole > 0 else { return 0 }
        return min(1, (Double(copiedBytes) + Double(verifiedBytes)) / whole)
    }
}

public enum OffloadEvent: Sendable {
    case progress(OffloadProgress)
    case file(FileRecord)
    case warning(String)
    case log(String)
}

public final class OffloadJob: @unchecked Sendable {
    public let spec: OffloadSpec
    public let cancel = CancelFlag()
    public var lanes = DiskLanes.shared
    /// Media details for the report (the app supplies an AVFoundation probe; WAV is built in).
    public var mediaProbe: ((URL) -> MediaInfo?)?
    public var codexSettleInterval = 2.0
    public var codexLogDir = "/Library/Logs/Codex/vfs"
    /// Called when the pre-flight mirror check finds problems. Return true to carry on.
    public var onMirrorIssues: ((MirrorReport) -> Bool)?
    public var chunkSize = 8 << 20

    private var progress = OffloadProgress()
    private var emit: (OffloadEvent) -> Void = { _ in }
    private var lastEmit = Date.distantPast
    private var rateWindow = [(Date, UInt64)]()
    private let progressLock = NSLock()
    private let ioQueue = DispatchQueue(label: "understudy.io", qos: .userInitiated, attributes: .concurrent)

    public init(spec: OffloadSpec) { self.spec = spec }

    // MARK: run

    public func run(events: @escaping (OffloadEvent) -> Void) -> OffloadRecord {
        emit = events
        let started = Date()
        var warnings = [String]()
        func warn(_ s: String) { warnings.append(s); emit(.warning(s)) }
        let fm = FileManager.default

        // 1. Sources
        phase("Scanning sources")
        var sourceFiles = [(URL, [ScannedFile])]()
        var sourceRecords = [SourceRecord]()
        for src in spec.sources {
            if Codex.isVFS(src) {
                phase("Waiting for CODEX volume")
                if !Codex.waitUntilBuilt(src, interval: codexSettleInterval, cancelled: { cancel.isCancelled }) {
                    warn("\(src.lastPathComponent): the CODEX volume did not finish building; offloaded what was listed.")
                }
                phase("Scanning sources")
            }
            let files = Scanner.files(under: src)
            let codex = Codex.info(src, files: files)
            if let c = codex, c.zeroSizeFiles > 0 {
                emit(.log("\(src.lastPathComponent): \(c.zeroSizeFiles) CODEX HDE files listed at 0 bytes; reading each to end of file."))
            }
            sourceFiles.append((src, files))
            sourceRecords.append(SourceRecord(name: src.lastPathComponent, path: src.path, files: files.count,
                                              bytes: files.reduce(0) { $0 + $1.size }, codex: codex))
        }
        let knownBytes = sourceRecords.reduce(UInt64(0)) { $0 + $1.bytes }
        let estimate = sourceRecords.reduce(UInt64(0)) { $0 + ($1.codex?.estimatedBytes ?? $1.bytes) }
        progress.totalBytes = max(knownBytes, estimate)
        progress.sizesEstimated = sourceRecords.contains { ($0.codex?.zeroSizeFiles ?? 0) > 0 }
        progress.filesTotal = sourceFiles.reduce(0) { $0 + $1.1.count }
        progress.verifyTotalBytes = spec.verifyDestinations ? progress.totalBytes * UInt64(spec.destinations.count) : 0
        if spec.verifySource { progress.verifyTotalBytes += progress.totalBytes }

        // 2. Destinations
        var destRecords = [DestinationRecord]()
        var usable = [Destination]()
        for d in spec.destinations {
            var isDir: ObjCBool = false
            if !fm.fileExists(atPath: d.root.path, isDirectory: &isDir) || !isDir.boolValue {
                warn("\(d.name): \(d.root.path) is not there (drive not mounted?). Skipped.")
                destRecords.append(DestinationRecord(destination: d, freeBefore: nil, freeAfter: nil, mhlFiles: [], failures: progress.filesTotal))
                continue
            }
            let free = RawFile.freeBytes(d.root.path)
            if let f = free, f < progress.totalBytes {
                warn("\(d.name): \(Fmt.bytes(f)) free, this offload needs about \(Fmt.bytes(progress.totalBytes)).")
            }
            usable.append(d)
            destRecords.append(DestinationRecord(destination: d, freeBefore: free, freeAfter: nil, mhlFiles: [], failures: 0))
        }

        // 3. Pre-flight mirror check across the destination roots.
        var mirrorBefore: MirrorReport?
        if spec.mirrorCheck && usable.count > 1 {
            phase("Mirror check (before)")
            let r = MirrorCheck.run(members: usable.map { MirrorMember(name: $0.name, root: $0.root, role: $0.role) }, deep: false)
            mirrorBefore = r
            if !r.isMirrored {
                warn("Before offload: the destinations were not mirrors of each other (\(r.summaryLine)).")
                if let ask = onMirrorIssues, !ask(r) {
                    cancel.cancel()
                }
            }
        }

        // 4. Copy
        var records = [FileRecord]()
        let codexSince = started
        let copyStart = Date()
        progress.phase = "Copying"
        tick(force: true)
        for (src, files) in sourceFiles {
            let folder = spec.folder(for: src, date: started)
            for f in files {
                if cancel.isCancelled { break }
                let rec = copyOne(source: src, folder: folder, file: f, to: usable)
                records.append(rec)
                progress.filesDone += 1
                if !rec.ok { progress.failures += 1 }
                emit(.file(rec))
                tick(force: true)
            }
        }

        let copySeconds = Date().timeIntervalSince(copyStart)

        // 5. Second read of the source.
        if spec.verifySource && !cancel.isCancelled {
            phase("Verifying source")
            for i in records.indices {
                if cancel.isCancelled { break }
                let src = spec.sources.first { $0.lastPathComponent == records[i].source }!
                let url = src.appendingPathComponent(records[i].relativePath)
                let want = records[i].hashes[spec.primaryHash.rawValue]
                let got = try? FileHasher.hash(url, kinds: [spec.primaryHash]) { n in self.addVerified(n) }
                records[i].sourceVerified = got?.digests[spec.primaryHash] == want
                if records[i].sourceVerified == false {
                    warn("Source read differently the second time: \(records[i].source)/\(records[i].relativePath)")
                }
            }
        }

        // 6. Media details for the report.
        phase("Reading clip details")
        for i in records.indices where records[i].ok {
            let r = records[i]
            if let d = usable.first(where: { r.destinations[$0.id.uuidString]?.status != .failed }) {
                let u = d.root.appendingPathComponent(r.destinationPath)
                records[i].media = mediaProbe?(u) ?? MediaProbe.basic(u)
            }
        }

        // 7. ASC MHL per destination folder.
        if spec.writeMHL {
            phase("Writing ASC MHL")
            for (src, _) in sourceFiles {
                let folder = spec.folder(for: src, date: started)
                for d in usable {
                    let mine = records.filter { $0.source == src.lastPathComponent }
                    let files: [MHLFile] = mine.compactMap { r in
                        guard let res = r.destinations[d.id.uuidString], let h = r.hashes[spec.primaryHash.rawValue] else { return nil }
                        switch res.status {
                        case .verified, .copied, .alreadyPresent:
                            return MHLFile(relativePath: r.relativePath, size: r.size == 0 ? fileSize(d.root.appendingPathComponent(r.destinationPath)) : r.size,
                                           modified: r.modified, hash: h)
                        default: return nil
                        }
                    }
                    guard !files.isEmpty else { continue }
                    do {
                        let u = try MHLWriter.writeGeneration(root: d.root.appendingPathComponent(folder), kind: spec.primaryHash, files: files,
                                                              operatorName: spec.operatorName)
                        if let k = destRecords.firstIndex(where: { $0.destination.id == d.id }) {
                            destRecords[k].mhlFiles.append(String(u.path.dropFirst(d.root.path.count + 1)))
                        }
                    } catch {
                        warn("\(d.name): could not write the ASC MHL in \(folder): \(error)")
                    }
                }
            }
        }

        // 8. CODEX checksum errors logged during this offload.
        if sourceRecords.contains(where: { $0.codex != nil }) {
            let errs = Codex.crcErrors(since: codexSince, logDir: codexLogDir)
            for e in errs { warn("CODEX VFS: \(e)") }
            for i in sourceRecords.indices where sourceRecords[i].codex != nil { sourceRecords[i].codex?.crcErrors = errs }
        }

        for i in destRecords.indices {
            let id = destRecords[i].destination.id.uuidString
            destRecords[i].freeAfter = RawFile.freeBytes(destRecords[i].destination.root.path)
            if usable.contains(where: { $0.id == destRecords[i].destination.id }) {
                destRecords[i].failures = records.filter { r in
                    guard let s = r.destinations[id]?.status else { return true }
                    return s == .failed || s == .conflict
                }.count
            }
        }

        // 9. Mirror check after.
        var mirrorAfter: MirrorReport?
        if spec.mirrorCheck && usable.count > 1 && !cancel.isCancelled {
            phase("Mirror check (after)")
            let r = MirrorCheck.run(members: usable.map { MirrorMember(name: $0.name, root: $0.root, role: $0.role) }, deep: false)
            mirrorAfter = r
            if !r.isMirrored { warn("After offload: the destinations are not mirrors of each other (\(r.summaryLine)).") }
        }

        let failed = records.filter { !$0.ok }.count
        phase(cancel.isCancelled ? "Stopped" : (failed == 0 ? "Done" : "Done with failures"))
        return OffloadRecord(spec: spec, started: started, finished: Date(), host: Host.name, appVersion: understudyVersion,
                             sources: sourceRecords, destinations: destRecords, files: records, warnings: warnings,
                             mirrorBefore: mirrorBefore, mirrorAfter: mirrorAfter, cancelled: cancel.isCancelled,
                             copySeconds: copySeconds)
    }

    private func fileSize(_ u: URL) -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    // MARK: one file

    private func copyOne(source: URL, folder: String, file f: ScannedFile, to dests: [Destination]) -> FileRecord {
        progress.currentFile = source.lastPathComponent + "/" + f.relativePath
        tick(force: true)
        let srcPath = source.appendingPathComponent(f.relativePath).path
        let destRel = folder.isEmpty ? f.relativePath : folder + "/" + f.relativePath
        var results = [String: DestFileResult]()

        // Existing files: same size -> compare after hashing the source; otherwise leave alone.
        var writeTo = [(Destination, String)]()
        var compareExisting = [(Destination, String)]()
        for d in dests {
            let final = d.root.appendingPathComponent(destRel).path
            var st = stat()
            if lstat(final, &st) == 0 {
                if f.size == 0 || UInt64(st.st_size) == f.size {
                    compareExisting.append((d, final))
                } else {
                    results[d.id.uuidString] = DestFileResult(status: .conflict, hash: nil,
                        error: "A different file (\(Fmt.bytes(UInt64(st.st_size)))) is already at this path. Left untouched.")
                }
            } else {
                writeTo.append((d, final))
            }
        }

        let devices = Set(writeTo.map { RawFile.deviceID($0.0.root.path) })
        if !lanes.acquire(devices, cancelled: { cancel.isCancelled }) {
            for (d, _) in writeTo { results[d.id.uuidString] = DestFileResult(status: .failed, hash: nil, error: "Stopped") }
            return FileRecord(source: source.lastPathComponent, relativePath: f.relativePath, destinationPath: destRel, size: f.size,
                              modified: f.modified, hashes: [:], sourceVerified: nil, destinations: results, media: nil)
        }
        let out = Copier.copy(source: srcPath, to: writeTo.map { $0.1 }, kinds: spec.hashes, chunk: chunkSize, modified: f.modified,
                              queue: ioQueue, cancel: cancel) { n in self.addCopied(n) }
        lanes.release(devices)

        for (i, (d, _)) in writeTo.enumerated() {
            if let e = out.errors[i] {
                results[d.id.uuidString] = DestFileResult(status: .failed, hash: nil, error: e)
            }
        }
        let primary = spec.primaryHash
        let want = out.hashes[primary]
        if out.sourceError != nil {
            for (d, _) in writeTo + compareExisting {
                results[d.id.uuidString] = DestFileResult(status: .failed, hash: nil, error: "Source read failed: \(out.sourceError!)")
            }
        }

        // Read each destination back from disk (in parallel) and compare.
        var checks = [(Destination, String, Bool)]()  // (dest, path, existedBefore)
        for (i, (d, p)) in writeTo.enumerated() where out.errors[i] == nil && out.sourceError == nil { checks.append((d, p, false)) }
        if out.sourceError == nil { for (d, p) in compareExisting { checks.append((d, p, true)) } }
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: checks.count) { k in
            let (d, p, existed) = checks[k]
            let res: DestFileResult
            if !existed && !spec.verifyDestinations {
                res = DestFileResult(status: .copied, hash: nil, error: nil)
            } else {
                do {
                    let got = try FileHasher.hash(URL(fileURLWithPath: p), kinds: [primary]) { n in
                        if !existed { self.addVerified(n) }
                    }
                    let h = got.digests[primary]
                    if h == want {
                        res = DestFileResult(status: existed ? .alreadyPresent : .verified, hash: h, error: nil)
                    } else if existed {
                        res = DestFileResult(status: .conflict, hash: h, error: "A different file with the same name and size is already here. Left untouched.")
                    } else {
                        res = DestFileResult(status: .failed, hash: h, error: "Checksum mismatch on read-back: \(h ?? "-") vs source \(want ?? "-")")
                    }
                } catch {
                    res = DestFileResult(status: .failed, hash: nil, error: "Read-back failed: \(error)")
                }
            }
            lock.lock(); results[d.id.uuidString] = res; lock.unlock()
        }

        var hashes = [String: String]()
        for (k, v) in out.hashes { hashes[k.rawValue] = v }
        return FileRecord(source: source.lastPathComponent, relativePath: f.relativePath, destinationPath: destRel,
                          size: f.size == 0 ? out.bytes : f.size, modified: f.modified, hashes: hashes, sourceVerified: nil,
                          destinations: results, media: nil)
    }

    // MARK: progress

    private func phase(_ p: String) {
        progress.phase = p
        tick(force: true)
    }

    private func addCopied(_ n: Int) {
        progressLock.lock()
        progress.copiedBytes += UInt64(n)
        if progress.copiedBytes > progress.totalBytes { progress.totalBytes = progress.copiedBytes }
        progressLock.unlock()
        tick()
    }

    private func addVerified(_ n: Int) {
        progressLock.lock()
        progress.verifiedBytes += UInt64(n)
        if progress.verifiedBytes > progress.verifyTotalBytes { progress.verifyTotalBytes = progress.verifiedBytes }
        progressLock.unlock()
        tick()
    }

    private func tick(force: Bool = false) {
        progressLock.lock()
        let now = Date()
        if !force && now.timeIntervalSince(lastEmit) < 0.2 { progressLock.unlock(); return }
        lastEmit = now
        let done = progress.copiedBytes + progress.verifiedBytes
        rateWindow.append((now, done))
        while let first = rateWindow.first, now.timeIntervalSince(first.0) > 5 { rateWindow.removeFirst() }
        if let first = rateWindow.first, now.timeIntervalSince(first.0) > 0.5 {
            progress.bytesPerSecond = Double(done - first.1) / now.timeIntervalSince(first.0)
            let left = Double(progress.totalBytes + progress.verifyTotalBytes) - Double(done)
            progress.etaSeconds = progress.bytesPerSecond > 0 ? max(0, left) / progress.bytesPerSecond : nil
        }
        let p = progress
        progressLock.unlock()
        emit(.progress(p))
    }
}

/// One read, many writes.
public enum Copier {
    public struct Output {
        public var hashes: [HashKind: String] = [:]
        public var bytes: UInt64 = 0
        public var errors: [String?] = []
        public var sourceError: String?
    }

    public static func copy(source: String, to finals: [String], kinds: [HashKind], chunk: Int = 8 << 20, modified: Date,
                            queue: DispatchQueue = .global(qos: .userInitiated), cancel: CancelFlag,
                            onBytes: @escaping (Int) -> Void) -> Output {
        var out = Output()
        out.errors = Array(repeating: nil, count: finals.count)
        let lock = NSLock()
        func fail(_ i: Int, _ msg: String) { lock.lock(); if out.errors[i] == nil { out.errors[i] = msg }; lock.unlock() }
        func failed(_ i: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return out.errors[i] != nil }

        let fd: Int32
        do { fd = try RawFile.openRead(source, noCache: true) } catch {
            out.sourceError = "\(error)"
            return out
        }
        defer { close(fd) }

        var temps = [String]()
        var fds = [Int32]()
        for (i, final) in finals.enumerated() {
            let dir = (final as NSString).deletingLastPathComponent
            let tmp = dir + "/." + (final as NSString).lastPathComponent + ".understudy-part"
            temps.append(tmp)
            do {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                RawFile.remove(tmp)
                fds.append(try RawFile.createExclusive(tmp))
            } catch {
                fds.append(-1)
                fail(i, "Could not create the file: \(error)")
            }
        }

        let md = MultiDigester(kinds)
        let bufs = [UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 4096),
                    UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 4096)]
        defer { bufs.forEach { $0.deallocate() } }
        var cur = 0
        var n: Int
        do { n = try RawFile.read(fd, bufs[0], chunk, path: source) } catch { out.sourceError = "\(error)"; n = 0 }
        while n > 0 {
            if cancel.isCancelled { out.sourceError = "Stopped"; break }
            let g = DispatchGroup()
            let b = bufs[cur]
            let count = n
            queue.async(group: g) { md.update(UnsafeRawBufferPointer(start: b, count: count)) }
            for i in fds.indices where fds[i] >= 0 && !failed(i) {
                let f = fds[i]
                let path = temps[i]
                queue.async(group: g) {
                    do { try RawFile.writeAll(f, b, count, path: path) } catch { fail(i, "Write failed: \(error)") }
                }
            }
            let next = 1 - cur
            do { n = try RawFile.read(fd, bufs[next], chunk, path: source) } catch { out.sourceError = "\(error)"; n = 0 }
            g.wait()
            out.bytes += UInt64(count)
            onBytes(count)
            cur = next
        }
        if out.sourceError == nil { out.hashes = md.finish() }

        for i in fds.indices where fds[i] >= 0 {
            let f = fds[i]
            if out.sourceError == nil && !failed(i) {
                do { try RawFile.sync(f, path: temps[i]) } catch { fail(i, "Flush to disk failed: \(error)") }
            }
            close(f)
            if out.sourceError != nil || failed(i) {
                RawFile.remove(temps[i])
                continue
            }
            RawFile.setModificationDate(temps[i], modified)
            do { try RawFile.rename(temps[i], finals[i]) } catch {
                RawFile.remove(temps[i])
                fail(i, "Could not move the finished file into place: \(error)")
            }
        }
        if out.sourceError != nil {
            for i in out.errors.indices where out.errors[i] == nil { out.errors[i] = "Source read failed" }
        }
        return out
    }
}
