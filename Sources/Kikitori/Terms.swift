import Foundation
import HaasCoreML
import MeetingCore

/// The terms as the settings show them. A transcriber takes the ones on disk when it is made, so a
/// change counts from the next recording or final pass.
@MainActor
final class TermBook: ObservableObject {
    @Published private(set) var list: TermList
    @Published private(set) var error: Notice?
    private let store: TermStore

    init(store: TermStore = TermStore()) {
        self.store = store
        list = store.load()
    }

    func update(_ change: (inout TermList) -> Void) {
        change(&list)
        do {
            try store.save(list)
            error = nil
        } catch {
            self.error = .failed("用語を保存できませんでした", error)
        }
    }
}

extension Vocabulary {
    /// nil without terms, which leaves the model as it is.
    init?(_ terms: [Term]) {
        guard !terms.isEmpty, let vocabulary = try? Vocabulary(terms.map { ($0.written, $0.readings.map(Self.asHeard)) }) else { return nil }
        self = vocabulary
    }

    /// A reading in hiragana goes to the model in katakana. In hiragana it would also be found inside
    /// everyday words, 「ただ」 in 「ただし」 for one (experiments/terms/README.md).
    private static func asHeard(_ reading: String) -> String {
        let isKana = reading.unicodeScalars.allSatisfy { (0x3040...0x30FF).contains($0.value) }
        return isKana ? reading.inKatakana : reading
    }
}
