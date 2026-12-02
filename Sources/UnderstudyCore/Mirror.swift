// MIRROR CHECK: are these drives exact copies of each other?
//
// Every file on every drive is matched by path. Anything that is on some drives but not all,
// differs in size, or (deep check) differs in content is a break in the mirror. Each file is also
// looked up in the ASC MHL histories on its own drive, which tells us whether Understudy wrote it
// there: a file on one drive with no MHL record is the "copied there by hand" case (sound rushes
// dropped on a client drive instead of the master), and is reported as such.
import Foundation

public struct MirrorMember: Codable, Hashable, Sendable {
    public var name: String
    public var root: URL
    public var role: DestinationRole
    public init(name: String, root: URL, role: DestinationRole = .client) {
        self.name = name
        self.root = root
        self.role = role
    }
}

public enum MirrorIssueKind: String, Codable, Sendable {
    case missing              // on some drives, not on others
    case sizeMismatch         // on every drive, sizes differ
    case contentMismatch      // on every drive, same size, different checksum (deep check)
    case changedSinceOffload  // checksum no longer matches the ASC MHL record on that drive (deep check)
    case untracked            // identical everywhere, but no ASC MHL record (copied outside Understudy)
}

public struct MirrorIssue: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var kind: MirrorIssueKind
    /// A file, or a folder when a whole folder is missing from some drives.
    public var path: String
    public var isFolder = false
    public var fileCount = 1
    public var bytes: UInt64 = 0
    public var files: [String] = []       // relative paths covered (for folders)
    public var presentOn: [String] = []
    public var missingFrom: [String] = []
    public var untrackedOn: [String] = []
    public var sizes: [String: UInt64] = [:]
    public var hashes: [String: String] = [:]
    public var alsoFoundAt: [String: String] = [:]
    public var headline = ""
    public var detail = ""

    /// true = the drives are not mirrors; false = worth a look but the copies agree.
    public var breaksMirror: Bool { kind != .untracked }
}

public struct MemberStat: Codable, Sendable {
    public var name: String
    public var files: Int
    public var bytes: UInt64
    public var tracked: Int
    public var reachable: Bool
}

public struct MirrorReport: Codable, Sendable {
    public var members: [MirrorMember]
    public var stats: [MemberStat]
    public var deep: Bool
    public var started: Date
    public var seconds: Double
    public var filesCompared: Int
    public var issues: [MirrorIssue]

    public var breaks: [MirrorIssue] { issues.filter { $0.breaksMirror } }
    public var isMirrored: Bool { breaks.isEmpty && stats.allSatisfy { $0.reachable } }

    public var summaryLine: String {
        if isMirrored {
            let u = issues.filter { $0.kind == .untracked }.reduce(0) { $0 + $1.fileCount }
            return "\(members.count) drives match, \(filesCompared) files" + (u > 0 ? "; \(u) not in any ASC MHL" : "")
        }
        var parts = [String]()
        let unreachable = stats.filter { !$0.reachable }.map { $0.name }
        if !unreachable.isEmpty { parts.append("not reachable: " + unreachable.joined(separator: ", ")) }
        let missing = breaks.filter { $0.kind == .missing }.reduce(0) { $0 + $1.fileCount }
        if missing > 0 { parts.append("\(missing) file\(missing == 1 ? "" : "s") not on every drive") }
        let size = breaks.filter { $0.kind == .sizeMismatch }.count
        if size > 0 { parts.append("\(size) size mismatch\(size == 1 ? "" : "es")") }
        let content = breaks.filter { $0.kind == .contentMismatch || $0.kind == .changedSinceOffload }.count
        if content > 0 { parts.append("\(content) checksum mismatch\(content == 1 ? "" : "es")") }
        return parts.joined(separator: ", ")
    }
}

public enum MirrorCheck {
    struct Side {
        var files: [String: ScannedFile] = [:]
        var tracked: [String: MHLEntry] = [:]
        var dirs: Set<String> = []
        var byNameSize: [String: [String]] = [:]
        var reachable = true
    }

    /// Compares the drives. `deep` reads every file (in parallel across drives) and compares checksums.
    public static func run(members: [MirrorMember], deep: Bool, cancel: CancelFlag = CancelFlag(),
                           onBytes: ((Int) -> Void)? = nil) -> MirrorReport {
        let started = Date()
        var sides = [Side](repeating: Side(), count: members.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: members.count) { i in
            var s = Side()
            let root = members[i].root
            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir) || !isDir.boolValue {
                s.reachable = false
            } else {
                for f in Scanner.files(under: root) {
                    s.files[f.relativePath] = f
                    var d = (f.relativePath as NSString).deletingLastPathComponent
                    while !d.isEmpty { if !s.dirs.insert(d).inserted { break }; d = (d as NSString).deletingLastPathComponent }
                    s.byNameSize[(f.relativePath as NSString).lastPathComponent + "#\(f.size)", default: []].append(f.relativePath)
                }
                for h in MHLHistory.findAll(under: root) {
                    let prefix = String(h.root.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count))
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    for (p, e) in h.entries where e.action != "failed" {
                        s.tracked[prefix.isEmpty ? p : prefix + "/" + p] = e
                    }
                }
            }
            lock.lock(); sides[i] = s; lock.unlock()
        }

        // Deep: hash everything, one thread per drive.
        var actual = [[String: [HashKind: String]]](repeating: [:], count: members.count)
        if deep {
            DispatchQueue.concurrentPerform(iterations: members.count) { i in
                var m = [String: [HashKind: String]]()
                for (p, _) in sides[i].files.sorted(by: { $0.key < $1.key }) {
                    if cancel.isCancelled { break }
                    var kinds: [HashKind] = [.xxh64]
                    if let t = sides[i].tracked[p], t.kind != .xxh64 { kinds.append(t.kind) }
                    if let r = try? FileHasher.hash(members[i].root.appendingPathComponent(p), kinds: kinds, progress: onBytes) {
                        m[p] = r.digests
                    }
                }
                lock.lock(); actual[i] = m; lock.unlock()
            }
        }

        let names = members.map { $0.name }
        let reachable = members.indices.filter { sides[$0].reachable }
        var all = Set<String>()
        for i in reachable { all.formUnion(sides[i].files.keys) }
        var issues = [MirrorIssue]()
        var missingFiles = [MirrorIssue]()

        for p in all.sorted() {
            let present = reachable.filter { sides[$0].files[p] != nil }
            let untracked = present.filter { sides[$0].tracked[p] == nil }
            var sizes = [String: UInt64]()
            for i in present { sizes[names[i]] = sides[i].files[p]!.size }

            if present.count < reachable.count {
                let missing = reachable.filter { sides[$0].files[p] == nil }
                var iss = MirrorIssue(kind: .missing, path: p)
                iss.bytes = sizes.values.max() ?? 0
                iss.files = [p]
                iss.presentOn = present.map { names[$0] }
                iss.missingFrom = missing.map { names[$0] }
                iss.untrackedOn = untracked.map { names[$0] }
                iss.sizes = sizes
                let key = (p as NSString).lastPathComponent + "#\(sizes.values.first ?? 0)"
                for m in missing {
                    if let other = sides[m].byNameSize[key]?.first { iss.alsoFoundAt[names[m]] = other }
                }
                missingFiles.append(iss)
                continue
            }

            if Set(sizes.values).count > 1 {
                var iss = MirrorIssue(kind: .sizeMismatch, path: p)
                iss.presentOn = present.map { names[$0] }
                iss.sizes = sizes
                iss.bytes = sizes.values.max() ?? 0
                iss.untrackedOn = untracked.map { names[$0] }
                // Which copy agrees with what Understudy wrote?
                let bad = present.filter { i in
                    if let t = sides[i].tracked[p], let s = t.size { return s != sides[i].files[p]!.size }
                    return false
                }
                iss.headline = "\(p): different sizes: " + present.map { "\(names[$0]) \(Fmt.bytes(sizes[names[$0]]!))" }.joined(separator: ", ")
                iss.detail = bad.isEmpty
                    ? "The copies are not the same file. Check which one is right before using either."
                    : "Doesn't match its offload record on " + bad.map { names[$0] }.joined(separator: ", ") + ": that copy changed or was cut short after the offload."
                issues.append(iss)
                continue
            }

            if deep {
                var hs = [String: String]()
                for i in present { if let h = actual[i][p]?[.xxh64] { hs[names[i]] = h } }
                var changed = [Int]()
                for i in present {
                    if let t = sides[i].tracked[p], let h = actual[i][p]?[t.kind], h != t.hash { changed.append(i) }
                }
                if !changed.isEmpty {
                    var iss = MirrorIssue(kind: .changedSinceOffload, path: p)
                    iss.presentOn = present.map { names[$0] }
                    iss.hashes = hs
                    iss.sizes = sizes
                    iss.bytes = sizes.values.max() ?? 0
                    iss.headline = "\(p): changed since offload on " + changed.map { names[$0] }.joined(separator: ", ")
                    iss.detail = "The checksum no longer matches the ASC MHL record written at offload. That copy is damaged or was overwritten; the others still match their records."
                    issues.append(iss)
                    continue
                }
                if Set(hs.values).count > 1 {
                    var iss = MirrorIssue(kind: .contentMismatch, path: p)
                    iss.presentOn = present.map { names[$0] }
                    iss.hashes = hs
                    iss.sizes = sizes
                    iss.bytes = sizes.values.max() ?? 0
                    iss.untrackedOn = untracked.map { names[$0] }
                    iss.headline = "\(p): same size, different content on " + present.map { names[$0] }.joined(separator: ", ")
                    iss.detail = "No offload record says which copy is right. Compare against the camera card or another backup."
                    issues.append(iss)
                    continue
                }
            }

            if !untracked.isEmpty {
                var iss = MirrorIssue(kind: .untracked, path: p)
                iss.presentOn = present.map { names[$0] }
                iss.untrackedOn = untracked.map { names[$0] }
                iss.sizes = sizes
                iss.bytes = sizes.values.max() ?? 0
                iss.files = [p]
                issues.append(iss)
            }
        }

        issues.append(contentsOf: groupMissing(missingFiles, sides: sides, reachable: reachable, names: names))
        issues = groupUntracked(issues)

        let stats = members.indices.map { i in
            MemberStat(name: names[i], files: sides[i].files.count, bytes: sides[i].files.values.reduce(0) { $0 + $1.size },
                       tracked: sides[i].files.keys.filter { sides[i].tracked[$0] != nil }.count, reachable: sides[i].reachable)
        }
        issues.sort { a, b in
            if a.breaksMirror != b.breaksMirror { return a.breaksMirror }
            return a.path < b.path
        }
        return MirrorReport(members: members, stats: stats, deep: deep, started: started,
                            seconds: Date().timeIntervalSince(started), filesCompared: all.count, issues: issues)
    }

    /// Collapses missing files into the highest folder that is entirely absent from the same drives.
    static func groupMissing(_ list: [MirrorIssue], sides: [Side], reachable: [Int], names: [String]) -> [MirrorIssue] {
        var groups = [String: MirrorIssue]()
        var order = [String]()
        for iss in list {
            let missingIdx = reachable.filter { iss.missingFrom.contains(names[$0]) }
            // Walk up while the folder is absent on every drive the file is missing from.
            var top = ""
            var d = (iss.path as NSString).deletingLastPathComponent
            while !d.isEmpty && missingIdx.allSatisfy({ !sides[$0].dirs.contains(d) }) {
                top = d
                d = (d as NSString).deletingLastPathComponent
            }
            let key = (top.isEmpty ? "f:" + iss.path : "d:" + top) + "|" + iss.presentOn.joined(separator: ",") + "|" + iss.untrackedOn.joined(separator: ",")
            if var g = groups[key] {
                g.fileCount += 1
                g.bytes += iss.bytes
                g.files.append(iss.path)
                for (k, v) in iss.alsoFoundAt where g.alsoFoundAt[k] == nil { g.alsoFoundAt[k] = v }
                groups[key] = g
            } else {
                var g = iss
                if !top.isEmpty { g.path = top; g.isFolder = true }
                groups[key] = g
                order.append(key)
            }
        }
        return order.map { key in
            var g = groups[key]!
            let what = g.isFolder ? "Folder \(g.path) (\(g.fileCount) file\(g.fileCount == 1 ? "" : "s"), \(Fmt.bytes(g.bytes)))" : g.path
            g.headline = "\(what): only on \(g.presentOn.joined(separator: ", ")), not on \(g.missingFrom.joined(separator: ", "))"
            let trackedOn = g.presentOn.filter { !g.untrackedOn.contains($0) }
            var lines = [String]()
            if !g.untrackedOn.isEmpty && trackedOn.isEmpty {
                lines.append("Not written by Understudy: there's no ASC MHL record of it on \(g.untrackedOn.joined(separator: ", ")). It was copied there some other way, and never reached \(g.missingFrom.joined(separator: ", ")).")
            } else if !trackedOn.isEmpty {
                lines.append("Understudy wrote it to \(trackedOn.joined(separator: ", ")). It has since gone from \(g.missingFrom.joined(separator: ", ")): deleted, moved, or that drive missed an offload.")
            }
            for (m, p) in g.alsoFoundAt.sorted(by: { $0.key < $1.key }) {
                lines.append("A file with the same name and size is on \(m) at \(p): moved or renamed?")
            }
            g.detail = lines.joined(separator: " ")
            return g
        }
    }

    /// Folds untracked files into one entry per top-level folder so the list stays readable.
    static func groupUntracked(_ list: [MirrorIssue]) -> [MirrorIssue] {
        var out = [MirrorIssue]()
        var groups = [String: MirrorIssue]()
        var order = [String]()
        for iss in list {
            guard iss.kind == .untracked else { out.append(iss); continue }
            let top = iss.path.split(separator: "/").first.map(String.init) ?? iss.path
            let isFolder = iss.path.contains("/")
            let key = top + "|" + iss.untrackedOn.joined(separator: ",")
            if var g = groups[key] {
                g.fileCount += 1
                g.bytes += iss.bytes
                g.files.append(contentsOf: iss.files)
                groups[key] = g
            } else {
                var g = iss
                if isFolder { g.path = top; g.isFolder = true }
                groups[key] = g
                order.append(key)
            }
        }
        for key in order {
            var g = groups[key]!
            let what = g.isFolder ? "Folder \(g.path) (\(g.fileCount) file\(g.fileCount == 1 ? "" : "s"), \(Fmt.bytes(g.bytes)))" : g.path
            g.headline = "\(what): identical on every drive, no offload record on \(g.untrackedOn.joined(separator: ", "))"
            g.detail = "The copies agree, but no ASC MHL says they were checked against a source. Seal them with a deep check if they're meant to be there."
            out.append(g)
        }
        return out
    }
}

// MARK: Repair

public struct RepairResult: Sendable {
    public var copied: [String] = []
    public var failed: [(String, String)] = []
    public var mhlWritten: [String] = []
}

public enum MirrorRepair {
    /// Copies a missing file or folder from `from` onto every drive it's missing from, verified, and records
    /// it in ASC MHL on every drive involved (including `from` when it had no record there), so the next
    /// check comes back clean and tracked.
    public static func copyMissing(_ issue: MirrorIssue, from: MirrorMember, to targets: [MirrorMember], kind: HashKind = .xxh64,
                                   operatorName: String = "", cancel: CancelFlag = CancelFlag(),
                                   onBytes: @escaping (Int) -> Void = { _ in }) -> RepairResult {
        var result = RepairResult()
        var recorded = [URL: [MHLFile]]()  // history root -> files to record
        for rel in issue.files.isEmpty ? [issue.path] : issue.files {
            if cancel.isCancelled { break }
            let src = from.root.appendingPathComponent(rel)
            var st = stat()
            guard lstat(src.path, &st) == 0 else { result.failed.append((rel, "Not on \(from.name) any more")); continue }
            let mtime = (try? FileManager.default.attributesOfItem(atPath: src.path))?[.modificationDate] as? Date ?? Date()
            let finals = targets.map { $0.root.appendingPathComponent(rel).path }
            if let clash = finals.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                result.failed.append((rel, "Something is already at \(clash). Left untouched."))
                continue
            }
            let out = Copier.copy(source: src.path, to: finals, kinds: [kind], modified: mtime, cancel: cancel, onBytes: onBytes)
            guard out.sourceError == nil, let want = out.hashes[kind] else {
                result.failed.append((rel, out.sourceError ?? "copy failed"))
                continue
            }
            var allGood = true
            for (i, p) in finals.enumerated() {
                if let e = out.errors[i] { result.failed.append((rel, "\(targets[i].name): \(e)")); allGood = false; continue }
                let got = try? FileHasher.hash(URL(fileURLWithPath: p), kinds: [kind])
                if got?.digests[kind] != want {
                    result.failed.append((rel, "\(targets[i].name): checksum mismatch on read-back"))
                    allGood = false
                }
            }
            guard allGood else { continue }
            result.copied.append(rel)
            for m in targets + [from] {
                let hroot = historyRoot(for: rel, in: m, issue: issue)
                let inner = String(m.root.appendingPathComponent(rel).standardizedFileURL.path.dropFirst(hroot.standardizedFileURL.path.count + 1))
                if m == from, let h = MHLHistory.load(hroot), h.entries[inner] != nil { continue }
                recorded[hroot, default: []].append(MHLFile(relativePath: inner, size: out.bytes, modified: mtime, hash: want))
            }
        }
        for (root, files) in recorded {
            if let u = try? MHLWriter.writeGeneration(root: root, kind: kind, files: files, process: "transfer", operatorName: operatorName) {
                result.mhlWritten.append(u.path)
            }
        }
        return result
    }

    /// The deepest existing ASC MHL history above the file on that drive, or a new one at the
    /// missing folder (or the file's folder).
    static func historyRoot(for rel: String, in m: MirrorMember, issue: MirrorIssue) -> URL {
        var d = (rel as NSString).deletingLastPathComponent
        while !d.isEmpty {
            if FileManager.default.fileExists(atPath: m.root.appendingPathComponent(d).appendingPathComponent("ascmhl").path) {
                return m.root.appendingPathComponent(d)
            }
            d = (d as NSString).deletingLastPathComponent
        }
        if FileManager.default.fileExists(atPath: m.root.appendingPathComponent("ascmhl").path) { return m.root }
        if issue.isFolder { return m.root.appendingPathComponent(issue.path) }
        let parent = (rel as NSString).deletingLastPathComponent
        return parent.isEmpty ? m.root : m.root.appendingPathComponent(parent)
    }

    /// Records files that are identical everywhere but untracked (after a deep check confirmed it).
    public static func seal(_ issue: MirrorIssue, members: [MirrorMember], kind: HashKind = .xxh64, operatorName: String = "") -> RepairResult {
        var result = RepairResult()
        var recorded = [URL: [MHLFile]]()
        for rel in issue.files {
            var hashes = Set<String>()
            var per = [(MirrorMember, UInt64, Date, String)]()
            for m in members {
                let u = m.root.appendingPathComponent(rel)
                guard let r = try? FileHasher.hash(u, kinds: [kind]), let h = r.digests[kind] else { continue }
                let mt = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date ?? Date()
                hashes.insert(h)
                per.append((m, r.bytes, mt, h))
            }
            guard per.count == members.count, hashes.count == 1 else { result.failed.append((rel, "Copies differ; not sealed")); continue }
            for (m, size, mt, h) in per where issue.untrackedOn.contains(m.name) {
                let hroot = historyRoot(for: rel, in: m, issue: issue)
                let inner = String(m.root.appendingPathComponent(rel).standardizedFileURL.path.dropFirst(hroot.standardizedFileURL.path.count + 1))
                recorded[hroot, default: []].append(MHLFile(relativePath: inner, size: size, modified: mt, hash: h))
            }
            result.copied.append(rel)
        }
        for (root, files) in recorded {
            if let u = try? MHLWriter.writeGeneration(root: root, kind: kind, files: files, process: "in-place", operatorName: operatorName) {
                result.mhlWritten.append(u.path)
            }
        }
        return result
    }
}
