import AppKit
import SwiftUI
import UnderstudyCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }
}

@main
struct UnderstudyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup("Offload", id: "station") {
            StationView()
                .frame(minWidth: 1180, minHeight: 820)
                .preferredColorScheme(.dark)
        }
        .windowStyle(HiddenTitleBarWindowStyle())
        .commands {
            CommandGroup(replacing: .newItem) {
                NewWindowButton()
            }
            CommandMenu("Drives") {
                OpenWindowButton(title: "Mirror Check", id: "mirror", key: "m")
                OpenWindowButton(title: "Reports", id: "reports", key: "r")
            }
        }

        Window("Mirror Check", id: "mirror") {
            MirrorView()
                .frame(minWidth: 1180, minHeight: 760)
                .preferredColorScheme(.dark)
        }
        .windowStyle(HiddenTitleBarWindowStyle())

        Window("Reports", id: "reports") {
            ReportsView()
                .frame(minWidth: 980, minHeight: 600)
                .preferredColorScheme(.dark)
        }
        .windowStyle(HiddenTitleBarWindowStyle())

        Settings {
            SettingsView().preferredColorScheme(.dark)
        }
    }
}

struct NewWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("New Offload Window") { openWindow(id: "station") }.keyboardShortcut("n", modifiers: [.command])
    }
}

struct OpenWindowButton: View {
    let title: String
    let id: String
    let key: Character
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button(title) { openWindow(id: id) }.keyboardShortcut(KeyEquivalent(key), modifiers: [.command, .shift])
    }
}

/// Self-test used by CI: UNDERSTUDY_DEMO=<folder> holding CARD_A, CARD_B, MASTER, CLIENT (and a stray
/// SOUND folder already on CLIENT). Window 1 offloads CARD_A and window 2 CARD_B to both drives at the
/// same time; the pre-flight mirror sheet is shown and answered; then Mirror Check runs, and a repair.
/// Writes marker files into the demo folder so CI knows when to take screenshots.
enum Demo {
    static let repairNote = Notification.Name("UnderstudyDemoRepair")
    static var root: URL? { ProcessInfo.processInfo.environment["UNDERSTUDY_DEMO"].map { URL(fileURLWithPath: $0) } }
    private static var counter = 0

    static func nextIndex() -> Int? {
        guard root != nil else { return nil }
        counter += 1
        return counter
    }

    static func mark(_ name: String) {
        guard let r = root else { return }
        try? Data().write(to: r.appendingPathComponent("marker-" + name))
    }

    static func configure(_ s: Station, index: Int?, openWindow: OpenWindowAction) {
        guard let r = root, let i = index, i <= 2, s.sources.isEmpty else { return }
        let app = AppState.shared
        app.project = "DEMO"
        app.day = 3
        app.template = "{project}/{day}/{source}"
        s.addSource(r.appendingPathComponent(i == 1 ? "CARD_A" : "CARD_B"))
        s.addDestination(r.appendingPathComponent("MASTER"))
        s.addDestination(r.appendingPathComponent("CLIENT"))
        s.alsoMD5 = true
        if i == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { openWindow(id: "station") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0 + Double(i)) { s.start() }
        // Answer the pre-flight sheet after it has been on screen for a while.
        var answered = false
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { t in
            if s.pendingMirror != nil && !answered {
                answered = true
                mark("preflight-\(i)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { s.answerMirror(goAhead: true) }
            }
            if s.state == .done {
                t.invalidate()
                mark("done-\(i)")
                if i == 2 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        app.mirrorMembers = s.mirrorMembers()
                        app.mirrorAutoRun = true
                        openWindow(id: "mirror")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { mark("mirror-shown") }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { NotificationCenter.default.post(name: repairNote, object: nil) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 16) {
                            mark("repaired")
                            if let rec = s.record {
                                PDFExport.write(html: Report.offloadHTML(rec), to: r.appendingPathComponent("report.pdf")) { _ in mark("pdf") }
                            }
                        }
                    }
                }
            }
        }
    }
}
