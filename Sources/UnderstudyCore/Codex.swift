// CODEX media, per the CODEX developer guide ("Working with CODEX Media",
// help.codex.online/content/developer-guides):
//  - CODEX Platform presents Capture/Compact Drives as a virtual file system (VFS).
//  - HDE files (.arx, and ALEXA 35 HDE .mxf) are listed as 0 bytes: read every file to end of file.
//  - Size estimates are in extended attributes: codex.decodedSize, codex.estimatedHDESize
//    (a conservative 75% of the original; real HDE output is variable, typically about 60%).
//  - The hidden .codexvfs file at the volume root keeps changing its modification time while
//    the VFS builds; once it stops changing (checks at least 2 s apart) the volume is ready.
//  - Checksum errors are logged per VFS session in /Library/Logs/Codex/vfs/ as "CRC ERROR:" lines.
//  - For Compact Drive MXF/ARRIRAW the HDE files appear on a separate volume with an "_hde" suffix.
import Foundation

public struct CodexInfo: Codable, Sendable {
    public var isVFS: Bool
    public var isHDEVolume: Bool
    public var label: String?
    public var mediaID: String?
    public var zeroSizeFiles: Int
    public var estimatedBytes: UInt64?
    public var decodedBytes: UInt64?
    public var crcErrors: [String]
}

public enum Codex {
    public static func isVFS(_ root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(".codexvfs").path)
    }

    static func mtime(_ path: String) -> Double? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        #if canImport(Darwin)
        return Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        #else
        return Double(st.st_mtim.tv_sec) + Double(st.st_mtim.tv_nsec) / 1e9
        #endif
    }

    /// Blocks until .codexvfs stops changing. `interval` is 2 s per the guide (shorter in tests).
    /// Returns false if cancelled or if it never settles within `timeout`.
    public static func waitUntilBuilt(_ root: URL, interval: Double = 2.0, timeout: Double = 900,
                                      cancelled: () -> Bool = { false }) -> Bool {
        let f = root.appendingPathComponent(".codexvfs").path
        let start = Date()
        var last = mtime(f)
        while Date().timeIntervalSince(start) < timeout {
            if cancelled() { return false }
            Thread.sleep(forTimeInterval: interval)
            let now = mtime(f)
            if now == last { return true }
            last = now
        }
        return false
    }

    /// Reads the label and media ID lines from .codexvfs when they are there (format not documented,
    /// so this only picks up "key: value" or "key=value" lines and never fails).
    static func vfsFields(_ root: URL) -> (label: String?, media: String?) {
        guard let s = try? String(contentsOf: root.appendingPathComponent(".codexvfs"), encoding: .utf8) else { return (nil, nil) }
        var label: String?
        var media: String?
        for line in s.split(whereSeparator: \.isNewline) {
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == ":" || $0 == "=" })
            guard parts.count == 2 else { continue }
            let k = parts[0].lowercased().trimmingCharacters(in: .whitespaces)
            let v = parts[1].trimmingCharacters(in: .whitespaces)
            if k.contains("label") { label = v }
            if k.contains("media") && k.contains("id") { media = v }
        }
        return (label, media)
    }

    public static func info(_ root: URL, files: [ScannedFile]) -> CodexInfo? {
        guard isVFS(root) || root.lastPathComponent.lowercased().hasSuffix("_hde") else { return nil }
        var est: UInt64 = 0
        var dec: UInt64 = 0
        var haveEst = false
        var zero = 0
        for f in files where f.size == 0 {
            zero += 1
            let p = root.appendingPathComponent(f.relativePath).path
            if let e = RawFile.xattr(p, "codex.estimatedHDESize").flatMap(UInt64.init) { est += e; haveEst = true }
            if let d = RawFile.xattr(p, "codex.decodedSize").flatMap(UInt64.init) { dec += d }
        }
        let known = files.reduce(UInt64(0)) { $0 + $1.size }
        let fields = vfsFields(root)
        return CodexInfo(isVFS: isVFS(root), isHDEVolume: root.lastPathComponent.lowercased().hasSuffix("_hde"),
                         label: fields.label, mediaID: fields.media, zeroSizeFiles: zero,
                         estimatedBytes: haveEst ? known + est : nil, decodedBytes: dec > 0 ? known + dec : nil, crcErrors: [])
    }

    /// "CRC ERROR:" lines from VFS session logs written since `since`.
    public static func crcErrors(since: Date, logDir: String = "/Library/Logs/Codex/vfs") -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: logDir) else { return [] }
        var out = [String]()
        for n in names {
            let p = logDir + "/" + n
            guard let t = mtime(p), t >= since.timeIntervalSince1970 - 5,
                  let s = try? String(contentsOfFile: p, encoding: .utf8) else { continue }
            for line in s.split(whereSeparator: \.isNewline) where line.contains("CRC ERROR:") {
                out.append(String(line).trimmingCharacters(in: .whitespaces))
            }
        }
        return out
    }
}
