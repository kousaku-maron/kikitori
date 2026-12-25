import Foundation

/// Text as the search compares it: 全角 and 半角, upper and lower case, and hiragana and katakana are
/// the same, and spaces do not count. In UTF-16, where one unit is one Japanese letter.
enum SearchLetters {
    /// Stands between two texts. No text has it, so no word is found across them.
    static let border: UInt16 = 0

    static func units(of text: String) -> [UInt16] {
        var units: [UInt16] = []
        units.reserveCapacity(text.utf16.count)
        for letter in text { append(letter, to: &units) }
        return units
    }

    static func append(_ letter: Character, to units: inout [UInt16]) {
        // The letters that nearly all of a transcript is made of. The rest takes many times as long.
        let scalars = letter.unicodeScalars
        let first = scalars[scalars.startIndex].value
        if scalars.index(after: scalars.startIndex) == scalars.endIndex {
            switch first {
            case 0x3041...0x3096, 0x309D...0x309E: return units.append(UInt16(first) + 0x60)
            case 0x30A1...0x30FE, 0x4E00...0x9FFF, 0x3001...0x3002, 0x21...0x40, 0x5B...0x7E: return units.append(UInt16(first))
            case 0x41...0x5A: return units.append(UInt16(first) + 0x20)
            default: break
            }
        }
        for scalar in String(letter).precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars
        where !scalar.properties.isWhitespace && scalar.value != 0 {
            switch scalar.value {
            case 0x3041...0x3096, 0x309D...0x309E: units.append(UInt16(scalar.value) + 0x60)
            // The mark of a half-width ｶﾞ is a letter of its own, and belongs to the one before it.
            case 0x3099...0x309A:
                let voiced = (units.last.flatMap(Unicode.Scalar.init).map { String($0) } ?? "") + String(scalar)
                let joined = Array(voiced.precomposedStringWithCanonicalMapping.utf16)
                if joined.count == 1, !units.isEmpty { units[units.count - 1] = joined[0] } else { units.append(UInt16(scalar.value)) }
            default: units.append(contentsOf: String(scalar).utf16)
            }
        }
    }

    /// Calls `found` with each place of `word`, which returns from where to go on.
    static func each(_ word: [UInt16], in units: [UInt16], _ found: (Int) -> Int) {
        guard let first = word.first else { return }
        units.withUnsafeBufferPointer { units in
            word.withUnsafeBufferPointer { word in
                var at = 0
                while at + word.count <= units.count {
                    if units[at] == first, (1..<word.count).allSatisfy({ units[at + $0] == word[$0] }) { at = found(at) } else { at += 1 }
                }
            }
        }
    }
}

/// What the user typed: words with spaces between them, all of which a meeting must have.
public struct SearchQuery: Equatable, Sendable {
    let words: [[UInt16]]

    public init(_ text: String) {
        words = text.split(whereSeparator: \.isWhitespace).map { SearchLetters.units(of: String($0)) }
            .reduce(into: []) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }
    }

    public var isEmpty: Bool { words.isEmpty }

    /// Where the words are in `text`, in order and not overlapping.
    func matches(in text: String) -> [Range<String.Index>] {
        var units: [UInt16] = []
        /// The letters that each unit is from.
        var letters: [Range<String.Index>] = []
        for at in text.indices {
            let last = units.last
            SearchLetters.append(text[at], to: &units)
            let end = text.index(after: at)
            if letters.count == units.count, last != units.last, let mark = letters.popLast() { letters.append(mark.lowerBound..<end) }
            while letters.count < units.count { letters.append(at..<end) }
        }
        var ranges: [Range<String.Index>] = []
        for word in words {
            SearchLetters.each(word, in: units) { at in
                ranges.append(letters[at].lowerBound..<letters[at + word.count - 1].upperBound)
                return at + word.count
            }
        }
        return ranges.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { joined, next in
            if let last = joined.last, next.lowerBound <= last.upperBound {
                joined[joined.count - 1] = last.lowerBound..<max(last.upperBound, next.upperBound)
            } else {
                joined.append(next)
            }
        }
    }

    /// A piece of a text, and whether it is what was looked for.
    public struct Piece: Equatable, Sendable {
        public let text: String
        public let isMatch: Bool
    }

    /// `text` in pieces. With `lead`, only what is around the first match, from at most that many letters
    /// before it.
    public func pieces(of text: String, lead: Int? = nil) -> [Piece] {
        let matches = matches(in: text)
        var (start, end) = (text.startIndex, text.endIndex)
        if let lead, let first = matches.first {
            start = text.index(first.lowerBound, offsetBy: -lead, limitedBy: start) ?? start
            end = text.index(first.lowerBound, offsetBy: 120, limitedBy: end) ?? end
            end = max(end, first.upperBound)
        }
        var pieces: [Piece] = start > text.startIndex ? [Piece(text: "…", isMatch: false)] : []
        var at = start
        for match in matches where match.upperBound <= end {
            if at < match.lowerBound { pieces.append(Piece(text: String(text[at..<match.lowerBound]), isMatch: false)) }
            pieces.append(Piece(text: String(text[match]), isMatch: true))
            at = match.upperBound
        }
        if at < end { pieces.append(Piece(text: String(text[at..<end]), isMatch: false)) }
        if end < text.endIndex { pieces.append(Piece(text: "…", isMatch: false)) }
        return pieces
    }
}

/// One meeting as the search sees it. What is said is cut as the page of the meeting cuts it, into
/// bubbles, so a word that the model wrote in two lines is found.
public struct SearchableMeeting: Sendable {
    public struct Line: Sendable {
        public let speaker: String
        /// Seconds from the start of the recording.
        public let start: Double
        public let text: String
        /// `lineStart` of its first segment, to find it on the page of the meeting.
        public let place: String
    }

    public let id: String
    public let title: String?
    public let startedAt: Date
    public let participants: [String]
    public let lines: [Line]
    /// The title and the participants.
    private let head: [UInt16]
    private let said: [UInt16]
    /// Where each line ends in `said`.
    private let ends: [Int]

    init(record: MeetingRecord, transcript: Transcript?, inCall: [String], bubbles: [JoinedSegments]) {
        (id, title, startedAt) = (record.id, record.title, record.startedAt)
        participants = Transcript.names(of: transcript, inCall: inCall)
        lines = bubbles.flatMap { [$0] + $0.replies }.map {
            Line(speaker: SpeakerStyle.name($0.first), start: $0.first.start, text: $0.text, place: $0.first.lineStart)
        }
        head = ([record.title ?? ""] + participants).flatMap { SearchLetters.units(of: $0) + [SearchLetters.border] }
        var said: [UInt16] = [], ends: [Int] = []
        for line in lines {
            said += SearchLetters.units(of: line.text)
            said.append(SearchLetters.border)
            ends.append(said.count)
        }
        (self.said, self.ends) = (said, ends)
    }

    /// nil when a word is nowhere in the meeting. Otherwise the lines to show: those with the most of
    /// the words, which are all of them when some line has them all.
    func hits(of query: SearchQuery) -> [Int]? {
        var words = [Int](repeating: 0, count: lines.count)
        for word in query.words {
            var isFound = false
            SearchLetters.each(word, in: head) { _ in
                isFound = true
                return head.count
            }
            var line = 0
            SearchLetters.each(word, in: said) { at in
                isFound = true
                while ends[line] <= at { line += 1 }
                words[line] += 1
                return ends[line]
            }
            if !isFound { return nil }
        }
        let most = words.max() ?? 0
        return most == 0 ? [] : words.indices.filter { words[$0] == most }
    }
}

/// A meeting that has all the words.
public struct SearchResult: Sendable {
    public let meeting: SearchableMeeting
    /// The places in `meeting.lines` to show. Empty when only the title and the names have the words.
    public let hits: [Int]
}

/// What the meetings of this Mac say, in memory only: nothing of it is on the disk or leaves the Mac,
/// and a deleted meeting is gone from it with the next `refreshed`.
public struct MeetingIndex: Sendable {
    /// Tells whether a file is still the one that was read. Every writer puts a new file in its place.
    private struct Stamp: Equatable, Sendable {
        var number: UInt64?
        var size: UInt64?
        var changed: Date?

        init(_ file: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) else { return }
            number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
            size = (attributes[.size] as? NSNumber)?.uint64Value
            changed = attributes[.modificationDate] as? Date
        }
    }

    private struct Entry: Sendable {
        let stamps: [Stamp]
        /// nil when the folder has no meeting that can be read.
        let meeting: SearchableMeeting?
    }

    private let root: URL
    private var entries: [String: Entry] = [:]
    /// Leaves room for a recording or a final pass.
    private static let readersAtOnce = 4

    public init(root: URL) { self.root = root }

    public var isEmpty: Bool { entries.isEmpty }

    /// The same as the disk now. Reads only the meetings that changed, whoever changed them.
    public func refreshed() async -> MeetingIndex {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        var next = MeetingIndex(root: root)
        var changed: [(URL, [Stamp])] = []
        for folder in folders {
            // Before the files are read, so that a change in the meantime is seen the next time.
            let stamps = MeetingStore.searchedFileNames.map { Stamp(folder.appendingPathComponent($0)) }
            if let entry = entries[folder.lastPathComponent], entry.stamps == stamps {
                next.entries[folder.lastPathComponent] = entry
            } else {
                changed.append((folder, stamps))
            }
        }
        await withTaskGroup(of: (String, Entry).self) { group in
            for (count, (folder, stamps)) in changed.enumerated() {
                if count >= Self.readersAtOnce, let (name, entry) = await group.next() { next.entries[name] = entry }
                group.addTask { (folder.lastPathComponent, Entry(stamps: stamps, meeting: MeetingStore.readSearchable(in: folder))) }
            }
            for await (name, entry) in group { next.entries[name] = entry }
        }
        return next
    }

    /// The newest meeting first, as in the list.
    public func results(for query: SearchQuery) async -> [SearchResult] {
        guard !query.isEmpty else { return [] }
        return entries.values.compactMap(\.meeting)
            .compactMap { meeting in meeting.hits(of: query).map { SearchResult(meeting: meeting, hits: $0) } }
            .sorted { ($0.meeting.startedAt, $0.meeting.id) > ($1.meeting.startedAt, $1.meeting.id) }
    }
}

extension MeetingStore {
    /// What `readSearchable` reads.
    fileprivate static let searchedFileNames = [recordFileName, transcriptFileName, participantsFileName, speakersFileName]

    static func readSearchable(in folder: URL) -> SearchableMeeting? {
        guard let record = try? readRecord(in: folder) else { return nil }
        let transcript = readTranscript(in: folder)
        return SearchableMeeting(record: record, transcript: transcript, inCall: readParticipants(in: folder),
                                 bubbles: JoinedSegments.join(transcript?.visibleSegments ?? [], cues: readSpeakerCues(in: folder), overReplies: true))
    }
}
