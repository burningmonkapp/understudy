import AppKit
import SwiftUI
import UnderstudyCore
import WebKit

struct ReportsView: View {
    @ObservedObject var app = AppState.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text("REPORTS").font(BM.display(40)).kerning(3).foregroundColor(BM.bone)
                    Caps(text: "every offload on this Mac", size: 12, color: BM.amber)
                }
                Spacer()
                ChunkyButton(title: "Show folder", height: 48) { Finder.open(app.library.folder) }
            }
            .padding(.horizontal, 24)
            .frame(height: 92)
            .background(BM.ink)
            Stripes(height: 10)
            ScrollView {
                VStack(spacing: 12) {
                    if app.records.isEmpty {
                        Text("No offloads yet.").font(BM.heavy(18)).foregroundColor(BM.boneDim).padding(40)
                    }
                    ForEach(app.records.indices, id: \.self) { i in
                        let r = app.records[i]
                        HStack(spacing: 14) {
                            Rectangle().fill(r.ok ? BM.green : BM.red).frame(width: 10)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(r.sources.map { $0.name }.joined(separator: " + ")).font(BM.heavy(20)).foregroundColor(BM.bone)
                                Text("\(Fmt.stamp(r.started)) · \(r.files.count) files · \(Fmt.bytes(r.totalBytes)) · → \(r.destinations.map { $0.destination.name }.joined(separator: ", "))")
                                    .font(BM.mono(13)).foregroundColor(BM.boneDim)
                            }
                            Spacer()
                            if let m = r.mirrorAfter { Stamp(text: m.isMirrored ? "Mirrored" : "Drives differ", color: m.isMirrored ? BM.green : BM.red) }
                            Stamp(text: r.ok ? "Verified" : (r.cancelled ? "Stopped" : "\(r.failedFiles.count) failed"), color: r.ok ? BM.green : BM.red)
                            ChunkyButton(title: "Open", height: 44) { Finder.open(app.library.reportURL(for: r)) }
                            ChunkyButton(title: "PDF", height: 44) {
                                PDFExport.save(html: Report.offloadHTML(r), suggested: app.library.reportURL(for: r).deletingPathExtension().lastPathComponent + ".pdf")
                            }
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 4).fill(BM.panel))
                        .background(RoundedRectangle(cornerRadius: 4).fill(BM.shadow).offset(x: 5, y: 5))
                    }
                }
                .padding(24)
            }
            Footer()
        }
        .bmWindowBackground()
    }
}

/// HTML report -> PDF through WebKit.
final class PDFExport: NSObject, WKNavigationDelegate {
    private static var live: [PDFExport] = []
    private let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1240, height: 1754))
    private let dest: URL
    private let done: ((URL?) -> Void)?

    private init(html: String, dest: URL, done: ((URL?) -> Void)?) {
        self.dest = dest
        self.done = done
        super.init()
        web.navigationDelegate = self
        web.loadHTMLString(html, baseURL: nil)
    }

    static func save(html: String, suggested: String) {
        let p = NSSavePanel()
        p.nameFieldStringValue = suggested
        p.allowedContentTypes = [.pdf]
        p.canCreateDirectories = true
        guard p.runModal() == .OK, let u = p.url else { return }
        write(html: html, to: u) { out in if let out = out { Finder.reveal(out) } }
    }

    static func write(html: String, to url: URL, done: ((URL?) -> Void)? = nil) {
        live.append(PDFExport(html: html, dest: url, done: done))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        web.createPDF(configuration: WKPDFConfiguration()) { result in
            var out: URL?
            if case .success(let data) = result, (try? data.write(to: self.dest)) != nil { out = self.dest }
            self.done?(out)
            PDFExport.live.removeAll { $0 === self }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var app = AppState.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Caps(text: "Project", size: 15, color: BM.bone)
            BigField(label: "Project name", text: $app.project, placeholder: "DONT_CRACK")
            BigStepper(label: "Shoot day", value: $app.day, range: 0...400)
            BigField(label: "Data wrangler", text: $app.operatorName)
            BigField(label: "Folder on each drive", text: $app.template, placeholder: "{project}/{day}/{source}", mono: true)
            Text("{project} {day} {date} {source}").font(BM.mono(12)).foregroundColor(BM.boneDim)
            BigStepper(label: "Files written to one drive at once (all windows)", value: $app.lanesPerVolume, range: 1...4)
            Text("1 suits spinning disks: two windows feeding the same drive take turns file by file. Raise it for fast SSD RAIDs.")
                .font(BM.body(13)).foregroundColor(BM.boneDim).fixedSize(horizontal: false, vertical: true)
        }
        .padding(28)
        .frame(width: 560)
        .bmWindowBackground()
    }
}
