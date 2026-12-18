#if os(macOS)
import AppKit
import ApplicationServices
import Foundation
import MeetAX
import MeetModel

/// Clock readings taken at the start of one sample.
struct Stamp: Codable {
    /// Monotonic seconds (CLOCK_UPTIME_RAW, does not advance while asleep).
    var mono: Double
    /// Wall clock, ISO 8601 UTC with milliseconds.
    var wall: String

    static func now() -> Stamp {
        Stamp(mono: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9, wall: isoFormatter.string(from: Date()))
    }

    static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

/// Window and app state that may change whether Chrome keeps the tree up to date.
struct WindowState: Codable, Equatable {
    var frontApp: String?
    var chromeFront: Bool
    var minimized: Bool
    var meetTabs: Int
}

/// One line of a trace file. `full` lines carry every node, `diff` lines only the nodes that changed
/// since the previous line (by path), and paths that disappeared.
struct TraceLine: Codable {
    var k: String
    var t: Stamp
    var walkMs: Double?
    var phase: String?
    var window: WindowState?
    var nodes: [Node]?
    var removed: [String]?
    var note: String?
}

/// Reads the Meet tab once per tick.
final class Sampler {
    let app: AXUIElement
    let bundleID: String
    private var area: MeetArea?
    private var lastFind = 0.0
    /// The last Meet web area found. A browser lists only the tab in front, so this is still read
    /// when the Meet tab goes behind another one (`meetTabs` is 0 on those samples). Chrome stops
    /// updating it then (see README.md).
    private var held: AXUIElement?

    let pid: pid_t

    init(pid: pid_t, bundleID: String) {
        app = AXUIElementCreateApplication(pid)
        self.bundleID = bundleID
        self.pid = pid
    }

    /// The CGWindowID of the window holding the Meet tab, matched by owner and bounds.
    func meetWindowID() -> CGWindowID? {
        guard let w = area?.window,
              let p = AX.attr(w, kAXPositionAttribute), let z = AX.attr(w, kAXSizeAttribute) else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(z as! AXValue, .cgSize, &sz)
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in list where (info[kCGWindowOwnerPID as String] as? Int32) == pid {
            guard let b = info[kCGWindowBounds as String] as? [String: Double] else { continue }
            if abs((b["X"] ?? -1) - pt.x) < 2, abs((b["Y"] ?? -1) - pt.y) < 2,
               abs((b["Width"] ?? -1) - sz.width) < 2, abs((b["Height"] ?? -1) - sz.height) < 2 {
                return info[kCGWindowNumber as String] as? CGWindowID
            }
        }
        return nil
    }

    struct Sample {
        var t: Stamp
        var walkMs: Double
        var window: WindowState
        var nodes: [Node]?
    }

    func sample() -> Sample {
        let t = Stamp.now()
        let start = DispatchTime.now().uptimeNanoseconds
        // Re-find the web area every 2 s, or at once if it went away (tab switch, navigation).
        if area == nil || t.mono - lastFind > 2 {
            area = Finder.meetAreas(app: app).first { $0.place == .page }
            lastFind = t.mono
        }
        var nodes: [Node]?
        if let a = area {
            let n = Finder.walk(a.element)
            if n.count <= 1 { area = nil } else { nodes = n; held = a.element }
        } else if let held {
            let n = Finder.walk(held)
            if n.count > 1 { nodes = n }
        }
        let front = NSWorkspace.shared.frontmostApplication
        let minimized = area.flatMap { AX.attr($0.window, kAXMinimizedAttribute) as? Bool } ?? false
        let ws = WindowState(frontApp: front?.bundleIdentifier, chromeFront: front?.bundleIdentifier == bundleID,
                             minimized: minimized, meetTabs: area == nil ? 0 : 1)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        return Sample(t: t, walkMs: ms, window: ws, nodes: nodes)
    }
}

final class TraceWriter {
    private let handle: FileHandle
    private var previous: [String: Node] = [:]
    private var lastFull = -1e9
    private let encoder = JSONEncoder()

    init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        encoder.outputFormatting = [.withoutEscapingSlashes]
    }

    func write(_ line: TraceLine) {
        guard var data = try? encoder.encode(line) else { return }
        data.append(0x0A)
        handle.write(data)
    }

    func write(_ s: Sampler.Sample, phase: String?) {
        guard let nodes = s.nodes else {
            previous = [:]
            write(TraceLine(k: "none", t: s.t, walkMs: s.walkMs, phase: phase, window: s.window))
            return
        }
        // A full snapshot every 10 s keeps any stretch of the file readable on its own.
        if previous.isEmpty || s.t.mono - lastFull > 10 {
            lastFull = s.t.mono
            previous = Dictionary(nodes.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            write(TraceLine(k: "full", t: s.t, walkMs: s.walkMs, phase: phase, window: s.window, nodes: nodes))
            return
        }
        var current: [String: Node] = [:]
        var changed: [Node] = []
        for n in nodes {
            current[n.path] = n
            if previous[n.path] != n { changed.append(n) }
        }
        let removed = previous.keys.filter { current[$0] == nil }.sorted()
        previous = current
        write(TraceLine(k: "diff", t: s.t, walkMs: s.walkMs, phase: phase, window: s.window,
                        nodes: changed, removed: removed))
    }
}

/// Replays a trace file, yielding the full node list at every line.
struct TraceReader: Sequence, IteratorProtocol {
    private var lines: [Substring]
    private var index = 0
    private var state: [String: Node] = [:]
    private let decoder = JSONDecoder()

    init(url: URL) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        lines = text.split(separator: "\n")
    }

    mutating func next() -> (TraceLine, [Node]?)? {
        while index < lines.count {
            let raw = lines[index]
            index += 1
            guard let line = try? decoder.decode(TraceLine.self, from: Data(raw.utf8)) else { continue }
            switch line.k {
            case "full":
                state = Dictionary((line.nodes ?? []).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            case "diff":
                for p in line.removed ?? [] { state[p] = nil }
                for n in line.nodes ?? [] { state[n.path] = n }
            case "none":
                state = [:]
                return (line, nil)
            default:
                return (line, nil)
            }
            return (line, state.values.sorted { pathLess($0.path, $1.path) })
        }
        return nil
    }
}

/// Orders "1.10" after "1.9", so a replayed list is in document order.
func pathLess(_ a: String, _ b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }
    let y = b.split(separator: ".").map { Int($0) ?? 0 }
    for (p, q) in zip(x, y) where p != q { return p < q }
    return x.count < y.count
}

#endif
