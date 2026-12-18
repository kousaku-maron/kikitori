import Foundation

/// What the sidebar has selected: one scope row (すべての会議, 未分類, or a folder), or one or
/// more meetings in that scope's list. The scope stays chosen while meetings are selected.
struct SidebarSelection: Equatable {
    /// How a click on a meeting changes the selection.
    enum Click {
        /// A plain click: select only this meeting.
        case replace
        /// ⌘-click: add or remove this meeting.
        case toggle
        /// ⇧-click: select the run from the last plainly clicked meeting to this one.
        case extend
    }

    private(set) var scope: MeetingScope
    /// Empty when the scope row itself is selected.
    private(set) var meetings: Set<String> = []
    /// Where a ⇧-click range starts.
    private(set) var anchor: String?
    /// The meeting last reached; the arrow keys go on from here.
    private(set) var lead: String?

    init(scope: MeetingScope = .all, meetings: Set<String> = []) {
        self.scope = scope
        self.meetings = meetings
        anchor = meetings.count == 1 ? meetings.first : nil
        lead = meetings.min()
    }

    /// The meeting to show in the detail pane, when exactly one is selected.
    var openMeeting: String? { meetings.count == 1 ? meetings.first : nil }

    var isScopeSelected: Bool { meetings.isEmpty }

    mutating func choose(_ scope: MeetingScope) {
        self.scope = scope
        meetings = []
        anchor = nil
        lead = nil
    }

    /// Moves the scope one row up or down in `order`, stopping at the ends.
    mutating func stepScope(_ offset: Int, order: [MeetingScope]) {
        guard !order.isEmpty else { return }
        let next = order.firstIndex(of: scope).map { min(max($0 + offset, 0), order.count - 1) } ?? 0
        choose(order[next])
    }

    /// Opens one meeting, switching to すべての会議 if `visible` (the scope's meetings) lacks it.
    mutating func open(_ id: String, visible: [String]) {
        if !visible.contains(id) { scope = .all }
        meetings = [id]
        anchor = id
        lead = id
    }

    /// `order` is the list as shown, top to bottom.
    mutating func click(_ id: String, _ click: Click, order: [String]) {
        switch click {
        case .replace:
            meetings = [id]
            anchor = id
        case .toggle:
            if meetings.contains(id) { meetings.remove(id) } else { meetings.insert(id) }
            anchor = id
        case .extend:
            guard let anchor, let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: id) else {
                self.click(id, .replace, order: order)
                return
            }
            meetings = Set(order[min(from, to)...max(from, to)])
        }
        lead = id
    }

    /// Moves one row up or down (by `offset`), staying in `order`. `extending` (⇧ with an
    /// arrow) grows or shrinks the run from the anchor instead of moving the selection.
    mutating func step(_ offset: Int, order: [String], extending: Bool = false) {
        guard !order.isEmpty else { return }
        let current = lead.flatMap(order.firstIndex(of:))
        let next = current.map { min(max($0 + offset, 0), order.count - 1) } ?? (offset > 0 ? 0 : order.count - 1)
        click(order[next], extending ? .extend : .replace, order: order)
    }

    /// The meetings an action on `id` applies to: the whole selection if `id` is in it,
    /// otherwise just `id`.
    func targets(for id: String) -> [String] {
        meetings.contains(id) ? meetings.sorted() : [id]
    }
}

/// Meetings dragged between sidebar rows travel as one string: their ids, one per line.
enum MeetingDrag {
    static func payload(_ ids: [String]) -> String { ids.joined(separator: "\n") }

    /// The meeting ids in dropped strings, keeping only ids in `known`.
    static func ids(in dropped: [String], known: Set<String>) -> [String] {
        var seen = Set<String>()
        return dropped.flatMap { $0.split(separator: "\n").map(String.init) }
            .filter { known.contains($0) && seen.insert($0).inserted }
    }
}
