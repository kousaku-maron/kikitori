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
        case (.meetPage, _), (_, .denied), (_, .unknown): access.openSettings(for: step)
        case (_, .needed):
            guard asking == nil else { return }
            asking = step
            await access.request(step)
            asking = nil
            refresh()
        }
    }

    /// Goes to a step out of order.
    func choose(_ step: SetupStep) { chosen = step }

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
        case .meetPage: "Google Meet の読み取り"
        case .screenReading: "カメラがオンの人の名前"
        }
    }

    var reason: String {
        switch self {
        case .microphone: "あなたの声を「自分」として録ります。"
        case .systemAudio: "相手の声を録ります。画面は録りません。"
        case .transcription:
            TranscriptionModel.haas.runsHere
                ? "モデルを選びます。Groq に音声を送るか、この Mac の中だけで文字にします。なくても録れます。"
                : "音声を Groq に送り、文字にします。なくても録れます。"
        case .meetPage: "ミュートと、話している人の名前を読みます。Meet でミュートしている間のあなたの声は、文字にしません。なくても録れます。"
        case .screenReading: "Meet のウィンドウだけを見て、マイクの印を読みます。画像は保存も送信もしません。なくても録れます。"
        }
    }

    /// Where to turn a denied permission back on.
    var settingsPath: String {
        switch self {
        case .microphone: "「マイク」で \(AppEdition.current.name) をオンにしてください。"
        case .systemAudio: "「画面収録とシステムオーディオ録音」で \(AppEdition.current.name) をオンにしてください。"
        case .screenReading: "「画面収録とシステムオーディオ録音」で \(AppEdition.current.name) をオンにして、\(AppEdition.current.name) を開き直してください。"
        case .meetPage:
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
        case .meetPage: "person.wave.2"
        case .screenReading: "video"
        }
    }
}

struct SetupGuideView: View {
    @ObservedObject var guide: SetupGuide
    var installer = HaasModelInstaller.shared
    let record: () -> Void
    @AppStorage(TranscriptionSettings.modelKey) private var model = TranscriptionSettings.defaultModel
    @FocusState private var focused: SetupStep?

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text(guide.isComplete ? "準備ができました" : "録音の準備")
                            .type(.title).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                        Text(guide.isComplete
                            ? "会議が始まったら「録音開始」を押してください。音声はこの Mac に保存します。"
                            : "会議にボットを入れず、この Mac の中で静かに聞き取ります。")
                            .type(.body).foregroundStyle(Theme.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(spacing: 2) { ForEach(guide.steps) { row($0) } }
                        // The marks, not the fill, line up with the title.
                        .padding(.horizontal, -Space.l)
                    Button(guide.isComplete ? "会議の一覧を見る" : "あとで設定する", action: guide.close)
                        .buttonStyle(SurfaceButtonStyle(kind: .plain))
                }
                .padding(.top, Space.l).padding(.bottom, guide.isComplete ? Space.dock : Space.xxl)
                .column(520)
                .frame(minHeight: geometry.size.height)
            }
        }
        .overlay(alignment: .bottom) {
            if guide.isComplete { RecordButton(action: record).padding(.bottom, Space.xl) }
        }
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

    /// The step to do now is open, with its reason and its button. The others are one line each,
    /// and a click opens one that is still to do.
    @ViewBuilder
    private func row(_ step: SetupStep) -> some View {
        let state = guide.state(of: step)
        let isCurrent = guide.current == step
        let line = HStack(spacing: Space.m) {
            Image(systemName: state == .done ? "checkmark" : step.icon).type(.icon, strong: state == .done)
                .foregroundStyle(isCurrent || state == .done ? Theme.ink : Theme.faintInk).frame(width: 22)
                .accessibilityHidden(true)
            Text(step.title).type(.reading, strong: isCurrent).foregroundStyle(isCurrent ? Theme.ink : Theme.secondaryInk)
            Spacer(minLength: Space.m)
            Text(stateWord(state)).type(.caption).foregroundStyle(Theme.faintInk)
        }
        .frame(minHeight: 24)
        if isCurrent {
            VStack(alignment: .leading, spacing: Space.m) {
                line.accessibilityElement(children: .combine)
                VStack(alignment: .leading, spacing: Space.m) {
                    Text(state == .denied ? "\(step.reason)\n\(step.settingsPath)" : step.reason)
                        .type(.body).foregroundStyle(Theme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    if step == .transcription {
                        transcription
                    } else {
                        HStack(spacing: Space.l) {
                            Button { Task { await guide.act(on: step) } } label: {
                                HStack(spacing: Space.s) {
                                    Text(actionLabel(step, state))
                                    KeyHint(key: "return", color: Theme.onAccent.opacity(0.7))
                                }
                            }
                            .buttonStyle(SurfaceButtonStyle(kind: .strong))
                            .disabled(guide.asking != nil)
                            .focused($focused, equals: step)
                            .keyboardShortcut(.defaultAction)
                            .accessibilityLabel("\(step.title)、\(actionLabel(step, state))")
                            if step.isOptional {
                                Button("使わない") { guide.decline(step) }
                                    .buttonStyle(SurfaceButtonStyle(kind: .plain))
                                    .accessibilityLabel("\(step.title)を使わない")
                            }
                            if guide.asking == step {
                                Text("macOS の画面で答えてください").type(.caption).foregroundStyle(Theme.faintInk)
                            }
                        }
                    }
                }
                .padding(.leading, step == .transcription ? 0 : 22 + Space.m)
            }
            .padding(Space.l)
            .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Theme.fill))
        } else if state == .done {
            line.padding(.horizontal, Space.l).padding(.vertical, Space.s).accessibilityElement(children: .combine)
        } else {
            Button {
                if state.isPending { guide.choose(step) } else { Task { await guide.act(on: step) } }
            } label: { line }
                .buttonStyle(StepStyle())
                .accessibilityLabel("\(step.title)、\(stateWord(state))")
        }
    }

    private var transcription: some View {
        ModelPicker(model: $model, installer: installer, hasKey: false, saveKey: guide.saveKey, focusesKey: true)
            .onChange(of: model) { guide.refresh() }
            .padding(.horizontal, -Space.m)
    }

    private func stateWord(_ state: SetupState) -> String {
        switch state {
        case .done: "済み"
        case .needed: "まだ"
        case .denied: "オフ"
        case .declined: "使わない"
        case .unknown: "確認できません"
        }
    }

    private func actionLabel(_ step: SetupStep, _ state: SetupState) -> String {
        state == .needed && step != .meetPage ? "許可する" : "システム設定を開く"
    }
}

/// A step that a click opens.
private struct StepStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        KeyboardButton(configuration: configuration, face: Face(), radius: Radius.row)
    }

    private struct Face: ButtonStyle {
        @State private var hovering = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(.horizontal, Space.l).padding(.vertical, Space.s)
                .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// The API key on the page's own surface, set into the fill around it.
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
            .frame(minHeight: Size.control)
            .background(alignment: .leading) {
                // The system draws its own placeholder too faint to read.
                if key.isEmpty {
                    Text("gsk_… を貼り付け").type(.body).foregroundStyle(Theme.faintInk).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Space.m)
            .background(RoundedRectangle(cornerRadius: Radius.field, style: .continuous).fill(Theme.page))
            .overlay(RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                .strokeBorder(focused ? Theme.accent : Theme.faintInk, lineWidth: focused ? 1.5 : 1))
            .accessibilityLabel("Groq の API キー")
    }
}
