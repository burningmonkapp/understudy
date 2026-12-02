import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UnderstudyCore

/// One offload window: its own sources, destinations and job. Open as many as you like (⌘N).
struct StationView: View {
    @StateObject var s = Station()
    @ObservedObject var app = AppState.shared
    @Environment(\.openWindow) private var openWindow
    @State private var demoIndex: Int? = nil
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar(station: s)
            Stripes(height: 10)
            HStack(alignment: .top, spacing: 22) {
                ScrollView {
                    VStack(spacing: 22) {
                        SourcesCard(s: s)
                        DestinationsCard(s: s)
                        OptionsCard(s: s)
                    }
                    .padding(.bottom, 8)
                    .padding(.trailing, 6)
                }
                .frame(width: 470)
                VStack(spacing: 22) {
                    StatusCard(s: s, openMirror: openMirror)
                    FileLogCard(s: s)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            VolumesStrip(s: s)
            Footer()
        }
        .bmWindowBackground()
        .sheet(isPresented: Binding(get: { s.pendingMirror != nil }, set: { _ in })) {
            PreflightSheet(s: s)
        }
        .onAppear {
            guard !appeared else { return }
            appeared = true
            demoIndex = Demo.nextIndex()
            Demo.configure(s, index: demoIndex, openWindow: openWindow)
        }
    }

    func openMirror() {
        app.mirrorMembers = s.mirrorMembers()
        app.mirrorAutoRun = true
        openWindow(id: "mirror")
    }
}

// MARK: top bar

struct TopBar: View {
    @ObservedObject var station: Station
    @ObservedObject var app = AppState.shared
    @Environment(\.openWindow) private var openWindow

    var stamp: (String, Color) {
        switch station.state {
        case .idle: return ("Ready", BM.boneDim)
        case .running: return (station.progress.phase, BM.amber)
        case .done:
            guard let r = station.record else { return ("Done", BM.green) }
            if r.cancelled { return ("Stopped", BM.red) }
            if !r.ok { return ("\(r.failedFiles.count) failed", BM.red) }
            if let m = r.mirrorAfter, !m.isMirrored { return ("Drives differ", BM.red) }
            return ("All verified", BM.green)
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                Text("UNDERSTUDY").font(BM.display(40)).kerning(3).foregroundColor(BM.bone)
                Caps(text: "offload · verify · mirror", size: 12, color: BM.amber)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(app.project.isEmpty ? "NO PROJECT SET" : app.project.uppercased()).font(BM.heavy(18)).foregroundColor(BM.bone).lineLimit(1)
                Caps(text: "Day \(app.day)" + (app.operatorName.isEmpty ? "" : " · \(app.operatorName)"), size: 11)
            }
            .padding(.horizontal, 14)
            .frame(height: 56)
            .background(RoundedRectangle(cornerRadius: 4).fill(BM.panel))
            ChunkyButton(title: "Mirror check", height: 52) {
                app.mirrorMembers = station.mirrorMembers()
                app.mirrorAutoRun = !station.destinations.isEmpty
                openWindow(id: "mirror")
            }
            ChunkyButton(title: "Reports", height: 52) { openWindow(id: "reports") }
            Stamp(text: stamp.0, color: stamp.1)
        }
        .padding(.horizontal, 24)
        .frame(height: 92)
        .background(BM.ink)
    }
}

// MARK: sources

struct SourcesCard: View {
    @ObservedObject var s: Station
    @State private var dropping = false

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Caps(text: "Source", size: 15, color: BM.bone)
                    Spacer()
                    if !s.sources.isEmpty {
                        Text(Fmt.bytes(s.totalBytes)).font(BM.mono(16, .heavy)).foregroundColor(BM.amber)
                    }
                }
                if s.sources.isEmpty {
                    DropZone(text: "Drop a card here", sub: "or pick a drive below", active: dropping)
                } else {
                    ForEach(s.sources) { src in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(src.url.lastPathComponent).font(BM.heavy(20)).foregroundColor(BM.bone).lineLimit(1)
                                    if src.codex { Stamp(text: "CODEX", color: BM.amber) }
                                }
                                Text(detail(src)).font(BM.mono(13)).foregroundColor(BM.boneDim).lineLimit(2)
                            }
                            Spacer()
                            if s.state != .running {
                                Button(action: { s.sources.removeAll { $0.id == src.id } }) {
                                    Text("✕").font(BM.heavy(18)).foregroundColor(BM.boneDim).frame(width: 36, height: 36)
                                }.buttonStyle(PlainButtonStyle())
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 4).fill(BM.raised))
                    }
                }
                HStack(spacing: 12) {
                    ChunkyButton(title: "Add source", height: 44) {
                        Finder.chooseFolders("Add source") { $0.forEach(s.addSource) }
                    }
                    .disabled(s.state == .running)
                    if s.state == .done { ChunkyButton(title: "Next card", kind: .primary, height: 44) { s.reset() } }
                }
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $dropping) { providers in
            loadURLs(providers) { s.addSource($0) }
            return true
        }
    }

    func detail(_ src: SourceItem) -> String {
        var t = "\(src.files) files · \(Fmt.bytes(src.bytes))"
        if src.codexZero > 0 {
            t = "\(src.files) files · \(src.codexZero) HDE listed at 0 B"
            if let e = src.estimated { t += " · about \(Fmt.bytes(e))" }
        }
        return t + "\n" + src.url.path
    }
}

struct DropZone: View {
    let text: String
    let sub: String
    var active = false
    var body: some View {
        VStack(spacing: 6) {
            Text(text.uppercased()).font(BM.display(22)).kerning(1.5).foregroundColor(active ? BM.ink : BM.bone)
            Caps(text: sub, size: 11, color: active ? BM.ink : BM.boneDim)
        }
        .frame(maxWidth: .infinity, minHeight: 110)
        .background(RoundedRectangle(cornerRadius: 4).fill(active ? BM.amber : BM.raised))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(active ? BM.ink : BM.boneDim.opacity(0.5), style: StrokeStyle(lineWidth: 3, dash: [10, 7])))
    }
}

func loadURLs(_ providers: [NSItemProvider], _ add: @escaping (URL) -> Void) {
    for p in providers {
        _ = p.loadObject(ofClass: URL.self) { u, _ in
            if let u = u { DispatchQueue.main.async { add(u.standardizedFileURL) } }
        }
    }
}

// MARK: destinations

struct DestinationsCard: View {
    @ObservedObject var s: Station
    @State private var dropping = false

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Caps(text: "Destinations", size: 15, color: BM.bone)
                    Spacer()
                    if s.destinations.count > 1 { Caps(text: "kept as mirrors", size: 11, color: BM.amber) }
                }
                if s.destinations.isEmpty {
                    DropZone(text: "Drop drives here", sub: "master, client, shuttle", active: dropping)
                }
                ForEach(s.destinations) { d in
                    DestRow(s: s, d: d)
                }
                ChunkyButton(title: "Add destination", height: 44) {
                    Finder.chooseFolders("Add destination") { $0.forEach(s.addDestination) }
                }
                .disabled(s.state == .running)
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $dropping) { providers in
            loadURLs(providers) { s.addDestination($0) }
            return true
        }
    }
}

struct DestRow: View {
    @ObservedObject var s: Station
    let d: Destination

    var body: some View {
        let free = RawFile.freeBytes(d.root.path)
        let total = RawFile.totalBytes(d.root.path)
        let need = s.totalBytes
        let short = free.map { $0 < need } ?? true
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button(action: { s.cycleRole(d) }) {
                    Text(d.role.label).font(BM.mono(13, .heavy)).kerning(1.2)
                        .foregroundColor(BM.ink).padding(.horizontal, 10).frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 3).fill(d.role == .master ? BM.amber : BM.bone))
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(s.state == .running)
                .help("Click to change the role")
                Text(d.name).font(BM.heavy(20)).foregroundColor(BM.bone).lineLimit(1)
                Spacer()
                if s.state != .running {
                    Button(action: { s.destinations.removeAll { $0.id == d.id } }) {
                        Text("✕").font(BM.heavy(18)).foregroundColor(BM.boneDim).frame(width: 36, height: 36)
                    }.buttonStyle(PlainButtonStyle())
                }
            }
            Text(d.root.path).font(BM.mono(12)).foregroundColor(BM.boneDim).lineLimit(1).truncationMode(.middle)
            if let f = free, let t = total, t > 0 {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3).fill(BM.ink)
                        RoundedRectangle(cornerRadius: 3).fill(BM.boneDim.opacity(0.5))
                            .frame(width: g.size.width * CGFloat(Double(t - f) / Double(t)))
                        RoundedRectangle(cornerRadius: 3).fill(short ? BM.red : BM.amber)
                            .frame(width: min(g.size.width, g.size.width * CGFloat(Double(need) / Double(t))))
                            .offset(x: g.size.width * CGFloat(Double(t - f) / Double(t)))
                    }
                }
                .frame(height: 14)
                Text(short ? "ONLY \(Fmt.bytes(f)) FREE — NOT ENOUGH" : "\(Fmt.bytes(f)) free of \(Fmt.bytes(t))")
                    .font(BM.mono(12, .heavy)).foregroundColor(short ? BM.red : BM.boneDim)
            } else {
                Text("NOT MOUNTED").font(BM.mono(12, .heavy)).foregroundColor(BM.red)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 4).fill(BM.raised))
    }
}

// MARK: options

struct OptionsCard: View {
    @ObservedObject var s: Station
    @ObservedObject var app = AppState.shared

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 16) {
                Caps(text: "Checksum", size: 15, color: BM.bone)
                HStack(spacing: 8) {
                    ForEach([HashKind.xxh64, .xxh3, .xxh128, .md5, .sha1], id: \.self) { k in
                        Button(action: { s.hash = k }) { Text(k.label.uppercased()).kerning(0.8).lineLimit(1).minimumScaleFactor(0.7) }
                            .buttonStyle(ChunkyButtonStyle(kind: s.hash == k ? .primary : .plain, height: 40))
                    }
                }
                .disabled(s.state == .running)
                VStack(spacing: 12) {
                    BigToggle(label: "Also MD5 (for the report)", isOn: $s.alsoMD5)
                    BigToggle(label: "Read destinations back", isOn: $s.verifyDestinations)
                    BigToggle(label: "Second read of the source", isOn: $s.verifySource)
                    BigToggle(label: "Mirror check before and after", isOn: $s.mirrorCheck)
                    BigToggle(label: "ASC MHL on every drive", isOn: $s.writeMHL)
                }
                .disabled(s.state == .running)
                BigField(label: "Folder on each drive", text: $app.template, placeholder: "{project}/{day}/{source}", mono: true)
                Text("→ " + previewFolder).font(BM.mono(13)).foregroundColor(BM.amber).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    var previewFolder: String {
        var spec = OffloadSpec(sources: [], destinations: [])
        spec.project = app.project
        spec.day = app.day
        spec.folderTemplate = app.template
        return spec.folder(for: s.sources.first?.url ?? URL(fileURLWithPath: "/Volumes/A001"))
    }
}

// MARK: status

struct StatusCard: View {
    @ObservedObject var s: Station
    var openMirror: () -> Void

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Caps(text: s.state == .idle ? "Ready" : s.progress.phase, size: 15, color: s.state == .running ? BM.amber : BM.bone)
                    Spacer()
                    if s.state == .running, s.progress.sizesEstimated { Caps(text: "CODEX sizes estimated", size: 11, color: BM.amber) }
                }
                HStack(alignment: .lastTextBaseline, spacing: 18) {
                    Text(String(format: "%.0f%%", s.progress.fraction * 100)).font(BM.mono(76, .heavy)).foregroundColor(BM.bone)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(s.progress.filesDone) / \(s.progress.filesTotal) files").font(BM.mono(18, .heavy)).foregroundColor(BM.bone)
                        Text(Fmt.bytes(s.progress.copiedBytes) + " of " + Fmt.bytes(s.progress.totalBytes)).font(BM.mono(14)).foregroundColor(BM.boneDim)
                    }
                    Spacer()
                }
                ChunkyBar(fraction: s.progress.fraction, color: s.progress.failures > 0 ? BM.red : BM.amber)
                HStack(spacing: 12) {
                    StatTile(label: "Speed", value: s.state == .running ? Fmt.rate(s.progress.bytesPerSecond) : "–")
                    StatTile(label: "Time left", value: s.state == .running ? (s.progress.etaSeconds.map(Fmt.duration) ?? "–") : "–")
                    StatTile(label: "Failures", value: "\(s.progress.failures)", color: s.progress.failures > 0 ? BM.red : BM.bone)
                }
                if s.state == .running && !s.progress.currentFile.isEmpty {
                    Text(s.progress.currentFile).font(BM.mono(13)).foregroundColor(BM.boneDim).lineLimit(1).truncationMode(.middle)
                }
                if let r = s.record { ResultBlock(s: s, r: r, openMirror: openMirror) }
                if !s.warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(s.warnings.suffix(4).enumerated()), id: \.offset) { _, w in
                            Text("⚠ " + w).font(BM.body(14)).foregroundColor(BM.amber).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                HStack(spacing: 14) {
                    if s.state == .running {
                        ChunkyButton(title: "Stop", kind: .danger, height: 60) { s.stop() }
                    } else {
                        ChunkyButton(title: s.state == .done ? "Offload again" : "Start offload", kind: .go, wide: true, height: 64) { s.start() }
                            .disabled(!s.canStart)
                    }
                }
                if let b = s.banner {
                    Text(b).font(BM.body(14)).foregroundColor(BM.ink).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 4).fill(BM.amber)).onTapGesture { s.banner = nil }
                }
            }
        }
    }
}

struct ResultBlock: View {
    @ObservedObject var s: Station
    let r: OffloadRecord
    var openMirror: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if r.cancelled { Stamp(text: "Stopped", color: BM.red) }
                else if r.ok { Stamp(text: "All verified", color: BM.green) }
                else { Stamp(text: "\(r.failedFiles.count) failed", color: BM.red) }
                if let m = r.mirrorAfter {
                    Stamp(text: m.isMirrored ? "Drives mirrored" : "Drives differ", color: m.isMirrored ? BM.green : BM.red)
                }
                Text("\(r.files.count) files · \(Fmt.bytes(r.totalBytes)) · \(Fmt.duration(r.seconds))").font(BM.mono(14)).foregroundColor(BM.boneDim)
            }
            if let m = r.mirrorAfter, !m.isMirrored {
                Text(m.summaryLine.uppercased()).font(BM.heavy(16)).foregroundColor(BM.red)
                ForEach(m.breaks.prefix(3)) { i in
                    Text(i.headline).font(BM.body(14)).foregroundColor(BM.bone).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 12) {
                if let u = s.reportURL {
                    ChunkyButton(title: "Open report", kind: .primary, height: 46) { Finder.open(u) }
                    ChunkyButton(title: "Save PDF", height: 46) { PDFExport.save(html: Report.offloadHTML(r), suggested: u.deletingPathExtension().lastPathComponent + ".pdf") }
                }
                if let m = r.mirrorAfter, !m.isMirrored {
                    ChunkyButton(title: "Fix drives", kind: .danger, height: 46) { openMirror() }
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 4).fill(BM.raised))
    }
}

struct ChunkyBar: View {
    let fraction: Double
    var color: Color = BM.amber
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4).fill(BM.raised)
                RoundedRectangle(cornerRadius: 4).fill(color).frame(width: max(0, g.size.width * CGFloat(fraction)))
            }
        }
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 4).fill(BM.shadow).offset(x: 4, y: 4))
    }
}

// MARK: file log

struct FileLogCard: View {
    @ObservedObject var s: Station

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Caps(text: "Files", size: 15, color: BM.bone)
                if s.log.isEmpty {
                    Text("Files appear here as each one is copied and checked on every drive.").font(BM.body(14)).foregroundColor(BM.boneDim)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(s.log.indices, id: \.self) { i in
                            let f = s.log[i]
                            HStack(spacing: 10) {
                                Rectangle().fill(f.ok ? BM.green : BM.red).frame(width: 8, height: 30)
                                Text((f.relativePath as NSString).lastPathComponent).font(BM.mono(14, .heavy)).foregroundColor(BM.bone).lineLimit(1)
                                Spacer()
                                Text(Fmt.bytes(f.size)).font(BM.mono(13)).foregroundColor(BM.boneDim)
                                ForEach(s.destinations) { d in
                                    let st = f.destinations[d.id.uuidString]?.status
                                    Text(d.name.prefix(8)).font(BM.mono(11, .heavy)).foregroundColor(BM.ink).padding(.horizontal, 6).frame(height: 22)
                                        .background(RoundedRectangle(cornerRadius: 3).fill(color(st)))
                                        .help(f.destinations[d.id.uuidString]?.error ?? (st?.rawValue ?? "not written"))
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    func color(_ s: FileStatus?) -> Color {
        switch s {
        case .verified, .alreadyPresent: return BM.green
        case .copied: return BM.amber
        default: return BM.red
        }
    }
}

// MARK: mounted drives

struct VolumesStrip: View {
    @ObservedObject var s: Station
    @ObservedObject var app = AppState.shared

    var body: some View {
        HStack(spacing: 12) {
            Caps(text: "Drives", size: 12)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(app.volumes) { v in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(v.name).font(BM.heavy(16)).foregroundColor(BM.bone).lineLimit(1)
                                    if v.codex { Text("CODEX").font(BM.mono(10, .heavy)).foregroundColor(BM.amber) }
                                }
                                Text(Fmt.bytes(v.free) + " free").font(BM.mono(11)).foregroundColor(BM.boneDim)
                            }
                            Button(action: { s.addSource(v.url) }) { Text("SRC") }
                                .buttonStyle(ChunkyButtonStyle(kind: .plain, height: 36))
                            Button(action: { s.addDestination(v.url) }) { Text("DEST") }
                                .buttonStyle(ChunkyButtonStyle(kind: .plain, height: 36))
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 58)
                        .background(RoundedRectangle(cornerRadius: 4).fill(BM.raised))
                        .disabled(s.state == .running)
                    }
                    if app.volumes.isEmpty { Caps(text: "no external drives mounted", size: 11) }
                }
                .padding(.vertical, 8)
                .padding(.trailing, 8)
            }
        }
        .padding(.horizontal, 24)
        .frame(height: 76)
        .background(BM.ink)
    }
}

// MARK: pre-flight mirror sheet

struct PreflightSheet: View {
    @ObservedObject var s: Station

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Stamp(text: "Mirror check", color: BM.red)
            Text("THESE DRIVES AREN'T MIRRORS").font(BM.display(32)).foregroundColor(BM.bone)
            if let m = s.pendingMirror {
                Text(m.summaryLine.uppercased()).font(BM.heavy(17)).foregroundColor(BM.red)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(m.breaks) { i in IssueCard(issue: i) }
                    }
                }
                .frame(maxHeight: 300)
            }
            Text("Fix it first in Mirror Check, or carry on and the report will record that the drives differed before this offload.")
                .font(BM.body(15)).foregroundColor(BM.boneDim).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                ChunkyButton(title: "Stop, fix first", kind: .danger, height: 52) { s.answerMirror(goAhead: false) }
                ChunkyButton(title: "Offload anyway", kind: .primary, height: 52) { s.answerMirror(goAhead: true) }
            }
        }
        .padding(32)
        .frame(width: 720)
        .background(BM.panel)
    }
}

struct IssueCard: View {
    let issue: MirrorIssue
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Rectangle().fill(issue.breaksMirror ? BM.red : BM.amber).frame(width: 10)
            VStack(alignment: .leading, spacing: 6) {
                Text(issue.headline).font(BM.heavy(16)).foregroundColor(BM.bone).fixedSize(horizontal: false, vertical: true)
                if !issue.detail.isEmpty {
                    Text(issue.detail).font(BM.body(14)).foregroundColor(BM.boneDim).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 4).fill(BM.raised))
    }
}

struct Footer: View {
    var body: some View {
        HStack(spacing: 14) {
            Caps(text: "A Burning Monk app", size: 11)
            Spacer()
            Button(action: { if let u = URL(string: "https://burning-monk.netlify.app") { NSWorkspace.shared.open(u) } }) {
                Text("BURNING MONK").font(BM.display(16)).kerning(2).foregroundColor(BM.amber)
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, 24)
        .frame(height: 44)
        .background(BM.panel)
    }
}
