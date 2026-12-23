import Foundation

/// Where the user is in the list: the folder shown, the meetings selected in it, and the meeting
/// opened as a page. Going back from a meeting finds the list as it was.
public struct MeetingSelection: Equatable {
    /// How a click on a meeting changes the selection.
    public enum Click {
        /// A plain click: select only this meeting.
        case replace
        /// ⌘-click: add or remove this meeting.
        case toggle
        /// ⇧-click: select the run from the last plainly clicked meeting to this one.
        case extend
    }

    public private(set) var scope: MeetingScope
    public private(set) var meetings: Set<String> = []
    /// Where a ⇧-click range starts.
    private(set) var anchor: String?
    /// The meeting last reached; the arrow keys go on from here.
    public private(set) var lead: String?
    /// The meeting shown in place of the list.
    public private(set) var opened: String?

    public init(scope: MeetingScope = .all, meetings: Set<String> = [], opened: String? = nil) {
        let meetings = opened.map { [$0] } ?? meetings
        self.scope = scope
        self.meetings = meetings
        anchor = meetings.count == 1 ? meetings.first : nil
        lead = meetings.min()
        self.opened = opened
    }

    /// The meeting an action from the menu bar is about.
    public var single: String? { opened ?? (meetings.count == 1 ? meetings.first : nil) }

    public mutating func choose(_ scope: MeetingScope) {
        self.scope = scope
        meetings = []
        anchor = nil
        lead = nil
    }

    /// Moves to the next or previous folder in `order`, stopping at the ends.
    public mutating func stepScope(_ offset: Int, order: [MeetingScope]) {
        guard !order.isEmpty else { return }
        let next = order.firstIndex(of: scope).map { min(max($0 + offset, 0), order.count - 1) } ?? 0
        choose(order[next])
    }

    /// Opens one meeting, switching to すべての会議 if `visible` (the scope's meetings) lacks it.
    public mutating func open(_ id: String, visible: [String]) {
        if !visible.contains(id) { scope = .all }
        meetings = [id]
        anchor = id
        lead = id
        opened = id
    }

    public mutating func close() { opened = nil }

    /// Lets go of the meetings that are gone, and goes back to the list if the open one is.
    public mutating func keep(_ existing: Set<String>) {
        meetings.formIntersection(existing)
        func kept(_ id: String?) -> String? { id.flatMap { existing.contains($0) ? $0 : nil } }
        anchor = kept(anchor)
        lead = kept(lead)
        opened = kept(opened)
    }

    /// `order` is the list as shown, top to bottom.
    public mutating func click(_ id: String, _ click: Click, order: [String]) {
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
    public mutating func step(_ offset: Int, order: [String], extending: Bool = false) {
        guard !order.isEmpty else { return }
        let current = lead.flatMap(order.firstIndex(of:))
        let next = current.map { min(max($0 + offset, 0), order.count - 1) } ?? (offset > 0 ? 0 : order.count - 1)
        click(order[next], extending ? .extend : .replace, order: order)
    }

    /// The meetings an action on `id` applies to: the whole selection if `id` is in it,
    /// otherwise just `id`.
    public func targets(for id: String) -> [String] {
        meetings.contains(id) ? meetings.sorted() : [id]
    }
}

/// Meetings dragged from the list to a folder travel as one string: their ids, one per line.
public enum MeetingDrag {
    public static func payload(_ ids: [String]) -> String { ids.joined(separator: "\n") }

    /// The meeting ids in dropped strings, keeping only ids in `known`.
    public static func ids(in dropped: [String], known: Set<String>) -> [String] {
        var seen = Set<String>()
        return dropped.flatMap { $0.split(separator: "\n").map(String.init) }
            .filter { known.contains($0) && seen.insert($0).inserted }
    }
}
