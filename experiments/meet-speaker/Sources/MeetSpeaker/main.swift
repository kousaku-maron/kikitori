import AppKit
import ApplicationServices
import Foundation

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
    guard let pid = AX.chromePID() else { fail("Google Chrome is not running") }
    let sampler = Sampler(pid: pid)
    func nodes() -> Int { Finder.meetAreas(app: sampler.app).first.map { Finder.walk($0.element).count } ?? 0 }
    print("before any switch: \(nodes()) nodes")
    let r = AX.enableWebAccessibility(app: sampler.app, enhanced: false)
    print("AXManualAccessibility set: \(r.manual)")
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

switch command {
case "check":
    let trusted = AX.trusted(prompt: flag("--prompt"))
    print("accessibility trusted: \(trusted)")
    guard let pid = AX.chromePID() else { print("chrome: not running"); exit(0) }
    print("chrome: running")
    guard trusted else { exit(0) }
    let app = AXUIElementCreateApplication(pid)
    let r = AX.enableWebAccessibility(app: app, enhanced: flag("--enhanced"))
    print("AXManualAccessibility set: \(r.manual)")
    Thread.sleep(forTimeInterval: 1)
    print("windows: \(AX.windows(app).count)")
    for a in Finder.meetAreas(app: app) {
        let t0 = Stamp.now().mono
        let n = Finder.walk(a.element)
        print("meet tab: \(n.count) nodes, walk \(Int((Stamp.now().mono - t0) * 1000)) ms, minimized \(a.minimized)")
    }

case "trace":
    guard let out = option("--out") else { fail("trace needs --out DIR") }
    let dir = URL(fileURLWithPath: out)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let sampler = connect()
    let writer = try TraceWriter(url: dir.appendingPathComponent("trace.jsonl"))
    writer.write(TraceLine(k: "meta", t: Stamp.now(), note: "interval_ms=\(Int(interval * 1000)) enhanced=\(flag("--enhanced"))"))
    runLoop(seconds: option("--seconds").flatMap(Double.init), guide: flag("--guide")) { phase in
        writer.write(sampler.sample(), phase: phase)
    }

case "watch":
    guard let out = option("--out") else { fail("watch needs --out FILE") }
    let sampler = connect()
    FileManager.default.createFile(atPath: out, contents: nil)
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
    runLoop(seconds: option("--seconds").flatMap(Double.init), guide: flag("--guide")) { phase in
        let s = sampler.sample()
        let e = s.nodes.map(Meet.extract)
        handle.write(SpeakerLine(t: s.t, walkMs: s.walkMs, window: s.window, phase: phase, reading: e).json())
    }

case "replay":
    guard let path = args.first else { fail("replay needs a trace file") }
    var reader = try TraceReader(url: URL(fileURLWithPath: path))
    while let (line, nodes) = reader.next() {
        guard line.k != "meta" else { continue }
        let e = nodes.map(Meet.extract)
        FileHandle.standardOutput.write(SpeakerLine(t: line.t, walkMs: line.walkMs, window: line.window, phase: line.phase, reading: e).json())
    }

case "analyze":
    guard let path = args.first else { fail("analyze needs a trace file") }
    try Analyze.run(trace: URL(fileURLWithPath: path))

default:
    fail("unknown command \(command)")
}
