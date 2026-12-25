import AppKit
import Combine
import Foundation
import MeetingCore
import SpeakerCues

/// The meetings on disk, plus the actions on them: transcribe, export, and delete. The final passes
/// belong here and not to a page, so they go on whatever the window shows, one at a time in the
/// order they were asked for.
@MainActor
final class MeetingLibrary: ObservableObject {
    struct Item: Identifiable, Hashable {
        let folder: URL
        let record: MeetingRecord
        /// In bytes; nil when the meeting has no audio, for example after it was deleted.
        let audioSize: Int?
        /// Whether a final pass leaves something out because the user was muted.
        var hasMutedTime = false
        var id: String { record.id }
        static func == (a: Item, b: Item) -> Bool {
            a.id == b.id && a.record.state == b.record.state && a.record.title == b.record.title && a.audioSize == b.audioSize
        }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    enum Activity: Equatable {
        /// In line for its final pass.
        case waiting
        case transcribing(done: Int, total: Int)
        case exporting
    }

    /// How far a meeting is from its final text.
    enum Stage: Equatable {
        case recording
        case waiting
        case transcribing(done: Int, total: Int)
        /// The app quit or crashed before the end.
        case interrupted
        case failed
        /// Only the audio, or the text written while recording.
        case notTranscribed
    }

    private struct FinalPass {
        let id: String
        let transcriber: Transcriber
        let includeMuted: Bool
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var activity: [String: Activity] = [:]
    @Published private(set) var messages: [String: Notice] = [:]
    /// Who was in each meeting, for the list. What they said stays out of it: the list may be on a
    /// screen that others see.
    @Published private(set) var participants: [String: String] = [:]
    @Published private(set) var folders: MeetingFolders
    /// `folders` as they are on disk.
    private var savedFolders: MeetingFolders
    /// Counts what other Macs changed in a meeting, for the page that shows it.
    @Published private(set) var revisions: [String: Int] = [:]
    /// The meetings whose last final pass failed since the app started.
    @Published private var failed: Set<String> = []
    /// The meetings without the text of a final pass.
    @Published private var notTranscribed: Set<String> = []
    /// Set when folders.json could not be written; the change stays in memory.
    @Published private(set) var folderError: Notice?

    /// Set when a meeting or its audio could not be deleted.
    @Published private(set) var deletionError: Notice?

    let root: URL
    /// The transcriber to use now, or why there is none.
    let makeTranscriber: () -> Result<Transcriber, TranscriptionError>

    private var waiting: [FinalPass] = [] { didSet { passStore.save(waiting.map(\.id)) } }
    private var running: (id: String, task: Task<Void, Never>)?
    private var transcriptsRead: Set<String> = []
    /// The meetings whose title the user changed since the app started.
    private var titledByUser: Set<String> = []
    private var subscriptions: Set<AnyCancellable> = []
    private let folderStore: MeetingFolderStore
    private let passStore: FinalPassStore
    private let syncHooks: MeetingSyncHooks

    /// The Mac that new recordings are from.
    let mac: MacIdentity

    init(root: URL = MeetingStore.meetingsRoot, folderStore: MeetingFolderStore = MeetingFolderStore(),
         syncHooks: MeetingSyncHooks = .none, mac: MacIdentity = .current,
         makeTranscriber: @escaping () -> Result<Transcriber, TranscriptionError> = TranscriptionSettings.makeTranscriber) {
        self.root = root
        self.mac = mac
        self.makeTranscriber = makeTranscriber
        self.folderStore = folderStore
        self.syncHooks = syncHooks
        passStore = FinalPassStore(directory: root.deletingLastPathComponent())
        savedFolders = folderStore.load()
        folders = savedFolders
    }

    /// The folder of a new recording.
    func createFolder(startedAt: Date) throws -> (id: String, folder: URL) {
        try MeetingStore.createFolder(id: MeetingStore.makeID(startedAt: startedAt, on: mac), in: root, avoiding: syncHooks.deletedMeetings())
    }

    /// Applies a folder change and saves it.
    func updateFolders(_ change: (inout MeetingFolders) -> Void) {
        change(&folders)
        do {
            try folderStore.save(folders)
            folderError = nil
            let old = savedFolders
            savedFolders = folders
            syncHooks.foldersChanged(old, folders)
        } catch {
            folderError = .failed("フォルダの変更を保存できませんでした", error)
        }
    }

    func recorder(of item: Item) -> MeetingRecorder { syncHooks.recorder(item.record) }

    /// From where these meetings go when they are deleted here.
    func deletionReach(_ items: [Item]) -> Deletion.Reach {
        if syncHooks.isOn() { return .everywhere }
        return items.contains { syncHooks.isShared($0.id) } ? .everywhereLater : .here
    }

    func refresh() {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        items = folders.compactMap { folder in
            (try? MeetingStore.readRecord(in: folder)).map { Item(folder: folder, record: $0, audioSize: MeetingStore.audioSize(in: folder),
                                                                        hasMutedTime: !MeetingStore.readMutedTime(in: folder).isEmpty) }
        }.sorted { $0.record.startedAt > $1.record.startedAt }
        readTranscripts()
    }

    /// Reads the transcripts not read yet, off the main thread, since a long one takes a while.
    private func readTranscripts() {
        let unread = items.filter { isSettled($0) && transcriptsRead.insert($0.id).inserted }.map { ($0.id, $0.folder) }
        guard !unread.isEmpty else { return }
        Task {
            let found = await Task.detached(priority: .utility) {
                unread.map { id, folder in
                    let transcript = MeetingStore.readTranscript(in: folder)
                    return (id, Transcript.participants(of: transcript, inCall: MeetingStore.readParticipants(in: folder)), transcript?.pass == .final)
                }
            }.value
            for (id, people, isFinal) in found {
                participants[id] = people
                if isFinal { notTranscribed.remove(id) } else { notTranscribed.insert(id) }
            }
        }
    }

    /// nil when nothing is left to do, or nothing can be done since the audio is gone.
    func stage(of item: Item) -> Stage? {
        switch (activity[item.id], item.record.state) {
        case (.waiting, _), (nil, .transcribing): .waiting
        case (.transcribing(let done, let total), _): .transcribing(done: done, total: total)
        case (_, .recording): .recording
        case (_, .interrupted): .interrupted
        case (.exporting, _), (nil, .done):
            failed.contains(item.id) ? .failed : notTranscribed.contains(item.id) && item.audioSize != nil ? .notTranscribed : nil
        }
    }

    /// Sets the meeting's title; a blank one goes back to the default.
    func rename(_ item: Item, to title: String?) {
        // Another Mac may have deleted it while the title was being typed.
        guard items.contains(where: { $0.id == item.id }) else { return }
        titledByUser.insert(item.id)
        syncHooks.willChangeMeeting(item.id)
        do {
            try MeetingStore.setTitle(title, in: item.folder)
            messages[item.id] = nil
            syncHooks.upsertMeeting(item.id)
        } catch {
            messages[item.id] = .failed("題名を保存できませんでした", error)
        }
        refresh()
    }

    /// Gives the meeting being recorded the title that the call shows, unless the user gave it one or
    /// took one away.
    func fillTitle(_ title: String, of id: String) {
        let folder = folder(of: id)
        guard !titledByUser.contains(id), let record = try? MeetingStore.readRecord(in: folder), record.title == nil else { return }
        do {
            try MeetingStore.setTitle(title, in: folder)
        } catch {
            log.error("the title of the call was not saved: \(String(describing: error), privacy: .public)")
        }
        refresh()
    }

    /// Gives every line of one person another name, or 「相手」 for nil. Returns the new transcript.
    /// `shown` is what the page had when the user began to type.
    func renameSpeaker(_ old: String, to new: String?, in item: Item, shown: ShownNames? = nil) -> Transcript? {
        guard activity[item.id] == nil, isSettled(item), items.contains(where: { $0.id == item.id }) else { return transcript(of: item) }
        guard let old = nameNow(old, in: item, shown: shown) else {
            messages[item.id] = Notice(title: "話者の名前を保存できませんでした", text: "「\(old)」は、ほかの Mac で変わりました。もう一度直してください。")
            return transcript(of: item)
        }
        let cleaned = new?.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        syncHooks.willChangeMeeting(item.id)
        do {
            try MeetingStore.renameSpeaker(old, to: cleaned == "相手" || cleaned?.isEmpty == true ? nil : cleaned, in: item.folder)
            messages[item.id] = nil
            syncHooks.upsertMeeting(item.id)
        } catch {
            messages[item.id] = .failed("話者の名前を保存できませんでした", error)
        }
        let transcript = transcript(of: item)
        participants[item.id] = Transcript.participants(of: transcript, inCall: callParticipants(of: item))
        return transcript
    }

    struct ShownNames {
        var transcript: Transcript?
        var inCall: [String]
    }

    /// Another Mac may have given `old` another name while the user typed one. nil when nobody can tell.
    private func nameNow(_ old: String, in item: Item, shown: ShownNames?) -> String? {
        let (transcript, inCall) = (transcript(of: item), callParticipants(of: item))
        guard let shown, !Transcript.names(of: transcript, inCall: inCall).contains(old) else { return old }
        if let before = shown.transcript?.segments, let now = transcript?.segments, before.map(\.text) == now.map(\.text),
           let place = before.firstIndex(where: { $0.name == old }), let name = now[place].name { return name }
        guard shown.inCall.count == inCall.count, let place = shown.inCall.firstIndex(of: old) else { return nil }
        return inCall[place]
    }

    func transcript(of item: Item) -> Transcript? { MeetingStore.readTranscript(in: item.folder) }
    /// The others that the call showed, also those who said nothing.
    func callParticipants(of item: Item) -> [String] { MeetingStore.readParticipants(in: item.folder) }
    func speakerCues(of item: Item) -> [SpeakerCue] { MeetingStore.readSpeakerCues(in: item.folder) }

    /// At launch no meeting can still be recording or transcribing: those were cut off by a
    /// quit or crash. Only this app writes meeting folders, so this is safe.
    func markInterruptedMeetings() {
        refresh()
        for item in items where item.record.state == .recording || item.record.state == .transcribing {
            settle(item.record, as: .interrupted)
        }
    }

    /// Library actions apply to finished meetings only, never the one being recorded or transcribed.
    func isSettled(_ item: Item) -> Bool { item.record.state == .done || item.record.state == .interrupted }

    /// Why these meetings cannot be deleted here and now, if any of them cannot.
    func deletionBlock(_ items: [Item]) -> String? {
        for item in items {
            switch (activity[item.id], item.record.state) {
            case (.waiting, _): return "清書を待っている会議は削除できません"
            case (.transcribing, _), (nil, .transcribing): return "清書中の会議は削除できません"
            case (_, .recording): return "録音中の会議は削除できません"
            case (.exporting, _): return "書き出し中の会議は削除できません"
            case (nil, .done), (nil, .interrupted): continue
            }
        }
        return nil
    }

    /// Deletes the meetings for good, and forgets which of the app's folders they were in. Not to
    /// the Trash: other people's voices would stay there, and so would the space they take.
    func delete(_ items: [Item]) {
        guard deletionBlock(items) == nil else { return }
        deletionError = nil
        var gone: [String] = []
        for item in items {
            // First, so that a quit in the middle does not bring the meeting back.
            do {
                try syncHooks.willDeleteMeeting(item.id)
            } catch {
                deletionError = .failed("削除できなかった会議があります", error)
                continue
            }
            do {
                try MeetingStore.delete(item.folder)
                gone.append(item.id)
            } catch {
                syncHooks.keptMeeting(item.id)
                deletionError = .failed("削除できなかった会議があります", error)
            }
        }
        if gone.contains(where: { folders.folder(of: $0) != nil }) {
            updateFolders { folders in gone.forEach { folders.move($0, to: nil) } }
        }
        for id in gone {
            syncHooks.deleteMeeting(id)
        }
        refresh()
    }

    /// Deletes the recorded tracks for good; the transcripts stay.
    func deleteAudio(_ items: [Item]) {
        guard !items.isEmpty, deletionBlock(items) == nil else { return }
        deletionError = nil
        for item in items {
            do {
                try MeetingStore.deleteAudio(in: item.folder)
                // It may say that the recording is still there.
                messages[item.id] = nil
            } catch {
                deletionError = .failed("削除できなかった音声があります", error)
            }
        }
        refresh()
    }

    /// What all the audio takes, in bytes.
    var audioSize: Int { items.reduce(0) { $0 + ($1.audioSize ?? 0) } }

    /// The meetings whose audio `retention` lets go of now.
    func expiredAudio(_ retention: AudioRetention, now: Date = Date()) async -> [Item] {
        guard let cutoff = retention.cutoff(now: now) else { return [] }
        let finished = items.filter { $0.record.state == .done && $0.audioSize != nil }
        let expired = await Task.detached(priority: .utility) {
            Set(finished.filter { MeetingStore.isTranscribed(in: $0.folder, by: cutoff) }.map(\.id))
        }.value
        // A final pass or an export may have begun in the meantime.
        return items.filter { expired.contains($0.id) && deletionBlock([$0]) == nil }
    }

    func deleteExpiredAudio(_ retention: AudioRetention = .current, now: Date = Date()) async {
        let expired = await expiredAudio(retention, now: now)
        guard !expired.isEmpty else { return }
        log.info("deleting the audio of \(expired.count) meetings, \(retention.rawValue, privacy: .public)")
        deleteAudio(expired)
    }

    /// Looks now, once a day, and each time a recording or a final pass ends.
    func startDeletingExpiredAudio(recorder: Recorder) {
        let idle = recorder.$phase.map(\.isIdle).combineLatest($activity.map(\.isEmpty)) { $0 && $1 }.removeDuplicates().filter { $0 }.map { _ in }
        // Published values arrive just before they change.
        idle.receive(on: DispatchQueue.main).sink { [weak self] in
            Task {
                self?.refresh()
                await self?.deleteExpiredAudio()
            }
        }
        .store(in: &subscriptions)
        Task { [weak self] in
            while true {
                try await Task.sleep(for: .seconds(86_400))
                guard let self else { return }
                await deleteExpiredAudio()
            }
        }
    }

    /// Puts the meeting in line for another final pass, e.g. once the model is there. `includeMuted`
    /// also writes down what the user said while muted, in case that was read wrongly. A quit before
    /// its end forgets `includeMuted`.
    /// Whether `retranscribe` would start, or wait for another meeting.
    func canRetranscribe(_ item: Item) -> Bool {
        guard activity[item.id] == nil, isSettled(item), item.audioSize != nil, case .success = makeTranscriber() else { return false }
        return true
    }

    func retranscribe(_ item: Item, includeMuted: Bool = false) {
        guard activity[item.id] == nil, isSettled(item) else { return }
        guard MeetingStore.audioSize(in: item.folder) != nil else {
            messages[item.id] = Notice(title: "清書し直せません", text: withoutAudio(item))
            return
        }
        switch makeTranscriber() {
        case .success(let transcriber): startFinalPass(of: item.record, with: transcriber, includeMuted: includeMuted)
        case .failure(let error): messages[item.id] = .failed("清書を始められません", error)
        }
    }

    /// Why a meeting without audio gets no final pass.
    func withoutAudio(_ item: Item) -> String {
        recorder(of: item).isCopy ? "音声があるのは、録音した Mac だけです。清書はその Mac でできます。" : "音声はもうないので、清書はできません。"
    }

    /// Takes over a recording that has stopped. Without a transcriber it keeps the audio alone.
    func recordingEnded(_ record: MeetingRecord, live: Transcript?, transcriber: Result<Transcriber, TranscriptionError>) {
        if let live, !live.segments.isEmpty { try? MeetingStore.write(live, record: record, to: folder(of: record.id)) }
        switch transcriber {
        case .success(let transcriber): startFinalPass(of: record, with: transcriber)
        case .failure(let error):
            messages[record.id] = Notice(title: "音声だけを保存しました", text: "文字起こしのモデルをダウンロードすると、清書できます。",
                                         action: Notice.failed("", error).action)
            settle(record, as: .done)
        }
    }

    private func startFinalPass(of record: MeetingRecord, with transcriber: Transcriber, includeMuted: Bool = false) {
        messages[record.id] = nil
        failed.remove(record.id)
        // Before the recorder says that it is idle, so that an update does not slip in between.
        activity[record.id] = .waiting
        write(record, as: .transcribing)
        waiting.append(FinalPass(id: record.id, transcriber: transcriber, includeMuted: includeMuted))
        refresh()
        runNextFinalPass()
    }

    private func runNextFinalPass() {
        guard running == nil, !waiting.isEmpty else { return }
        let pass = waiting.removeFirst()
        running = (pass.id, Task(priority: .utility) {
            await run(pass)
            guard !Task.isCancelled else { return }
            running = nil
            runNextFinalPass()
        })
    }

    private func run(_ pass: FinalPass) async {
        let (id, folder) = (pass.id, folder(of: pass.id))
        guard let record = try? MeetingStore.readRecord(in: folder) else { return activity[id] = nil }
        activity[id] = .transcribing(done: 0, total: 0)
        let started = ContinuousClock.now
        var isTranscribed = false
        do {
            let transcript = try await FinalTranscription.run(
                folder: folder, meetingId: id, transcriber: pass.transcriber, includeMuted: pass.includeMuted,
                progress: { p in if !Task.isCancelled { self.activity[id] = .transcribing(done: p.done, total: p.total) } })
            log.info("final pass took \((ContinuousClock.now - started) / .seconds(1), format: .fixed(precision: 1)) s")
            try MeetingStore.write(transcript, record: record, to: folder)
            notTranscribed.remove(id)
            isTranscribed = true
        } catch {
            // The app is quitting, and `prepareToQuit` has said so on disk.
            guard !Task.isCancelled else { return }
            log.error("final pass failed: \(String(describing: error), privacy: .public)")
            messages[id] = .failed("清書できませんでした。録音は残っています", error, action: .retranscribe)
            failed.insert(id)
        }
        activity[id] = nil
        transcriptsRead.remove(id)
        settle(record, as: .done)
        if isTranscribed { syncHooks.transcribedMeeting(record, folders.folder(of: id)?.id) }
    }

    /// Returns when the meeting is neither in line nor being transcribed.
    func finalPassEnded(_ id: String) async {
        for await activity in $activity.values {
            switch activity[id] {
            case .waiting, .transcribing: continue
            case .exporting, nil: return
            }
        }
    }

    /// The app is about to quit: the pass that runs and the ones in line go on at the next launch.
    func prepareToQuit() {
        let unfinished = [running?.id].compactMap { $0 } + waiting.map(\.id)
        running?.task.cancel()
        passStore.save(unfinished)
        for id in unfinished {
            if let record = try? MeetingStore.readRecord(in: folder(of: id)) { settle(record, as: .interrupted) }
        }
    }

    /// Goes on with what `prepareToQuit` left. Call it after `markInterruptedMeetings`.
    func resumeFinalPasses() {
        let ids = passStore.load()
        passStore.save([])
        for item in ids.compactMap({ id in items.first { $0.id == id } }) where item.record.state == .interrupted { retranscribe(item) }
    }

    private func folder(of id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    private func write(_ record: MeetingRecord, as state: MeetingRecord.State) {
        var record = record
        record.state = state
        syncHooks.willChangeMeeting(record.id)
        do {
            try MeetingStore.write(record, to: folder(of: record.id))
        } catch {
            messages[record.id] = .failed("会議の情報を保存できませんでした", error)
        }
    }

    private func settle(_ record: MeetingRecord, as state: MeetingRecord.State) {
        write(record, as: state)
        syncHooks.upsertMeeting(record.id)
        refresh()
    }

    /// Saves one format of the meeting in `directory` (Downloads unless given), next to
    /// whatever is there already.
    func export(_ item: Item, as format: ExportFormat,
                into directory: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) async {
        guard activity[item.id] == nil, isSettled(item) else { return }
        activity[item.id] = .exporting
        defer { activity[item.id] = nil }
        let (folder, id) = (item.folder, item.id)
        do {
            let file = try await Task.detached {
                try MeetingExporter.export(format, folder: folder, id: id, into: directory)
            }.value
            messages[id] = Notice(title: "ダウンロードに保存しました", text: file.lastPathComponent, action: .reveal(file))
        } catch {
            messages[id] = .failed("書き出せませんでした", error)
        }
    }

    /// `--export`: writes the zip to an exact path.
    func export(_ item: Item, to destination: URL) async {
        guard activity[item.id] == nil, isSettled(item) else { return }
        activity[item.id] = .exporting
        defer { activity[item.id] = nil }
        let (folder, id) = (item.folder, item.id)
        do {
            let zip = try await Task.detached { try MeetingExporter.makeZip(folder: folder, id: id) }.value
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.moveItem(at: zip, to: destination)
            try? FileManager.default.removeItem(at: zip.deletingLastPathComponent())
            messages[item.id] = Notice(title: "書き出しました", text: destination.lastPathComponent)
        } catch {
            messages[item.id] = .failed("書き出せませんでした", error)
        }
    }
}

extension MeetingLibrary: MeetingSyncTarget {
    func isBusy(_ id: String) -> Bool { activity[id] != nil }

    func meetingsChanged(_ ids: Set<String>) {
        transcriptsRead.subtract(ids)
        for id in ids { revisions[id, default: 0] += 1 }
        refresh()
    }

    func foldersChanged(_ folders: MeetingFolders) { (self.folders, savedFolders) = (folders, folders) }
}
