import Foundation
import MeetModel
import MeetingCore
import os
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
/// stretch as it ends, and the settled list when the recording stops. Use from one queue, except `soFar`.
final class SpeakerCapture: @unchecked Sendable {
    private let folder: URL
    /// The clock of the sound: neither goes on while the Mac sleeps.
    private let started: SuspendingClock.Instant
    private var tracker: CueTracker
    private var cues: [SpeakerCue] = []
    private var call = RecordedCall()
    private let onTitle: @Sendable (String) -> Void
    private var isTitled = false
    private var participants: [String] = []
    private let latest = OSAllocatedUnfairLock<(cues: [SpeakerCue], lit: Set<SpeakerCue.Who>, at: Double)>(initialState: ([], [], 0))

    /// Who spoke when until now, without the user. Whoever is speaking has a cue that does not end
    /// yet, so that a line is told apart from the one before as soon as it shows.
    var soFar: [SpeakerCue] { latest.withLock { $0.cues } }
    /// The time of the last look: what `soFar` reaches to.
    var watched: Double { latest.withLock { $0.at } }

    /// `onTitle` gets the title of the call, once.
    init(folder: URL, started: SuspendingClock.Instant, knownSelf: String?, onTitle: @escaping @Sendable (String) -> Void = { _ in }) {
        self.folder = folder
        self.onTitle = onTitle
        self.started = started
        tracker = CueTracker(knownSelf: knownSelf)
    }

    var now: Double { (.now - started) / .seconds(1) }

    /// Takes what the page showed at `time`, or nil when it could not be believed.
    func look(_ reading: Reading?, at time: Double) {
        let ended = tracker.look(reading, at: time)
        cues += ended
        keepLatest(hasEnded: !ended.isEmpty, at: time)
        guard !ended.isEmpty else { return }
        do {
            try MeetingStore.append(SpeakerLog.encode(ended), to: MeetingStore.speakersFileName, in: folder)
        } catch {
            log.error("speakers.jsonl append failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Takes what every window with a call showed: what the call is called, and who is in it.
    func follow(_ readings: [Reading]) {
        call.look(readings)
        if !isTitled, let title = call.title {
            isTitled = true
            onTitle(title)
        }
        saveParticipants()
    }

    /// Nobody while it is not known who of them the user is, or the user would be among them.
    private func saveParticipants() {
        let me = tracker.me(among: call.people)
        let others = me == nil ? [] : call.people.filter { $0 != me }
        guard others != participants else { return }
        participants = others
        do {
            try MeetingStore.writeParticipants(others, to: folder)
        } catch {
            log.error("participants.json write failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func keepLatest(hasEnded: Bool, at time: Double) {
        var ending = tracker
        var open = ending.finish()
        let lit = Set(open.map(\.who))
        guard hasEnded || lit != latest.withLock({ $0.lit }) else { return latest.withLock { $0.at = time } }
        for index in open.indices { open[index].end = .infinity }
        let settled = tracker.settle(cues + open, duration: time)
        latest.withLock { $0 = (settled, lit, time) }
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
