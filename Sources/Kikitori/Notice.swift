import AppKit
import SwiftUI

/// Something to tell the user on the page: what it means for the meeting first, then the reason,
/// then the one thing to do about it.
struct Notice: Identifiable, Equatable {
    enum Tone { case info, error }

    enum Action: Equatable {
        case openSettings
        /// Opens 録音の準備, where permissions are.
        case openSetup
        /// Asks for the first final pass, or for another one.
        case transcribe, retranscribe
        case reveal(URL)

        var label: String {
            switch self {
            case .openSettings: "設定を開く"
            case .openSetup: "録音の準備を開く"
            case .transcribe: "清書する"
            case .retranscribe: "清書し直す"
            case .reveal: "Finder で表示"
            }
        }
    }

    var tone = Tone.info
    let title: String
    var text = ""
    var action: Action?

    var id: String { title + text }
    /// On one line, for VoiceOver and the log.
    var spoken: String { text.isEmpty ? title : "\(title)。\(text)" }

    /// While recording without the permission to read Google Meet.
    static let cannotReadMute = Notice(title: "Google Meet でミュートしても、あなたの声は文字になります",
                                       text: "ミュートを読む許可がまだありません。設定の「Google Meet」から許可できます。", action: .openSettings)

    /// An error in the live transcription never stops the recording, so that comes first.
    static func whileRecording(_ error: Error) -> Notice {
        Notice(title: "録音は続いています", text: "\(reason(error))停止したあとの清書で、はじめから文字にします。", action: settingsHelp(error))
    }

    static func failed(_ title: String, _ error: Error, action: Action? = nil) -> Notice {
        Notice(tone: .error, title: title, text: reason(error), action: settingsHelp(error) ?? action)
    }

    /// Why, in words for someone who does not read HTTP. The log has the details.
    static func reason(_ error: Error) -> String {
        switch error {
        case let error as TranscriptionError: return error.reason
        case let error as URLError:
            return switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: "インターネットにつながっていません。"
            case .timedOut: "返事がなく、時間切れになりました。"
            default: "インターネットで通信できませんでした。"
            }
        case let error as LocalizedError where error.errorDescription != nil: return error.errorDescription!
        default:
            // A Swift error describes itself in the app's own words; an NSError does in the system's.
            return type(of: error) is NSError.Type ? error.localizedDescription : "\(error)"
        }
    }

    private static func settingsHelp(_ error: Error) -> Action? {
        switch error as? TranscriptionError {
        case .missingAPIKey, .missingLocalModel, .http(status: 401, _), .http(status: 403, _): .openSettings
        default: nil
        }
    }
}

extension TranscriptionError {
    fileprivate var reason: String {
        switch self {
        case .missingAPIKey: "Groq の API キーがありません。"
        case .missingLocalModel: "選んだモデルが、まだこの Mac にありません。Groq には送っていません。"
        case .http(status: 401, _), .http(status: 403, _): "Groq が API キーを受け付けませんでした。"
        case .http(let status, _): "Groq でエラーが起きました（番号 \(status)）。"
        case .rateLimited: "Groq の利用上限に達しました。"
        case .oldEngineArgument, .localModelUnsupported, .localModelFailed: description
        }
    }
}

struct NoticeBanner: View {
    let notice: Notice
    /// Does what the banner cannot do by itself.
    var act: (Notice.Action) -> Void = { _ in }
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Image(systemName: notice.tone == .error ? "exclamationmark.triangle" : "info.circle")
                .type(.icon).foregroundStyle(Theme.ink).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title).type(.body, strong: true).foregroundStyle(Theme.ink)
                if !notice.text.isEmpty { Text(notice.text).type(.body).foregroundStyle(Theme.secondaryInk) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(notice.tone == .error ? "エラー" : "お知らせ")、\(notice.spoken)")
            Spacer(minLength: Space.s)
            HStack(spacing: Space.l) {
                switch notice.action {
                case nil: EmptyView()
                case .openSettings: SettingsLink { Text(Notice.Action.openSettings.label).underline() }
                case .reveal(let file):
                    Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: { Text(Notice.Action.reveal(file).label).underline() }
                case .openSetup, .transcribe, .retranscribe:
                    Button { act(notice.action!) } label: { Text(notice.action!.label).underline() }
                }
                if let dismiss {
                    Button(action: dismiss) { Image(systemName: "xmark").type(.icon) }.help("閉じる").accessibilityLabel("閉じる")
                }
            }
            .buttonStyle(SurfaceButtonStyle(kind: .plain))
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.s)
        .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Theme.fill))
        .onAppear { AccessibilityNotification.Announcement(notice.spoken).post() }
    }
}

/// What a page says when it has nothing to show yet, under an outline of the conversation to come.
struct EmptyPage<Action: View>: View {
    let title: String
    let text: String
    @ViewBuilder var action: Action

    var body: some View {
        VStack(spacing: Space.xl) {
            VStack(spacing: Space.s) {
                ForEach([(132.0, false), (96, true), (156, false)], id: \.0) { width, mine in
                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(Theme.fill)
                        .frame(width: width, height: 28)
                        .frame(width: 216, alignment: mine ? .trailing : .leading)
                }
            }
            .accessibilityHidden(true)
            VStack(spacing: Space.xs) {
                Text(title).type(.reading, strong: true).foregroundStyle(Theme.ink)
                Text(text).type(.body).foregroundStyle(Theme.secondaryInk)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            action
        }
        .padding(Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyPage where Action == EmptyView {
    init(title: String, text: String) { self.init(title: title, text: text) { EmptyView() } }
}
