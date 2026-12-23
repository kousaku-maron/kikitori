import Foundation
import KikitoriR2

/// The files of a meeting that the Macs share, by name (`R2Layout.syncedMeetingFiles`).
typealias SyncedFiles = [String: Data]

/// Brings together what two Macs made of one meeting. `base` is what both started from: what `local`
/// changed since then goes on top of `remote`, and the rest stays as `remote` has it. Titles merge as
/// one, names person by person, and a new transcript takes over the names that the other side gave.
struct MeetingMerge {
    /// What to do when nobody knows what both started from.
    enum WithoutBase {
        /// `remote` is an older copy of `local`.
        case takeLocal
        /// Keep a title or a name that only one side has; where both have one, `names`' side. Of two
        /// different texts, the final one, or else `text`'s.
        case prefer(names: Side, text: Side)

        static func prefer(_ side: Side) -> WithoutBase { .prefer(names: side, text: side) }
    }

    enum Side { case local, remote }

    static func merge(base: SyncedFiles?, local: SyncedFiles, remote: SyncedFiles, withoutBase: WithoutBase = .prefer(.remote)) -> SyncedFiles {
        if base == nil, case .takeLocal = withoutBase { return remote.merging(local) { $1 } }
        let (side, text): (Side, Side) = if case .prefer(let names, let text) = withoutBase { (names, text) } else { (.local, .local) }
        return MeetingMerge(base: base, local: local, remote: remote, side: side, textSide: text).merged()
    }

    private let base: SyncedFiles?
    private let local: SyncedFiles
    private let remote: SyncedFiles
    /// Whose value stays when both changed it, or when there is no base.
    private let side: Side
    /// The same for the lines of the transcript.
    private let textSide: Side

    private init(base: SyncedFiles?, local: SyncedFiles, remote: SyncedFiles, side: Side, textSide: Side) {
        (self.base, self.local, self.remote, self.side, self.textSide) = (base, local, remote, base == nil ? side : .local, textSide)
    }

    private func merged() -> SyncedFiles {
        var result: SyncedFiles = [:]
        // A file never goes away: where one side has none yet, the other's stays, with the names that this side gave.
        for name in R2Layout.syncedMeetingFiles where name != MeetingStore.transcriptMarkdownFileName {
            guard let l = local[name], let r = remote[name] else {
                result[name] = remote[name].map { renamed(name, $0, renamesOverRemote()) } ?? local[name].map { renamed(name, $0, renames(to: remote)) }
                continue
            }
            result[name] = l == r ? r : mergedFile(name, l, r)
        }
        renameEverywhere(&result)
        result[MeetingStore.transcriptMarkdownFileName] = markdown(for: result)
        return result
    }

    /// The app gives a name in all files at once. Two Macs that wrote at the same moment can leave it in
    /// some of them only, and then it belongs in the others too.
    private func renameEverywhere(_ result: inout SyncedFiles) {
        guard let base else { return }
        let voices = [MeetingStore.transcriptFileName, MeetingStore.speakersFileName]
        for side in [remote, local] where voices.contains(where: { side[$0] != nil && side[$0] != base[$0] }) {
            let missed = (voices + [MeetingStore.participantsFileName]).filter { base[$0] != nil && side[$0] == base[$0] }
            guard !missed.isEmpty else { continue }
            let names = renames(to: side)
            for name in missed { result[name] = result[name].map { renamed(name, $0, names) } }
        }
    }

    private func mergedFile(_ name: String, _ l: Data, _ r: Data) -> Data {
        switch name {
        case MeetingStore.recordFileName:
            json(l, r) { l, r in fields(base?[name].flatMap(JSONValue.parse), l, r) }
        case MeetingStore.participantsFileName:
            json(l, r) { l, r in
                var merged = fields(base?[name].flatMap(JSONValue.parse), l, r)
                merged["names"] = .array(participants(base: base?[name].flatMap(JSONValue.parse), l, r).map(JSONValue.string))
                return merged
            }
        case MeetingStore.transcriptFileName:
            json(l, r) { l, r in
                let old = base?[name].flatMap(JSONValue.parse)
                let (text, lines) = lines(base: old.map(NamedLines.init(transcript:)), NamedLines(transcript: l), NamedLines(transcript: r),
                                          isBetter: Self.isFinal(l) != Self.isFinal(r) ? (Self.isFinal(l) ? .local : .remote) : nil)
                // The lines and what is said about them, such as the gaps, belong together.
                var merged = text == nil ? fields(old, l, r) : text == .local ? l : r
                merged["segments"] = .array(lines.values)
                return merged
            }
        default:
            mergedCues(l, r)
        }
    }

    /// Who lost the name of a voice is still in the call.
    private func renamed(_ name: String, _ file: Data, _ names: [String: String?]) -> Data {
        guard !names.isEmpty else { return file }
        switch name {
        case MeetingStore.speakersFileName:
            let old = NamedLines(log: file), new = old.renamed(names)
            return new == old ? file : new.log
        case MeetingStore.transcriptFileName, MeetingStore.participantsFileName:
            return json(file, file) { old, _ in
                var new = old
                if name == MeetingStore.transcriptFileName {
                    new["segments"] = .array(NamedLines(transcript: old).renamed(names).values)
                } else {
                    let people = (old["names"]?.array ?? []).compactMap(\.string).map { (names[$0] ?? nil) ?? $0 }
                    new["names"] = .array(people.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }.map(JSONValue.string))
                }
                return new
            }
        default:
            return file
        }
    }

    private static func isFinal(_ transcript: JSONValue) -> Bool { transcript["pass"]?.string == Transcript.Pass.final.rawValue }

    /// Keeps the bytes of a side that already says the same, so that nothing is written for nothing.
    private func json(_ l: Data, _ r: Data, _ merge: (JSONValue, JSONValue) -> JSONValue) -> Data {
        guard let left = JSONValue.parse(l) else { return r }
        guard let right = JSONValue.parse(r) else { return l }
        let merged = merge(left, right)
        return merged == right ? r : merged == left ? l : (try? MeetingStore.encoded(merged)) ?? r
    }

    private func mergedCues(_ l: Data, _ r: Data) -> Data {
        let (left, right) = (NamedLines(log: l), NamedLines(log: r))
        // The app only ever adds lines, so the shorter one is older, or lost its end.
        let merged = if right.isLonger(version: left) {
            right.renamed(renamesOverRemote())
        } else if left.isLonger(version: right) {
            left.renamed(renames(to: remote))
        } else {
            lines(base: base?[MeetingStore.speakersFileName].map(NamedLines.init(log:)), left, right).lines
        }
        return merged == right ? r : merged == left ? l : merged.log
    }

    // MARK: - Fields

    private func fields(_ base: JSONValue?, _ l: JSONValue, _ r: JSONValue) -> JSONValue {
        let (left, right) = (l.object ?? [:], r.object ?? [:])
        var merged = right
        for key in Set(left.keys).union(right.keys) {
            merged[key] = value(base.map { $0[key] }, left[key], right[key])
        }
        return .object(merged)
    }

    /// `base` is nil when there is none, and holds nil when it has no such value.
    private func value<T: Equatable>(_ base: T??, _ l: T?, _ r: T?) -> T? {
        if let base { return l != base ? l : r }
        guard let l, let r else { return l ?? r }
        return side == .local ? l : r
    }

    // MARK: - Names

    /// Which lines stay, and with which names. The side is nil when both have the same lines. `better`
    /// has the lines to keep when there is no base.
    private func lines(base: NamedLines?, _ l: NamedLines, _ r: NamedLines, isBetter better: Side? = nil) -> (side: Side?, lines: NamedLines) {
        if l.hasSameLines(as: r) {
            let alignedBase = base.flatMap { $0.hasSameLines(as: l) ? $0 : nil }
            var merged = r
            for index in merged.lines.indices {
                merged.lines[index].name = if base != nil, alignedBase == nil {
                    // Both have the same new lines, so one had them from the other.
                    l.lines[index].name ?? r.lines[index].name
                } else {
                    value(alignedBase.map { $0.lines[index].name }, l.lines[index].name, r.lines[index].name)
                }
            }
            return (nil, merged)
        }
        guard let base else {
            let side = better ?? textSide
            return (side, side == .local ? l : r)
        }
        return base.hasSameLines(as: l) ? (.remote, r.renamed(renamesOverRemote())) : (.local, l.renamed(renames(to: remote)))
    }

    /// The names that `local` gave, for the lines of `remote`: whom both renamed is there under the
    /// name that the other side gave, unless somebody else had that one before.
    private func renamesOverRemote() -> [String: String?] {
        let (mine, theirs) = (renames(to: local), renames(to: remote))
        let taken = Set(theirs.keys).union(base.map(Self.names) ?? [])
        return mine.reduce(into: mine) { all, change in
            if let given = theirs[change.key] ?? nil, !taken.contains(given) { all[given] = .some(change.value) }
        }
    }

    private static func names(in files: SyncedFiles) -> Set<String> {
        let transcript = files[MeetingStore.transcriptFileName].flatMap(JSONValue.parse).map(NamedLines.init(transcript:))
        let cues = files[MeetingStore.speakersFileName].map(NamedLines.init(log:))
        return Set([transcript, cues].compactMap { $0?.lines.compactMap(\.name) }.joined())
    }

    /// Whom one side gave another name since `base`, or none.
    private func renames(to side: SyncedFiles) -> [String: String?] {
        guard let base else { return [:] }
        var found: [String: String?] = [:]
        func compare(_ old: NamedLines, _ new: NamedLines) {
            // A final pass adds lines to speakers.jsonl, after the old ones.
            guard new.lines.count >= old.lines.count, zip(old.lines, new.lines).allSatisfy({ $0.rest == $1.rest }) else { return }
            for (old, new) in zip(old.lines, new.lines) {
                if let name = old.name, name != new.name, found[name] == nil { found[name] = .some(new.name) }
            }
        }
        if let old = base[MeetingStore.speakersFileName], let new = side[MeetingStore.speakersFileName] {
            compare(NamedLines(log: old), NamedLines(log: new))
        }
        if let old = base[MeetingStore.transcriptFileName].flatMap(JSONValue.parse), let new = side[MeetingStore.transcriptFileName].flatMap(JSONValue.parse) {
            compare(NamedLines(transcript: old), NamedLines(transcript: new))
        }
        return found
    }

    /// Those who were in the call, silent or not. A person that one side renamed or took off is so in
    /// the result; the ones that a side added come last.
    private func participants(base: JSONValue?, _ l: JSONValue, _ r: JSONValue) -> [String] {
        func names(_ value: JSONValue) -> [String] { (value["names"]?.array ?? []).compactMap(\.string) }
        let (left, right) = (names(l), names(r))
        guard let base else {
            // Without a base, a name on one side only may be the new name of one on the other.
            return side == .local ? left : right
        }
        let old = names(base)
        /// What became of each person of `old`; the ones not in it are as they were.
        func changes(_ new: [String], _ side: SyncedFiles) -> [String: String?] {
            if new.count == old.count {
                return zip(old, new).reduce(into: [:]) { if $1.0 != $1.1 { $0[$1.0] = .some($1.1) } }
            }
            let renamed = renames(to: side)
            return old.filter { !new.contains($0) }.reduce(into: [:]) { $0[$1] = .some((renamed[$1] ?? nil).flatMap { new.contains($0) ? $0 : nil }) }
        }
        let (mine, theirs) = (changes(left, local), changes(right, remote))
        var merged = old.compactMap { name in mine[name] ?? theirs[name] ?? name }
        for (new, changes) in [(left, mine), (right, theirs)] {
            let known = Set(old).union(changes.values.compactMap { $0 })
            merged += new.filter { !known.contains($0) }
        }
        return merged.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    // MARK: - The Markdown copy

    private func markdown(for merged: SyncedFiles) -> Data? {
        let (name, sources) = (MeetingStore.transcriptMarkdownFileName, [MeetingStore.transcriptFileName, MeetingStore.speakersFileName])
        guard merged[MeetingStore.transcriptFileName] != nil else { return nil }
        for side in [remote, local] where side[name] != nil && sources.allSatisfy({ side[$0] == merged[$0] }) { return side[name] }
        return MeetingStore.markdown(of: merged) ?? remote[name] ?? local[name]
    }
}

/// The lines of transcript.json or speakers.jsonl, with the names apart from the rest.
struct NamedLines: Equatable {
    struct Line: Equatable {
        var name: String?
        /// Without `name`. A line of speakers.jsonl that is no JSON is a string.
        var rest: JSONValue
        var value: JSONValue {
            var value = rest
            if let name { value["name"] = .string(name) }
            return value
        }
    }

    var lines: [Line]
    var values: [JSONValue] { lines.map(\.value) }

    init(transcript: JSONValue) { lines = (transcript["segments"]?.array ?? []).map(Self.line) }

    init(log: Data) {
        lines = log.split(separator: 0x0A).map { raw in
            JSONValue.parse(Data(raw)).map(Self.line) ?? Line(name: nil, rest: .string(String(decoding: raw, as: UTF8.self)))
        }
    }

    private static func line(_ value: JSONValue) -> Line {
        var rest = value
        rest["name"] = nil
        return Line(name: value["name"]?.string, rest: rest)
    }

    func hasSameLines(as other: NamedLines) -> Bool {
        lines.count == other.lines.count && zip(lines, other.lines).allSatisfy { $0.rest == $1.rest }
    }

    /// Whether this has all lines of `other`, and more after them. The last one of `other` may be cut off.
    func isLonger(version other: NamedLines) -> Bool {
        guard lines.count > other.lines.count || (lines.count == other.lines.count && other.endsBroken && !endsBroken) else { return false }
        let whole = other.endsBroken ? other.lines.dropLast() : other.lines[...]
        return zip(lines, whole).allSatisfy { $0.rest == $1.rest }
    }

    private var endsBroken: Bool { if case .string = lines.last?.rest { true } else { false } }

    func renamed(_ names: [String: String?]) -> NamedLines {
        var copy = self
        for index in lines.indices {
            if let name = lines[index].name, let new = names[name] { copy.lines[index].name = new }
        }
        return copy
    }

    var log: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return lines.reduce(into: Data()) { data, line in
            if case .string(let raw) = line.rest { data += Data(raw.utf8) } else { data += (try? encoder.encode(line.value)) ?? Data() }
            data.append(0x0A)
        }
    }
}
