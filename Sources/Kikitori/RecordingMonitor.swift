import Foundation
import MeetingCore
import SpeakerCues

/// What the monitor asks the Mac about, and how it reaches the user. A test answers in its place.
struct RecordingSurroundings: Sendable {
    /// Bytes that can still be written where the folder is, or nil when macOS does not say.
    var freeSpace: @Sendable (_ folder: URL) -> Int64? = Self.freeSpace
    var isMicMuted: @Sendable () -> Bool = { SoundSurroundings.isMicMuted }
    var isAnotherAppPlaying: @Sendable () -> Bool = { SoundSurroundings.isAnotherAppPlaying }
    var isSystemAllowed: @MainActor @Sendable () -> Bool = { SystemSetupAccess().state(of: .systemAudio) != .denied }
    /// Gets every notice that holds, and the ones that are new and worth a word over the other apps.
    var alert: @MainActor @Sendable (_ all: [Notice], _ new: [Notice]) -> Void = { RecordingAlertWindow.shared.update(all: $0, new: $1) }
    /// Between two looks at the devices, and between two at the files and the Mac.
    var pause = Duration.seconds(1)
    var longPause = Duration.seconds(5)

    /// With what macOS would clear for a file the user wants. Some disks know only what is empty.
    @Sendable static func freeSpace(at folder: URL) -> Int64? {
        var folder = folder
        folder.removeAllCachedResourceValues()
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return [values?.volumeAvailableCapacityForImportantUsage, values?.volumeAvailableCapacity.map(Int64.init)].compactMap { $0 }.max()
    }

    fileprivate struct Answer: Sendable {
        var isMicMuted: Bool, isAnotherAppPlaying: Bool, free: Int64?, sizes: [Int64]
    }

    /// Off the main actor: the sound system may take its time.
    fileprivate func ask(about folder: URL) async -> Answer {
        await Task.detached(priority: .utility) {
            let sizes = [MeetingStore.micFileName, MeetingStore.systemFileName, MeetingStore.micEchoCancelledFileName].map { name in
                (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? Int64) ?? 0
            }
            return Answer(isMicMuted: isMicMuted(), isAnotherAppPlaying: isAnotherAppPlaying(), free: freeSpace(folder), sizes: sizes)
        }.value
    }
}

/// Watches one recording for as long as it runs, and says what is wrong with it.
@MainActor
final class RecordingMonitor {
    struct Call {
        var isMuted: (_ at: Double) -> Bool = { _ in false }
        var cues: () -> (soFar: [SpeakerCue], watched: Double) = { ([], 0) }
    }

    private let source: AudioSource
    private let folder: URL
    private let surroundings: RecordingSurroundings
    private let call: Call
    private let changed: (_ all: [Notice], _ toShow: [Notice]) -> Void
    private let spaceRanOut: () -> Void
    private var health = RecordingHealth()
    private var alerts = RecordingAlerts()
    private var micName: String?
    private var switched: (notice: Notice, until: ContinuousClock.Instant)?
    private var notices: [Notice] = []
    private var loop: Task<Void, Never>?

    /// `changed` gets every notice that holds, and the ones to show over the other apps now.
    init(source: AudioSource, folder: URL, surroundings: RecordingSurroundings, call: Call,
         changed: @escaping (_ all: [Notice], _ toShow: [Notice]) -> Void, spaceRanOut: @escaping () -> Void) {
        (self.source, self.folder, self.surroundings, self.call) = (source, folder, surroundings, call)
        (self.changed, self.spaceRanOut) = (changed, spaceRanOut)
        micName = source.micName
        loop = Task { [weak self, surroundings] in
            let started = ContinuousClock.now
            var answer: RecordingSurroundings.Answer?, asked = started
            while !Task.isCancelled {
                let isDue = answer == nil || .now - asked >= surroundings.longPause
                if isDue {
                    asked = .now
                    answer = await surroundings.ask(about: folder)
                }
                guard let self, !Task.isCancelled, let answer else { return }
                look(answer, isNew: isDue, at: (.now - started) / .seconds(1))
                try? await Task.sleep(for: surroundings.pause)
            }
        }
    }

    func stop() { loop?.cancel() }

    private func look(_ answer: RecordingSurroundings.Answer, isNew: Bool, at time: Double) {
        let minutes = answer.free.map { DiskSpace.minutes(free: $0, sampleRate: source.sampleRate) }
        if isNew, let minutes, minutes <= 0 { return spaceRanOut() }
        // A replay has no devices that could fail, and its files were there from the start.
        let status = source.status ?? CaptureStatus(at: time, lastSound: time, micName: micName, mic: .init(), system: .init())
        var reading = RecordingHealth.Reading(at: status.at, lastSound: status.lastSound, mic: status.mic, system: status.system)
        reading.isMicMuted = answer.isMicMuted || call.isMuted(status.at)
        reading.isAnotherAppPlaying = answer.isAnotherAppPlaying
        reading.minutesLeft = minutes
        if isNew, source.status != nil { reading.fileSizes = answer.sizes }
        if let since = status.system?.silentSince {
            reading.isSystemAllowed = surroundings.isSystemAllowed()
            let (cues, watched) = call.cues()
            // A call with one other person says that everything is theirs, spoken or not.
            reading.othersSpoke = cues.filter { $0.source != .oneOnOne }.map { max(min($0.end, watched) - max($0.start, since), 0) }.reduce(0, +)
        }
        noteMicrophone(status.micName)
        let problems = health.look(reading)
        let toShow = alerts.take(problems, at: status.at).map(Notice.recording)
        let all = problems.map(Notice.recording) + [switched?.notice].compactMap { $0 }
        guard all != notices || !toShow.isEmpty else { return }
        for notice in all where !notices.contains(notice) { log.info("while recording: \(notice.title, privacy: .public)") }
        notices = all
        changed(all, toShow)
    }

    /// The name stays while there is none, so that the same one coming back says nothing.
    private func noteMicrophone(_ name: String?) {
        if let until = switched?.until, until < .now { switched = nil }
        guard let name, name != micName else { return }
        micName = name
        switched = (.microphoneChanged(to: name), .now + .seconds(20))
    }
}

extension Notice {
    static func microphoneChanged(to name: String) -> Notice {
        Notice(title: "マイクを「\(name)」に切り替えました", text: "録音は続いています。")
    }

    static func recording(_ problem: RecordingProblem) -> Notice {
        switch problem {
        case .noSound:
            Notice(tone: .error, title: "音を録れていません", text: "つなぎ直しています。マイクや音の出力先を確かめてください。戻ると、自動で再開します。")
        case .noMic:
            Notice(tone: .error, title: "マイクがないので、相手の声だけを録音しています", text: "マイクをつなぐと、自動で再開します。")
        case .noSystem:
            Notice(tone: .error, title: "相手の声を録れないので、マイクだけを録音しています", text: "録れるようになると、自動で再開します。")
        case .systemNotAllowed:
            Notice(tone: .error, title: "相手の声を録音する許可がありません",
                   text: "あなたの声だけを録音しています。「画面収録とシステムオーディオ録音」で \(AppEdition.current.name) をオンにしてください。", action: .allow(.systemAudio))
        case .micSilent:
            Notice(title: "マイクから音が届いていません", text: "ミュートしているなら、このままで大丈夫です。話しているなら、マイクを確かめてください。")
        case .systemLost:
            Notice(tone: .error, title: "相手の声が録音に入っていません", text: "相手は話していますが、音が届いていません。会議アプリの音の出力先を確かめてください。")
        case .systemSilent:
            Notice(title: "相手の声がまだ届いていません", text: "だれも話していないなら、このままで大丈夫です。")
        case .notWriting:
            Notice(tone: .error, title: "録音を保存できていません", text: "一度止めて、もう一度始めてください。ここまでの音声は残ります。")
        case .spaceLow(let minutes):
            Notice(tone: minutes > 30 ? .info : .error, title: "録音できる時間は、あと \(minutes >= 60 ? "\(minutes / 60) 時間" : "\(minutes) 分")を切っています",
                   text: "ディスクの空きを増やしてください。なくなる前に、録音を止めて保存します。")
        }
    }

    static let stoppedForSpace = Notice(tone: .error, title: "ディスクの空きがなくなる前に、録音を止めました",
                                        text: "ここまでの録音は残っています。空きを増やしてから、もう一度始めてください。")
    static let noSpaceToStart = Notice(tone: .error, title: "ディスクの空きが足りないので、録音を始められません", text: "空きを増やしてから、もう一度始めてください。")
}
