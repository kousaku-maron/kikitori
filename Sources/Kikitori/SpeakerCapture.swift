import ApplicationServices
import Foundation
import MeetAX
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

/// Watches the meeting page while recording and writes who spoke when to `speakers.jsonl`: each
/// stretch as it ends, and the settled list when the recording stops.
final class SpeakerCapture: @unchecked Sendable {
    private let source: MeetPageSource
    private let folder: URL
    private let started: ContinuousClock.Instant
    private let queue = DispatchQueue(label: "app.kikitori.speakers", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var tracker: CueTracker
    private var cues: [SpeakerCue] = []
    private let latest = OSAllocatedUnfairLock<(cues: [SpeakerCue], lit: Set<SpeakerCue.Who>, at: Double)>(initialState: ([], [], 0))

    /// Who spoke when until now, without the user. Whoever is speaking has a cue that does not end
    /// yet, so that a line is told apart from the one before as soon as it shows.
    var soFar: [SpeakerCue] { latest.withLock { $0.cues } }
    /// The time of the last look: what `soFar` reaches to.
    var watched: Double { latest.withLock { $0.at } }

    /// Nil when the user turned names off or macOS does not let the app read other windows.
    static func startIfAllowed(folder: URL, started: ContinuousClock.Instant) -> SpeakerCapture? {
        guard SpeakerNameSettings.isOn, AXIsProcessTrusted() else { return nil }
        let capture = SpeakerCapture(source: MeetPage(camera: CGPreflightScreenCaptureAccess() ? WindowCamera() : nil,
                                              mayUseCamera: { SpeakerNameSettings.readsScreen }),
                             folder: folder, started: started, knownSelf: SpeakerNameSettings.selfName)
        capture.start()
        return capture
    }

    init(source: MeetPageSource, folder: URL, started: ContinuousClock.Instant, knownSelf: String?) {
        self.source = source
        self.folder = folder
        self.started = started
        tracker = CueTracker(knownSelf: knownSelf)
    }

    private func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(200), leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.look() }
        timer.resume()
        self.timer = timer
    }

    /// One reading, stamped with the time before it started.
    func look(at time: Double? = nil) {
        let time = time ?? (.now - started) / .seconds(1)
        let ended = tracker.look(source.look(), at: time)
        cues += ended
        keepLatest(hasEnded: !ended.isEmpty, at: time)
        guard !ended.isEmpty else { return }
        do {
            try MeetingStore.append(SpeakerLog.encode(ended), to: MeetingStore.speakersFileName, in: folder)
        } catch {
            log.error("speakers.jsonl append failed: \(String(describing: error), privacy: .public)")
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
    func stop(duration: Double? = nil) -> String? {
        timer?.cancel()
        return queue.sync {
            let duration = duration ?? (.now - started) / .seconds(1)
            source.close()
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
}
