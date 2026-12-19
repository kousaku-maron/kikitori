import AppKit
import SwiftUI

/// Walks through what is still missing, one step at a time. A step that gets done hands over
/// to the next one by itself.
@MainActor
final class SetupGuide: ObservableObject {
    let steps = SetupStep.allCases
    @Published private(set) var states: [SetupStep: SetupState] = [:]
    @Published private(set) var isOpen: Bool
    /// The step whose macOS dialog is up.
    @Published private(set) var asking: SetupStep?
    @Published private(set) var keyError: String?
    /// A step the user picked out of order.
    @Published private var chosen: SetupStep?

    private let access: SetupAccess

    /// Opens by itself when something is missing.
    init(access: SetupAccess) {
        self.access = access
        let states = Self.read(steps, from: access)
        self.states = states
        isOpen = states.values.contains(where: \.isPending)
    }

    func state(of step: SetupStep) -> SetupState { states[step] ?? .unknown }

    var isComplete: Bool { !steps.contains { state(of: $0).isPending } }

    /// The step to do now: the picked one until it is done, then the first one missing.
    var current: SetupStep? {
        if let chosen, state(of: chosen).isPending { return chosen }
        return steps.first { state(of: $0).isPending }
    }

    /// Reads every state again, since System Settings can change them at any time.
    func refresh() {
        let latest = Self.read(steps, from: access)
        if latest != states { states = latest }
    }

    /// The button of a step: ask, or open System Settings when macOS no longer lets the app ask.
    func act(on step: SetupStep) async {
        chosen = step
        switch (step, state(of: step)) {
        case (.transcription, _), (_, .done): break
        case (_, .declined):
            access.use(step, true)
            refresh()
        case (.speakerNames, _), (_, .denied), (_, .unknown): access.openSettings(for: step)
        case (_, .needed):
            guard asking == nil else { return }
            asking = step
            await access.request(step)
            asking = nil
            refresh()
        }
    }

    /// Does without an optional step, so the guide stops asking. The settings can turn it back on.
    func decline(_ step: SetupStep) {
        access.use(step, false)
        chosen = nil
        refresh()
    }

    /// Returns whether the key was saved.
    func saveKey(_ key: String) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return false }
        let saved = access.saveKey(key)
        keyError = saved ? nil : "キーチェーンに保存できませんでした。もう一度お試しください。"
        refresh()
        return saved
    }

    func open() {
        chosen = nil
        refresh()
        isOpen = true
    }

    func close() { isOpen = false }

    private static func read(_ steps: [SetupStep], from access: SetupAccess) -> [SetupStep: SetupState] {
        Dictionary(uniqueKeysWithValues: steps.map { ($0, access.state(of: $0)) })
    }
}

extension SetupStep {
    var title: String {
        switch self {
        case .microphone: "マイク"
        case .systemAudio: "システム音声"
        case .transcription: "文字起こし"
        case .speakerNames: "話している人の名前"
        case .screenReading: "カメラがオンの人の名前"
        }
    }

    var reason: String {
        switch self {
        case .microphone: "あなたの声を「自分」として録ります。"
        case .systemAudio: "相手の声を録ります。画面は録りません。"
        case .transcription:
            TranscriptionEngine.canRunHere
                ? "Groq に音声を送るか、この Mac の中だけで、文字にします。なくても録れます。"
                : "音声を Groq に送り、文字にします。なくても録れます。"
        case .speakerNames: "Google Meet の画面から、話している人の名前を読みます。なくても録れます。"
        case .screenReading: "Meet のウィンドウだけを見て、マイクの印を読みます。画像は保存も送信もしません。なくても録れます。"
        }
    }

    /// Where to turn a denied permission back on.
    var settingsPath: String {
        switch self {
        case .microphone: "「マイク」で \(AppEdition.current.name) をオンにしてください。"
        case .systemAudio: "「画面収録とシステムオーディオ録音」で \(AppEdition.current.name) をオンにしてください。"
        case .screenReading: "「画面収録とシステムオーディオ録音」で \(AppEdition.current.name) をオンにして、\(AppEdition.current.name) を開き直してください。"
        case .speakerNames:
            // macOS 27 renamed the pane and asks which apps may be read.
            if #available(macOS 27, *) {
                "「システムとアプリの保護の上書き」で \(AppEdition.current.name) を足し、会議に使うブラウザを選んでください。"
            } else {
                "「アクセシビリティ」で \(AppEdition.current.name) をオンにしてください。"
            }
        case .transcription: ""
        }
    }

    var icon: String {
        switch self {
        case .microphone: "mic"
        case .systemAudio: "speaker.wave.2"
        case .transcription: "text.bubble"
        case .speakerNames: "person.wave.2"
        case .screenReading: "video"
        }
    }
}

struct SetupGuideView: View {
    @ObservedObject var guide: SetupGuide
    var installer = HaasModelInstaller.shared
    let record: () -> Void
    @AppStorage(TranscriptionSettings.engineKey) private var engine = TranscriptionEngine.groq
    @State private var key = ""
    @FocusState private var focused: SetupStep?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text(guide.isComplete ? "準備ができました" : "録音の準備")
                        .type(.title, strong: true).foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(guide.isComplete
                        ? "会議が始まったら「録音開始」を押してください。音声はこの Mac に保存します。"
                        : "会議にボットを入れず、この Mac の中で静かに聞き取ります。\n必要なものは \(guide.steps.count) つです。")
                        .type(.body).foregroundStyle(Theme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 0) {
                    ForEach(guide.steps) { step in
                        if step != guide.steps.first {
                            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.horizontal, Space.l)
                        }
                        row(step)
                    }
                }
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Theme.control))
                HStack(spacing: Space.l) {
                    if guide.isComplete {
                        RecordButton(action: record).frame(width: 232)
                        Button("会議の一覧を見る", action: guide.close).buttonStyle(SurfaceButtonStyle(kind: .plain))
                    } else {
                        Spacer()
                        Button("あとで設定する", action: guide.close).buttonStyle(SurfaceButtonStyle(kind: .plain))
                    }
                }
            }
            .frame(maxWidth: 560)
            .padding(Space.xxl)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
        .card()
        .onAppear { focused = guide.current }
        .onChange(of: guide.current) { _, step in focused = step }
        .onChange(of: guide.states) { old, new in
            for step in guide.steps where new[step] == .done && old[step] != .done {
                AccessibilityNotification.Announcement("\(step.title)、済み").post()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in guide.refresh() }
        .task {
            // System Settings can sit next to this window, so the app may never become active again.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guide.refresh()
            }
        }
    }

    private func row(_ step: SetupStep) -> some View {
        let state = guide.state(of: step)
        let isCurrent = guide.current == step
        return HStack(alignment: .top, spacing: Space.m) {
            Image(systemName: step.icon).type(.reading).foregroundStyle(Theme.ink).frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.s) {
                    Text(step.title).type(.reading, strong: true).foregroundStyle(Theme.ink)
                    stateLabel(state)
                }
                .accessibilityElement(children: .combine)
                Text(step.reason).type(.body).foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                if state == .denied {
                    Text(step.settingsPath).type(.body).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if step == .transcription, isCurrent { transcription }
            }
            Spacer(minLength: Space.m)
            if step.isOptional, state.isPending {
                Button("使わない") { guide.decline(step) }
                    .buttonStyle(SurfaceButtonStyle(kind: .plain))
                    .frame(minHeight: Size.barButton)
                    .accessibilityLabel("\(step.title)を使わない")
            }
            if state != .done, !(step == .transcription && isCurrent) {
                Button(actionLabel(step, state)) { Task { await guide.act(on: step) } }
                    .buttonStyle(SurfaceButtonStyle(kind: isCurrent ? .strong : .outline, scale: .bar))
                    .disabled(guide.asking != nil)
                    .focused($focused, equals: step)
                    .keyboardShortcut(isCurrent ? .defaultAction : nil)
                    .accessibilityLabel("\(step.title)、\(actionLabel(step, state))")
            }
        }
        .padding(Space.l)
    }

    private var transcription: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if TranscriptionEngine.choices.count > 1 || engine != .groq { EngineChoice(engine: $engine, explains: false) }
            switch engine {
            case .groq: keyEntry
            case .haas: HaasModelPanel(installer: installer)
            }
        }
        .padding(.top, Space.s)
    }

    private var keyEntry: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.m) {
                APIKeyField(key: $key, focusesOnAppear: true, submit: saveKey)
                Button("保存", action: saveKey)
                    .buttonStyle(SurfaceButtonStyle(kind: .strong, scale: .bar))
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let error = guide.keyError { Text(error).type(.body).foregroundStyle(Theme.ink) }
            HStack(spacing: Space.l) {
                Link("Groq でキーを作る", destination: URL(string: "https://console.groq.com/keys")!)
                    .buttonStyle(SurfaceButtonStyle(kind: .plain))
                Text("キーは Mac のキーチェーンに保存します。").type(.caption).foregroundStyle(Theme.faintInk)
            }
        }
    }

    private func saveKey() {
        if guide.saveKey(key) { key = "" }
    }

    /// A symbol and a word, so the state never depends on color.
    private func stateLabel(_ state: SetupState) -> some View {
        let (icon, text) = switch state {
        case .done: ("checkmark.circle.fill", "済み")
        case .needed: ("circle", "まだ")
        case .denied: ("minus.circle", "オフ")
        case .declined: ("minus.circle", "使わない")
        case .unknown: ("questionmark.circle", "確認できません")
        }
        return HStack(spacing: Space.xs) {
            Image(systemName: icon).type(.caption).accessibilityHidden(true)
            Text(text).type(.caption, strong: true)
        }
        .foregroundStyle(state == .done ? Theme.ink : Theme.secondaryInk)
    }

    private func actionLabel(_ step: SetupStep, _ state: SetupState) -> String {
        if step == .transcription { return "用意する" }
        if state == .declined { return "使う" }
        return state == .needed && step != .speakerNames ? "許可する" : "システム設定を開く"
    }
}

/// The API key as plain text on a line, not a box. The line darkens while typing.
struct APIKeyField: View {
    @Binding var key: String
    var focusesOnAppear = false
    let submit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        SecureField("Groq の API キー", text: $key, prompt: Text(""))
            .textFieldStyle(.plain).type(.body).foregroundStyle(Theme.ink)
            .focused($focused)
            .onAppear {
                // Later, because the button that had focus is leaving the screen right now.
                if focusesOnAppear { DispatchQueue.main.async { focused = true } }
            }
            .onSubmit(submit)
            .claimsSpaceKey(focused)
            .frame(minHeight: Size.barButton)
            .background(alignment: .leading) {
                // The system draws its own placeholder too faint to read.
                if key.isEmpty {
                    Text("gsk_… を貼り付け").type(.body).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(focused ? Theme.accent : Theme.faintInk).frame(height: focused ? 2 : 1)
            }
            .accessibilityLabel("Groq の API キー")
    }
}
