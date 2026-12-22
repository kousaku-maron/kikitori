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
    /// A's own microphone turned on or off, and what it is afterwards.
    struct Switch: Codable { var time: Double; var how: String; var muted: Bool }
    /// Whether A is muted as B's window shows it, each time that changed. Nil when it does not say.
    struct Seen: Codable { var time: Double; var muted: Bool? }
    var note: String
    var seconds: Double
    var lines: [Line]
    var switches: [Switch] = []
    var seenByOther: [Seen] = []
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
    /// The button of one's own microphone, named after what a click does.
    private static let microphone = "^(マイクを|Turn o(n|ff) microphone)"
    /// Who sits where, by the names Meet shows. In memory only.
    private let names: [String: String]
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
        names = people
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
        // What the others see is the answer that does not come from A's page.
        nonisolated(unsafe) var seen: [Raw.Seen] = []
        let witness = steps.contains { ["mic", "key", "muted-by"].contains($0.verb) } ? windows["B"] : nil
        let witnessQueue = DispatchQueue(label: "witness", qos: .utility)
        let witnessTimer = DispatchSource.makeTimerSource(queue: witnessQueue)
        if let witness {
            let (app, me) = (app, names["A"]!)
            witnessTimer.schedule(deadline: .now(), repeating: .milliseconds(200), leeway: .milliseconds(20))
            witnessTimer.setEventHandler {
                let time = Stamp.now().mono - began
                let page = Finder.meetAreas(app: app).first { CFEqual($0.window, witness) }
                let reading = page.flatMap { tree(fromAX: Finder.walk($0.element)) }.map { Meet.extract($0) }
                let muted = reading.flatMap { r in r.tiles.contains { $0.name == me } ? r.muted.contains(me) : nil }
                if seen.isEmpty || seen.last!.muted != muted { seen.append(.init(time: time, muted: muted)) }
            }
        }
        witnessTimer.resume()
        for (i, step) in steps.enumerated() {
            print("\(String(format: "%6.2f", Stamp.now().mono - began)) \(step.verb) \(step.rest)"); fflush(stdout)
            switch step.verb {
            case "note": raw.note = step.rest
            case "wait": wait(Double(step.rest) ?? 1)
            case "say": speak(spoken[i]!, began: began)
            case "mic": toggle(how: "button", began: began) { timed { press(Self.microphone, "AXButton", in: host) } }
            case "key": toggle(how: "shortcut", began: began) { shortcut(in: host) }
            case "muted-by": toggle(how: "by \(step.rest)", began: began) { muteOther(from: windows[step.rest]!) }
            case "camera": press(#"^カメラを"#, "AXButton", in: windows[step.rest]!)
            case "tab": press(cast.otherTab, "AXRadioButton", in: host)
            case "back": press(cast.meetTab, "AXRadioButton", in: host)
            case "leave": press("^(通話から退出|Leave call)$", "AXButton", in: host)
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
        witnessTimer.cancel()
        witnessQueue.sync {}
        raw.seenByOther = seen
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
        for line in lines { press(Self.microphone, "AXButton", in: windows[line.who]!) }
        wait(0.6)
        let delay = 0.3
        let start = Stamp.now().mono - began + delay
        for line in lines { line.player.play(atTime: line.player.deviceCurrentTime + delay) }
        raw.lines += lines.map { .init(who: $0.who, text: $0.text, wav: $0.wav.lastPathComponent, start: start) }
        wait(delay + (lines.map(\.player.duration).max() ?? 0) + 0.3)
        for line in lines { press(Self.microphone, "AXButton", in: windows[line.who]!) }
        wait(0.3)
    }

    /// Does something that changes A's microphone, and notes when and to what. The button names what a
    /// click would do, so its name before says what the microphone is after.
    private func toggle(how: String, began: Double, _ act: () -> Double?) {
        let before = Finder.meetAreas(app: app).first { CFEqual($0.window, windows["A"]!) }
            .flatMap { tree(fromAX: Finder.walk($0.element)) }.flatMap { Meet.extract($0).micMuted }
        guard let before else { return print("       FAILED: cannot see A's microphone") }
        guard let time = act().map({ $0 - began }) else { return }
        raw.switches.append(.init(time: time, how: how, muted: how.hasPrefix("by") ? true : !before))
    }

    /// ⌘D, sent to the browser alone. The page takes it only with the focus in it; anywhere else the
    /// browser makes a bookmark of whatever is in front.
    private func shortcut(in window: AXUIElement) -> Double? {
        var pid: pid_t = 0
        AXUIElementGetPid(app, &pid)
        guard let page = Finder.meetAreas(app: app).first(where: { $0.place == .page && CFEqual($0.window, window) })?.element else { return nil }
        if AX.string(window, kAXMainAttribute) != "1" || NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            NSRunningApplication(processIdentifier: pid)?.activate()
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        AXUIElementSetAttributeValue(page, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        wait(0.3)
        var focus = AX.attr(app, kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }
        while let element = focus, !CFEqual(element, page) { focus = AX.attr(element, kAXParentAttribute).map { $0 as! AXUIElement } }
        guard focus != nil, AX.string(window, kAXMainAttribute) == "1" else { print("       FAILED: the page has no focus"); return nil }
        let time = Stamp.now().mono
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 2, keyDown: down)
            event?.flags = .maskCommand
            event?.postToPid(pid)
        }
        return time
    }

    /// The host's way to mute someone: their row in the people panel, and then the question.
    private func muteOther(from window: AXUIElement) -> Double? {
        guard press("のマイクをミュート$", "AXButton", in: window) else { return nil }
        wait(0.6)
        return timed { press("^ミュート$", "AXButton", in: window) }
    }

    /// When it was done, or nil when it could not be.
    private func timed(_ act: () -> Bool) -> Double? {
        let time = Stamp.now().mono
        return act() ? time : nil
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
