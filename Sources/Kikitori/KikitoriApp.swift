import AppKit
import ApplicationServices
import SwiftUI

@main
struct KikitoriApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        // One window. Scripted runs start from the delegate, so they work even when
        // window restoration brings the app back without a window.
        Window(AppEdition.current.name, id: "main") {
            MainView(recorder: delegate.recorder, library: delegate.library, guide: delegate.guide)
                .appTypography()
                .frame(minWidth: 640, minHeight: 480)
        }
        .commands { AppCommands(recorder: delegate.recorder, library: delegate.library, guide: delegate.guide, updates: delegate.updates) }
        Settings {
            SettingsView(updates: delegate.updates).appTypography()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let recorder = Recorder()
    let library = MeetingLibrary()
    let guide = SetupGuide(access: SystemSetupAccess())
    let updates = Updates()

    func applicationDidFinishLaunching(_ notification: Notification) {
        library.markInterruptedMeetings()
        // Permissions must survive an update, and this line shows whether they did.
        let permissions = [SetupStep.microphone, .systemAudio, .speakerNames, .screenReading]
            .map { "\($0) \(guide.state(of: $0))" }.joined(separator: ", ")
        log.info("\(AppEdition.current.name, privacy: .public) \(self.updates.version, privacy: .public): \(permissions, privacy: .public)")
        if AppEdition.current.updatesItself, !ScriptedRuns.isRequested { updates.start(recorder: recorder, library: library) }
        Task {
            await ScriptedRuns.runIfRequested(library: library)
            await recorder.runScriptedRecordingIfRequested()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard updates.gate.mayQuit(orLater: { sender.terminate(nil) }) else { return .terminateCancel }
        recorder.prepareToQuit()
        return .terminateNow
    }

    /// Closing the window must not stop a recording.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// The setup guide while something is missing, the meeting list, or the recording screen from
/// 録音開始 until the final pass ends.
/// When recording ends, the list opens on the new meeting.
struct MainView: View {
    @ObservedObject var recorder: Recorder
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var guide: SetupGuide
    @State private var selection: SidebarSelection
    @State private var titleEditRequest = 0
    @State private var exportRequest = 0
    @State private var speakerEditRequest = 0
    @State private var detailClaimsSpace = false
    @State private var dismissedNotice: String?
    private let renaming: MeetingFolders.Folder.ID?
    private let detailPreview: DetailPreview

    /// `selection`, `renaming`, and `detailPreview` set the opening state, for rendering previews.
    init(recorder: Recorder, library: MeetingLibrary, guide: SetupGuide, selection: SidebarSelection = SidebarSelection(),
         renaming: MeetingFolders.Folder.ID? = nil, detailPreview: DetailPreview = .none) {
        self.recorder = recorder
        self.library = library
        self.guide = guide
        _selection = State(initialValue: selection)
        self.renaming = renaming
        self.detailPreview = detailPreview
    }

    var body: some View {
        Group {
            if !recorder.isIdle {
                RecorderScreen(recorder: recorder)
            } else if guide.isOpen {
                SetupGuideView(guide: guide) {
                    guide.close()
                    record()
                }
            } else {
                NavigationSplitView {
                    MeetingSidebar(library: library, selection: $selection, record: record,
                                   renameMeeting: { titleEditRequest += 1 }, detailClaimsSpace: detailClaimsSpace,
                                   renaming: renaming)
                } detail: {
                    VStack(spacing: 0) {
                        ForEach(notices) { NoticeBanner(notice: $0, dismiss: { dismissedNotice = recorder.notice }) }
                        detail
                    }
                    .card()
                    .onPreferenceChange(SpaceKeyClaim.self) { claimed in
                        MainActor.assumeIsolated { detailClaimsSpace = claimed }
                    }
                }
                .focusedSceneValue(\.meetingMenu, MeetingMenu(
                    open: selection.openMeeting, selected: selection.meetings.sorted(),
                    rename: { titleEditRequest += 1 }, renameSpeakers: { speakerEditRequest += 1 }, export: { exportRequest += 1 }))
            }
        }
        .background(Theme.canvas)
        .onAppear { library.refresh() }
        .onChange(of: recorder.isIdle) { _, idle in
            library.refresh()
            guard idle, let id = recorder.result?.folder.lastPathComponent else { return }
            let visible = library.items.map(\.id).filter { library.folders.contains($0, in: selection.scope) }
            selection.open(id, visible: visible)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let id = selection.openMeeting {
            if let item = library.items.first(where: { $0.id == id }) {
                MeetingDetailView(item: item, library: library, preview: detailPreview,
                                  titleEditRequest: titleEditRequest, exportRequest: exportRequest,
                                  speakerEditRequest: speakerEditRequest).id(item.id)
            } else {
                Placeholder(text: "会議が見つかりません")
            }
        } else if selection.meetings.count > 1 {
            Placeholder(text: "\(selection.meetings.count) 件の会議を選んでいます。フォルダへドラッグするか、右クリックか「会議」メニューで移動できます。")
        } else {
            Placeholder(text: "左の一覧から会議を選ぶか、「録音開始」を押してください")
        }
    }

    private var notices: [Notice] {
        var notices: [Notice] = []
        if case .failed(let message) = recorder.phase { notices.append(Notice(text: message, tone: .error)) }
        if let notice = recorder.notice, notice != dismissedNotice {
            notices.append(Notice(text: notice, tone: .warning, opensSettings: true, dismissible: true))
        }
        return notices
    }

    private func record() {
        dismissedNotice = nil
        Task { await recorder.toggle() }
    }
}

/// The 録音開始 button: black, lit by the red dot. The space bar presses it too, except while a
/// name is being typed.
struct RecordButton: View {
    let action: () -> Void
    var shortcutEnabled = true
    /// Draws the hover state, for previews.
    var previewHover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                RecordingDot(size: Size.buttonMark)
                Text("録音開始")
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(RaisedButtonStyle(hovering: previewHover))
        .keyboardShortcut(shortcutEnabled ? KeyboardShortcut(.space, modifiers: []) : nil)
        .help("録音を始める（スペースキー）")
    }
}

struct MeetingDetailView: View {
    let item: MeetingLibrary.Item
    @ObservedObject var library: MeetingLibrary
    @State private var transcript: Transcript?
    @State private var exportMenuOpen: Bool
    @State private var highlighted: ExportFormat?
    @FocusState private var menuFocused: Bool
    @FocusState private var exportButtonFocused: Bool
    private let editingTitle: Bool
    private let titleEditRequest: Int
    private let exportRequest: Int
    private let speakerEditRequest: Int
    private let editingSpeaker: Bool

    /// `preview` opens the エクスポート menu or the title field from the start, for rendering previews.
    init(item: MeetingLibrary.Item, library: MeetingLibrary, preview: DetailPreview = .none,
         titleEditRequest: Int = 0, exportRequest: Int = 0, speakerEditRequest: Int = 0) {
        self.item = item
        self.library = library
        _exportMenuOpen = State(initialValue: preview == .exportMenu)
        _highlighted = State(initialValue: preview == .exportMenu ? ExportFormat.allCases.first : nil)
        editingTitle = preview == .editingTitle
        self.titleEditRequest = titleEditRequest
        self.exportRequest = exportRequest
        self.speakerEditRequest = speakerEditRequest
        editingSpeaker = preview == .editingSpeaker
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: Space.s) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    InlineTitle(item.record.displayTitle, role: .title, editing: editingTitle,
                                editRequest: titleEditRequest) {
                        library.rename(item, to: $0)
                    }
                    Text(meta).type(.body, digits: true).foregroundStyle(Theme.faintInk)
                }
                Spacer(minLength: Space.l)
                switch library.activity[item.id] {
                case .transcribing(let done, let total):
                    VStack(alignment: .trailing, spacing: Space.xs) {
                        Text("清書中 \(done)/\(total)").type(.caption, digits: true).foregroundStyle(Theme.secondaryInk)
                        ProgressLine(done: done, total: total).frame(width: 120)
                    }
                case .exporting:
                    Text("書き出し中…").type(.caption).foregroundStyle(Theme.secondaryInk)
                case nil where !library.isSettled(item):
                    Text("録音中または清書中").type(.caption).foregroundStyle(Theme.secondaryInk)
                case nil:
                    Button { exportMenuOpen ? closeExportMenu() : openExportMenu() } label: {
                        HStack(spacing: Space.s) {
                            Text("エクスポート")
                            Image(systemName: "chevron.down").type(.icon, strong: true)
                        }
                    }
                    .buttonStyle(SurfaceButtonStyle(kind: .strong))
                    .focused($exportButtonFocused)
                    .help("文字起こしや音声をダウンロードに保存（⌘E）")
                }
            }
            .padding(.horizontal, Space.xxl).padding(.top, Space.xl).padding(.bottom, Space.l)
            if let names = transcript?.speakerNames, !names.isEmpty { speakers(names) }
            if let message = library.messages[item.id] {
                HStack(spacing: Space.s) {
                    Text(message).type(.caption).foregroundStyle(Theme.secondaryInk)
                    if let file = library.exported[item.id] {
                        Button("Finder で表示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                            .buttonStyle(SurfaceButtonStyle(kind: .plain))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Space.xxl).padding(.bottom, Space.m)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if let transcript, !transcript.visibleSegments.isEmpty {
                TranscriptList(segments: transcript.visibleSegments)
            } else {
                Placeholder(text: "文字起こしがありません。会議の行を右クリックして「清書し直す」で作れます。")
            }
        }
        .overlay(alignment: .topTrailing) {
            if exportMenuOpen {
                ZStack(alignment: .topTrailing) {
                    // A click anywhere else closes the menu.
                    Color.clear.contentShape(Rectangle()).onTapGesture(perform: closeExportMenu)
                        .accessibilityHidden(true)
                    ExportMenu(highlighted: $highlighted, choose: export)
                        .focusable()
                        .focused($menuFocused)
                        .focusEffectDisabled()
                        .claimsSpaceKey(true)
                        .onAppear { menuFocused = true }
                        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                            let all = ExportFormat.allCases
                            let index = highlighted.flatMap(all.firstIndex(of:)) ?? -1
                            highlighted = all[min(max(index + (press.key == .upArrow ? -1 : 1), 0), all.count - 1)]
                            return .handled
                        }
                        .onKeyPress(keys: [.return, .space]) { _ in
                            guard let highlighted else { return .ignored }
                            export(highlighted)
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            closeExportMenu()
                            return .handled
                        }
                    .padding(.trailing, Space.xxl).padding(.top, Space.xl + Size.button + Space.xs)
                }
            }
        }
        .onExitCommand(perform: closeExportMenu)
        .onChange(of: exportRequest) { if canExport { openExportMenu() } }
        .onAppear { transcript = library.transcript(of: item) }
        .onChange(of: library.activity[item.id]) { _, activity in
            // 清書し直す runs from the sidebar; reload when it ends.
            if activity == nil { transcript = library.transcript(of: item) }
        }
    }

    /// The people in this meeting. Typing over a name here changes it on all of their lines.
    private func speakers(_ names: [String]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: Space.l) {
                Eyebrow(text: "相手の名前")
                ForEach(names, id: \.self) { name in
                    if canExport {
                        InlineTitle(name, role: .body, editing: editingSpeaker && name == names.first,
                                    editRequest: name == names.first ? speakerEditRequest : 0,
                                    subject: "「\(name)」の名前", fieldWidth: 180) {
                            transcript = library.renameSpeaker(name, to: $0, in: item)
                        }
                    } else {
                        Text(name).type(.body, strong: true).foregroundStyle(Theme.ink)
                    }
                }
            }
            .padding(.horizontal, Space.xxl).padding(.vertical, Space.xs)
        }
        .scrollIndicators(.never)
        .padding(.bottom, Space.m)
    }

    private var canExport: Bool { library.isSettled(item) && library.activity[item.id] == nil }

    private func openExportMenu() {
        highlighted = ExportFormat.allCases.first
        exportMenuOpen = true
    }

    private func closeExportMenu() {
        exportMenuOpen = false
        exportButtonFocused = true
    }

    private func export(_ format: ExportFormat) {
        closeExportMenu()
        Task { await library.export(item, as: format) }
    }

    private var meta: String {
        var parts = [meetingDate(item.record.startedAt, withYear: true)]
        if let ended = item.record.endedAt {
            parts.append(durationLabel(ended.timeIntervalSince(item.record.startedAt)))
        }
        return parts.joined(separator: " · ")
    }
}

enum DetailPreview { case none, exportMenu, editingTitle, editingSpeaker }

/// The エクスポート dropdown: one row per format, on a raised surface.
private struct ExportMenu: View {
    static let padding = Space.xs
    /// The row under the pointer or reached with the arrow keys.
    @Binding var highlighted: ExportFormat?
    let choose: (ExportFormat) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Eyebrow(text: "ダウンロードに保存").padding(.horizontal, Space.s).frame(minHeight: Size.row)
            ForEach(ExportFormat.allCases) { format in
                MenuRow(title: format.title, isHighlighted: highlighted == format) { choose(format) }
                    .onHover { if $0 { highlighted = format } }
            }
        }
        .padding(ExportMenu.padding)
        .frame(width: 240)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("エクスポート")
        .background(RoundedRectangle(cornerRadius: Radius.menu, style: .continuous).fill(Theme.selected))
        .overlay(RoundedRectangle(cornerRadius: Radius.menu, style: .continuous).strokeBorder(Theme.hairline))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
    }
}

private struct MenuRow: View {
    let title: String
    let isHighlighted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).type(.body).foregroundStyle(isHighlighted ? Theme.onAccent : Theme.ink)
                .padding(.horizontal, Space.s).frame(maxWidth: .infinity, minHeight: Size.row, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Radius.inset(Radius.menu, by: ExportMenu.padding), style: .continuous)
                    .fill(isHighlighted ? Theme.accent : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

/// e.g. 「12月18日（金） 10:15 の会議」.
func meetingTitle(_ startedAt: Date) -> String { "\(meetingDate(startedAt)) の会議" }

/// e.g. 「12月18日（金） 10:15」, or with the year: 「2026年12月18日（金） 10:15」.
func meetingDate(_ date: Date, withYear: Bool = false) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.dateFormat = withYear ? "y年M月d日（E） H:mm" : "M月d日（E） H:mm"
    return formatter.string(from: date)
}

/// e.g. 「42分」「1時間5分」.
func durationLabel(_ seconds: TimeInterval) -> String {
    let minutes = Int(seconds / 60)
    return minutes < 1 ? "1分未満" : minutes < 60 ? "\(minutes)分" : "\(minutes / 60)時間\(minutes % 60)分"
}

/// An error or a warning shown in a strip above the content.
struct Notice: Identifiable {
    enum Tone { case warning, error }

    let text: String
    let tone: Tone
    var opensSettings = false
    var dismissible = false
    var id: String { text }
}

struct NoticeBanner: View {
    let notice: Notice
    var dismiss: () -> Void = {}

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: notice.tone == .error ? "exclamationmark.triangle.fill" : "info.circle")
                .type(.icon).foregroundStyle(Theme.ink)
                .accessibilityLabel(notice.tone == .error ? "エラー" : "お知らせ")
            Text(notice.text).type(.body).foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.s)
            if notice.opensSettings {
                SettingsLink { Text("設定を開く") }.buttonStyle(SurfaceButtonStyle(kind: .outline))
            }
            if notice.dismissible {
                Button(action: dismiss) { Image(systemName: "xmark").type(.icon) }
                    .buttonStyle(SurfaceButtonStyle(kind: .plain)).help("閉じる").accessibilityLabel("閉じる")
            }
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.control)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
        .onAppear { AccessibilityNotification.Announcement(notice.text).post() }
    }
}

struct Placeholder: View {
    let text: String

    var body: some View {
        Text(text).type(.body).foregroundStyle(Theme.faintInk).multilineTextAlignment(.center)
            .padding(Space.xxl).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One option of several; the chosen one has a check mark as well as a fill.
struct ChoiceLabel: View {
    let text: String
    let isChosen: Bool

    var body: some View {
        HStack(spacing: Space.s) {
            if isChosen { Image(systemName: "checkmark").type(.icon, strong: true).accessibilityHidden(true) }
            Text(text)
        }
        .frame(maxWidth: .infinity)
    }
}

struct SettingsView: View {
    @State private var key = ""
    @State private var hasKey: Bool
    @State private var saveFailed = false
    @AppStorage(TextSize.key) private var textSize = TextSize.medium
    @AppStorage(TranscriptionSettings.engineKey) private var engine = TranscriptionEngine.groq
    @AppStorage(TranscriptionSettings.modelKey) private var model = TranscriptionSettings.models[0]
    @AppStorage(SpeakerNameSettings.namesKey) private var speakerNames = true
    @AppStorage(SpeakerNameSettings.screenReadingKey) private var screenReading = true
    @State private var canReadMeet: Bool
    @State private var canCapture: Bool
    @State private var contentHeight: CGFloat = 700

    private let installer: HaasModelInstaller
    @ObservedObject private var updates: Updates
    private let edition: AppEdition

    @MainActor init(updates: Updates, edition: AppEdition = .current, hasKey: Bool = APIKeyStore.exists, installer: HaasModelInstaller? = nil, canReadMeet: Bool = AXIsProcessTrusted(),
         canCapture: Bool = CGPreflightScreenCaptureAccess()) {
        self.updates = updates
        self.edition = edition
        self.installer = installer ?? .shared
        _hasKey = State(initialValue: hasKey)
        _canReadMeet = State(initialValue: canReadMeet)
        _canCapture = State(initialValue: canCapture)
    }

    var body: some View {
        // As tall as the sections, or as the screen allows; large text needs more than some screens have.
        ScrollView {
            sections.background(GeometryReader { geometry in
                Color.clear.onChange(of: geometry.size.height, initial: true) { _, height in contentHeight = height }
            })
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 420, height: min(contentHeight, (NSScreen.main?.visibleFrame.height ?? 800) - 60))
        .background(Theme.canvas)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            canReadMeet = AXIsProcessTrusted()
            canCapture = CGPreflightScreenCaptureAccess()
        }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            if TranscriptionEngine.choices.count > 1 || engine != .groq {
                section("文字起こし") {
                    EngineChoice(engine: $engine)
                    if engine == .haas { HaasModelPanel(installer: installer) }
                }
            }
            if engine == .groq { groqSections }
            section("話している人の名前") {
                choice("Google Meet の画面から名前を付ける", isOn: $speakerNames)
                if speakerNames, !canReadMeet { permission(.speakerNames) }
                Rectangle().fill(Theme.hairline).frame(height: 1)
                choice("カメラがオンの人は、画面を読み取って見分ける", isOn: $screenReading)
                    .disabled(!speakerNames)
                if speakerNames, screenReading, !canCapture { permission(.screenReading) }
                Text("録音中、カメラがオンの人が話せる間だけ、Meet のウィンドウを見てマイクの印を読みます。顔は見分けません。画像は保存も送信もしません。")
                    .type(.caption).foregroundStyle(Theme.faintInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            section("文字の大きさ") {
                HStack(spacing: Space.s) {
                    ForEach(TextSize.allCases) { size in
                        Button { textSize = size } label: {
                            ChoiceLabel(text: size.name, isChosen: textSize == size)
                        }
                        .buttonStyle(SurfaceButtonStyle(kind: textSize == size ? .strong : .outline, scale: .bar))
                        .accessibilityLabel("文字の大きさ、\(size.name)")
                        .accessibilityAddTraits(textSize == size ? .isSelected : [])
                    }
                }
            }
            if edition.updatesItself { updateSection } else {
                section("開発版") {
                    Text("バージョン \(updates.version)").type(.caption).foregroundStyle(Theme.secondaryInk)
                    Text("会議と設定は、本番の kikitori と別です。自動では更新しません。")
                        .type(.caption).foregroundStyle(Theme.faintInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(Space.xl)
        .frame(width: 420, alignment: .topLeading)
    }

    private var updateSection: some View {
        section("更新") {
            choice("自動で更新を確かめる", isOn: $updates.checksAutomatically)
            HStack(spacing: Space.s) {
                Button("今すぐ確かめる", action: updates.check)
                    .buttonStyle(SurfaceButtonStyle(kind: .outline, scale: .bar))
                    .disabled(!updates.canCheck)
                Spacer()
                Text("バージョン \(updates.version)").type(.caption).foregroundStyle(Theme.secondaryInk)
            }
            Text(updates.isBusy
                ? "録音と清書が終わってから確かめます。"
                : "起動したときと1日1回、新しい版があるかを確かめます。録音中と清書中は更新を入れません。")
                .type(.caption).foregroundStyle(Theme.faintInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var groqSections: some View {
        section("Groq API キー") {
            APIKeyField(key: $key, submit: saveKey)
            HStack(spacing: Space.s) {
                Button("保存", action: saveKey)
                .buttonStyle(SurfaceButtonStyle(kind: .strong))
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("削除") { APIKeyStore.delete(); hasKey = false }
                    .buttonStyle(SurfaceButtonStyle(kind: .outline))
                    .disabled(!hasKey)
                Spacer()
                Label(saveFailed ? "保存できませんでした" : hasKey ? "キーチェーンに保存済み" : "未設定",
                      systemImage: saveFailed ? "exclamationmark.triangle.fill" : hasKey ? "checkmark.circle.fill" : "circle")
                    .type(.caption)
                    .foregroundStyle(Theme.secondaryInk)
            }
            Text("録った音声は、文字起こしのためだけに Groq に送ります。")
                .type(.caption).foregroundStyle(Theme.faintInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        section("Groq のモデル") {
            VStack(spacing: Space.s) {
                ForEach(TranscriptionSettings.models, id: \.self) { name in
                    Button { model = name } label: { ChoiceLabel(text: name, isChosen: model == name) }
                        .buttonStyle(SurfaceButtonStyle(kind: model == name ? .strong : .outline, scale: .bar))
                        .accessibilityAddTraits(model == name ? .isSelected : [])
                }
            }
        }
    }

    private func choice(_ title: String, isOn: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(title).type(.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s) {
                ForEach([true, false], id: \.self) { value in
                    Button { isOn.wrappedValue = value } label: {
                        ChoiceLabel(text: value ? "オン" : "オフ", isChosen: isOn.wrappedValue == value)
                    }
                    .buttonStyle(SurfaceButtonStyle(kind: isOn.wrappedValue == value ? .strong : .outline, scale: .bar))
                    .accessibilityLabel("\(title)、\(value ? "オン" : "オフ")")
                    .accessibilityAddTraits(isOn.wrappedValue == value ? .isSelected : [])
                }
            }
        }
    }

    /// Says that a permission is missing, and leads to it.
    @ViewBuilder private func permission(_ step: SetupStep) -> some View {
        Text("まだ許可がありません。\(step.settingsPath)")
            .type(.caption).foregroundStyle(Theme.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
        Button("システム設定を開く") {
            let access = SystemSetupAccess()
            // Puts kikitori on the list there.
            if access.state(of: step) == .needed { Task { await access.request(step) } }
            access.openSettings(for: step)
        }
        .buttonStyle(SurfaceButtonStyle(kind: .outline, scale: .bar))
    }

    private func saveKey() {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        saveFailed = !APIKeyStore.save(trimmed)
        hasKey = APIKeyStore.exists
        if !saveFailed { key = "" }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Eyebrow(text: title)
            VStack(alignment: .leading, spacing: Space.m) { content() }
                .padding(Space.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Theme.hairline))
        }
    }
}
