import AppKit
import AVFoundation
import Combine
import SwiftUI
import UnderstudyCore

// MARK: shared app state

/// Project settings and the drives on this Mac, shared by every window.
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var project: String { didSet { UserDefaults.standard.set(project, forKey: "project") } }
    @Published var day: Int { didSet { UserDefaults.standard.set(day, forKey: "day") } }
    @Published var operatorName: String { didSet { UserDefaults.standard.set(operatorName, forKey: "operator") } }
    @Published var template: String { didSet { UserDefaults.standard.set(template, forKey: "template") } }
    @Published var lanesPerVolume: Int { didSet { UserDefaults.standard.set(lanesPerVolume, forKey: "lanes"); DiskLanes.shared.perVolume = lanesPerVolume } }
    @Published var volumes: [Volume] = []
    @Published var records: [OffloadRecord] = []
    /// The drives the Mirror Check window compares (set from an offload window or picked by hand).
    @Published var mirrorMembers: [MirrorMember] = []
    @Published var mirrorAutoRun = false

    let library = RecordLibrary.standard
    private var observers: [NSObjectProtocol] = []

    init() {
        let d = UserDefaults.standard
        project = d.string(forKey: "project") ?? ""
        day = d.object(forKey: "day") as? Int ?? 1
        operatorName = d.string(forKey: "operator") ?? NSFullUserName()
        template = d.string(forKey: "template") ?? "{project}/{day}/{source}"
        lanesPerVolume = d.object(forKey: "lanes") as? Int ?? 1
        DiskLanes.shared.perVolume = lanesPerVolume
        refreshVolumes()
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.refreshVolumes() })
        }
        records = library.offloads()
    }

    func refreshVolumes() {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeIsInternalKey, .volumeIsRootFileSystemKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        volumes = urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
            if v.volumeIsRootFileSystem == true { return nil }
            return Volume(url: u, name: v.volumeName ?? u.lastPathComponent, total: UInt64(v.volumeTotalCapacity ?? 0),
                          free: UInt64(v.volumeAvailableCapacity ?? 0), internal: v.volumeIsInternal ?? false,
                          codex: Codex.isVFS(u) || u.lastPathComponent.lowercased().hasSuffix("_hde"))
        }.sorted { $0.name < $1.name }
    }

    func add(_ r: OffloadRecord) -> URL {
        let u = library.save(r)
        records.insert(r, at: 0)
        return u
    }
}

struct Volume: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let name: String
    let total: UInt64
    let free: UInt64
    let `internal`: Bool
    let codex: Bool
}

// MARK: one offload window

struct SourceItem: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    var files = 0
    var bytes: UInt64 = 0
    var codex = false
    var codexZero = 0
    var estimated: UInt64?
}

enum StationState { case idle, running, done }

final class Station: ObservableObject {
    @Published var sources: [SourceItem] = []
    @Published var destinations: [Destination] = []
    @Published var hash: HashKind = .xxh64
    @Published var alsoMD5 = false
    @Published var verifyDestinations = true
    @Published var verifySource = false
    @Published var mirrorCheck = true
    @Published var writeMHL = true

    @Published var state: StationState = .idle
    @Published var progress = OffloadProgress()
    @Published var log: [FileRecord] = []
    @Published var warnings: [String] = []
    @Published var record: OffloadRecord?
    @Published var reportURL: URL?
    @Published var pendingMirror: MirrorReport?
    @Published var banner: String?

    private var job: OffloadJob?
    private var mirrorAnswer = DispatchSemaphore(value: 0)
    private var mirrorGoAhead = true
    let app = AppState.shared

    var canStart: Bool { state != .running && !sources.isEmpty && !destinations.isEmpty }

    // Sources and destinations

    func addSource(_ u: URL) {
        guard !sources.contains(where: { $0.url == u }) else { return }
        if destinations.contains(where: { $0.root == u }) { banner = "\(u.lastPathComponent) is already a destination."; return }
        var item = SourceItem(url: u)
        sources.append(item)
        DispatchQueue.global(qos: .userInitiated).async {
            let files = Scanner.files(under: u)
            let info = Codex.info(u, files: files)
            item.files = files.count
            item.bytes = files.reduce(0) { $0 + $1.size }
            item.codex = info != nil
            item.codexZero = info?.zeroSizeFiles ?? 0
            item.estimated = info?.estimatedBytes
            DispatchQueue.main.async {
                if let i = self.sources.firstIndex(where: { $0.id == item.id }) { self.sources[i] = item }
            }
        }
    }

    func addDestination(_ u: URL) {
        guard !destinations.contains(where: { $0.root == u }) else { return }
        if sources.contains(where: { $0.url == u }) { banner = "\(u.lastPathComponent) is already a source."; return }
        let name = u.pathComponents.count > 2 && u.path.hasPrefix("/Volumes/") ? u.pathComponents[2] : u.lastPathComponent
        let role: DestinationRole = destinations.isEmpty ? .master : .client
        destinations.append(Destination(name: name.uppercased(), root: u, role: role))
    }

    func cycleRole(_ d: Destination) {
        guard let i = destinations.firstIndex(of: d) else { return }
        let all = DestinationRole.allCases
        destinations[i].role = all[(all.firstIndex(of: d.role)! + 1) % all.count]
    }

    var totalBytes: UInt64 { sources.reduce(0) { $0 + max($1.bytes, $1.estimated ?? 0) } }

    // Running

    func start() {
        guard canStart else { return }
        var spec = OffloadSpec(sources: sources.map { $0.url }, destinations: destinations)
        spec.project = app.project
        spec.day = app.day
        spec.operatorName = app.operatorName
        spec.folderTemplate = app.template
        spec.hashes = alsoMD5 && hash != .md5 ? [hash, .md5] : [hash]
        spec.verifyDestinations = verifyDestinations
        spec.verifySource = verifySource
        spec.mirrorCheck = mirrorCheck
        spec.writeMHL = writeMHL
        let job = OffloadJob(spec: spec)
        job.mediaProbe = AVProbe.probe
        job.onMirrorIssues = { [weak self] report in
            guard let self = self else { return true }
            self.mirrorAnswer = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { self.pendingMirror = report }
            self.mirrorAnswer.wait()
            return self.mirrorGoAhead
        }
        self.job = job
        state = .running
        log = []
        warnings = []
        record = nil
        reportURL = nil
        progress = OffloadProgress()
        DispatchQueue.global(qos: .userInitiated).async {
            let rec = job.run { ev in
                DispatchQueue.main.async {
                    switch ev {
                    case .progress(let p): self.progress = p
                    case .file(let f): self.log.insert(f, at: 0); if self.log.count > 400 { self.log.removeLast() }
                    case .warning(let w): self.warnings.append(w)
                    case .log: break
                    }
                }
            }
            DispatchQueue.main.async {
                self.record = rec
                self.reportURL = self.app.add(rec)
                self.state = .done
                self.job = nil
                if let m = rec.mirrorAfter ?? rec.mirrorBefore { self.app.mirrorMembers = m.members }
                NSApp.requestUserAttention(.informationalRequest)
            }
        }
    }

    func stop() { job?.cancel.cancel(); answerMirror(goAhead: false) }

    func answerMirror(goAhead: Bool) {
        mirrorGoAhead = goAhead
        pendingMirror = nil
        mirrorAnswer.signal()
    }

    func reset() {
        state = .idle
        record = nil
        log = []
        warnings = []
        progress = OffloadProgress()
        sources = []
    }

    func mirrorMembers() -> [MirrorMember] { destinations.map { MirrorMember(name: $0.name, root: $0.root, role: $0.role) } }
}

// MARK: AVFoundation clip details and thumbnails

enum AVProbe {
    static func probe(_ url: URL) -> MediaInfo? {
        let kind = MediaProbe.kind(of: url)
        if kind == "audio", let w = MediaProbe.wav(url) { return w }
        guard ["mov", "mp4", "m4v", "mxf"].contains(url.pathExtension.lowercased()) else { return MediaProbe.basic(url) }
        let asset = AVURLAsset(url: url)
        var info = MediaInfo(kind: kind)
        guard let v = asset.tracks(withMediaType: .video).first else { return MediaProbe.basic(url) }
        let size = v.naturalSize.applying(v.preferredTransform)
        info.width = Int(abs(size.width))
        info.height = Int(abs(size.height))
        info.fps = v.nominalFrameRate > 0 ? Double(v.nominalFrameRate) : nil
        let d = asset.duration
        if d.isValid && !d.isIndefinite && d.timescale != 0 { info.duration = d.seconds }
        if let fmt = v.formatDescriptions.first {
            let sub = CMFormatDescriptionGetMediaSubType(fmt as! CMFormatDescription)
            info.codec = codecName(sub)
        }
        info.timecode = timecode(asset)
        if let a = asset.tracks(withMediaType: .audio).first, let f = a.formatDescriptions.first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(f as! CMAudioFormatDescription) {
            info.sampleRate = Int(asbd.pointee.mSampleRate)
            info.channels = asset.tracks(withMediaType: .audio).reduce(0) { n, t in
                guard let ff = t.formatDescriptions.first, let s = CMAudioFormatDescriptionGetStreamBasicDescription(ff as! CMAudioFormatDescription) else { return n }
                return n + Int(s.pointee.mChannelsPerFrame)
            }
        }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 320, height: 180)
        let at = CMTime(seconds: min(1, (info.duration ?? 0) / 2), preferredTimescale: 600)
        if let cg = try? gen.copyCGImage(at: at, actualTime: nil) {
            let rep = NSBitmapImageRep(cgImage: cg)
            if let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) {
                info.thumbnailJPEGBase64 = jpg.base64EncodedString()
            }
        }
        return info
    }

    static func codecName(_ sub: FourCharCode) -> String {
        let known: [FourCharCode: String] = [
            0x6170_6368: "ProRes 422 HQ", 0x6170_636E: "ProRes 422", 0x6170_6373: "ProRes 422 LT", 0x6170_636F: "ProRes 422 Proxy",
            0x6170_3468: "ProRes 4444", 0x6170_3478: "ProRes 4444 XQ", 0x6176_6331: "H.264", 0x6876_6331: "HEVC",
            0x6865_7631: "HEVC", 0x6170_7268: "ProRes RAW HQ", 0x6170_726E: "ProRes RAW",
        ]
        if let k = known[sub] { return k }
        let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((sub >> $0) & 0xff))) }
        return String(chars).trimmingCharacters(in: .whitespaces)
    }

    /// Start timecode from a QuickTime tmcd track.
    static func timecode(_ asset: AVURLAsset) -> String? {
        guard let t = asset.tracks(withMediaType: .timecode).first, let reader = try? AVAssetReader(asset: asset) else { return nil }
        let out = AVAssetReaderTrackOutput(track: t, outputSettings: nil)
        guard reader.canAdd(out) else { return nil }
        reader.add(out)
        guard reader.startReading(), let sb = out.copyNextSampleBuffer(), let bb = CMSampleBufferGetDataBuffer(sb),
              let fd = CMSampleBufferGetFormatDescription(sb) else { return nil }
        var frame: Int32 = 0
        guard CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: 4, destination: &frame) == noErr else { return nil }
        frame = Int32(bigEndian: frame)
        let fps = Int32(CMTimeCodeFormatDescriptionGetFrameQuanta(fd))
        guard fps > 0 else { return nil }
        let dropFrame = (CMTimeCodeFormatDescriptionGetTimeCodeFlags(fd) & UInt32(kCMTimeCodeFlag_DropFrame)) != 0
        let f = Int(frame)
        let r = Int(fps)
        return String(format: "%02d:%02d:%02d%@%02d", (f / (r * 3600)) % 24, (f / (r * 60)) % 60, (f / r) % 60, dropFrame ? ";" : ":", f % r)
    }
}

// MARK: Finder helpers

enum Finder {
    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    static func open(_ url: URL) { NSWorkspace.shared.open(url) }

    static func chooseFolders(_ prompt: String, multiple: Bool = true, completion: ([URL]) -> Void) {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.allowsMultipleSelection = multiple
        p.prompt = prompt
        p.directoryURL = URL(fileURLWithPath: "/Volumes")
        if p.runModal() == .OK { completion(p.urls) }
    }
}
