#if os(macOS)
import Foundation
import MeetAX
import MeetModel

/// Finds AX features (a class token, a description, or just existence, at a path) whose presence
/// follows the guide's talk/quiet steps. A speaking indicator is present while talking and absent
/// while quiet, so it scores near 1.
enum Analyze {
    struct Count { var talk = 0; var quiet = 0 }

    static func run(trace: URL) throws {
        var reader = try TraceReader(url: trace)
        var counts: [String: [String: Count]] = [:]   // layout prefix -> feature -> count
        var samples: [String: Count] = [:]
        // Features seen at least once in each step (by its label). Short pulses, like one syllable,
        // fill only a few samples of a step, so the per-sample score misses them; this one does not.
        var stepFeatures: [String: Set<String>] = [:]
        var walk: [Double] = []
        var last: [String: Node] = [:]
        var stateRows: [String] = []
        var previousState = ""

        while let (line, nodes) = reader.next() {
            if let ms = line.walkMs { walk.append(ms) }
            if let w = line.window {
                let s = "\(line.phase ?? "-") front=\(w.frontApp ?? "-") minimized=\(w.minimized) meetTabs=\(w.meetTabs) nodes=\(nodes?.count ?? 0)"
                let key = "\(line.phase ?? "") \(w.minimized) \(w.meetTabs) \(w.chromeFront)"
                if key != previousState { stateRows.append("\(line.t.wall) \(s)"); previousState = key }
            }
            guard let phase = line.phase, let nodes else { continue }
            let parts = phase.split(separator: ":")
            guard parts.count == 2 else { continue }
            let layout = String(parts[0])
            let talking = parts[1].contains("talk")
            var feats = Set<String>()
            for n in nodes {
                feats.insert("\(n.path) exists")
                for c in n.classes ?? [] { feats.insert("\(n.path) class=\(c)") }
                if let d = n.desc { feats.insert("\(n.path) desc=\(d)") }
                if let t = n.title { feats.insert("\(n.path) title=\(t)") }
                last[n.path] = n
            }
            var s = samples[layout, default: Count()]
            if talking { s.talk += 1 } else { s.quiet += 1 }
            samples[layout] = s
            stepFeatures[phase, default: []].formUnion(feats)
            for f in feats {
                var c = counts[layout, default: [:]][f, default: Count()]
                if talking { c.talk += 1 } else { c.quiet += 1 }
                counts[layout, default: [:]][f] = c
            }
        }

        walk.sort()
        if !walk.isEmpty {
            print("walk ms: p50 \(Int(walk[walk.count / 2])) p95 \(Int(walk[walk.count * 95 / 100])) max \(Int(walk.last!)) (n=\(walk.count))")
        }
        print("\n== state changes ==")
        stateRows.forEach { print($0) }

        for layout in counts.keys.sorted() {
            guard let s = samples[layout], s.talk > 0, s.quiet > 0 else { continue }
            print("\n== \(layout): \(s.talk) talk samples, \(s.quiet) quiet samples ==")
            let scored = counts[layout]!.map { f, c -> (String, Double, Count) in
                (f, Double(c.talk) / Double(s.talk) - Double(c.quiet) / Double(s.quiet), c)
            }
            for (f, score, c) in scored.sorted(by: { abs($0.1) > abs($1.1) }).prefix(25) where abs(score) >= 0.3 {
                let path = String(f.split(separator: " ").first ?? "")
                print(String(format: "%+.2f", score), "talk \(c.talk) quiet \(c.quiet)", f, "|", context(path, last))
            }
        }
        stepReport(stepFeatures, last)
    }

    static func stepReport(_ steps: [String: Set<String>], _ last: [String: Node]) {
        var byLayout: [String: (talk: [Set<String>], quiet: [Set<String>])] = [:]
        for (label, feats) in steps {
            let parts = label.split(separator: ":")
            guard parts.count == 2 else { continue }
            if parts[1].contains("talk") { byLayout[String(parts[0]), default: ([], [])].talk.append(feats) }
            else { byLayout[String(parts[0]), default: ([], [])].quiet.append(feats) }
        }
        for (layout, v) in byLayout.sorted(by: { $0.key < $1.key }) where !v.talk.isEmpty && !v.quiet.isEmpty {
            print("\n== \(layout) by step: \(v.talk.count) talk steps, \(v.quiet.count) quiet steps ==")
            let all = v.talk.reduce(Set<String>(), { $0.union($1) })
            let scored = all.map { f -> (String, Double) in
                let t = Double(v.talk.filter { $0.contains(f) }.count) / Double(v.talk.count)
                let q = Double(v.quiet.filter { $0.contains(f) }.count) / Double(v.quiet.count)
                return (f, t - q)
            }
            for (f, score) in scored.sorted(by: { $0.1 > $1.1 }).prefix(15) where score >= 0.3 {
                let path = String(f.split(separator: " ").first ?? "")
                print(String(format: "%+.2f", score), f, "|", context(path, last))
            }
        }
    }

    /// The nearest labelled ancestor, so a feature can be tied to a tile.
    static func context(_ path: String, _ nodes: [String: Node]) -> String {
        var parts = path.split(separator: ".").map(String.init)
        var out: [String] = []
        while !parts.isEmpty, out.count < 3 {
            let p = parts.joined(separator: ".")
            if let n = nodes[p] {
                let label = [n.title, n.desc, n.value].compactMap { $0 }.joined(separator: "/")
                if !label.isEmpty { out.append("\(n.role ?? "?")[\(label.prefix(60))]") }
            }
            parts.removeLast()
        }
        return out.joined(separator: " < ")
    }
}

#endif
