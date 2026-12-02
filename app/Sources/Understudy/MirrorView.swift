import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UnderstudyCore

/// MIRROR CHECK: compare a set of drives, see exactly what differs and fix it.
final class MirrorModel: ObservableObject {
    @Published var running = false
    @Published var deep = false
    @Published var report: MirrorReport?
    @Published var bytesRead: UInt64 = 0
    @Published var message: String?
    @Published var reportURL: URL?
    let app = AppState.shared
    private var cancel = CancelFlag()

    func run(deep: Bool) {
        let members = app.mirrorMembers
        guard members.count > 1, !running else { return }
        self.deep = deep
        running = true
        bytesRead = 0
        message = nil
        cancel = CancelFlag()
        let c = cancel
        DispatchQueue.global(qos: .userInitiated).async {
            let lock = NSLock()
            var pending: UInt64 = 0
            var last = Date()
            let r = MirrorCheck.run(members: members, deep: deep, cancel: c) { n in
                lock.lock()
                pending += UInt64(n)
                let flush = Date().timeIntervalSince(last) > 0.2
                let add = pending
                if flush { pending = 0; last = Date() }
                lock.unlock()
                if flush { DispatchQueue.main.async { self.bytesRead += add } }
            }
            let url = self.app.library.save(r, project: self.app.project)
            DispatchQueue.main.async {
                self.report = r
                self.reportURL = url
                self.running = false
            }
        }
    }

    func stop() { cancel.cancel() }

    func repair(_ issue: MirrorIssue, from: String) {
        guard let src = app.mirrorMembers.first(where: { $0.name == from }) else { return }
        let targets = app.mirrorMembers.filter { issue.missingFrom.contains($0.name) }
        running = true
        message = "Copying \(issue.isFolder ? issue.path : (issue.path as NSString).lastPathComponent) from \(from) to \(targets.map { $0.name }.joined(separator: ", "))…"
        DispatchQueue.global(qos: .userInitiated).async {
            let r = MirrorRepair.copyMissing(issue, from: src, to: targets, operatorName: self.app.operatorName)
            DispatchQueue.main.async {
                self.running = false
                self.message = r.failed.isEmpty
                    ? "Copied and verified \(r.copied.count) file\(r.copied.count == 1 ? "" : "s"); recorded in ASC MHL on every drive."
                    : "\(r.copied.count) copied, \(r.failed.count) failed: " + r.failed.prefix(3).map { "\($0.0): \($0.1)" }.joined(separator: "; ")
                self.run(deep: false)
            }
        }
    }

    func seal(_ issue: MirrorIssue) {
        running = true
        message = "Reading every copy of \(issue.path) to confirm they match…"
        let members = app.mirrorMembers
        DispatchQueue.global(qos: .userInitiated).async {
            let r = MirrorRepair.seal(issue, members: members, operatorName: self.app.operatorName)
            DispatchQueue.main.async {
                self.running = false
                self.message = r.failed.isEmpty ? "Sealed \(r.copied.count) file\(r.copied.count == 1 ? "" : "s") in ASC MHL." : "\(r.failed.count) files differ between drives, not sealed."
                self.run(deep: false)
            }
        }
    }
}

struct MirrorView: View {
    @StateObject var m = MirrorModel()
    @ObservedObject var app = AppState.shared
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("MIRROR CHECK").font(BM.display(40)).kerning(3).foregroundColor(BM.bone)
                    Caps(text: "are these drives exact copies?", size: 12, color: BM.amber)
                }
                Spacer()
                if let r = m.report, !m.running {
                    Text(r.isMirrored ? "MIRRORED" : "NOT MIRRORED")
                        .font(BM.display(34)).kerning(2).foregroundColor(r.isMirrored ? BM.green : BM.red)
                        .padding(.horizontal, 18).frame(height: 62)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(r.isMirrored ? BM.green : BM.red, lineWidth: 5))
                        .rotationEffect(.degrees(-2))
                }
            }
            .padding(.horizontal, 24)
            .frame(height: 92)
            .background(BM.ink)
            Stripes(height: 10)
            HStack(alignment: .top, spacing: 22) {
                VStack(spacing: 22) {
                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            Caps(text: "Drives in the set", size: 15, color: BM.bone)
                            ForEach(app.mirrorMembers, id: \.self) { mem in
                                HStack(spacing: 10) {
                                    Text(mem.role.label).font(BM.mono(12, .heavy)).foregroundColor(BM.ink).padding(.horizontal, 8).frame(height: 26)
                                        .background(RoundedRectangle(cornerRadius: 3).fill(mem.role == .master ? BM.amber : BM.bone))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(mem.name).font(BM.heavy(18)).foregroundColor(BM.bone)
                                        Text(mem.root.path).font(BM.mono(11)).foregroundColor(BM.boneDim).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    if let st = m.report?.stats.first(where: { $0.name == mem.name }) {
                                        VStack(alignment: .trailing, spacing: 2) {
                                            Text(st.reachable ? "\(st.files) files" : "NOT FOUND").font(BM.mono(13, .heavy)).foregroundColor(st.reachable ? BM.bone : BM.red)
                                            Text(Fmt.bytes(st.bytes)).font(BM.mono(11)).foregroundColor(BM.boneDim)
                                        }
                                    }
                                    Button(action: { app.mirrorMembers.removeAll { $0 == mem } }) {
                                        Text("✕").font(BM.heavy(16)).foregroundColor(BM.boneDim).frame(width: 30, height: 30)
                                    }.buttonStyle(PlainButtonStyle()).disabled(m.running)
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 4).fill(BM.raised))
                            }
                            if app.mirrorMembers.count < 2 {
                                DropZone(text: "Drop drives here", sub: "two or more folders to compare", active: dropping)
                            }
                            ChunkyButton(title: "Add drive or folder", height: 44) {
                                Finder.chooseFolders("Compare") { urls in
                                    for u in urls where !app.mirrorMembers.contains(where: { $0.root == u }) {
                                        app.mirrorMembers.append(MirrorMember(name: u.lastPathComponent.uppercased(), root: u, role: app.mirrorMembers.isEmpty ? .master : .client))
                                    }
                                }
                            }
                            .disabled(m.running)
                        }
                    }
                    .onDrop(of: [UTType.fileURL], isTargeted: $dropping) { providers in
                        loadURLs(providers) { u in
                            if !app.mirrorMembers.contains(where: { $0.root == u }) {
                                app.mirrorMembers.append(MirrorMember(name: u.lastPathComponent.uppercased(), root: u, role: app.mirrorMembers.isEmpty ? .master : .client))
                            }
                        }
                        return true
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 14) {
                            Caps(text: "Check", size: 15, color: BM.bone)
                            ChunkyButton(title: "Quick check", kind: .primary, wide: true, height: 56) { m.run(deep: false) }
                                .disabled(m.running || app.mirrorMembers.count < 2)
                            Text("Names and sizes on every drive, plus the ASC MHL records. Seconds.").font(BM.body(13)).foregroundColor(BM.boneDim)
                            ChunkyButton(title: "Deep check", wide: true, height: 56) { m.run(deep: true) }
                                .disabled(m.running || app.mirrorMembers.count < 2)
                            Text("Reads every file on every drive (in parallel) and compares checksums. Finds silent damage.").font(BM.body(13)).foregroundColor(BM.boneDim)
                            if m.running {
                                HStack {
                                    Caps(text: m.deep ? "Reading · \(Fmt.bytes(m.bytesRead))" : "Comparing", size: 13, color: BM.amber)
                                    Spacer()
                                    ChunkyButton(title: "Stop", kind: .danger, height: 40) { m.stop() }
                                }
                            }
                            if let u = m.reportURL, !m.running {
                                HStack(spacing: 10) {
                                    ChunkyButton(title: "Open report", height: 44) { Finder.open(u) }
                                    if let r = m.report {
                                        ChunkyButton(title: "Save PDF", height: 44) { PDFExport.save(html: Report.mirrorHTML(r, project: app.project), suggested: "Mirror check.pdf") }
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(width: 440)

                Card {
                    VStack(alignment: .leading, spacing: 14) {
                        if let msg = m.message {
                            Text(msg).font(BM.body(15)).foregroundColor(BM.ink).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 4).fill(BM.amber))
                        }
                        if let r = m.report {
                            Text(r.summaryLine.uppercased()).font(BM.heavy(18)).foregroundColor(r.isMirrored ? BM.green : BM.red)
                            HStack(spacing: 12) {
                                StatTile(label: "Files compared", value: "\(r.filesCompared)")
                                StatTile(label: "Breaks", value: "\(r.breaks.count)", color: r.breaks.isEmpty ? BM.green : BM.red)
                                StatTile(label: "Check", value: r.deep ? "DEEP" : "QUICK")
                            }
                            ScrollView {
                                VStack(alignment: .leading, spacing: 12) {
                                    ForEach(r.issues) { i in IssueRow(m: m, issue: i) }
                                    if r.issues.isEmpty {
                                        Text("Every file is on every drive, the same size\(r.deep ? " and the same checksum" : ""), and recorded in ASC MHL.")
                                            .font(BM.body(16)).foregroundColor(BM.bone)
                                    }
                                }
                            }
                        } else {
                            Caps(text: "No check yet", size: 15, color: BM.bone)
                            Text("Add the drives that should be identical (master, clients, shuttles) and run a check. Anything on one drive but not the others is flagged, along with whether Understudy put it there.")
                                .font(BM.body(15)).foregroundColor(BM.boneDim).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Footer()
        }
        .bmWindowBackground()
        .onAppear {
            if app.mirrorAutoRun { app.mirrorAutoRun = false; m.run(deep: false) }
        }
        .onChange(of: app.mirrorAutoRun) { v in
            if v { app.mirrorAutoRun = false; m.run(deep: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: Demo.repairNote)) { _ in
            if let i = m.report?.breaks.first, i.kind == .missing, let from = i.presentOn.first { m.repair(i, from: from) }
        }
    }
}

struct IssueRow: View {
    @ObservedObject var m: MirrorModel
    let issue: MirrorIssue

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Rectangle().fill(issue.breaksMirror ? BM.red : BM.amber).frame(width: 12)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Stamp(text: label, color: issue.breaksMirror ? BM.red : BM.amber)
                    if !issue.untrackedOn.isEmpty && issue.kind == .missing { Stamp(text: "Not from Understudy", color: BM.amber) }
                }
                Text(issue.headline).font(BM.heavy(17)).foregroundColor(BM.bone).fixedSize(horizontal: false, vertical: true)
                if !issue.detail.isEmpty {
                    Text(issue.detail).font(BM.body(14)).foregroundColor(BM.boneDim).fixedSize(horizontal: false, vertical: true)
                }
                if !issue.hashes.isEmpty {
                    Text(issue.hashes.sorted(by: { $0.key < $1.key }).map { "\($0.key) \($0.value)" }.joined(separator: "   "))
                        .font(BM.mono(12)).foregroundColor(BM.boneDim)
                }
                HStack(spacing: 10) {
                    if issue.kind == .missing {
                        ForEach(issue.presentOn, id: \.self) { from in
                            ChunkyButton(title: "Copy from \(from) to \(issue.missingFrom.joined(separator: " + "))", kind: .primary, height: 42) {
                                m.repair(issue, from: from)
                            }
                        }
                    }
                    if issue.kind == .untracked {
                        ChunkyButton(title: "Deep-check and seal", height: 42) { m.seal(issue) }
                    }
                    if let mem = m.app.mirrorMembers.first(where: { issue.presentOn.contains($0.name) }) {
                        ChunkyButton(title: "Reveal", height: 42) { Finder.reveal(mem.root.appendingPathComponent(issue.path)) }
                    }
                }
                .disabled(m.running)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 4).fill(BM.raised))
    }

    var label: String {
        switch issue.kind {
        case .missing: return issue.isFolder ? "Missing folder" : "Missing file"
        case .sizeMismatch: return "Size differs"
        case .contentMismatch: return "Content differs"
        case .changedSinceOffload: return "Changed since offload"
        case .untracked: return "No offload record"
        }
    }
}
