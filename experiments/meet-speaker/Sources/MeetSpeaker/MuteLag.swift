#if os(macOS)
import Foundation
import MeetModel
import SpeakerScenes

/// How late the page shows that A turned the microphone on or off, and what it says between the
/// switches, from a recording of `record-scene`.
enum MuteLag {
    static func run(folder: URL) throws {
        let raw = try JSONDecoder().decode(Raw.self, from: Data(contentsOf: folder.appendingPathComponent("raw.json")))
        let looks = try ViewLog.read(Data(contentsOf: folder.appendingPathComponent("ax.jsonl")))
            .map { (time: $0.time, reading: Reading.believed(in: $0.views, host: Scene.host)) }
        let gaps = zip(looks, looks.dropFirst()).map { $1.time - $0.time }.sorted()
        print("\(looks.count) looks, \(looks.filter { $0.reading == nil }.count) without a believed page; between looks: median \(ms(gaps[gaps.count / 2])), most \(ms(gaps.last ?? 0))")

        var lags: [String: [Double]] = [:]
        var wrong = 0, right = 0, unknown = 0
        for (i, change) in raw.switches.enumerated() {
            let end = i + 1 < raw.switches.count ? raw.switches[i + 1].time : raw.seconds
            let after = looks.filter { $0.time >= change.time && $0.time < end }
            let shown = after.first { $0.reading?.micMuted == change.muted }
            let key = "\(change.how) \(change.muted ? "mute" : "unmute")"
            // A's own tile says it too, apart from the button.
            if let tile = after.first(where: { look in
                look.reading.map { r in r.tiles.contains { $0.name == "Participant A" } && r.muted.contains("Participant A") == change.muted } ?? false
            }) { lags["\(key), on A's tile", default: []].append(tile.time - change.time) }
            // The other person's window: independent of A's page.
            let other = raw.seenByOther.first { $0.time >= change.time - 0.05 && $0.time < end && $0.muted == change.muted }
            guard let shown else { print("  never shown: \(key) at \(ms(change.time))"); wrong += after.count; continue }
            lags[key, default: []].append(shown.time - change.time)
            if let other { lags["\(key), at the other person's window", default: []].append(other.time - change.time) }
            // A look takes a while, so the last one before the next switch may show that switch already.
            for look in after.dropLast() where look.time > shown.time {
                switch look.reading?.micMuted {
                case change.muted?: right += 1
                case nil: unknown += 1
                default: wrong += 1; print("  wrong at \(ms(look.time)), place \(look.reading!.place.rawValue)")
                }
            }
        }
        for (key, lag) in lags.sorted(by: { $0.key < $1.key }) {
            let lag = lag.sorted()
            print("\(key): n \(lag.count), median \(ms(lag[lag.count / 2])), most \(ms(lag.last!))")
        }
        // From the last look that knew to the next one that did.
        var known: (time: Double, muted: Bool)?
        for look in looks {
            guard let muted = look.reading.flatMap({ $0.inCall ? $0.micMuted : nil }) else { continue }
            if let known, look.time - known.time > 0.7 { print("no answer from \(ms(known.time)) (\(known.muted ? "muted" : "open")) for \(ms(look.time - known.time)), then \(muted ? "muted" : "open") in \(look.reading!.place.rawValue)") }
            known = (look.time, muted)
        }
        print("after each switch showed: right \(right), unknown \(unknown), wrong \(wrong)")
    }

    private static func ms(_ seconds: Double) -> String { "\(Int((seconds * 1000).rounded())) ms" }
}
#endif
