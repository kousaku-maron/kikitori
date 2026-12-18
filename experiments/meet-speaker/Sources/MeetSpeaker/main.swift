#if os(macOS)
import AppKit
import ApplicationServices
import Foundation
import MeetModel
import MeetScreen
import ImageIO

// Usage:
//   meet-speaker check [--prompt]                 permission, Chrome, and whether a Meet tab is visible
//   meet-speaker trace --out DIR [--guide] [--seconds N] [--interval-ms 200] [--enhanced]
//   meet-speaker watch --out FILE [--seconds N] [--interval-ms 200] [--enhanced]
//   meet-speaker replay TRACE                     speaker JSON Lines from a trace, to stdout
//   meet-speaker analyze TRACE                    which AX features follow the guide's talk/quiet steps
//
// Run trace and watch through `open` (see build.sh) so the Accessibility permission belongs to
// MeetSpeaker.app, not to the terminal.

var args = Array(CommandLine.arguments.dropFirst())
let command = args.isEmpty ? "check" : args.removeFirst()

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func flag(_ name: String) -> Bool { args.contains(name) }
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let interval = (option("--interval-ms").flatMap(Double.init) ?? 200) / 1000

/// Waits (up to 15 minutes) for the Accessibility permission and a visible Meet tab with a built
/// web tree, logging which switch made Chrome build it.
func connect() -> Sampler {
    var asked = false
    for _ in 0..<900 {
        if AX.trusted(prompt: !asked) { break }
        asked = true
        Thread.sleep(forTimeInterval: 1)
    }
    guard AX.trusted(prompt: false) else { fail("not trusted: allow MeetSpeaker in System Settings > Privacy & Security > Accessibility") }
    let browsers = AX.runningBrowsers()
    guard !browsers.isEmpty else { fail("no Chromium browser is running") }
    for b in browsers {
        let app = AXUIElementCreateApplication(b.pid)
        print("\(b.bundleID): AXWindows error \(AX.windowsError(app)), windows \(AX.windows(app).count), meet tabs before switch \(Finder.meetAreas(app: app).count)")
        print("\(b.bundleID): AXManualAccessibility set: \(AX.enableWebAccessibility(app: app, enhanced: false).manual)")
    }
    // Wait (up to 15 minutes) until one browser shows a Meet tab in front.
    var found: (bundleID: String, pid: pid_t)?
    for i in 0..<900 {
        Thread.sleep(forTimeInterval: 1)
        found = browsers.first { !Finder.meetAreas(app: AXUIElementCreateApplication($0.pid)).isEmpty }
        if found != nil { break }
        if i % 10 == 0 { print("waiting for a Meet tab in front (+\(i + 1)s)"); fflush(stdout) }
    }
    guard let chosen = found else { fail("no Meet tab in front of any browser window") }
    print("using \(chosen.bundleID)")
    let sampler = Sampler(pid: chosen.pid, bundleID: chosen.bundleID)
    func nodes() -> Int { Finder.meetAreas(app: sampler.app).first.map { Finder.walk($0.element).count } ?? 0 }
    for i in 0..<300 {
        Thread.sleep(forTimeInterval: 1)
        let n = nodes()
        if i % 5 == 0 { print("after AXManualAccessibility +\(i + 1)s: \(n) nodes") }
        if n > 50 { print("ready: \(n) nodes"); break }
        if i == 10 || (i == 0 && flag("--enhanced")) {
            let e = AX.enableWebAccessibility(app: sampler.app, enhanced: true)
            print("AXEnhancedUserInterface set: \(e.enhanced ?? -1)")
        }
    }
    fflush(stdout)
    return sampler
}

/// Runs `tick` every `interval` on the main run loop, then exits after `seconds` (or when the guide ends).
func runLoop(seconds: Double?, guide: Bool, tick: @escaping (_ phase: String?) -> Void) -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let panel = guide ? GuidePanel() : nil
    let start = Stamp.now().mono
    Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
        let elapsed = Stamp.now().mono - start
        var phase: String?
        if guide {
            guard let (step, remaining, next) = Script.step(at: elapsed) else { exit(0) }
            panel?.show(step, remaining: remaining, next: next)
            phase = step.label
        }
        if let seconds, elapsed > seconds { exit(0) }
        tick(phase)
    }
    app.run()
    exit(0)
}

func savePNG(_ image: CGImage, _ url: URL) {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

switch command {
case "check":
    let trusted = AX.trusted(prompt: flag("--prompt"))
    print("accessibility trusted: \(trusted)")
    guard trusted else { exit(0) }
    for b in AX.runningBrowsers() {
        let app = AXUIElementCreateApplication(b.pid)
        print("\(b.bundleID): AXWindows error \(AX.windowsError(app)), windows \(AX.windows(app).count)")
        print("\(b.bundleID): AXManualAccessibility set: \(AX.enableWebAccessibility(app: app, enhanced: flag("--enhanced")).manual)")
        Thread.sleep(forTimeInterval: 1)
        for a in Finder.meetAreas(app: app) {
            let t0 = Stamp.now().mono
            let n = Finder.walk(a.element)
            print("\(b.bundleID): meet tab: \(n.count) nodes, walk \(Int((Stamp.now().mono - t0) * 1000)) ms, minimized \(a.minimized)")
        }
    }

case "webareas":
    // Lists web areas by host only (no path, so no meeting codes), with depth, to debug finding.
    for b in AX.runningBrowsers() {
        let app = AXUIElementCreateApplication(b.pid)
        for w in AX.windows(app) {
            var stack: [(AXUIElement, Int)] = [(w, 0)]
            var roles: [String: Int] = [:]
            while let (el, d) = stack.popLast() {
                let role = AX.string(el, kAXRoleAttribute) ?? "?"
                roles[role, default: 0] += 1
                if role == "AXWebArea" {
                    let url = AX.string(el, "AXURL").flatMap { URL(string: $0)?.host } ?? "-"
                    print("\(b.bundleID) webarea depth \(d) host \(url) children \(AX.children(el).count)")
                }
                if d < 40 { stack.append(contentsOf: AX.children(el).map { ($0, d + 1) }) }
            }
            print("\(b.bundleID) window roles: \(roles.sorted { $0.value > $1.value }.prefix(12).map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
        }
    }

case "trace":
    guard let out = option("--out") else { fail("trace needs --out DIR") }
    let dir = URL(fileURLWithPath: out)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if flag("--short") { Script.active = Script.short }
    let sampler = connect()
    let writer = try TraceWriter(url: dir.appendingPathComponent("trace.jsonl"))
    writer.write(TraceLine(k: "meta", t: Stamp.now(), note: "interval_ms=\(Int(interval * 1000)) enhanced=\(flag("--enhanced"))"))
    // Screenshots (for screen analysis): one at the start, and two after each talk cue begins.
    let shots = flag("--screenshots")
    var lastPhase: String?
    var phaseStart = 0.0
    var taken = Set<String>()
    func shoot(_ name: String) {
        guard let id = sampler.meetWindowID() else { print("screenshot \(name): Meet window not found"); return }
        let url = dir.appendingPathComponent("shot-\(name).png")
        Task {
            do {
                guard let f = try await WindowCapture(windowID: id).frame(), let cg = f.image.cgImage() else { return }
                savePNG(cg, url)
                print("screenshot \(name): \(f.image.width)x\(f.image.height)")
            } catch { print("screenshot \(name): \(error)") }
            fflush(stdout)
        }
    }
    runLoop(seconds: option("--seconds").flatMap(Double.init), guide: flag("--guide")) { phase in
        let s = sampler.sample()
        writer.write(s, phase: phase)
        guard shots else { return }
        if phase != lastPhase { lastPhase = phase; phaseStart = s.t.mono }
        let since = s.t.mono - phaseStart
        let label = phase ?? "none"
        if taken.isEmpty, s.nodes != nil { taken.insert("start"); shoot("start") }
        if label.contains("talk") {
            for at in [1.0, 2.5] where since >= at && !taken.contains("\(label)-\(at)") {
                taken.insert("\(label)-\(at)")
                shoot("\(label.replacingOccurrences(of: ":", with: "_"))-\(Int(at * 1000))ms")
            }
        }
    }

case "watch":
    guard let out = option("--out") else { fail("watch needs --out FILE") }
    let sampler = connect()
    FileManager.default.createFile(atPath: out, contents: nil)
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
    runLoop(seconds: option("--seconds").flatMap(Double.init), guide: flag("--guide")) { phase in
        let s = sampler.sample()
        let e = s.nodes.flatMap(tree(fromAX:)).map { Meet.extract($0) }
        handle.write(SpeakerLine(t: s.t, walkMs: s.walkMs, window: s.window, phase: phase, reading: e).json())
    }

case "replay":
    guard let path = args.first else { fail("replay needs a trace file") }
    var reader = try TraceReader(url: URL(fileURLWithPath: path))
    while let (line, nodes) = reader.next() {
        guard line.k != "meta" else { continue }
        let e = nodes.flatMap(tree(fromAX:)).map { Meet.extract($0) }
        FileHandle.standardOutput.write(SpeakerLine(t: line.t, walkMs: line.walkMs, window: line.window, phase: line.phase, reading: e).json())
    }

case "analyze":
    guard let path = args.first else { fail("analyze needs a trace file") }
    try Analyze.run(trace: URL(fileURLWithPath: path))

default:
    fail("unknown command \(command)")
}

#else
print("meet-speaker reads macOS AX and runs only on macOS. The Meet rules live in MeetModel.")
#endif
