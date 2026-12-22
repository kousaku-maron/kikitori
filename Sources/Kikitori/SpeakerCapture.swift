import Foundation
import MeetModel
import SpeakerCues

enum SpeakerNameSettings {
    static let namesKey = "speakerNames"
    static let screenReadingKey = "speakerScreenReading"
    private static let askedForScreenKey = "speakerScreenAsked"
    /// The user's own name in Meet, learned in an earlier call.
    private static let selfKey = "speakerSelfName"

    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: namesKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: namesKey) }
    }

    /// Whether the screen may be read for people whose camera is on. Part of the names.
    static var readsScreen: Bool {
        get { isOn && UserDefaults.standard.object(forKey: screenReadingKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: screenReadingKey) }
    }

    /// macOS shows its screen recording dialog once, and does not tell whether it did.
    static var askedForScreen: Bool {
        get { UserDefaults.standard.bool(forKey: askedForScreenKey) }
        set { UserDefaults.standard.set(newValue, forKey: askedForScreenKey) }
    }

    static var selfName: String? {
        get { UserDefaults.standard.string(forKey: selfKey) }
        set { UserDefaults.standard.set(newValue, forKey: selfKey) }
    }
}

/// Writes who spoke when to `speakers.jsonl` from what the meeting page shows while recording: each
/// stretch as it ends, and the settled list when the recording stops. Use from one queue.
final class SpeakerCapture {
    private let folder: URL
    private let started: ContinuousClock.Instant
    private var tracker: CueTracker
    private var cues: [SpeakerCue] = []

    init(folder: URL, started: ContinuousClock.Instant, knownSelf: String?) {
        self.folder = folder
        self.started = started
        tracker = CueTracker(knownSelf: knownSelf)
    }

    var now: Double { (.now - started) / .seconds(1) }

    /// Takes what the page showed at `time`, or nil when it could not be believed.
    func look(_ reading: Reading?, at time: Double) {
        let ended = tracker.look(reading, at: time)
        guard !ended.isEmpty else { return }
        cues += ended
        do {
            try MeetingStore.append(SpeakerLog.encode(ended), to: MeetingStore.speakersFileName, in: folder)
        } catch {
            log.error("speakers.jsonl append failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Returns the user's own name when this call gave it away.
    @discardableResult
    func stop(duration: Double) -> String? {
        cues = tracker.settle(cues + tracker.finish(), duration: duration)
        do {
            try MeetingStore.writeSpeakerCues(cues, to: folder)
        } catch {
            log.error("speakers.jsonl write failed: \(String(describing: error), privacy: .public)")
        }
        log.info("speakers: \(self.cues.count) stretches")
        return tracker.learnedSelf
    }
}
