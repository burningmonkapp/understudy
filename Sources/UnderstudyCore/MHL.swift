// ASC MHL v2.0 histories (https://github.com/ascmitc/mhl). Each offloaded folder on each destination
// gets an ascmhl/ folder holding numbered generation files and ascmhl_chain.xml. Directory and root
// hashes follow the reference implementation (ascmhl.hasher.DirectoryHashContext): content hash =
// hash of the children's hashes sorted as strings; structure hash = hash of the sorted
// hash(name + child hash) values.
import Foundation

public struct MHLEntry: Sendable {
    public var kind: HashKind
    public var hash: String
    public var size: UInt64?
    public var action: String
}

public struct MHLHistory: Sendable {
    /// The folder that holds ascmhl/.
    public let root: URL
    public var generationFiles: [String]
    /// Latest entry per relative path (relative to `root`).
    public var entries: [String: MHLEntry]

    public var mhlFolder: URL { root.appendingPathComponent("ascmhl") }
    public var nextSequence: Int { (generationFiles.compactMap { Int($0.prefix(4)) }.max() ?? 0) + 1 }

    public static func load(_ root: URL) -> MHLHistory? {
        let dir = root.appendingPathComponent("ascmhl")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        let gens = names.filter { $0.hasSuffix(".mhl") }.sorted()
        var entries = [String: MHLEntry]()
        for g in gens {
            guard let xml = try? String(contentsOf: dir.appendingPathComponent(g), encoding: .utf8) else { continue }
            for (rel, e) in parseHashes(xml) { entries[rel] = e }
        }
        return MHLHistory(root: root, generationFiles: gens, entries: entries)
    }

    /// Every ASC MHL history at or below `top`.
    public static func findAll(under top: URL) -> [MHLHistory] {
        var out = [MHLHistory]()
        func walk(_ dir: URL, depth: Int) {
            guard depth < 12, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
            if names.contains("ascmhl"), let h = load(dir) { out.append(h) }
            for n in names where n != "ascmhl" && !Junk.isJunk(n) {
                let u = dir.appendingPathComponent(n)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                    var st = stat()
                    if lstat(u.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK { continue }
                    walk(u, depth: depth + 1)
                }
            }
        }
        walk(top, depth: 0)
        return out
    }

    static func parseHashes(_ xml: String) -> [(String, MHLEntry)] {
        var out = [(String, MHLEntry)]()
        var rest = Substring(xml)
        while let open = rest.range(of: "<hash>") {
            guard let close = rest.range(of: "</hash>", range: open.upperBound..<rest.endIndex) else { break }
            let block = rest[open.upperBound..<close.lowerBound]
            rest = rest[close.upperBound...]
            guard let p0 = block.range(of: "<path"), let p1 = block.range(of: ">", range: p0.upperBound..<block.endIndex),
                  let p2 = block.range(of: "</path>", range: p1.upperBound..<block.endIndex) else { continue }
            let attrs = block[p0.upperBound..<p1.lowerBound]
            let path = XML.unescape(String(block[p1.upperBound..<p2.lowerBound]))
            var size: UInt64?
            if let s = attrs.range(of: "size=\"") {
                let tail = attrs[s.upperBound...]
                if let q = tail.firstIndex(of: "\"") { size = UInt64(tail[..<q]) }
            }
            let after = block[p2.upperBound...]
            for kind in HashKind.allCases {
                guard let h0 = after.range(of: "<\(kind.rawValue)") else { continue }
                guard let h1 = after.range(of: ">", range: h0.upperBound..<after.endIndex),
                      let h2 = after.range(of: "</\(kind.rawValue)>", range: h1.upperBound..<after.endIndex) else { continue }
                let a = after[h0.upperBound..<h1.lowerBound]
                var action = "original"
                if let s = a.range(of: "action=\"") {
                    let tail = a[s.upperBound...]
                    if let q = tail.firstIndex(of: "\"") { action = String(tail[..<q]) }
                }
                let hash = String(after[h1.upperBound..<h2.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                out.append((path, MHLEntry(kind: kind, hash: hash, size: size, action: action)))
                break
            }
        }
        return out
    }
}

public struct MHLFile: Sendable {
    public var relativePath: String
    public var size: UInt64
    public var modified: Date
    public var hash: String
    public var failed = false
    public init(relativePath: String, size: UInt64, modified: Date, hash: String, failed: Bool = false) {
        self.relativePath = relativePath
        self.size = size
        self.modified = modified
        self.hash = hash
        self.failed = failed
    }
}

public enum MHLWriter {
    /// Writes a new generation into `root`/ascmhl and updates the chain. Files already recorded with
    /// the same hash are written as "verified", new ones as "original", mismatches as "failed".
    /// Directory and root hashes are included only when every non-ignored file under `root` has a hash.
    @discardableResult
    public static func writeGeneration(root: URL, kind: HashKind, files: [MHLFile], process: String = "transfer",
                                       operatorName: String = "", location: String = "", date: Date = Date()) throws -> URL {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("ascmhl")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let history = MHLHistory.load(root)
        let seq = history?.nextSequence ?? 1
        let stampF = DateFormatter()
        stampF.dateFormat = "yyyy-MM-dd_HHmmss"
        stampF.timeZone = TimeZone(secondsFromGMT: 0)
        stampF.locale = Locale(identifier: "en_GB_POSIX")
        let name = String(format: "%04d_", seq) + root.lastPathComponent + "_" + stampF.string(from: date) + "Z.mhl"
        let now = Fmt.iso(date)

        // Hash lookup for directory hashes: this generation's files plus earlier records.
        var lookup = [String: String]()
        for (p, e) in history?.entries ?? [:] where e.kind == kind { lookup[p] = e.hash }
        for f in files where !f.failed { lookup[f.relativePath] = f.hash }
        let tree = DirTree.build(root: root, kind: kind, lookup: lookup)

        var x = """
        <?xml version="1.0" encoding="UTF-8"?>
        <hashlist version="2.0" xmlns="urn:ASC:MHL:v2.0">
          <creatorinfo>
            <creationdate>\(now)</creationdate>
            <hostname>\(XML.escape(Host.name))</hostname>
            <tool version="\(understudyVersion)">Understudy</tool>

        """
        if !operatorName.isEmpty { x += "    <author>\(XML.escape(operatorName))</author>\n" }
        if !location.isEmpty { x += "    <location>\(XML.escape(location))</location>\n" }
        x += """
          </creatorinfo>
          <processinfo>
            <process>\(process)</process>

        """
        if let t = tree, let r = t.dirs[""] {
            x += """
                <roothash>
                  <content>
                    <\(kind.rawValue) hashdate="\(now)">\(r.content)</\(kind.rawValue)>
                  </content>
                  <structure>
                    <\(kind.rawValue) hashdate="\(now)">\(r.structure)</\(kind.rawValue)>
                  </structure>
                </roothash>

            """
        }
        x += "    <ignore>\n"
        for p in Junk.mhlPatterns { x += "      <pattern>\(XML.escape(p))</pattern>\n" }
        x += "    </ignore>\n  </processinfo>\n  <hashes>\n"
        for f in files.sorted(by: { $0.relativePath.utf8.lexicographicallyPrecedes($1.relativePath.utf8) }) {
            var action = "original"
            if f.failed { action = "failed" } else if let prev = history?.entries[f.relativePath], prev.kind == kind {
                action = prev.hash == f.hash ? "verified" : "failed"
            }
            x += """
                <hash>
                  <path size="\(f.size)" lastmodificationdate="\(Fmt.iso(f.modified))">\(XML.escape(f.relativePath))</path>
                  <\(kind.rawValue) action="\(action)" hashdate="\(now)">\(f.hash)</\(kind.rawValue)>
                </hash>

            """
        }
        if let t = tree {
            for (rel, d) in t.dirs.sorted(by: { $0.key < $1.key }) where !rel.isEmpty {
                x += """
                    <directoryhash>
                      <path lastmodificationdate="\(Fmt.iso(d.modified))">\(XML.escape(rel))</path>
                      <content>
                        <\(kind.rawValue) hashdate="\(now)">\(d.content)</\(kind.rawValue)>
                      </content>
                      <structure>
                        <\(kind.rawValue) hashdate="\(now)">\(d.structure)</\(kind.rawValue)>
                      </structure>
                    </directoryhash>

                """
            }
        }
        x += "  </hashes>\n</hashlist>\n"
        let data = Data(x.utf8)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url, options: .withoutOverwriting)

        // Chain: keep earlier entries, add this one with the C4 of the file bytes.
        var chain = [(Int, String, String)]()
        let chainURL = dir.appendingPathComponent("ascmhl_chain.xml")
        if let old = try? String(contentsOf: chainURL, encoding: .utf8) { chain = parseChain(old) }
        chain.append((seq, name, Hashing.hash(data, .c4)))
        var c = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<ascmhldirectory xmlns=\"urn:ASC:MHL:DIRECTORY:v2.0\">\n"
        for (n, p, h) in chain {
            c += "  <hashlist sequencenr=\"\(n)\">\n    <path>\(XML.escape(p))</path>\n    <c4>\(h)</c4>\n  </hashlist>\n"
        }
        c += "</ascmhldirectory>\n"
        try Data(c.utf8).write(to: chainURL, options: .atomic)
        return url
    }

    static func parseChain(_ xml: String) -> [(Int, String, String)] {
        var out = [(Int, String, String)]()
        var rest = Substring(xml)
        while let a = rest.range(of: "<hashlist sequencenr=\"") {
            let t = rest[a.upperBound...]
            guard let q = t.firstIndex(of: "\""), let n = Int(t[..<q]),
                  let e = rest.range(of: "</hashlist>", range: a.upperBound..<rest.endIndex) else { break }
            let block = rest[a.upperBound..<e.lowerBound]
            rest = rest[e.upperBound...]
            func tag(_ name: String) -> String? {
                guard let o = block.range(of: "<\(name)>"), let c = block.range(of: "</\(name)>", range: o.upperBound..<block.endIndex) else { return nil }
                return String(block[o.upperBound..<c.lowerBound])
            }
            if let p = tag("path"), let h = tag("c4") { out.append((n, XML.unescape(p), h)) }
        }
        return out
    }
}

/// Directory hash computation over a real folder, using known file hashes.
struct DirTree {
    struct Dir { var content: String; var structure: String; var modified: Date }
    var dirs: [String: Dir]

    /// nil if any file under root is missing from `lookup`.
    static func build(root: URL, kind: HashKind, lookup: [String: String]) -> DirTree? {
        var dirs = [String: Dir]()
        var missing = false
        func visit(_ rel: String) -> Dir? {
            let path = rel.isEmpty ? root.path : root.path + "/" + rel
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
            var contents = [String]()
            var structures = [String]()
            for name in names.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
                if Junk.isJunk(name) || name == "ascmhl" { continue }
                let r = rel.isEmpty ? name : rel + "/" + name
                var st = stat()
                guard lstat(root.path + "/" + r, &st) == 0 else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFDIR {
                    guard let d = visit(r) else { return nil }
                    contents.append(d.content)
                    structures.append(Hashing.hash(Data(name.utf8) + Data(Hashing.bytes(of: d.structure, kind)), kind))
                } else if mode == S_IFREG {
                    guard let h = lookup[r] else { missing = true; return nil }
                    contents.append(h)
                    structures.append(Hashing.hash(Data(name.utf8) + Data(Hashing.bytes(of: h, kind)), kind))
                }
            }
            let d = Dir(content: hashOfList(contents, kind), structure: hashOfList(structures, kind), modified: mtime(path))
            dirs[rel] = d
            return d
        }
        guard visit("") != nil, !missing else { return nil }
        return DirTree(dirs: dirs)
    }

    static func hashOfList(_ list: [String], _ kind: HashKind) -> String {
        let d = Hashing.digester(kind)
        for s in list.sorted() { d.update(Hashing.bytes(of: s, kind)) }
        return d.finish()
    }

    static func mtime(_ path: String) -> Date {
        let a = try? FileManager.default.attributesOfItem(atPath: path)
        return (a?[.modificationDate] as? Date) ?? Date()
    }
}

enum XML {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

public enum Host {
    /// The machine's name from gethostname(): local only. (ProcessInfo.hostName does a network
    /// lookup, which stalls for ~30 s offline and makes macOS ask for local-network permission.)
    public static let name: String = {
        var buf = [CChar](repeating: 0, count: 256)
        guard gethostname(&buf, buf.count) == 0 else { return "unknown" }
        let n = String(cString: buf)
        return n.isEmpty ? "unknown" : n
    }()
}
