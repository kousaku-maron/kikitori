import ApplicationServices
import Foundation
import MeetAX
import MeetModel
import MeetingCore
import SpeakerCues

/// Whether kikitori may read the Google Meet page. macOS asks for it as accessibility.
enum MeetPageAccess {
    private static let declinedKey = "meetPageDeclined"

    /// Nothing to ask for, as far as the browsers that run now can tell.
    static var isAllowed: Bool { isAllowed(isTrusted: AXIsProcessTrusted(), browsers: MeetPage.runningBrowsers().map(\.isReadable)) }

    /// Since macOS 27.3 the user allows each browser on its own, and `AXIsProcessTrusted` is true as
    /// soon as any app is allowed, whichever it is.
    static func isAllowed(isTrusted: Bool, browsers: [Bool]) -> Bool {
        isTrusted && (browsers.isEmpty || browsers.contains(true))
    }

    /// The browsers that run now and that macOS does not let kikitori read.
    static var refusedBrowsers: [String] { MeetPage.runningBrowsers().filter { !$0.isReadable }.map(\.name) }

    /// The user chose in 録音の準備 to do without it, so nothing asks again.
    static var isDeclined: Bool {
        get { UserDefaults.standard.bool(forKey: declinedKey) }
        set { UserDefaults.standard.set(newValue, forKey: declinedKey) }
    }
}

/// Reads the Google Meet page a few times a second while recording: for whether the user is muted,
/// and, unless they turned names off, for who speaks, who is there, and what the call is called.
final class MeetWatch: @unchecked Sendable {
    private let source: MeetPageSource
    private let mute: MuteWatch
    let speakers: SpeakerCapture?
    private let recordedSeconds: () -> Double
    private let queue = DispatchQueue(label: "app.kikitori.meet", qos: .utility)
    private var timer: DispatchSourceTimer?

    /// The pages of the browsers, or nil when macOS does not let the app read other windows.
    static func browsers() -> MeetPageSource? {
        // Even with no browser to read yet: one may open, or be allowed, during the recording.
        guard AXIsProcessTrusted() else { return nil }
        return MeetPage(camera: SpeakerNameSettings.isOn && CGPreflightScreenCaptureAccess() ? WindowCamera() : nil,
                        mayUseCamera: { SpeakerNameSettings.readsScreen })
    }

    static func start(reading source: MeetPageSource, folder: URL, started: SuspendingClock.Instant, mute: MuteWatch,
                      recordedSeconds: @escaping () -> Double, onTitle: @escaping @Sendable (String) -> Void) -> MeetWatch {
        let names = SpeakerNameSettings.isOn
        let watch = MeetWatch(source: source, mute: mute,
                              speakers: names ? SpeakerCapture(folder: folder, started: started, knownSelf: SpeakerNameSettings.selfName, onTitle: onTitle) : nil,
                              recordedSeconds: recordedSeconds)
        watch.start()
        return watch
    }

    /// `recordedSeconds` is the clock for muting, because it says which sound to leave out: the
    /// devices take a moment to start.
    init(source: MeetPageSource, mute: MuteWatch, speakers: SpeakerCapture?, recordedSeconds: @escaping () -> Double) {
        (self.source, self.mute, self.speakers, self.recordedSeconds) = (source, mute, speakers, recordedSeconds)
        mute.begin()
    }

    /// Who spoke when until now. Empty with the names turned off.
    var speakersSoFar: [SpeakerCue] { speakers?.soFar ?? [] }

    private func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(200), leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.look() }
        timer.resume()
        self.timer = timer
    }

    /// One reading, stamped with the time before it started.
    func look() {
        let (recorded, now) = (recordedSeconds(), speakers?.now)
        let readings = source.look()
        mute.look(readings, at: recorded)
        if let speakers, let now {
            speakers.look(Reading.believed(readings), at: now)
            speakers.follow(readings)
        }
    }

    /// Returns the user's own name when this call gave it away.
    func stop() -> String? {
        timer?.cancel()
        return queue.sync {
            source.close()
            mute.finish()
            return speakers.flatMap { $0.stop(duration: $0.now) }
        }
    }
}

/// When the user was muted in the call being recorded, for the live transcription, and in
/// `mic-state.jsonl` for the final pass. Written from one queue and read from another.
final class MuteWatch: @unchecked Sendable {
    private let folder: URL
    private let lock = NSLock()
    /// Nil while nobody looks at the call.
    private var tracker: MuteTracker?
    private var muted: MutedTime

    /// A replayed meeting brings its mic-state.jsonl along.
    init(folder: URL) {
        self.folder = folder
        muted = MeetingStore.readMutedTime(in: folder)
    }

    func begin() { lock.withLock { tracker = MuteTracker() } }

    func look(_ readings: [Reading], at time: Double) {
        lock.withLock { save(tracker?.look(readings, at: time)) }
    }

    /// When the user was muted, which is certain up to `settledUntil`.
    func status(at now: Double) -> (muted: MutedTime, settledUntil: Double) {
        lock.withLock {
            save(tracker?.wait(until: now))
            return (muted, tracker?.settledUntil ?? .infinity)
        }
    }

    /// Whether the user is muted as far as it is known yet.
    func isMuted(at time: Double) -> Bool { lock.withLock { muted.stretches.contains { $0.contains(time) } } }

    func finish() {
        lock.withLock {
            save(tracker?.finish())
            // Once more as a whole, in case a line could not be added.
            if let changes = tracker?.changes, !changes.isEmpty {
                do {
                    try MeetingStore.writeAtomically(MicLog.encode(changes), named: MeetingStore.micStateFileName, in: folder)
                } catch {
                    log.error("mic-state.jsonl write failed: \(String(describing: error), privacy: .public)")
                }
            }
            log.info("muted: \(self.muted.stretches.count) stretches")
            tracker = nil
        }
    }

    private func save(_ added: [MicChange]?) {
        guard let added, !added.isEmpty, let tracker else { return }
        muted = MutedTime(tracker.changes)
        do {
            try MeetingStore.append(MicLog.encode(added), to: MeetingStore.micStateFileName, in: folder)
        } catch {
            log.error("mic-state.jsonl append failed: \(String(describing: error), privacy: .public)")
        }
    }
}
