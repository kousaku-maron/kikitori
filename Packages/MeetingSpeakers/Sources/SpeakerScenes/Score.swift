import Foundation
import SpeakerCues

/// How much of the other track's text got the right name, counted in characters.
public struct Score: Equatable, Sendable, CustomStringConvertible {
    public var right = 0
    public var wrong = 0
    /// Left as 相手.
    public var unnamed = 0

    public var total: Int { right + wrong + unnamed }
    private func share(_ count: Int) -> Double { total == 0 ? 0 : Double(count) / Double(total) }
    public var rightShare: Double { share(right) }
    public var wrongShare: Double { share(wrong) }

    /// Spreads each line's characters over its time and asks who spoke then. While two people speak
    /// at once, either name is right. A character outside every turn belongs to the nearest one,
    /// because the model's times are off by a little.
    public init(_ lines: [NamedLine], truth: [Scene.Turn]) {
        for line in lines {
            let count = line.line.text.filter { !$0.isWhitespace && !$0.isPunctuation }.count
            for i in 0..<count {
                let time = line.line.start + (line.line.end - line.line.start) * (Double(i) + 0.5) / Double(count)
                guard let name = line.name else { unnamed += 1; continue }
                let distance = { (turn: Scene.Turn) in max(turn.start - time, time - turn.end, 0) }
                let nearest = truth.map(distance).min() ?? 0
                if truth.contains(where: { $0.who == name && distance($0) == nearest }) { right += 1 } else { wrong += 1 }
            }
        }
    }

    /// What keeps this score from passing, or nil.
    public func problem(_ limit: Scene.Limit) -> String? {
        if total == 0 { return "no text to score" }
        if rightShare < limit.right { return "right \(Self.percent(rightShare)) is under \(Self.percent(limit.right))" }
        if wrongShare > limit.wrong { return "wrong \(Self.percent(wrongShare)) is over \(Self.percent(limit.wrong))" }
        return nil
    }

    /// Prints the score and reports a problem through `fail`. With KIKITORI_SCENE_LIMITS set to the
    /// scene's name or "all", writes the limit instead: what this run reached, less a little slack.
    public func check(_ run: Scene.Run, of scene: Scene, fail: (String) -> Void) throws {
        Self.say("scene \(scene.name) \(run.rawValue): \(self)")
        let wanted = ProcessInfo.processInfo.environment["KIKITORI_SCENE_LIMITS"]
        if wanted == "all" || wanted == scene.name {
            var about = scene.about
            let limit = { (share: Double) in (max(0, min(1, share)) * 100).rounded() / 100 }
            about.limits[run] = .init(right: limit(rightShare - 0.05), wrong: limit(wrongShare + 0.03))
            return try about.write(to: scene.folder)
        }
        guard let limit = scene.about.limits[run] else { return fail("scene \(scene.name) has no limit for \(run.rawValue): run scripts/scene-limits.sh") }
        if let problem = problem(limit) { fail("scene \(scene.name) \(run.rawValue): \(problem) (\(self))") }
    }

    /// Not `print`, whose last lines are lost when the test process ends.
    public static func say(_ line: String) { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }

    public var description: String {
        "right \(Self.percent(rightShare)), wrong \(Self.percent(wrongShare)), 相手 \(Self.percent(share(unnamed)))"
    }

    private static func percent(_ share: Double) -> String { String(format: "%.1f %%", share * 100) }
}
