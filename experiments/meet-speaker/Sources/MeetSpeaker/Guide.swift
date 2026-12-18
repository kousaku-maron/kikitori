#if os(macOS)
import MeetAX
import MeetModel
import AppKit

/// A scripted session: each step tells the owner what to do, and its label goes into the trace
/// as the ground truth for that stretch of time.
struct Step {
    var label: String
    var text: String
    var seconds: Double
}

enum Script {
    /// Two rounds of "talk into the phone / stay quiet".
    static func talk(_ prefix: String, device: String = "phone") -> [Step] {
        let say = device == "phone" ? "スマホに向かって話す" : "Mac に向かって話す"
        return (1...2).flatMap { i in [
            Step(label: "\(prefix):\(device)-talk\(i)", text: say, seconds: 6),
            Step(label: "\(prefix):quiet\(i)", text: "黙る", seconds: 6),
        ] }
    }

    static let session: [Step] = {
        var s: [Step] = []
        func add(_ label: String, _ text: String, _ seconds: Double) { s.append(Step(label: label, text: text, seconds: seconds)) }
        add("ready", "Meet の通話に入り、タイル表示のまま待つ。Mac はミュート、スマホはミュート解除", 20)
        s += talk("tile")
        add("setup:self", "スマホをミュートし、Mac のミュートを解除", 12)
        s += talk("tile-self", device: "mac")
        add("setup:self-back", "Mac をミュートし、スマホのミュートを解除", 12)
        add("setup:spotlight", "レイアウトを「スポットライト」に変える", 15)
        s += talk("spotlight")
        add("setup:share", "画面共有を始める（何も映っていないタブなど）", 25)
        s += talk("share")
        add("setup:background", "共有を止め、レイアウトを「自動」に戻す。そのあと Finder をクリックしてブラウザを背面に", 25)
        s += talk("background")
        add("setup:minimized", "ブラウザの Meet ウィンドウを最小化する", 12)
        s += talk("minimized")
        add("setup:othertab", "ブラウザのウィンドウを戻し、同じウィンドウで新しいタブを開いて表示したままにする", 20)
        s += talk("othertab")
        add("end", "終わりです。Meet タブに戻して通話を抜けてかまいません", 5)
        return s
    }()

    static func phoneRounds(_ prefix: String) -> [Step] {
        (1...2).flatMap { i in [
            Step(label: "\(prefix):phone-talk\(i)", text: "今: スマホに向かって、区切らず話し続ける", seconds: 6),
            Step(label: "\(prefix):quiet\(i)", text: "黙る", seconds: 5),
        ] }
    }

    /// About a minute in a second browser: one more participant, then a change of speaker with the cameras on.
    static let people: [Step] =
        [Step(label: "ready", text: "このまま待つ。スマホはミュート解除、ほかはミュート", seconds: 8)]
        + phoneRounds("three")
        + [Step(label: "setup:camera", text: "スマホと、もう一方のブラウザのカメラをオンにする", seconds: 25)]
        + phoneRounds("camera")
        + [Step(label: "setup:switch", text: "スマホをミュートし、もう一方のブラウザのミュートを解除", seconds: 14),
           Step(label: "switch:mac-talk1", text: "今: Mac に向かって話し続ける", seconds: 6),
           Step(label: "switch:quiet1", text: "黙る", seconds: 5),
           Step(label: "switch:mac-talk2", text: "今: Mac に向かって話し続ける", seconds: 6),
           Step(label: "switch:quiet2", text: "黙る", seconds: 5)]
        + [Step(label: "end", text: "これで全部終わりです。ありがとうございました。通話を抜けてかまいません", seconds: 8)]

    /// About six minutes with the owner at the Mac: layouts, two people at once, and the window states.
    static let field: [Step] = {
        var s: [Step] = []
        func add(_ label: String, _ text: String, _ seconds: Double) { s.append(Step(label: label, text: text, seconds: seconds)) }
        func rounds(_ prefix: String) { s += phoneRounds(prefix) }
        add("ready", "やり直します。Mac とスマホの両方で、カメラをオフにしてください。Mac はミュート、スマホはミュート解除、音量は小さく", 25)
        rounds("tile")
        add("setup:both", "Mac の Meet のミュートを解除（スマホも解除のまま）", 12)
        add("both:both-talk1", "今: スマホと Mac の両方に聞こえるように話し続ける", 8)
        add("both:quiet1", "黙る", 5)
        add("setup:spotlight", "Mac をミュートに戻し、レイアウトを「スポットライト」に変える", 25)
        rounds("spotlight")
        add("setup:share", "画面共有を始める（何も映っていない新しいタブを選ぶ）。終わったら Meet のタブに戻る", 35)
        rounds("share")
        add("setup:background", "共有を止め、レイアウトを「自動」に戻す。そのあと Finder をクリックしてブラウザを背面に", 30)
        rounds("background")
        add("setup:othertab", "Meet と同じウィンドウで、新しいタブを開いて表示したままにする", 15)
        rounds("othertab")
        add("setup:minimized", "Meet のタブに戻してから、そのウィンドウを最小化する", 15)
        rounds("minimized")
        add("setup:camera", "ウィンドウを戻し、スマホだけカメラをオンにする（Mac はオフのまま）", 20)
        rounds("camera")
        add("end", "終わりです。ありがとうございました。通話はまだ抜けないでください", 8)
        return s
    }()

    /// A short session: three cues, about 10 s apart, to unmute the phone, say one syllable, and mute again.
    static let short: [Step] = {
        var s = [Step(label: "ready", text: "Meet タブを前面のまま待つ。スマホはミュートのまま", seconds: 12)]
        for i in 1...3 {
            s.append(Step(label: "short:phone-talk\(i)", text: "今: スマホのミュートを外して「あ」と言い、すぐミュートに戻す", seconds: 4))
            s.append(Step(label: "short:quiet\(i)", text: "待つ（スマホはミュート）", seconds: 8))
        }
        s.append(Step(label: "end", text: "終わりです", seconds: 4))
        return s
    }()

    nonisolated(unsafe) static var active: [Step] = session

    static func step(at elapsed: Double) -> (Step, remaining: Double, next: Step?)? {
        var t = 0.0
        for (i, s) in active.enumerated() {
            if elapsed < t + s.seconds {
                return (s, t + s.seconds - elapsed, i + 1 < active.count ? active[i + 1] : nil)
            }
            t += s.seconds
        }
        return nil
    }
}

/// A small always-on-top panel that shows the current step.
final class GuidePanel {
    private let panel: NSPanel
    private let label = NSTextField(wrappingLabelWithString: "")

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 120),
                        styleMask: [.titled, .nonactivatingPanel, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "meet-speaker"
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        label.font = .systemFont(ofSize: 17, weight: .medium)
        label.frame = NSRect(x: 12, y: 8, width: 396, height: 104)
        panel.contentView?.addSubview(label)
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - 440, y: screen.maxY - 150))
        }
        panel.orderFrontRegardless()
    }

    func show(_ text: String) { if label.stringValue != text { label.stringValue = text } }

    func show(_ step: Step, remaining: Double, next: Step?) {
        var s = "\(step.text)\nあと \(Int(remaining.rounded(.up))) 秒"
        if let next { s += "\n次: \(next.text)" }
        show(s)
    }
}

#endif
