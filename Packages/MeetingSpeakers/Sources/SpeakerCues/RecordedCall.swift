import MeetModel

/// What the call of a recording is called, and who was in it. A recording belongs to the first call
/// that the user is in while it runs: nothing of a later one is taken, and a page that is only open
/// changes nothing.
public struct RecordedCall {
    /// Looks (0.2 s apart) that must agree before a title or another call is believed. The first look
    /// at a page that was out of sight may still show the old one.
    static let believedAfter = 3
    /// Looks before a person counts as having been in the call, as in `CueTracker`.
    static let presentAfter = 5

    private enum Call: Equatable {
        /// Seen only in the small window, which does not say which call it is.
        case unnamed
        case named(String)
    }

    /// The title of its calendar event, once one was seen. It stays when the event is renamed.
    public private(set) var title: String?
    /// Everyone who was in the call for a second or longer, the user and those who left too, in the
    /// order they were seen. People whom Meet never gave a tile or a row are missing.
    public private(set) var people: [String] = []

    private var recorded: Call?
    /// The call the user is in now, as far as known.
    private var current: Call?
    private var isRecorded = false
    private var places: Set<Place> = []
    private var nextCall: (name: String, looks: Int)?
    private var nextTitle: (text: String, looks: Int)?
    private var looks: [String: Int] = [:]

    public init() {}

    /// Takes what the windows that can be seen showed.
    public mutating func look(_ readings: [Reading]) {
        let trusted = readings.filter { places.contains($0.place) }
        places = Set(readings.map(\.place))
        let inCall = trusted.filter(\.inCall)
        let names = Set(inCall.compactMap(\.call))
        // In two calls at once, nothing says which one is meant.
        guard names.count < 2 else { return nextCall = nil }
        if let name = names.first {
            guard isBelieved(name) else { return }
        } else {
            nextCall = nil
            if inCall.isEmpty {
                // A call with a name lasts until the page of another. Without one, any page that is not
                // in a call may be where the user goes next.
                if current == .unnamed, !readings.contains(where: \.inCall), trusted.contains(where: { $0.place == .page }) {
                    (current, isRecorded) = (nil, false)
                }
                return
            }
            if current == nil { enter(.unnamed) }
        }
        guard isRecorded else { return }

        // Tiles are in one place at a time, and the small window may be of another call than the page.
        let pages = inCall.filter { $0.place == .page }
        readTitle(pages.compactMap(\.title).first)
        let onPages = pages.flatMap(\.people)
        var counted: Set<String> = []
        for name in onPages.isEmpty ? inCall.flatMap(\.people) : onPages where counted.insert(name).inserted {
            looks[name, default: 0] += 1
            if looks[name] == Self.presentAfter { people.append(name) }
        }
    }

    private mutating func isBelieved(_ name: String) -> Bool {
        if current == .named(name) { nextCall = nil; return true }
        nextCall = (name, nextCall?.name == name ? nextCall!.looks + 1 : 1)
        guard nextCall!.looks >= Self.believedAfter else { return false }
        nextCall = nil
        // The page of the call whose small window was seen first.
        if current == .unnamed, isRecorded { recorded = .named(name) }
        enter(.named(name))
        return true
    }

    private mutating func enter(_ call: Call) {
        // Another unnamed call may not be the first one again.
        isRecorded = recorded == nil || recorded == call && call != .unnamed
        if recorded == nil { recorded = call }
        (current, nextTitle) = (call, nil)
    }

    private mutating func readTitle(_ text: String?) {
        guard title == nil else { return }
        guard let text else { return nextTitle = nil }
        nextTitle = (text, nextTitle?.text == text ? nextTitle!.looks + 1 : 1)
        if nextTitle!.looks >= Self.believedAfter { title = text }
    }
}
