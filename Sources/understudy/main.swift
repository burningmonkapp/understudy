// understudy — the engine from the command line (scripting, CI, and a fallback when the app isn't open).
//
//   understudy offload --source CARD [--source CARD2] --dest NAME=PATH[:role] ... [options]
//       --hash xxh64[,md5,...]   checksums (first one goes in the ASC MHL)   default xxh64
//       --template "{source}"    folder under each destination ({source} {project} {day} {date})
//       --project NAME --day N --operator NAME
//       --no-verify              don't read destinations back
//       --verify-source          read the source a second time and compare
//       --no-mhl  --no-mirror
//       --report FILE.html  --json FILE.json
//   understudy mirror NAME=PATH NAME=PATH ... [--deep] [--report FILE.html] [--json FILE.json]
//       exit status 0 = drives are mirrors, 2 = they aren't
//   understudy repair NAME=PATH NAME=PATH ... --from NAME [--deep]
//       copies everything missing from some drives over from NAME (verified, recorded in ASC MHL)
//   understudy hash FILE [--hash xxh64,md5]
import Foundation
import UnderstudyCore

setvbuf(stdout, nil, _IOLBF, 0)
var args = Array(CommandLine.arguments.dropFirst())

func die(_ s: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("understudy: " + s + "\n").utf8))
    exit(code)
}

func take(_ flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

func takeAll(_ flag: String) -> [String] {
    var out = [String]()
    while let v = take(flag) { out.append(v) }
    return out
}

func has(_ flag: String) -> Bool {
    guard let i = args.firstIndex(of: flag) else { return false }
    args.remove(at: i)
    return true
}

func parseHashes(_ s: String?) -> [HashKind] {
    guard let s = s else { return [.xxh64] }
    return s.split(separator: ",").map { k in
        guard let h = HashKind(rawValue: String(k).lowercased()) else { die("unknown hash \(k) (xxh64 xxh3 xxh128 md5 sha1 c4)") }
        return h
    }
}

/// NAME=PATH[:role]
func member(_ s: String) -> (String, URL, DestinationRole) {
    guard let eq = s.firstIndex(of: "=") else { die("expected NAME=PATH, got \(s)") }
    let name = String(s[..<eq])
    var path = String(s[s.index(after: eq)...])
    var role = DestinationRole.client
    if let c = path.lastIndex(of: ":"), let r = DestinationRole(rawValue: String(path[path.index(after: c)...]).lowercased()) {
        role = r
        path = String(path[..<c])
    }
    return (name, URL(fileURLWithPath: path).standardizedFileURL, role)
}

func printMirror(_ m: MirrorReport) {
    print(m.isMirrored ? "MIRRORED: \(m.summaryLine)" : "NOT MIRRORED: \(m.summaryLine)")
    for i in m.issues {
        print("  [\(i.kind.rawValue)] \(i.headline.isEmpty ? i.path : i.headline)")
        if !i.detail.isEmpty { print("      \(i.detail)") }
    }
}

guard let cmd = args.first else { die("usage: understudy offload|mirror|repair|hash … (see the top of main.swift)") }
args.removeFirst()

switch cmd {
case "offload":
    let sources = takeAll("--source").map { URL(fileURLWithPath: $0).standardizedFileURL }
    let dests = takeAll("--dest").map { s -> Destination in
        let (n, u, r) = member(s)
        return Destination(name: n, root: u, role: r)
    }
    if sources.isEmpty || dests.isEmpty { die("offload needs at least one --source and one --dest") }
    var spec = OffloadSpec(sources: sources, destinations: dests)
    spec.hashes = parseHashes(take("--hash"))
    if let t = take("--template") { spec.folderTemplate = t }
    if let p = take("--project") { spec.project = p }
    if let d = take("--day") { spec.day = Int(d) }
    if let o = take("--operator") { spec.operatorName = o }
    if has("--no-verify") { spec.verifyDestinations = false }
    if has("--verify-source") { spec.verifySource = true }
    if has("--no-mhl") { spec.writeMHL = false }
    if has("--no-mirror") { spec.mirrorCheck = false }
    let reportPath = take("--report")
    let jsonPath = take("--json")
    let job = OffloadJob(spec: spec)
    if let s = ProcessInfo.processInfo.environment["UNDERSTUDY_CODEX_SETTLE"], let v = Double(s) { job.codexSettleInterval = v }
    var lastPhase = ""
    let rec = job.run { ev in
        switch ev {
        case .progress(let p):
            if p.phase != lastPhase { print("== \(p.phase)"); lastPhase = p.phase }
        case .file(let f):
            let marks = dests.map { d in "\(d.name):\(f.destinations[d.id.uuidString]?.status.rawValue ?? "none")" }.joined(separator: " ")
            print("  \(f.ok ? "OK  " : "FAIL") \(f.destinationPath)  \(Fmt.bytes(f.size))  \(marks)")
            for d in dests { if let e = f.destinations[d.id.uuidString]?.error { print("       \(d.name): \(e)") } }
        case .warning(let w): print("  ! \(w)")
        case .log(let l): print("  \(l)")
        }
    }
    if let r = reportPath { try? Data(Report.offloadHTML(rec).utf8).write(to: URL(fileURLWithPath: r)) }
    if let j = jsonPath { try? RecordLibrary.encoder().encode(rec).write(to: URL(fileURLWithPath: j)) }
    print("\(rec.ok ? "ALL VERIFIED" : "FAILURES: \(rec.failedFiles.count)") — \(rec.files.count) files, \(Fmt.bytes(rec.totalBytes)) in \(Fmt.duration(rec.seconds))")
    if let m = rec.mirrorAfter { printMirror(m) }
    exit(rec.ok ? 0 : 1)

case "mirror", "repair":
    let deep = has("--deep")
    let reportPath = take("--report")
    let jsonPath = take("--json")
    let from = take("--from")
    let members = args.map { s -> MirrorMember in
        let (n, u, r) = member(s)
        return MirrorMember(name: n, root: u, role: r)
    }
    if members.count < 2 { die("give at least two drives as NAME=PATH") }
    var m = MirrorCheck.run(members: members, deep: deep)
    if cmd == "repair" {
        guard let fromName = from, let src = members.first(where: { $0.name == fromName }) else { die("repair needs --from NAME") }
        for i in m.issues where i.kind == .missing && i.presentOn.contains(src.name) {
            let targets = members.filter { i.missingFrom.contains($0.name) }
            let r = MirrorRepair.copyMissing(i, from: src, to: targets)
            print("repaired \(i.path): \(r.copied.count) copied, \(r.failed.count) failed")
            for (p, e) in r.failed { print("  FAIL \(p): \(e)") }
        }
        m = MirrorCheck.run(members: members, deep: deep)
    }
    printMirror(m)
    if let r = reportPath { try? Data(Report.mirrorHTML(m).utf8).write(to: URL(fileURLWithPath: r)) }
    if let j = jsonPath { try? RecordLibrary.encoder().encode(m).write(to: URL(fileURLWithPath: j)) }
    exit(m.isMirrored ? 0 : 2)

case "hash":
    let kinds = parseHashes(take("--hash"))
    for p in args {
        do {
            let r = try FileHasher.hash(URL(fileURLWithPath: p), kinds: kinds)
            print(kinds.map { "\($0.rawValue) \(r.digests[$0]!)" }.joined(separator: "  ") + "  \(p)")
        } catch { die("\(error)") }
    }

default:
    die("unknown command \(cmd)")
}
