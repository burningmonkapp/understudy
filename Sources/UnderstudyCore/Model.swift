import Foundation

public let understudyVersion = "0.1.0"

public enum DestinationRole: String, Codable, CaseIterable, Sendable {
    case master, client, shuttle, backup
    public var label: String { rawValue.uppercased() }
}

public struct Destination: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var root: URL
    public var role: DestinationRole
    public init(id: UUID = UUID(), name: String, root: URL, role: DestinationRole) {
        self.id = id
        self.name = name
        self.root = root
        self.role = role
    }
}

public struct OffloadSpec: Codable, Sendable {
    public var id = UUID()
    public var project: String = ""
    public var day: Int? = nil
    public var operatorName: String = ""
    public var sources: [URL]
    public var destinations: [Destination]
    /// The first is the primary hash: it goes into the ASC MHL and drives verification.
    public var hashes: [HashKind] = [.xxh64]
    public var verifyDestinations = true
    /// Re-read the source after copying and compare (catches a card that read differently twice).
    public var verifySource = false
    /// Folder each source lands in, under each destination root. Tokens: {source} {project} {day} {date}.
    public var folderTemplate = "{source}"
    public var writeMHL = true
    /// Check the destinations are mirrors of each other before starting and after finishing.
    public var mirrorCheck = true

    public init(sources: [URL], destinations: [Destination]) {
        self.sources = sources
        self.destinations = destinations
    }

    public var primaryHash: HashKind { hashes.first ?? .xxh64 }

    public func folder(for source: URL, date: Date = Date()) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.locale = Locale(identifier: "en_GB_POSIX")
        var s = folderTemplate
        s = s.replacingOccurrences(of: "{source}", with: source.lastPathComponent)
        s = s.replacingOccurrences(of: "{project}", with: project.isEmpty ? "PROJECT" : project)
        s = s.replacingOccurrences(of: "{day}", with: day.map { String(format: "DAY_%02d", $0) } ?? "DAY")
        s = s.replacingOccurrences(of: "{date}", with: df.string(from: date))
        let parts = s.split(separator: "/").map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return parts.joined(separator: "/")
    }
}

public enum FileStatus: String, Codable, Sendable {
    case verified        // copied, re-read from the destination and the checksum matched
    case copied          // copied, not re-read (verification off)
    case alreadyPresent  // was already on the destination and its checksum matched the source
    case failed          // copy or verification failed
    case conflict        // a different file with the same name was already there; left untouched
}

public struct DestFileResult: Codable, Sendable {
    public var status: FileStatus
    public var hash: String?
    public var error: String?
}

public struct FileRecord: Codable, Sendable {
    public var source: String            // source folder name (card)
    public var relativePath: String      // path inside the source
    public var destinationPath: String   // path under each destination root
    public var size: UInt64
    public var modified: Date
    public var hashes: [String: String]  // HashKind raw value -> digest of the source read
    public var sourceVerified: Bool?
    public var destinations: [String: DestFileResult]  // destination id -> result
    public var media: MediaInfo?

    public var ok: Bool { destinations.values.allSatisfy { $0.status == .verified || $0.status == .copied || $0.status == .alreadyPresent } }
}

public struct MediaInfo: Codable, Sendable {
    public var kind: String              // "video", "audio", "image", "sidecar"
    public var codec: String?
    public var width: Int?
    public var height: Int?
    public var fps: Double?
    public var duration: Double?
    public var timecode: String?
    public var sampleRate: Int?
    public var channels: Int?
    public var bitDepth: Int?
    public var thumbnailJPEGBase64: String?
    public init(kind: String) { self.kind = kind }
}

public struct SourceRecord: Codable, Sendable {
    public var name: String
    public var path: String
    public var files: Int
    public var bytes: UInt64
    public var codex: CodexInfo?
}

public struct DestinationRecord: Codable, Sendable {
    public var destination: Destination
    public var freeBefore: UInt64?
    public var freeAfter: UInt64?
    public var mhlFiles: [String]
    public var failures: Int
}

public struct OffloadRecord: Codable, Sendable {
    public var spec: OffloadSpec
    public var started: Date
    public var finished: Date
    public var host: String
    public var appVersion: String
    public var sources: [SourceRecord]
    public var destinations: [DestinationRecord]
    public var files: [FileRecord]
    public var warnings: [String]
    public var mirrorBefore: MirrorReport?
    public var mirrorAfter: MirrorReport?
    public var cancelled: Bool
    /// Seconds spent copying and checking (excludes scanning, waiting on prompts, reports).
    public var copySeconds: Double? = nil

    public var totalBytes: UInt64 { files.reduce(0) { $0 + $1.size } }
    public var failedFiles: [FileRecord] { files.filter { !$0.ok } }
    public var ok: Bool { !cancelled && failedFiles.isEmpty && files.allSatisfy { $0.sourceVerified != false } }
    public var seconds: Double { max(0.001, finished.timeIntervalSince(started)) }
}

/// Files that never get copied, hashed or compared: Finder, Spotlight and Trash leftovers.
public enum Junk {
    public static let names: Set<String> = [".DS_Store", ".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems",
                                            ".DocumentRevisions-V100", ".apdisk", ".VolumeIcon.icns", "Icon\r",
                                            ".codexvfs", "$RECYCLE.BIN", "System Volume Information"]
    /// Patterns written into the ASC MHL ignore list so the reference tool skips the same things.
    public static let mhlPatterns = [".DS_Store", "ascmhl", "ascmhl/", "._*", ".Spotlight-V100", ".Trashes", ".fseventsd",
                                     ".TemporaryItems", ".DocumentRevisions-V100", ".apdisk", ".codexvfs", "*.understudy-part"]
    public static func isJunk(_ name: String) -> Bool {
        names.contains(name) || name.hasPrefix("._") || name.hasSuffix(".understudy-part")
    }
}

public struct ScannedFile: Sendable {
    public var relativePath: String
    public var size: UInt64
    public var modified: Date
}

public enum Scanner {
    /// Every file under `root` (no symlinks followed), sorted by path. Skips junk and,
    /// unless `includeMHL`, the ascmhl folders.
    public static func files(under root: URL, includeMHL: Bool = false) -> [ScannedFile] {
        var out = [ScannedFile]()
        walk(root.path, "", includeMHL: includeMHL, into: &out)
        return out.sorted { $0.relativePath < $1.relativePath }
    }

    private static func walk(_ base: String, _ rel: String, includeMHL: Bool, into out: inout [ScannedFile]) {
        let dir = rel.isEmpty ? base : base + "/" + rel
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
        for name in names.sorted() {
            if Junk.isJunk(name) { continue }
            if !includeMHL && name == "ascmhl" { continue }
            let r = rel.isEmpty ? name : rel + "/" + name
            let full = base + "/" + r
            var st = stat()
            guard lstat(full, &st) == 0 else { continue }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFDIR {
                walk(base, r, includeMHL: includeMHL, into: &out)
            } else if mode == S_IFREG {
                #if canImport(Darwin)
                let t = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
                #else
                let t = Double(st.st_mtim.tv_sec) + Double(st.st_mtim.tv_nsec) / 1e9
                #endif
                out.append(ScannedFile(relativePath: r, size: UInt64(st.st_size), modified: Date(timeIntervalSince1970: t)))
            }
        }
    }
}

public enum Fmt {
    public static func bytes(_ b: UInt64) -> String {
        let u = ["B", "KB", "MB", "GB", "TB", "PB"]
        var v = Double(b)
        var i = 0
        while v >= 1000 && i < u.count - 1 { v /= 1000; i += 1 }
        return i == 0 ? "\(b) B" : String(format: v >= 100 ? "%.0f %@" : "%.1f %@", v, u[i])
    }
    public static func rate(_ bps: Double) -> String { bytes(UInt64(max(0, bps))) + "/s" }
    public static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        if t >= 3600 { return String(format: "%dh %02dm", t / 3600, (t % 3600) / 60) }
        if t >= 60 { return String(format: "%dm %02ds", t / 60, t % 60) }
        return "\(t)s"
    }
    public static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f.string(from: d).replacingOccurrences(of: "Z", with: "+00:00")
    }
    public static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_GB_POSIX")
        return f.string(from: d)
    }
}
