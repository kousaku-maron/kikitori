import AppKit
import Combine
import MeetingCore

/// The search over all meetings: what is typed, what it finds, and the row that the arrow keys are on.
/// It outlives the list, so going back from a meeting finds the results as they were. What the meetings
/// say is read when the search is opened for the first time, and from then on after every change.
@MainActor
final class MeetingSearch: ObservableObject {
    enum Row: Hashable {
        case meeting(String)
        /// A place in the lines of a meeting.
        case line(String, Int)
        /// The lines of a meeting that are not shown yet.
        case more(String)
    }

    struct Found {
        let query: SearchQuery
        let results: [SearchResult]
        fileprivate(set) var rows: [Row] = []

        func result(of row: Row) -> SearchResult? {
            let id = switch row { case .meeting(let id), .line(let id, _), .more(let id): id }
            return places[id].map { results[$0] }
        }

        private let places: [String: Int]

        fileprivate init(query: SearchQuery, results: [SearchResult], expanded: Set<String>) {
            (self.query, self.results) = (query, results)
            places = Dictionary(uniqueKeysWithValues: results.enumerated().map { ($1.meeting.id, $0) })
            show(expanded)
        }

        fileprivate mutating func show(_ expanded: Set<String>) {
            rows = results.flatMap { result -> [Row] in
                let id = result.meeting.id
                // One more line takes no more room than saying that there is one.
                let isWhole = expanded.contains(id) || result.hits.count <= MeetingSearch.shownLines + 1
                let lines = isWhole ? result.hits[...] : result.hits.prefix(MeetingSearch.shownLines)
                return [.meeting(id)] + lines.map { .line(id, $0) } + (isWhole ? [] : [.more(id)])
            }
        }
    }

    /// How many lines of a meeting are shown at first.
    nonisolated static let shownLines = 3

    @Published private(set) var isOpen = false
    /// Without a word that is still being converted: the field keeps that to itself.
    @Published var text = "" {
        didSet {
            guard text != oldValue else { return }
            if SearchQuery(text).isEmpty { found = nil }
            look()
        }
    }
    /// nil while nothing is typed, and until the first results are there.
    @Published private(set) var found: Found?
    @Published private(set) var selected: Row?

    private var index: MeetingIndex
    private var isIndexOld = true
    private var isWaiting = false
    private var work: Task<Void, Never>?
    private var expanded: Set<String> = []
    private var changes: AnyCancellable?
    /// The list before the first result was opened.
    private var before: MeetingSelection?
    private var opened: (meeting: String, place: String)?

    init(library: MeetingLibrary) {
        index = MeetingIndex(root: library.root)
        // The library publishes one of these after each change of a file, its own or of another Mac.
        changes = Publishers.Merge3(library.$items.map { _ in }, library.$participants.map { _ in }, library.$revisions.map { _ in })
            .sink { [weak self] in self?.meetingsChanged() }
    }

    var query: SearchQuery { SearchQuery(text) }

    /// The one that the field is in.
    weak var window: NSWindow?

    /// The field lets go of the keyboard, and then `action` puts something else on the screen. On macOS 15
    /// nothing gets the keyboard after a field that goes away with it.
    func leaveField(_ action: @escaping @MainActor () -> Void) {
        window?.makeFirstResponder(nil)
        DispatchQueue.main.async(execute: action)
    }

    func open() {
        isOpen = true
        look()
    }

    /// Returns the list as it was, when a meeting was opened from the results.
    func close() -> MeetingSelection? {
        defer { (before, opened, selected) = (nil, nil, nil) }
        isOpen = false
        text = ""
        return before
    }

    /// The line to show in `meeting`, when it was opened from one.
    func place(in meeting: String) -> String? { isOpen && opened?.meeting == meeting ? opened?.place : nil }

    // MARK: rows

    /// The arrow keys.
    func step(_ offset: Int) {
        guard let rows = found?.rows, !rows.isEmpty else { return }
        let now = selected.flatMap(rows.firstIndex(of:)) ?? (offset > 0 ? -1 : rows.count)
        selected = rows[min(max(now + offset, 0), rows.count - 1)]
    }

    /// What Return chooses: the row of the arrow keys, or else the first line found.
    var chosen: Row? {
        if let selected { return selected }
        return found?.rows.first { if case .line = $0 { true } else { false } } ?? found?.rows.first
    }

    func choose(_ row: Row, in selection: inout MeetingSelection) {
        guard let found, let result = found.result(of: row) else { return }
        let id = result.meeting.id
        switch row {
        case .more:
            expanded.insert(id)
            self.found?.show(expanded)
            selected = .line(id, result.hits[Self.shownLines])
            return
        case .meeting: opened = nil
        case .line(_, let line): opened = (id, result.meeting.lines[line].place)
        }
        selected = row
        before = before ?? selection
        selection.open(id, visible: [id])
    }

    // MARK: looking

    private func meetingsChanged() {
        isIndexOld = true
        // Also while closed, so that nothing of a deleted meeting stays.
        if isOpen || work != nil || !index.isEmpty { look() }
    }

    /// One look at a time. What is typed meanwhile is looked for once, after it.
    private func look() {
        isWaiting = true
        guard work == nil else { return }
        work = Task { [weak self] in
            while let self, isWaiting { await lookOnce() }
            self?.work = nil
        }
    }

    private func lookOnce() async {
        isWaiting = false
        if isIndexOld {
            isIndexOld = false
            index = await index.refreshed()
        }
        let query = query
        let results = await index.results(for: query)
        guard query == self.query else { return }
        if query != found?.query { (expanded, selected) = ([], nil) }
        found = query.isEmpty ? nil : Found(query: query, results: results, expanded: expanded)
        if let row = selected, found?.rows.contains(row) != true { selected = nil }
        if let found, query != announced {
            AccessibilityNotification.Announcement(found.results.isEmpty ? "見つかりません" : "会議 \(found.results.count) 件").post()
        }
        announced = query
    }

    /// What VoiceOver was told the results of.
    private var announced = SearchQuery("")
}
