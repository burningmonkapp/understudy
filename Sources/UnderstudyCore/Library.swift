import Foundation

/// Offload and mirror-check records kept by the app (one JSON per run) plus their HTML reports.
public final class RecordLibrary: @unchecked Sendable {
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    public static var standard: RecordLibrary {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return RecordLibrary(folder: base.appendingPathComponent("Understudy/Records"))
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HHmmss"
        f.locale = Locale(identifier: "en_GB_POSIX")
        return f.string(from: d)
    }

    static func safe(_ s: String) -> String {
        String(s.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }).prefix(60).description
    }

    /// Saves the record and its HTML report; returns the report's URL.
    @discardableResult
    public func save(_ r: OffloadRecord) -> URL {
        let base = Self.stamp(r.started) + "_" + Self.safe(r.sources.map { $0.name }.joined(separator: "+"))
        let json = folder.appendingPathComponent(base + ".offload.json")
        let html = folder.appendingPathComponent(base + ".html")
        try? Self.encoder().encode(r).write(to: json)
        try? Data(Report.offloadHTML(r).utf8).write(to: html)
        return html
    }

    @discardableResult
    public func save(_ m: MirrorReport, project: String = "") -> URL {
        let base = Self.stamp(m.started) + "_mirror_" + Self.safe(m.members.map { $0.name }.joined(separator: "+"))
        try? Self.encoder().encode(m).write(to: folder.appendingPathComponent(base + ".mirror.json"))
        let html = folder.appendingPathComponent(base + ".html")
        try? Data(Report.mirrorHTML(m, project: project).utf8).write(to: html)
        return html
    }

    public func offloads() -> [OffloadRecord] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".offload.json") }.sorted().reversed().compactMap {
            guard let d = try? Data(contentsOf: folder.appendingPathComponent($0)) else { return nil }
            return try? Self.decoder().decode(OffloadRecord.self, from: d)
        }
    }

    public func reportURL(for r: OffloadRecord) -> URL {
        folder.appendingPathComponent(Self.stamp(r.started) + "_" + Self.safe(r.sources.map { $0.name }.joined(separator: "+")) + ".html")
    }
}
