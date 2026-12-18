#if os(macOS)
import AppKit
import ApplicationServices
import AVFoundation
import MeetAX
import MeetModel
import SpeakerScenes

/// Who sits in which browser window (out/cast.json). The names Meet shows are read from the windows
/// instead, so that they are in no file.
struct Cast: Codable {
    struct Person: Codable {
        /// The top left corner of the person's window, "x,y".
        var window: String
        /// A voice of `say`.
        var voice: String
    }
    /// By letter. A is the one at this Mac, whose window is recorded.
    var people: [String: Person]
    /// Parts of the titles of the call's tab and of another tab in A's window.
    var meetTab, otherTab: String
}

/// What `record-scene` writes besides ax.jsonl, for `make-scene`.
struct Raw: Codable {
    struct Line: Codable { var who: String; var text: String; var wav: String; var start: Double }
    var note: String
    var seconds: Double
    var lines: [Line]
}

/// Plays a script (scenes/*.txt) in a call that is already open, with each person in a window of
/// this Mac, and writes down what the app would read from A's page and small window.
@MainActor
final class Stage {
    private struct Line { var who: String; var text: String; var player: AVAudioPlayer; var wav: URL }

    private let cast: Cast
    private let out: URL
    private let app: AXUIElement
    private var windows: [String: AXUIElement] = [:]
    private var raw = Raw(note: "", seconds: 0, lines: [])
    private var mask: NameMask
    private var steps: [(verb: String, rest: String)] = []
    private var spoken: [Int: [Line]] = [:]
    private var cover: NSWindow?

    init(script: URL, cast: Cast, pid: pid_t, out: URL) throws {
        (self.cast, self.out, app) = (cast, out, AXUIElementCreateApplication(pid))
        let allowed = try AllowedTexts.ofRepository()
        mask = NameMask(allowed: allowed)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for (letter, person) in cast.people {
            let at = person.window.split(separator: ",").compactMap { Double($0) }
            windows[letter] = AX.windows(app).first { AX.bounds($0).map { abs($0.x - at[0]) < 12 && abs($0.y - at[1]) < 12 } ?? false }
            if windows[letter] == nil { fail("no window at \(person.window) for \(letter)") }
        }
        var people: [String: String] = [:]
        for (letter, window) in windows { people[letter] = Self.owner(of: window, letter, in: app) }
        guard Set(people.values).count == people.count else { fail("two people have the same name in Meet, so their tiles cannot be told apart") }
        mask = NameMask(people: people, allowed: allowed, host: Finder.host)
        for line in try String(contentsOf: script, encoding: .utf8).split(separator: "\n") where !line.hasPrefix("#") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            steps.append((parts[0], parts.count > 1 ? parts[1] : ""))
        }
        // Every line is spoken to a file first, so nothing waits for `say` during the call.
        for (i, step) in steps.enumerated() where step.verb == "say" {
            spoken[i] = try step.rest.components(separatedBy: " | ").enumerated().map { j, part in
                let who = String(part.prefix(1)), text = String(part.dropFirst(2))
                guard let person = cast.people[who] else { fail("nobody is \(who): \(part)") }
                let wav = out.appendingPathComponent("\(i)-\(j).wav")
                let say = Process()
                say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                say.arguments = ["-v", person.voice, "-o", wav.path, "--data-format=LEI16@22050", text]
                try say.run()
                say.waitUntilExit()
                let player = try AVAudioPlayer(contentsOf: wav)
                player.volume = 0.8
                player.prepareToPlay()
                return Line(who: who, text: text, player: player, wav: wav)
            }
        }
    }

    /// The name Meet shows for the account of a window, from the row of the people panel that says "you".
    private static func owner(of window: AXUIElement, _ letter: String, in app: AXUIElement) -> String {
        for area in Finder.meetAreas(app: app) where CFEqual(area.window, window) {
            if let me = tree(fromAX: Finder.walk(area.element)).flatMap({ Meet.extract($0).me }) { return me }
        }
        fail("cannot see who \(letter) is: open the people panel in the window of \(letter)")
    }

    func run() throws {
        let page = MeetPage(camera: CGPreflightScreenCaptureAccess() ? WindowCamera() : nil)
        let host = windows["A"]!
        let queue = DispatchQueue(label: "scene", qos: .utility)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let began = Stamp.now().mono
        nonisolated(unsafe) var looks: [(time: Double, views: [PageView])] = []
        timer.schedule(deadline: .now(), repeating: .milliseconds(200), leeway: .milliseconds(20))
        timer.setEventHandler {
            let time = Stamp.now().mono - began
            // The guests' windows are only on this Mac because everybody is; a real call has A's alone.
            looks.append((time, page.views { $0.place == .miniWindow || CFEqual($0.window, host) }))
        }
        timer.resume()
        for (i, step) in steps.enumerated() {
            print("\(String(format: "%6.2f", Stamp.now().mono - began)) \(step.verb) \(step.rest)"); fflush(stdout)
            switch step.verb {
            case "note": raw.note = step.rest
            case "wait": wait(Double(step.rest) ?? 1)
            case "say": speak(spoken[i]!, began: began)
            case "camera": press(#"^カメラを"#, "AXButton", in: windows[step.rest]!)
            case "tab": press(cast.otherTab, "AXRadioButton", in: host)
            case "back": press(cast.meetTab, "AXRadioButton", in: host)
            case "minimize": minimize(true)
            case "restore": minimize(false)
            case "cover": coverHost()
            case "uncover": cover?.orderOut(nil); cover = nil
            case "open-small": openSmall()
            case "close-small": closeSmall()
            default: fail("unknown step \(step.verb)")
            }
        }
        timer.cancel()
        queue.sync {}
        raw.seconds = Stamp.now().mono - began
        page.close()
        // Nothing of the page is written before this, so no name reaches the disk. Learning from
        // every look first masks a name that shows up in a message before its tile does.
        for look in looks { _ = mask.mask(look.views) }
        let masked = looks.map { (time: $0.time, views: mask.mask($0.views)) }
        mask.hiddenAt.sorted().forEach { print("hidden: a text that is not in allowed-texts.txt, \($0)") }
        try ViewLog.write(masked).write(to: out.appendingPathComponent("ax.jsonl"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(raw).write(to: out.appendingPathComponent("raw.json"))
        print("\(looks.count) looks in \(Int(raw.seconds)) s")
    }

    /// Turns on the microphones of those who speak, plays their lines at once, and turns them off.
    private func speak(_ lines: [Line], began: Double) {
        for line in lines { press("^マイクを", "AXButton", in: windows[line.who]!) }
        wait(0.6)
        let delay = 0.3
        let start = Stamp.now().mono - began + delay
        for line in lines { line.player.play(atTime: line.player.deviceCurrentTime + delay) }
        raw.lines += lines.map { .init(who: $0.who, text: $0.text, wav: $0.wav.lastPathComponent, start: start) }
        wait(delay + (lines.map(\.player.duration).max() ?? 0) + 0.3)
        for line in lines { press("^マイクを", "AXButton", in: windows[line.who]!) }
        wait(0.3)
    }

    @discardableResult
    private func press(_ pattern: String, _ role: String, in root: AXUIElement, inPage: Bool = true) -> Bool {
        var stack = [root]
        while let el = stack.popLast() {
            let (node, kids) = AX.read(el, path: "")
            if node.role == role, (node.title ?? node.desc ?? "").range(of: pattern, options: .regularExpression) != nil {
                AXUIElementPerformAction(el, kAXPressAction as CFString)
                return true
            }
            if inPage || node.role != "AXWebArea" { stack.append(contentsOf: kids.reversed()) }
        }
        print("       FAILED: no \(role) \(pattern)")
        return false
    }

    private func minimize(_ on: Bool) {
        AXUIElementSetAttributeValue(windows["A"]!, kAXMinimizedAttribute as CFString, on as CFBoolean)
    }

    private func coverHost() {
        guard let b = AX.bounds(windows["A"]!), let screen = NSScreen.screens.first else { return }
        let panel = NSWindow(contentRect: NSRect(x: b.x, y: screen.frame.height - b.y - b.h, width: b.w, height: b.h),
                             styleMask: .borderless, backing: .buffered, defer: false)
        panel.backgroundColor = .darkGray
        panel.isReleasedWhenClosed = false
        panel.orderFrontRegardless()
        cover = panel
    }

    private func openSmall() {
        guard press("^その他のオプション", "AXPopUpButton", in: windows["A"]!) || press("^その他のオプション", "AXButton", in: windows["A"]!) else { return }
        wait(0.8)
        press("ピクチャー イン ピクチャーを開く", "AXMenuItem", in: windows["A"]!)
    }

    private func closeSmall() {
        guard let small = Finder.meetAreas(app: app).first(where: { $0.place == .miniWindow }) else { return print("       FAILED: no small window") }
        press("^Close$", "AXButton", in: small.window, inPage: false)
    }
}
#endif
