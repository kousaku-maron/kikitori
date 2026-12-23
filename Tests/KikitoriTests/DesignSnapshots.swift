import AppKit
import KikitoriR2
import SwiftUI
import XCTest
@testable import Kikitori

/// Renders the main screens with made-up meetings to PNG files, for reviewing the design.
/// The app icon has its own renderer: `swift scripts/make-icon.swift icon-1024.png icon-32.png`.
/// Runs only when asked: `KIKITORI_SNAPSHOT_DIR=/tmp/kikitori-snapshots swift test --filter DesignSnapshots`
@MainActor
final class DesignSnapshots: XCTestCase {
    func testRenderScreens() throws {
        guard let path = ProcessInfo.processInfo.environment["KIKITORI_SNAPSHOT_DIR"] else {
            throw XCTSkip("set KIKITORI_SNAPSHOT_DIR to render the screens")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-snapshots-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let (library, ids) = try Self.sampleLibrary(in: scratch.appendingPathComponent("a"))
        let (renamingLibrary, renamingIDs) = try Self.sampleLibrary(in: scratch.appendingPathComponent("b"))
        let newFolder = renamingLibrary.folders.folders.last!.id

        // Names come with the final pass, so the lines have none until then.
        let live = Self.segments.map { segment in
            var segment = segment
            segment.name = nil
            return segment
        }
        let recording = RecordingScreen(
            title: "リリース準備の打ち合わせ", stage: .listening(since: Date().addingTimeInterval(-756)),
            segments: live, meLevel: { 0.55 }, otherLevel: { 0.8 }, rename: { _ in }, stop: {})
        // The model writes as people speak, so both sides can be in the middle of a line.
        let streaming = RecordingScreen(
            title: "リリース準備の打ち合わせ", stage: .listening(since: Date().addingTimeInterval(-112)),
            segments: live + [TranscriptSegment(speaker: .other, start: 106, end: 110, text: "ありがとうございます。では、次の議題に移りますね。来月の予"),
                              TranscriptSegment(speaker: .me, start: 109, end: 111, text: "はい、お願いし")],
            meLevel: { 0.4 }, otherLevel: { 0.8 }, rename: { _ in }, stop: {})
        let preparing = RecordingScreen(
            title: meetingTitle(Self.start), stage: .listening(since: Date().addingTimeInterval(-4)), segments: [],
            waiting: .loadingModel, meLevel: { 0.2 }, otherLevel: { 0 }, stop: {})
        let recordingTitleEditing = RecordingScreen(
            title: "リリース準備の打ち合わせ", stage: .listening(since: Date().addingTimeInterval(-756)),
            segments: live, meLevel: { 0.55 }, otherLevel: { 0.8 }, rename: { _ in }, editingTitle: true, stop: {})
        let waiting = RecordingScreen(
            title: meetingTitle(Self.start), stage: .listening(since: Date().addingTimeInterval(-4)), segments: [], meLevel: { 0.2 }, otherLevel: { 0 }, stop: {})
        let ready = SetupGuide(access: FakeSetupAccess(.done, .done, .done))
        func setup(_ microphone: SetupState, _ systemAudio: SetupState, _ model: SetupState,
                   _ meetPage: SetupState, _ screenReading: SetupState = .needed) -> AnyView {
            let guide = SetupGuide(access: FakeSetupAccess(microphone, systemAudio, model, meetPage: meetPage, screenReading: screenReading))
            guide.open()
            return AnyView(MainView(recorder: Recorder(library: library), library: library, guide: guide))
        }
        let list = MainView(recorder: Recorder(library: library), library: library, guide: ready)
        let detail = MainView(recorder: Recorder(library: library), library: library, guide: ready, selection: MeetingSelection(opened: ids[0]))
        let longTalk = MainView(recorder: Recorder(library: library), library: library, guide: ready, selection: MeetingSelection(opened: ids[4]))
        let titleEditing = MainView(recorder: Recorder(library: library), library: library, guide: ready, selection: MeetingSelection(opened: ids[0]),
                                    editing: .title)
        let folders = MainView(recorder: Recorder(library: renamingLibrary), library: renamingLibrary, guide: ready,
                               selection: MeetingSelection(meetings: [renamingIDs[1], renamingIDs[2]]), renaming: newFolder)
        let speakerEditing = MainView(recorder: Recorder(library: library), library: library, guide: ready, selection: MeetingSelection(opened: ids[0]),
                                      editing: .speaker)
        let terms = try Self.sampleTerms(3, in: scratch.appendingPathComponent("terms"))
        let settings = SettingsView(updates: Updates(isReady: true, version: "0.2.0（260）"), library: library, terms: terms, edition: .release, canReadMeet: true, refusedBrowsers: [], canCapture: true)
        let settingsNoAccess = SettingsView(updates: Updates(isReady: true, version: "0.2.0（260）"), library: library, terms: terms, edition: .release, canReadMeet: false, refusedBrowsers: [], canCapture: false)
        let settingsOneBrowser = SettingsView(updates: Updates(isReady: true, version: "0.2.0（260）"), library: library, terms: terms, edition: .release, canReadMeet: true, refusedBrowsers: ["Google Chrome"], canCapture: true)
        let settingsRecording = SettingsView(updates: Updates(isReady: true, isBusy: true, version: "0.2.0（260）"), library: library, terms: terms, edition: .release, canReadMeet: true, refusedBrowsers: [], canCapture: true)
        let settingsDevelopment = SettingsView(updates: Updates(version: "0.2.0（260）"), library: library, terms: terms, edition: .development, canReadMeet: true, refusedBrowsers: [], canCapture: true)
        func haasSettings(_ state: HaasModelInstaller.State, received: Int = 0) -> AnyView {
            let installer = HaasModelInstaller(state: state, receivedBytes: received)
            return AnyView(SettingsView(updates: Updates(isReady: true, version: "0.2.0（260）"), library: library, terms: terms, edition: .release, installer: installer, canReadMeet: true, refusedBrowsers: [], canCapture: true))
        }
        let modelGuide = SetupGuide(access: FakeSetupAccess(.done, .done, .needed, meetPage: .denied, screenReading: .needed))
        func modelSetup(_ state: HaasModelInstaller.State, received: Int = 0) -> AnyView {
            AnyView(SetupGuideView(guide: modelGuide, installer: HaasModelInstaller(state: state, receivedBytes: received), record: {}))
        }
        let haasSize = CGSize(width: 580, height: 1080)
        let manyTerms = try Self.sampleTerms(12, in: scratch.appendingPathComponent("many-terms"))
        let noTerms = TermBook(store: TermStore(directory: scratch.appendingPathComponent("no-terms")))
        func termsSection(_ book: TermBook) -> AnyView {
            AnyView(VStack(alignment: .leading, spacing: Space.m) { Eyebrow(text: "用語"); TermsSection(book: book) }
                .padding(48).frame(width: 580, alignment: .topLeading))
        }
        let termsSize = CGSize(width: 580, height: 620)
        let noWebhooks = try Self.sampleWebhooks(in: scratch.appendingPathComponent("webhooks-none"), [])
        let someWebhooks = try Self.sampleWebhooks(in: scratch.appendingPathComponent("webhooks"), [nil, nil])
        let failingWebhooks = try Self.sampleWebhooks(in: scratch.appendingPathComponent("webhooks-failing"), [.status(503), .status(410), .status(401)])
        func webhookSection(_ webhooks: WebhookService, r2IsOn: Bool = true) -> AnyView {
            AnyView(VStack(alignment: .leading, spacing: Space.m) { Eyebrow(text: "Webhook"); WebhookSettingsSection(webhooks: webhooks, r2IsOn: r2IsOn) }
                .padding(48).frame(width: 580, alignment: .topLeading))
        }
        let webhookSize = CGSize(width: 580, height: 700), webhookEmptySize = CGSize(width: 580, height: 300), webhookTallSize = CGSize(width: 580, height: 980)
        let recordButtons = HStack(spacing: Space.xxl) {
            ForEach([("通常", false), ("ホバー", true)], id: \.0) { label, hover in
                VStack(alignment: .leading, spacing: Space.m) {
                    Eyebrow(text: label)
                    RecordButton(action: {}, previewHover: hover)
                }
            }
        }
        .padding(Space.xxl)
        let emptyLibrary = MeetingLibrary(root: scratch.appendingPathComponent("c/meetings"),
                                          folderStore: MeetingFolderStore(directory: scratch.appendingPathComponent("c")))
        let empty = MainView(recorder: Recorder(library: emptyLibrary), library: emptyLibrary, guide: ready)
        let failing = RecordingScreen(
            title: "リリース準備の打ち合わせ", stage: .listening(since: Date().addingTimeInterval(-756)), segments: live,
            notices: [.whileRecording(TranscriptionError.modelFailed("メモリが足りません"))], meLevel: { 0.55 }, otherLevel: { 0.8 }, rename: { _ in }, stop: {})
        let cannotReadMute = RecordingScreen(
            title: meetingTitle(Self.start), stage: .listening(since: Date().addingTimeInterval(-64)), segments: live,
            notices: [.cannotReadMute], meLevel: { 0.55 }, otherLevel: { 0.8 }, rename: { _ in }, stop: {})
        let noModel = RecordingScreen(
            title: meetingTitle(Self.start), stage: .listening(since: Date().addingTimeInterval(-64)), segments: [], waiting: .off,
            notices: [.whileRecording(TranscriptionError.missingModel)], meLevel: { 0.55 }, otherLevel: { 0.8 }, rename: { _ in }, stop: {})
        let (brokenLibrary, brokenIDs) = try Self.sampleLibrary(in: scratch.appendingPathComponent("d"))
        let interrupted = brokenLibrary.items.first { $0.id == brokenIDs[1] }!
        var record = interrupted.record
        record.state = .interrupted
        try MeetingStore.write(record, to: interrupted.folder)
        try FileManager.default.removeItem(at: interrupted.folder.appendingPathComponent(MeetingStore.transcriptFileName))
        brokenLibrary.refresh()
        let interruptedDetail = MainView(recorder: Recorder(library: brokenLibrary), library: brokenLibrary, guide: ready, selection: MeetingSelection(opened: brokenIDs[1]))
        let errors = VStack(spacing: Space.m) {
            NoticeBanner(notice: Notice(tone: .error, title: "マイクの許可がないので、録音を始められません",
                                        text: "システム設定の「プライバシーとセキュリティ」>「マイク」で、kikitori をオンにしてください。", action: .openSetup), dismiss: {})
            NoticeBanner(notice: .failed("清書できませんでした。録音は残っています", TranscriptionError.modelFailed("メモリが足りません"), action: .retranscribe))
            NoticeBanner(notice: .whileRecording(TranscriptionError.missingModel))
            NoticeBanner(notice: Notice(title: "ダウンロードに保存しました", text: "リリース準備の打ち合わせ.md", action: .reveal(scratch)))
        }.column()
        let (replyLibrary, replyIDs) = try Self.sampleLibrary(in: scratch.appendingPathComponent("g"))
        let replying = replyLibrary.items.first { $0.id == replyIDs[0] }!
        try MeetingStore.write(Transcript(meetingId: replying.id, pass: .final, model: "sample", language: "ja", segments: Self.replies),
                               record: replying.record, to: replying.folder)
        replyLibrary.refresh()
        let repliesDetail = MainView(recorder: Recorder(library: replyLibrary), library: replyLibrary, guide: ready, selection: MeetingSelection(opened: replyIDs[0]))
        let (silentLibrary, silentIDs) = try Self.sampleLibrary(in: scratch.appendingPathComponent("e"))
        try Data(count: 148_000_000).write(to: silentLibrary.items.first { $0.id == silentIDs[1] }!.folder.appendingPathComponent(MeetingStore.micFileName))
        silentLibrary.refresh()
        let noAudioDetail = MainView(recorder: Recorder(library: silentLibrary), library: silentLibrary, guide: ready, selection: MeetingSelection(opened: silentIDs[0]))
        let audioDetail = MainView(recorder: Recorder(library: silentLibrary), library: silentLibrary, guide: ready, selection: MeetingSelection(opened: silentIDs[1]))
        let keeping = UserDefaults(suiteName: "kikitori-snapshots-audio")!
        keeping.set(AudioRetention.month.rawValue, forKey: AudioRetention.key)
        defer { keeping.removePersistentDomain(forName: "kikitori-snapshots-audio") }
        let settingsAudio = SettingsView(updates: Updates(isReady: true, version: "0.2.0（260）"), library: silentLibrary, terms: terms, edition: .release, canReadMeet: true, refusedBrowsers: [], canCapture: true).defaultAppStorage(keeping)
        let narrow = CGSize(width: 640, height: 480)
        let (busyLibrary, busyIDs) = try Self.sampleLibrary(in: scratch.appendingPathComponent("f"))
        let recorder = Self.recording(in: busyLibrary)
        // One meeting for each stage on the way to its text.
        for (id, stage) in zip(busyIDs[1...], [MeetingRecord.State.transcribing, .interrupted]) {
            let item = busyLibrary.items.first { $0.id == id }!
            var record = item.record
            record.state = stage
            try MeetingStore.write(record, to: item.folder)
            try Data(count: 1000).write(to: item.folder.appendingPathComponent(MeetingStore.micFileName))
        }
        busyLibrary.refresh()
        let listRecording = MainView(recorder: recorder, library: busyLibrary, guide: ready)
        let detailRecording = MainView(recorder: recorder, library: busyLibrary, guide: ready, selection: MeetingSelection(opened: busyIDs[0]))
        let focusedList = MainView(recorder: Recorder(library: library), library: library, guide: ready,
                                   selection: MeetingSelection(meetings: [ids[0]])).environment(\.previewsFocus, true)
        let detailFocused = detail.environment(\.previewsFocus, true)
        // As another Mac shows what this one recorded: without the audio.
        let (copyLibrary, copyIDs) = try Self.sampleLibrary(in: scratch.appendingPathComponent("h"))
        var copyHooks = MeetingSyncHooks()
        copyHooks.recorder = { _ in .other(name: "MacBook Air", isCopy: true) }
        try FileManager.default.removeItem(at: copyLibrary.items.first { $0.id == copyIDs[1] }!.folder.appendingPathComponent(MeetingStore.transcriptFileName))
        let copies = MeetingLibrary(root: copyLibrary.root, folderStore: MeetingFolderStore(directory: copyLibrary.root.deletingLastPathComponent()), syncHooks: copyHooks)
        copies.refresh()
        let copyDetail = MainView(recorder: Recorder(library: copies), library: copies, guide: ready, selection: MeetingSelection(opened: copyIDs[0]))
        let copyWithoutText = MainView(recorder: Recorder(library: copies), library: copies, guide: ready, selection: MeetingSelection(opened: copyIDs[1]))
        // The longest bucket name there is.
        let longBucket = String(repeating: "kikitori-", count: 7)
        let syncing = try Self.sampleSync(in: scratch.appendingPathComponent("sync"))
        let failingSync = try Self.sampleSync(in: scratch.appendingPathComponent("failing-sync"), failing: .notAllowed(.write))
        let failingLong = try Self.sampleSync(in: scratch.appendingPathComponent("failing-long"), failing: .other(code: "NotEntitled"), bucket: longBucket)
        let refusedKey = try Self.sampleSync(in: scratch.appendingPathComponent("refused-key"), isConnected: false, failing: .notAllowed(.write))
        let refusedLong = try Self.sampleSync(in: scratch.appendingPathComponent("refused-long"), isConnected: false, failing: .notAllowed(.read), bucket: longBucket)
        let notConnected = try Self.sampleSync(in: scratch.appendingPathComponent("no-sync"), isConnected: false)
        func syncPage(_ part: some View) -> AnyView {
            AnyView(VStack(alignment: .leading, spacing: Space.m) { Eyebrow(text: "クラウド同期"); part }
                .padding(48).frame(width: 580, alignment: .topLeading))
        }
        func form(_ sync: R2SyncService, _ draft: R2KeyDraft) -> AnyView {
            syncPage(R2ConnectForm(sync: sync, draft: draft).padding(Space.l).background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Theme.fill)))
        }
        // In the form of real keys, so that the page sees what it would see.
        let (someID, someSecret) = (String(repeating: "0a", count: 16), String(repeating: "0a", count: 32))
        let someURL = "https://account.r2.cloudflarestorage.com"
        let syncPages: [(String, AnyView)] = [
            ("not-connected", syncPage(R2SettingsSection(sync: notConnected))),
            ("typing", form(notConnected, R2KeyDraft(accessKeyId: someID, secretKey: someSecret, endpoint: someURL))),
            ("mistakes", form(notConnected, R2KeyDraft(accessKeyId: someSecret, secretKey: "cfut_" + someSecret, endpoint: "https://dash.cloudflare.com/"))),
            ("refused", form(refusedKey, R2KeyDraft(accessKeyId: someID, secretKey: someSecret, endpoint: someURL + "/kikitori-meetings"))),
            ("refused-long", form(refusedLong, R2KeyDraft(accessKeyId: someID, secretKey: someSecret, endpoint: someURL + "/" + longBucket))),
            ("connected", syncPage(R2SettingsSection(sync: syncing))),
            ("failing", syncPage(R2SettingsSection(sync: failingSync))),
            ("failing-long", syncPage(R2SettingsSection(sync: failingLong))),
            ("replacing", syncPage(R2SettingsSection(sync: failingSync, isReplacingKey: true))),
        ]
        let syncRenders = syncPages.flatMap { name, page in
            [("settings-sync-\(name)-light", page, CGSize(width: 580, height: 960), false), ("settings-sync-\(name)-dark", page, CGSize(width: 580, height: 960), true),
             ("settings-sync-\(name)-large-text-light", AnyView(page.environment(\.textSize, .large)), CGSize(width: 580, height: 1240), false),
             ("settings-sync-\(name)-large-text-dark", AnyView(page.environment(\.textSize, .large)), CGSize(width: 580, height: 1240), true)]
        }
        let renders: [(String, AnyView, CGSize, Bool)] = [
            ("recording-dark", AnyView(recording), Self.window, true),
            ("recording-light", AnyView(recording), Self.window, false),
            ("recording-streaming-dark", AnyView(streaming), Self.window, true),
            ("recording-streaming-light", AnyView(streaming), Self.window, false),
            ("recording-preparing-dark", AnyView(preparing), Self.window, true),
            ("recording-empty-dark", AnyView(waiting), Self.window, true),
            ("detail-dark", AnyView(detail), Self.window, true),
            ("detail-light", AnyView(detail), Self.window, false),
            ("detail-long-talk-dark", AnyView(longTalk), Self.window, true),
            ("detail-long-talk-light", AnyView(longTalk), Self.window, false),
            ("detail-replies-dark", AnyView(repliesDetail), Self.window, true),
            ("detail-replies-light", AnyView(repliesDetail), Self.window, false),
            ("detail-title-editing-dark", AnyView(titleEditing), Self.window, true),
            ("recording-title-editing-dark", AnyView(recordingTitleEditing), Self.window, true),
            ("list-dark", AnyView(list), Self.window, true),
            ("list-recording-dark", AnyView(listRecording), Self.window, true),
            ("list-recording-light", AnyView(listRecording), Self.window, false),
            ("detail-recording-dark", AnyView(detailRecording), Self.window, true),
            ("detail-recording-light", AnyView(detailRecording), Self.window, false),
            ("narrow-list-recording-light", AnyView(listRecording), narrow, false),
            ("folders-rename-multiselect-dark", AnyView(folders), Self.window, true),
            ("setup-1-nothing-done-dark", setup(.needed, .needed, .needed, .denied), Self.window, true),
            ("setup-1-nothing-done-light", setup(.needed, .needed, .needed, .denied), Self.window, false),
            ("setup-2-in-progress-dark", setup(.done, .denied, .needed, .denied), Self.window, true),
            ("setup-2-model-dark", modelSetup(.absent), Self.window, true),
            ("setup-3-all-done-dark", setup(.done, .done, .done, .done, .done), Self.window, true),
            ("setup-3-all-done-light", setup(.done, .done, .done, .done, .done), Self.window, false),
            ("detail-large-text-dark", AnyView(detail.environment(\.textSize, .large)), Self.window, true),
            ("detail-large-text-light", AnyView(detail.environment(\.textSize, .large)), Self.window, false),
            ("detail-focus-dark", AnyView(detailFocused), Self.window, true),
            ("list-focus-light", AnyView(focusedList), Self.window, false),
            ("list-focus-dark", AnyView(focusedList), Self.window, true),
            ("detail-speaker-editing-dark", AnyView(speakerEditing), Self.window, true),
            ("setup-2-speaker-names-dark", setup(.done, .done, .done, .denied), Self.window, true),
            ("setup-2-speaker-names-light", setup(.done, .done, .done, .denied), Self.window, false),
            ("setup-3-names-declined-dark", setup(.done, .done, .done, .declined, .declined), Self.window, true),
            ("setup-2-screen-reading-dark", setup(.done, .done, .done, .done, .denied), Self.window, true),
            ("settings-dark", AnyView(settings), CGSize(width: 580, height: 1080), true),
            ("settings-light", AnyView(settings), CGSize(width: 580, height: 1080), false),
            ("settings-development-dark", AnyView(settingsDevelopment), CGSize(width: 580, height: 1080), true),
            ("settings-recording-dark", AnyView(settingsRecording), CGSize(width: 580, height: 1080), true),
            ("settings-no-access-dark", AnyView(settingsNoAccess), CGSize(width: 580, height: 1080), true),
            ("settings-one-browser-dark", AnyView(settingsOneBrowser), CGSize(width: 580, height: 1080), true),
            ("settings-haas-absent-dark", haasSettings(.absent), haasSize, true),
            ("settings-haas-absent-light", haasSettings(.absent), haasSize, false),
            ("settings-haas-downloading-dark", haasSettings(.downloading, received: 312_000_000), haasSize, true),
            ("settings-haas-downloading-light", haasSettings(.downloading, received: 312_000_000), haasSize, false),
            ("settings-haas-paused-dark", haasSettings(.paused, received: 312_000_000), haasSize, true),
            ("settings-haas-preparing-dark", haasSettings(.preparing, received: 717_000_000), haasSize, true),
            ("settings-haas-failed-dark", haasSettings(.failed("ダウンロードが途切れました。つながっているか確かめて、再開してください。"), received: 312_000_000), haasSize, true),
            ("settings-haas-installed-dark", haasSettings(.installed), haasSize, true),
            ("settings-haas-installed-light", haasSettings(.installed), haasSize, false),
            ("settings-terms-dark", termsSection(terms), termsSize, true),
            ("settings-terms-light", termsSection(terms), termsSize, false),
            ("settings-terms-empty-dark", termsSection(noTerms), termsSize, true),
            ("settings-terms-many-light", termsSection(manyTerms), termsSize, false),
            ("settings-terms-large-text-dark", AnyView(termsSection(terms).environment(\.textSize, .large)), termsSize, true),
            ("settings-terms-large-text-light", AnyView(termsSection(terms).environment(\.textSize, .large)), termsSize, false),
            ("settings-webhooks-none-dark", webhookSection(noWebhooks, r2IsOn: false), webhookEmptySize, true),
            ("settings-webhooks-none-light", webhookSection(noWebhooks, r2IsOn: false), webhookEmptySize, false),
            ("settings-webhooks-dark", webhookSection(someWebhooks), webhookSize, true),
            ("settings-webhooks-light", webhookSection(someWebhooks), webhookSize, false),
            ("settings-webhooks-failing-dark", webhookSection(failingWebhooks), webhookTallSize, true),
            ("settings-webhooks-failing-light", webhookSection(failingWebhooks), webhookTallSize, false),
            ("settings-webhooks-large-text-dark", AnyView(webhookSection(failingWebhooks).environment(\.textSize, .large)), CGSize(width: 580, height: 1200), true),
            ("settings-webhooks-large-text-light", AnyView(webhookSection(someWebhooks, r2IsOn: false).environment(\.textSize, .large)), CGSize(width: 580, height: 900), false),
            ("setup-2-model-light", modelSetup(.absent), Self.window, false),
            ("setup-2-downloading-dark", modelSetup(.downloading, received: 312_000_000), Self.window, true),
            ("setup-2-downloading-light", modelSetup(.downloading, received: 312_000_000), Self.window, false),
            ("list-light", AnyView(list), Self.window, false),
            ("detail-no-audio-dark", AnyView(noAudioDetail), Self.window, true),
            ("detail-no-audio-light", AnyView(noAudioDetail), Self.window, false),
            ("detail-audio-size-dark", AnyView(audioDetail), Self.window, true),
            ("settings-audio-dark", AnyView(settingsAudio), haasSize, true),
            ("settings-audio-light", AnyView(settingsAudio), haasSize, false),
            ("narrow-list-light", AnyView(list), narrow, false),
            ("narrow-recording-dark", AnyView(recording), narrow, true),
            ("empty-dark", AnyView(empty), Self.window, true),
            ("empty-light", AnyView(empty), Self.window, false),
            ("recording-empty-light", AnyView(waiting), Self.window, false),
            ("recording-cannot-read-mute-dark", AnyView(cannotReadMute), Self.window, true),
            ("recording-model-failed-dark", AnyView(failing), Self.window, true),
            ("recording-model-failed-light", AnyView(failing), Self.window, false),
            ("recording-no-model-dark", AnyView(noModel), Self.window, true),
            ("recording-no-model-light", AnyView(noModel), Self.window, false),
            ("detail-interrupted-dark", AnyView(interruptedDetail), Self.window, true),
            ("detail-interrupted-light", AnyView(interruptedDetail), Self.window, false),
            ("detail-copy-dark", AnyView(copyDetail), Self.window, true),
            ("detail-copy-light", AnyView(copyDetail), Self.window, false),
            ("detail-copy-without-text-dark", AnyView(copyWithoutText), Self.window, true),
            ("notices-dark", AnyView(errors), CGSize(width: 760, height: 420), true),
            ("notices-light", AnyView(errors), CGSize(width: 760, height: 420), false),
            ("record-button-states-dark", AnyView(recordButtons), CGSize(width: 600, height: 170), true),
            ("record-button-states-light", AnyView(recordButtons), CGSize(width: 600, height: 170), false),
        ] + syncRenders
        let windows = renders.map { Self.host($0.1, size: $0.2, dark: $0.3) }
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        for (window, render) in zip(windows, renders) {
            try Self.draw(window, to: output.appendingPathComponent("\(render.0).png"))
        }
    }

    /// Made-up words and the names of public products, up to 12.
    static func sampleTerms(_ count: Int, in directory: URL) throws -> TermBook {
        let book = TermBook(store: TermStore(directory: directory))
        let words = [("Haas", "はーす"), ("霧浜計画", "きりはまけいかく"), ("Third Intelligence", "サードインテリジェンス、サードインテリ"), ("Norvexa", ""), ("Lumitra", "るみとら"), ("雪椋", "ゆきむく"),
                     ("碧峰ライン", "へきほうらいん"), ("K-Loom", "けーるーむ"), ("ことのは便", "ことのはびん"), ("Zenlith", ""), ("SwiftUI", "すうぃふとゆーあい"), ("Fuvio", "ふーびお")]
        for (written, readings) in words.prefix(count).reversed() {
            let term = try XCTUnwrap(Term(written: written, readings: readings))
            book.update { $0.add(term) }
        }
        return book
    }

    /// Made-up receivers, one for each failure; nil arrived. The first has a key, and nothing is sent.
    static func sampleWebhooks(in directory: URL, _ failures: [WebhookFailure?]) throws -> WebhookService {
        let store = WebhookStore(directory: directory), addresses = InMemoryWebhookAddresses()
        let now = start
        let webhooks = WebhookService(store: store, addresses: addresses, now: { now })
        for (index, url) in ["https://hooks.example.com/a", "https://agent.example.net:8443/b", "http://localhost:4000/c"].prefix(failures.count).enumerated() {
            try webhooks.add(url: url)
            let id = webhooks.state.endpoints[index].id
            if index == 0 { try webhooks.replaceKey(of: id, with: WebhookKey()) } else { webhooks.setEvents([.uploaded, .updated], id) }
        }
        var state = webhooks.state
        for (endpoint, failure) in zip(state.endpoints, failures) { state.note(failure.map { .failed($0) } ?? .delivered, from: endpoint.id, now: now) }
        store.save(state)
        return WebhookService(store: store, addresses: addresses, now: { now })
    }

    /// With a made-up bucket. When it fails, the bucket refuses the sync, or the new key while none is saved.
    static func sampleSync(in directory: URL, isConnected: Bool = true, failing refusal: R2Refusal? = nil, bucket: String = "kikitori-meetings") throws -> R2SyncService {
        let suite = "kikitori-snapshots-sync-\(directory.lastPathComponent)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defaults.set("MacBook Air", forKey: MacName.key)
        let keys = InMemoryCredentials()
        if isConnected {
            keys.save("k", for: .accessKeyId)
            keys.save("s", for: .secretAccessKey)
        }
        let store = R2SyncQueueStore(directory: directory)
        var state = R2SyncQueueState()
        if isConnected { state.lastSyncedAt = start }
        store.save(state)
        let error = R2Error.s3Unauthorized(status: 403, bucket: bucket, reason: refusal ?? .unknownKey)
        let sync = R2SyncService(remote: RefusingRemote(error: error), credentials: keys, defaults: defaults, queueStore: store,
                                 meetingsRoot: directory.appendingPathComponent("meetings"), folderStore: MeetingFolderStore(directory: directory))
        let endpoint = "https://account.r2.cloudflarestorage.com"
        if isConnected { sync.settings = R2SettingsSnapshot(enabled: true, accountId: "account", bucket: bucket, endpoint: endpoint) }
        if refusal != nil {
            var isDone = false
            Task {
                if isConnected { await sync.flush() } else { await sync.verifyAndSave(endpoint: endpoint, bucket: bucket, accessKeyId: "k", secretAccessKey: "s") }
                isDone = true
            }
            while !isDone { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        return sync
    }

    /// A recorder in the middle of a silent recording.
    static func recording(in library: MeetingLibrary) -> Recorder {
        let recorder = Recorder(library: library) { _ in SilentSource() }
        Task { await recorder.toggle() }
        while recorder.recording == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return recorder
    }

    private final class SilentSource: AudioSource {
        let sampleRate = 48_000.0, micName = "Sample Mic", systemName = "Sample Output"
        let micMeter = LevelMeter(), systemMeter = LevelMeter()
        func start(pipeline: EchoCancelPipeline) {}
        func stop() {}
    }

    private nonisolated static let window = CGSize(width: 1000, height: 680)

    /// Hosts the view in an offscreen window. All windows go up together, so the views need to
    /// settle only once.
    private static func host(_ view: some View, size: CGSize, dark: Bool) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.ignoresMouseEvents = true
        let host = NSHostingView(
            rootView: view.japaneseTypesetting().frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.page)
                .environment(\.previewToday, start))
        host.sizingOptions = []
        // The toolbar as the app's window has it.
        host.sceneBridgingOptions = .toolbars
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = host
        window.setFrame(CGRect(origin: window.frame.origin, size: size), display: false)
        window.orderFrontRegardless()
        return window
    }

    private static func draw(_ window: NSWindow, to url: URL) throws {
        let host = try XCTUnwrap(window.contentView?.superview)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        window.orderOut(nil)
    }

    static let start: Date = {
        var components = DateComponents(year: 2026, month: 12, day: 18, hour: 10, minute: 15)
        components.timeZone = .current
        return Calendar(identifier: .gregorian).date(from: components)!
    }()

    private static let segments: [TranscriptSegment] = [
        (Speaker.other, "佐藤 花子" as String?, 12.0, "おはようございます。今日は来月のリリースの段取りを確認させてください。"),
        (.me, nil, 19.5, "はい、お願いします。先に、テストの進み具合から共有しますね。"),
        (.me, nil, 26.2, "画面まわりは八割ほど終わっていて、残りは設定画面と書き出しの確認です。"),
        (.other, "Tanaka Ken", 48.8, "ありがとうございます。書き出しは、大きい会議でも時間がかからないか見ておきたいです。"),
        (.me, nil, 63.0, "了解です。長めのサンプルで測って、金曜までに数字をお送りします。"),
        (.other, "佐藤 花子", 80.4, "助かります。それと、案内のメールは水曜に出す予定で進めています。文面はSlackに置いたので、火曜の15時までに、気になるところがあれば「コメント」で教えてください。"),
        (.other, nil, 101.0, "はい、見ておきます。"),
    ].map { TranscriptSegment(speaker: $0.0, start: $0.2, end: $0.2 + 6, text: $0.3, name: $0.1) }

    /// Two people who talk while others listen, and an answer that is no reply in passing.
    private static let replies: [TranscriptSegment] = [
        (Speaker.other, "佐藤 花子" as String?, 5.0, 11.0, "来月の展示会は、受付を二人で担当します。"), (.me, nil, 11.1, 11.6, "はい。"),
        (.other, "佐藤 花子", 11.8, 18.0, "名札と名簿は、前の日に用意しておきます。"), (.other, "Tanaka Ken", 18.2, 18.8, "なるほど。"),
        (.other, "佐藤 花子", 19.0, 24.0, "机は10台予約しました。椅子も同じ数でいいですか？"), (.me, nil, 24.3, 24.8, "はい。"),
        (.other, "佐藤 花子", 25.2, 29.0, "では、その数で頼みます。"),
        (.me, nil, 30.0, 36.0, "荷物を運ぶ車は、朝の8時までに建物の裏側に入れてください。"), (.other, "Tanaka Ken", 36.1, 36.6, "うん。"),
        (.me, nil, 36.8, 42.0, "昼休みは交代で取ります。"), (.other, nil, 42.1, 42.6, "はい、はい。"), (.me, nil, 42.8, 47.0, "順番は、あとで書いておきます。"),
    ].map { TranscriptSegment(speaker: $0.0, start: $0.2, end: $0.3, text: $0.4, name: $0.1) }

    /// One person who talks for long, stops, and goes on.
    private static let talk: [TranscriptSegment] = [
        (0.0, 8.0, "それでは、来月の展示会の準備について話します。"), (8.4, 15.0, "会場の机は10台予約しました。椅子は、"),
        (16.1, 24.0, "当日の朝に借ります。"), (24.5, 33.0, "案内のチラシは印刷に出していて、木曜日に届く予定です。"),
        (33.4, 45.0, "受付は二人で担当します。名札と名簿は、前の日に用意しておきます。"),
        (45.6, 60.0, "駐車場は建物の裏側にあります。荷物を運ぶ車は、朝の8時までに入れてください。"),
        (60.8, 72.0, "昼休みは交代で取ります。順番は、あとで Slack に書いておきますね。"),
        (72.5, 80.0, "ここまでで、気になるところはありますか。"),
        (81.0, 90.0, "なければ、次は片付けの話に進みます。終わりは17時で、机は会場の人が引き取ってくれます。"),
        (104.0, 110.0, "すみません、画面が止まっていました。"), (110.6, 118.0, "続きを話します。"),
    ].map { TranscriptSegment(speaker: .me, start: $0.0, end: $0.1, text: $0.2) }

    /// Five made-up meetings and two folders, the newest meeting filed in one. The library at
    /// a path ending in "b" also has a third folder, still named 新しいフォルダ.
    static func sampleLibrary(in root: URL) throws -> (MeetingLibrary, [String]) {
        let meetings = root.appendingPathComponent("meetings")
        var ids: [String] = []
        // Both names, none known, one name, more names than the row shows, and one side only.
        let nameless = segments.map { var s = $0; s.name = nil; return s }
        let crowd = zip(segments, ["佐藤 花子", "Tanaka Ken", "鈴木 一郎", "Alex Kim", "高橋 みどり"]).map { segment, name in
            var s = segment; s.speaker = .other; s.name = name; return s
        }
        let speaking = [segments, nameless, segments.filter { $0.name != "Tanaka Ken" }, crowd, talk]
        for (days, minutes) in [(0, 42.0), (1, 18.0), (1, 27.0), (3, 65.0), (6, 9.0)] {
            let started = start.addingTimeInterval(Double(-days) * 86_400 - Double(ids.count) * 7200)
            let (id, folder) = try MeetingStore.createFolder(id: MeetingStore.makeID(startedAt: started), in: meetings)
            let record = MeetingRecord(id: id, state: .done, startedAt: started,
                                       endedAt: started.addingTimeInterval(minutes * 60), sampleRate: 48_000,
                                       devices: .init(mic: "Sample Mic", system: "Sample Output"))
            try MeetingStore.write(record, to: folder)
            let transcript = Transcript(meetingId: id, pass: .final, model: "sample", language: "ja", segments: speaking[ids.count])
            try MeetingStore.write(transcript, record: record, to: folder)
            ids.append(id)
        }
        let library = MeetingLibrary(root: meetings, folderStore: MeetingFolderStore(directory: root))
        library.updateFolders { folders in
            let weekly = folders.create(named: "週次定例")
            let hiring = folders.create(named: "採用")
            folders.move(ids[0], to: weekly)
            folders.move(ids[3], to: weekly)
            folders.move(ids[4], to: hiring)
            if root.lastPathComponent == "b" { folders.create(named: "") }
        }
        library.refresh()
        let items = library.items
        library.rename(items.first { $0.id == ids[0] }!, to: "リリース準備の打ち合わせ")
        library.rename(items.first { $0.id == ids[3] }!, to: "週次定例")
        return (library, ids)
    }
}

/// A bucket that lets nobody in.
private struct RefusingRemote: R2RemoteStorage {
    let error: R2Error
    func verifyConnection(config: R2ConnectionConfig) async throws { throw error }
    func putObject(config: R2ConnectionConfig, key: String, data: Data, contentType: String, condition: R2WriteCondition) async throws -> String { throw error }
    func getObject(config: R2ConnectionConfig, key: String, unlessETag: String?, largest: Int) async throws -> R2Reading { throw error }
    func deleteObject(config: R2ConnectionConfig, key: String) async throws { throw error }
    func listAllObjects(config: R2ConnectionConfig, prefix: String?) async throws -> [R2ObjectSummary] { throw error }
}
