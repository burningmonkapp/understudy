// Media details that need no Apple frameworks: file kind by extension, and Broadcast WAV
// (format chunk plus the bext time reference, shown as samples since midnight -> timecode).
// The Mac app adds an AVFoundation probe for QuickTime/MP4/MXF clips and thumbnails.
import Foundation

public enum MediaProbe {
    static let video: Set<String> = ["mov", "mp4", "mxf", "r3d", "braw", "ari", "arx", "crm", "mts", "m2ts", "avi", "dng", "nev", "cine"]
    static let audio: Set<String> = ["wav", "bwf", "aif", "aiff", "mp3", "m4a", "flac"]
    static let image: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff", "exr", "dpx", "heic"]

    public static func kind(of url: URL) -> String {
        let e = url.pathExtension.lowercased()
        if video.contains(e) { return "video" }
        if audio.contains(e) { return "audio" }
        if image.contains(e) { return "image" }
        return "sidecar"
    }

    public static func basic(_ url: URL) -> MediaInfo? {
        let k = kind(of: url)
        if ["wav", "bwf"].contains(url.pathExtension.lowercased()), let w = wav(url) { return w }
        return MediaInfo(kind: k)
    }

    /// Reads the RIFF chunks at the start of a WAV/BWF (up to 4 MB) for format, length and bext TC.
    public static func wav(_ url: URL) -> MediaInfo? {
        guard let h = FileHandle(forReadingAtPath: url.path) else { return nil }
        defer { try? h.close() }
        let head = h.readData(ofLength: 4 << 20)
        guard head.count >= 12, head.prefix(4) == Data("RIFF".utf8) || head.prefix(4) == Data("RF64".utf8),
              head.subdata(in: 8..<12) == Data("WAVE".utf8) else { return nil }
        func u16(_ o: Int) -> Int { Int(head[o]) | Int(head[o + 1]) << 8 }
        func u32(_ o: Int) -> UInt64 { (0..<4).reduce(UInt64(0)) { $0 | UInt64(head[o + $1]) << (8 * UInt64($1)) } }
        var info = MediaInfo(kind: "audio")
        info.codec = "PCM"
        var o = 12
        var dataSize: UInt64?
        var byteRate: UInt64 = 0
        var timeRef: UInt64?
        while o + 8 <= head.count {
            let id = String(decoding: head.subdata(in: o..<o + 4), as: UTF8.self)
            let size = Int(u32(o + 4))
            let body = o + 8
            if id == "fmt " && body + 16 <= head.count {
                let fmt = u16(body)
                info.codec = fmt == 3 ? "PCM float" : (fmt == 1 || fmt == 0xFFFE ? "PCM" : "WAV format \(fmt)")
                info.channels = u16(body + 2)
                info.sampleRate = Int(u32(body + 4))
                byteRate = u32(body + 8)
                info.bitDepth = u16(body + 14)
            } else if id == "bext" && body + 346 <= head.count {
                timeRef = u32(body + 338) | u32(body + 342) << 32
            } else if id == "data" {
                dataSize = UInt64(size)
                break
            }
            o = body + size + (size & 1)
        }
        if let d = dataSize, byteRate > 0 { info.duration = Double(d) / Double(byteRate) }
        if let t = timeRef, let sr = info.sampleRate, sr > 0 {
            let secs = Double(t) / Double(sr)
            let s = Int(secs)
            // Frames are not stored in bext; shown at whole seconds with the sample offset.
            info.timecode = String(format: "%02d:%02d:%02d (+%d smp)", (s / 3600) % 24, (s / 60) % 60, s % 60, Int(t % UInt64(sr)))
        }
        return info
    }
}
