#if os(macOS)
import AppKit
import ApplicationServices
import Foundation
import MeetAX
import MeetModel
import MeetScreen
import SpeakerCues
import ImageIO

// Usage:
//   meet-speaker check [--prompt]                 permission, Chrome, and whether a Meet tab is visible
//   meet-speaker trace --out DIR [--guide] [--seconds N] [--interval-ms 200] [--enhanced]
//         --field | --people | --short   which guide script; --screenshots also saves window images
//         --browser chrome|dia           else the first browser with a Meet tab in front
//         --pid N --host HOST --no-switch   another process and page, for cdp/ax-latency.mjs
//   meet-speaker permit-screen --guide            asks for the screen recording permission
//   meet-speaker watch --out FILE [--seconds N] [--no-screen]    reads as the app does: FILE gets speakers.jsonl, and
//         readings.jsonl beside it every reading
//   meet-speaker replay TRACE                     speaker JSON Lines from a trace, to stdout
//   meet-speaker cues TRACE                       speakers.jsonl as the app would write it, to stdout
//   meet-speaker record-scene SCRIPT --cast FILE --out DIR [--browser dia|chrome]
//   meet-speaker make-scene DIR SCENE             both described in Packages/MeetingSpeakers/Scenes/README.md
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

/// Sleeps while the run loop keeps going, so the guide panel stays drawn.
func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

let interval = (option("--interval-ms").flatMap(Double.init) ?? 200) / 1000

/// Waits (up to 15 minutes) for the Accessibility permission and a visible Meet tab with a built
/// web tree, logging which switch made Chrome build it.
func connect(panel: GuidePanel? = nil) -> Sampler {
    var asked = false
    for _ in 0..<900 {
        if AX.trusted(prompt: !asked) { break }
        asked = true
        wait(1)
    }
    guard AX.trusted(prompt: false) else { fail("not trusted: allow MeetSpeaker in System Settings > Privacy & Security > Accessibility") }
    let browsers = option("--pid").flatMap(pid_t.init).map { [(bundleID: "pid \($0)", pid: $0)] }
        ?? AX.runningBrowsers().filter { b in option("--browser").map { b.bundleID.lowercased().hasSuffix($0) } ?? true }
    if let host = option("--host") { Finder.host = host }
    guard !browsers.isEmpty else { fail("no Chromium browser is running") }
    for b in browsers {
        let app = AXUIElementCreateApplication(b.pid)
        print("\(b.bundleID): AXWindows error \(AX.windowsError(app)), windows \(AX.windows(app).count), meet tabs before switch \(Finder.meetAreas(app: app).count)")
        if flag("--no-switch") { continue }
        // Chrome has no AXManualAccessibility (-25205), so it needs AXEnhancedUserInterface.
        let manual = AX.enableWebAccessibility(app: app, enhanced: false).manual
        print("\(b.bundleID): AXManualAccessibility set: \(manual)")
        if manual != 0 { print("\(b.bundleID): AXEnhancedUserInterface set: \(AX.enableWebAccessibility(app: app, enhanced: true).enhanced ?? -1)") }
    }
    // Wait (up to 15 minutes) until one browser shows a Meet tab in front.
    panel?.show("Meet のタブを前面に出してください。見つかると自動で始まります")
    var found: (bundleID: String, pid: pid_t)?
    for i in 0..<900 {
        wait(1)
        found = browsers.first { Finder.meetAreas(app: AXUIElementCreateApplication($0.pid)).contains { $0.place == .page } }
        if found != nil { break }
        if i % 10 == 0 { print("waiting for a Meet tab in front (+\(i + 1)s)"); fflush(stdout) }
    }
    guard let chosen = found else { fail("no Meet tab in front of any browser window") }
    print("using \(chosen.bundleID)"); fflush(stdout)
    let sampler = Sampler(pid: chosen.pid, bundleID: chosen.bundleID)
    func nodes() -> Int { Finder.meetAreas(app: sampler.app).first.map { Finder.walk($0.element).count } ?? 0 }
    for i in 0..<300 {
        wait(1)
        let n = nodes()
        if i % 5 == 0 { print("after AXManualAccessibility +\(i + 1)s: \(n) nodes") }
        if n > 20 { print("ready: \(n) nodes"); break }
        if flag("--no-switch") { if i == 3 { break } else { continue } }
        if i == 10 || (i == 0 && flag("--enhanced")) {
            let e = AX.enableWebAccessibility(app: sampler.app, enhanced: true)
            print("AXEnhancedUserInterface set: \(e.enhanced ?? -1)")
        }
    }
    fflush(stdout)
    return sampler
}

/// Runs `tick` every `interval` on the main run loop, then exits after `seconds` (or when the guide ends).
func runLoop(seconds: Double?, panel: GuidePanel?, tick: @escaping (_ phase: String?) -> Void) -> Never {
    let start = Stamp.now().mono
    Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
        let elapsed = Stamp.now().mono - start
        var phase: String?
        if let panel {
            guard let (step, remaining, next) = Script.step(at: elapsed) else { exit(0) }
            panel.show(step, remaining: remaining, next: next)
            phase = step.label
        }
        if let seconds, elapsed > seconds { exit(0) }
        tick(phase)
    }
    NSApplication.shared.run()
    exit(0)
}

func makePanel() -> GuidePanel? {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.finishLaunching()
    return flag("--guide") ? GuidePanel() : nil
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
    print("screen recording allowed: \(CGPreflightScreenCaptureAccess())")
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

case "permit-screen":
    // Asks for the screen recording permission with a panel saying why. The grant only reaches a
    // new process, so run `check` to see it.
    let panel = makePanel()
    panel?.show("スクリーンショットのため「画面収録とシステムオーディオ録音」で MeetSpeaker をオンにしてください。再起動を聞かれたら「あとで」を選んでください")
    _ = CGRequestScreenCaptureAccess()
    wait(option("--seconds").flatMap(Double.init) ?? 120)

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
    if flag("--field") { Script.active = Script.field }
    if flag("--people") { Script.active = Script.people }
    if flag("--short") { Script.active = Script.short }
    let panel = makePanel()
    let sampler = connect(panel: panel)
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
        Task.detached {
            do {
                guard let f = try await WindowCapture(windowID: id).frame(), let cg = f.image.cgImage() else { return }
                savePNG(cg, url)
                print("screenshot \(name): \(f.image.width)x\(f.image.height)")
            } catch { print("screenshot \(name): \(error)") }
            fflush(stdout)
        }
    }
    runLoop(seconds: option("--seconds").flatMap(Double.init), panel: panel) { phase in
        let s = sampler.sample()
        writer.write(s, phase: phase)
        guard shots else { return }
        if phase != lastPhase { lastPhase = phase; phaseStart = s.t.mono }
        let since = s.t.mono - phaseStart
        let label = phase ?? "none"
        if taken.isEmpty, s.nodes != nil { taken.insert("start"); shoot("start") }
        if label.contains("talk") || label.contains("quiet") {
            for at in label.contains("talk") ? [1.5, 3.5] : [3.5] where since >= at && !taken.contains("\(label)-\(at)") {
                taken.insert("\(label)-\(at)")
                shoot("\(label.replacingOccurrences(of: ":", with: "_"))-\(Int(at * 1000))ms")
            }
        }
    }

case "watch":
    // The app's own path: MeetPage decides when the page can be believed, CueTracker makes the cues.
    guard let out = option("--out") else { fail("watch needs --out FILE") }
    let panel = makePanel()
    let readings = URL(fileURLWithPath: out).deletingLastPathComponent().appendingPathComponent("readings.jsonl")
    FileManager.default.createFile(atPath: readings.path, contents: nil)
    let handle = try FileHandle(forWritingTo: readings)
    let page = MeetPage(camera: !flag("--no-screen") && CGPreflightScreenCaptureAccess() ? WindowCamera() : nil)
    var watched = CueTracker()
    var ended: [SpeakerCue] = []
    let began = Stamp.now().mono
    let limit = option("--seconds").flatMap(Double.init)
    runLoop(seconds: limit.map { $0 + 5 }, panel: panel) { phase in
        let t = Stamp.now()
        let reading = page.look()
        handle.write(SpeakerLine(t: t, walkMs: (Stamp.now().mono - t.mono) * 1000, phase: phase, reading: reading).json())
        ended += watched.look(reading, at: t.mono - began)
        guard let limit, t.mono - began > limit else { return }
        page.close()
        let cues = watched.settle(ended + watched.finish(), duration: t.mono - began)
        try? SpeakerLog.encode(cues).write(to: URL(fileURLWithPath: out))
        exit(0)
    }

case "replay":
    guard let path = args.first else { fail("replay needs a trace file") }
    var reader = try TraceReader(url: URL(fileURLWithPath: path))
    while let (line, nodes) = reader.next() {
        guard line.k != "meta" else { continue }
        let e = nodes.flatMap { tree(fromAX: $0) }.map { Meet.extract($0) }
        FileHandle.standardOutput.write(SpeakerLine(t: line.t, walkMs: line.walkMs, window: line.window, phase: line.phase, reading: e).json())
    }

case "cues":
    guard let path = args.first else { fail("cues needs a trace file") }
    var trace = try TraceReader(url: URL(fileURLWithPath: path))
    var tracker = CueTracker()
    var cues: [SpeakerCue] = []
    var started: Double?
    var end = 0.0
    while let (line, nodes) = trace.next() {
        guard line.k != "meta" else { continue }
        let t = line.t.mono - (started ?? line.t.mono)
        if started == nil { started = line.t.mono }
        let live = line.window.map { $0.meetTabs > 0 && !$0.minimized } ?? true
        cues += tracker.look((live ? nodes : nil).flatMap { tree(fromAX: $0) }.map { Meet.extract($0) }, at: t)
        end = t
    }
    cues += tracker.finish()
    FileHandle.standardOutput.write(SpeakerLog.encode(tracker.settle(cues, duration: end)))

case "record-scene":
    guard let script = args.first, let cast = option("--cast"), let out = option("--out") else { fail("record-scene needs SCRIPT, --cast, and --out") }
    guard AX.trusted(prompt: true) else { fail("not trusted: allow MeetSpeaker in System Settings > Privacy & Security > Accessibility") }
    _ = makePanel()
    guard let browser = AX.runningBrowsers().first(where: { b in option("--browser").map { b.bundleID.lowercased().hasSuffix($0) } ?? true }) else { fail("no browser") }
    try MainActor.assumeIsolated {
        try Stage(script: URL(fileURLWithPath: script), cast: JSONDecoder().decode(Cast.self, from: Data(contentsOf: URL(fileURLWithPath: cast))),
                  pid: browser.pid, out: URL(fileURLWithPath: out)).run()
    }

case "make-scene":
    guard args.count >= 2 else { fail("make-scene needs DIR and SCENE") }
    try MakeScene.run(raw: URL(fileURLWithPath: args[0]), to: URL(fileURLWithPath: args[1]))

case "analyze":
    guard let path = args.first else { fail("analyze needs a trace file") }
    try Analyze.run(trace: URL(fileURLWithPath: path))

default:
    fail("unknown command \(command)")
}

#else
print("meet-speaker reads macOS AX and runs only on macOS. The Meet rules live in MeetModel.")
#endif
