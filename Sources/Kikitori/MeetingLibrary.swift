import AppKit
import Foundation

/// Past meetings on disk, plus the actions on one: re-transcribe and export.
@MainActor
final class MeetingLibrary: ObservableObject {
    struct Item: Identifiable, Hashable {
        let folder: URL
        let record: MeetingRecord
        var id: String { record.id }
        static func == (a: Item, b: Item) -> Bool {
            a.id == b.id && a.record.state == b.record.state && a.record.title == b.record.title
        }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    enum Activity: Equatable {
        case transcribing(done: Int, total: Int)
        case exporting
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var activity: [String: Activity] = [:]
    @Published private(set) var messages: [String: String] = [:]
    /// The last file エクスポート saved for each meeting, for 「Finder で表示」.
    @Published private(set) var exported: [String: URL] = [:]
    @Published private(set) var folders: MeetingFolders
    /// Set when folders.json could not be written; the change stays in memory.
    @Published private(set) var folderError: String?

    private let folderStore: MeetingFolderStore
    private let root: URL

    init(root: URL = MeetingStore.meetingsRoot, folderStore: MeetingFolderStore = MeetingFolderStore()) {
        self.root = root
        self.folderStore = folderStore
        folders = folderStore.load()
    }

    /// Applies a folder change and saves it.
    func updateFolders(_ change: (inout MeetingFolders) -> Void) {
        change(&folders)
        do {
            try folderStore.save(folders)
            folderError = nil
        } catch {
            folderError = "フォルダを保存できませんでした: \(error.localizedDescription)"
        }
    }

    func refresh() {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        items = folders.compactMap { folder in
            (try? MeetingStore.readRecord(in: folder)).map { Item(folder: folder, record: $0) }
        }.sorted { $0.record.startedAt > $1.record.startedAt }
    }

    /// Sets the meeting's title; a blank one goes back to the default.
    func rename(_ item: Item, to title: String?) {
        do {
            try MeetingStore.setTitle(title, in: item.folder)
            messages[item.id] = nil
        } catch {
            messages[item.id] = "題名を保存できませんでした: \(error.localizedDescription)"
        }
        refresh()
    }

    /// Gives every line of one person another name, or 「相手」 for nil. Returns the new transcript.
    func renameSpeaker(_ old: String, to new: String?, in item: Item) -> Transcript? {
        guard activity[item.id] == nil, isSettled(item) else { return transcript(of: item) }
        let cleaned = new?.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        do {
            try MeetingStore.renameSpeaker(old, to: cleaned == "相手" || cleaned?.isEmpty == true ? nil : cleaned, in: item.folder)
            messages[item.id] = nil
        } catch {
            messages[item.id] = "話者の名前を保存できませんでした: \(error.localizedDescription)"
        }
        return transcript(of: item)
    }

    func transcript(of item: Item) -> Transcript? { MeetingStore.readTranscript(in: item.folder) }

    /// At launch no meeting can still be recording or transcribing: those were cut off by a
    /// quit or crash. Only this app writes meeting folders, so this is safe.
    func markInterruptedMeetings() {
        refresh()
        for item in items where item.record.state == .recording || item.record.state == .transcribing {
            var record = item.record
            record.state = .interrupted
            try? MeetingStore.write(record, to: item.folder)
        }
        refresh()
    }

    /// Library actions apply to finished meetings only, never the one being recorded or transcribed.
    func isSettled(_ item: Item) -> Bool { item.record.state == .done || item.record.state == .interrupted }

    /// Runs the final pass again, e.g. after adding the API key or after hitting Groq's limit.
    func retranscribe(_ item: Item) async {
        guard activity[item.id] == nil, isSettled(item) else { return }
        let transcriber: Transcriber
        switch TranscriptionSettings.makeTranscriber() {
        case .success(let value): transcriber = value
        case .failure(let error): messages[item.id] = "\(error)"; return
        }
        var record = item.record
        record.state = .transcribing
        try? MeetingStore.write(record, to: item.folder)
        activity[item.id] = .transcribing(done: 0, total: 0)
        messages[item.id] = nil
        do {
            let id = item.id
            let transcript = try await FinalTranscription.run(
                folder: item.folder, meetingId: id, transcriber: transcriber,
                progress: { p in self.activity[id] = .transcribing(done: p.done, total: p.total) })
            try MeetingStore.write(transcript, record: record, to: item.folder)
        } catch {
            messages[item.id] = "清書に失敗しました: \(error)"
        }
        record.state = .done
        try? MeetingStore.write(record, to: item.folder)
        activity[item.id] = nil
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
            exported[id] = file
            messages[id] = "ダウンロードに保存しました: \(file.lastPathComponent)"
        } catch {
            exported[id] = nil
            messages[id] = "書き出しに失敗しました: \(error.localizedDescription)"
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
            messages[item.id] = "書き出しました: \(destination.lastPathComponent)"
        } catch {
            messages[item.id] = "書き出しに失敗しました: \(error)"
        }
    }
}
