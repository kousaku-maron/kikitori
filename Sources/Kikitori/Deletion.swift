import Foundation
import MeetingCore
import SwiftUI

/// What the user is about to delete, and the words that ask about it. Nothing brings it back.
struct Deletion {
    enum Part {
        /// The whole meeting folder.
        case meeting
        /// The recorded tracks. The transcript stays.
        case audio
    }

    /// From where a meeting goes.
    enum Reach {
        case here, everywhere
        /// From the other Macs too, but only when the sync is turned on again.
        case everywhereLater
    }

    let part: Part
    let items: [MeetingLibrary.Item]
    /// Meetings whose audio is all there is of them.
    private let untranscribed: Int
    private let size: String
    private let reach: Reach

    init(_ part: Part, of items: [MeetingLibrary.Item], reach: Reach = .here) {
        self.part = part
        self.reach = reach
        self.items = part == .audio ? items.filter { $0.audioSize != nil } : items
        untranscribed = self.items.filter { !MeetingStore.hasTranscript(in: $0.folder) }.count
        let bytes = switch part {
        case .meeting: items.reduce(0) { $0 + MeetingStore.size(of: $1.folder) }
        case .audio: items.reduce(0) { $0 + ($1.audioSize ?? 0) }
        }
        size = sizeLabel(bytes)
    }

    var title: String {
        switch part {
        case .meeting: "\(items.count) 件の会議を削除します"
        case .audio: "\(items.count) 件の会議の音声を削除します"
        }
    }

    var message: String {
        let name = items.count == 1 ? items.first.map { "「\($0.record.displayTitle)」の" } ?? "" : ""
        let what = switch part {
        case .meeting where reach == .everywhere: "\(name)録音と文字起こしを、同期しているすべての Mac から消します。"
        case .meeting where reach == .everywhereLater: "\(name)録音と文字起こしを消します。同期をオンにすると、ほかの Mac からも消えます。"
        case .meeting: "\(name)録音と文字起こしを消します。"
        case .audio where untranscribed == items.count: "\(name)文字起こしはまだないので、会話は何も残りません。"
        case .audio where untranscribed > 0: "文字起こしは残ります。まだない \(untranscribed) 件は、会話が何も残りません。\n\(Self.withoutAudio)"
        case .audio: "\(name)文字起こしは残ります。\n\(Self.withoutAudio)"
        }
        return "\(what)\n元に戻せません。\(size) が空きます。"
    }

    static let withoutAudio = "音声がないと、清書のやり直し、話者の見分けのやり直し、m4a の書き出しはできません。"
}

func sizeLabel(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file)) }

/// 「音声だけを削除…」 and 「会議を削除…」, with the reason under them when they are off. They have
/// no destructive role, which macOS draws in red: red is for recording only.
struct DeleteButtons: View {
    @ObservedObject var library: MeetingLibrary
    let meetings: [String]
    /// The menu bar's item holds the key, for the whole meeting.
    var shortcut: KeyboardShortcut?
    /// Asks before it deletes.
    let ask: (Deletion) -> Void

    var body: some View {
        let items = library.items.filter { meetings.contains($0.id) }
        let block = library.deletionBlock(items)
        let withAudio = items.filter { $0.audioSize != nil }.count
        Button(withAudio > 1 ? "\(withAudio) 件の音声だけを削除…" : "音声だけを削除…") { ask(Deletion(.audio, of: items)) }
            .disabled(withAudio == 0 || block != nil)
        if !items.isEmpty, withAudio == 0, block == nil { Text("音声はもうありません") }
        Button(items.count > 1 ? "\(items.count) 件の会議を削除…" : "会議を削除…") { ask(Deletion(.meeting, of: items, reach: library.deletionReach(items))) }
            .keyboardShortcut(shortcut)
            .disabled(items.isEmpty || block != nil)
        if let block { Text(block) }
    }
}

extension View {
    /// The macOS confirmation for a deletion. The button has no destructive role, which macOS draws
    /// in red. Its own key, ⌘D, keeps it from being the default button: Return must not delete.
    func confirmsDeletion(_ asked: Binding<Deletion?>, delete: @escaping (Deletion) -> Void) -> some View {
        confirmationDialog(asked.wrappedValue?.title ?? "",
                           isPresented: Binding(get: { asked.wrappedValue != nil }, set: { if !$0 { asked.wrappedValue = nil } }),
                           presenting: asked.wrappedValue) { deletion in
            Button("削除") { delete(deletion) }.keyboardShortcut("d", modifiers: .command)
            Button("キャンセル", role: .cancel) {}
        } message: { deletion in
            Text(deletion.message)
        }
    }
}
