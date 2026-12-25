import Foundation
import SpeakerCues

/// The on-disk contract for `<meetings>/<id>/transcript.json` (see docs/meeting-folder.md).
public struct Transcript: Codable, Equatable, Sendable {
    public enum Pass: String, Codable, Sendable { case live, final }

    var version = 1
    var meetingId: String
    public var pass: Pass
    var model: String
    var language: String
    public var segments: [TranscriptSegment]
    /// Stretches of audio that could not be transcribed (empty when complete).
    public var missing: [TranscriptGap] = []

    enum CodingKeys: String, CodingKey { case version, meetingId, pass, model, language, segments, missing }

    public init(meetingId: String, pass: Pass, model: String, language: String, segments: [TranscriptSegment], missing: [TranscriptGap] = []) {
        (self.meetingId, self.pass, self.model, self.language, self.segments, self.missing) = (meetingId, pass, model, language, segments, missing)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        meetingId = try c.decode(String.self, forKey: .meetingId)
        pass = try c.decode(Pass.self, forKey: .pass)
        model = try c.decode(String.self, forKey: .model)
        language = try c.decode(String.self, forKey: .language)
        segments = try c.decode([TranscriptSegment].self, forKey: .segments)
        missing = try c.decodeIfPresent([TranscriptGap].self, forKey: .missing) ?? []
    }

    public var visibleSegments: [TranscriptSegment] { segments.filter { $0.dropped == nil } }

    /// Who was there, for the list of meetings: the others' names when any are known, or else
    /// which sides spoke. nil when nobody did. `inCall` are the others the call showed.
    public static func participants(of transcript: Transcript?, inCall: [String]) -> String? {
        let names = names(of: transcript, inCall: inCall)
        if !names.isEmpty {
            let shown = names.prefix(3).joined(separator: "、")
            return names.count > 3 ? "\(shown) ほか \(names.count - 3) 人" : shown
        }
        let sides = Set((transcript?.visibleSegments ?? []).map(\.speaker))
        let spoke = [Speaker.me, .other].filter(sides.contains).map { SpeakerStyle.name($0) }
        return spoke.isEmpty ? nil : spoke.joined(separator: "と")
    }

    /// Everyone who was there: those who spoke first, in that order, and then those who said nothing.
    public static func names(of transcript: Transcript?, inCall: [String]) -> [String] {
        let speakers = transcript?.speakerNames ?? []
        return speakers + inCall.filter { !speakers.contains($0) }
    }

    /// The named speakers, in the order they first speak.
    var speakerNames: [String] {
        visibleSegments.sorted { $0.start < $1.start }.compactMap(\.name)
            .reduce(into: []) { names, name in if !names.contains(name) { names.append(name) } }
    }
}

public enum Speaker: String, Codable, Sendable { case me, other }

/// How each speaker is named. The transcript puts 自分 on the right in the accent and
/// everyone else on the left in gray, so speakers need no colors of their own.
public enum SpeakerStyle {
    public static func name(_ speaker: Speaker) -> String {
        switch speaker {
        case .me: "自分"
        case .other: "相手"
        }
    }

    public static func name(_ segment: TranscriptSegment) -> String { segment.name ?? name(segment.speaker) }
}

public struct TranscriptGap: Codable, Equatable, Error {
    public var speaker: Speaker
    public var start: Double
    public var end: Double

    public init(speaker: Speaker, start: Double, end: Double) { (self.speaker, self.start, self.end) = (speaker, start, end) }
}

public struct TranscriptSegment: Codable, Equatable, Identifiable, Sendable {
    public enum DropReason: String, Codable, Sendable {
        case noSpeech = "no_speech"
        /// A stock phrase written over silence, in the transcripts of versions up to 0.7.
        case hallucination
        case filler
        case echo
    }

    public var speaker: Speaker
    /// Seconds from the start of the recording.
    public var start: Double
    public var end: Double
    public var text: String
    /// Set when the segment is kept for review but hidden from transcript.md and the UI.
    public var dropped: DropReason?
    /// Who it was among the others. Nil for 自分, and when nothing says who.
    public var name: String?

    public init(speaker: Speaker, start: Double, end: Double, text: String, dropped: DropReason? = nil, name: String? = nil) {
        (self.speaker, self.start, self.end, self.text, self.dropped, self.name) = (speaker, start, end, text, dropped, name)
    }

    public var id: String { "\(speaker.rawValue)-\(start)-\(end)-\(name ?? "")" }
    /// Stays the same while a live line grows and gets its name.
    public var lineStart: String { "\(speaker.rawValue)-\(start)" }
}

/// The segments that read as one, in one bubble or one paragraph (`Passage` has the rule).
public struct JoinedSegments: Equatable {
    /// In order of time; never empty.
    let segments: [TranscriptSegment]
    public let text: String
    /// Whether another person, or the same one after a pause, starts here.
    public let startsRun: Bool
    /// The short replies of others that did not end it, only with `overReplies`. None are in `text`.
    public var replies: [JoinedSegments] = []
    public var first: TranscriptSegment { segments[0] }

    /// Whether the segment with this `lineStart` is in it or in one of its replies.
    public func holds(_ lineStart: String) -> Bool {
        segments.contains { $0.lineStart == lineStart } || replies.contains { $0.holds(lineStart) }
    }

    /// `segments` are the ones to show, in any order. `cues` keep two others without names apart.
    public static func join(_ segments: [TranscriptSegment], cues: [SpeakerCue], overReplies: Bool = false) -> [JoinedSegments] {
        let sorted = segments.sorted { $0.start < $1.start }
        let lines = sorted.map { SpokenLine(isMine: $0.speaker == .me, name: $0.name, start: $0.start, end: $0.end, text: $0.text) }
        func joined(_ passage: Passage) -> JoinedSegments {
            let own = passage.lines.filter { line in !passage.replies.contains { $0.lines.contains(line) } }
            return JoinedSegments(segments: own.map { sorted[$0] }, text: passage.text, startsRun: !passage.continues,
                                  replies: passage.replies.map(joined))
        }
        return Passage.join(lines, cues: cues, overReplies: overReplies).map(joined)
    }
}

public enum SegmentFilter {
    /// Lines that carry no words, often written over breathing and room noise.
    static let fillers: Set<String> = [
        "あー", "あの", "あのー", "うーん", "えー", "えーと", "えーっと", "ええと", "えっと", "んー", "んん",
    ]

    /// Places chunk-relative lines on the meeting timeline and marks the ones to hide.
    public static func place(_ lines: [TimedText], speaker: Speaker, offset: Double) -> [TranscriptSegment] {
        lines.compactMap { line in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return TranscriptSegment(speaker: speaker, start: offset + line.start, end: offset + line.end, text: text, dropped: dropReason(text))
        }
    }

    /// The same for the other side, with names. A line in which the speaker changes becomes one line
    /// per speaker. `voices` checks the names.
    public static func place(_ chunk: ChunkText, offset: Double, namer: SpeakerNamer, voices: KnownVoices? = nil) -> [TranscriptSegment] {
        func onTimeline(_ text: TimedText) -> TimedText {
            TimedText(text: text.text.trimmingCharacters(in: .whitespacesAndNewlines), start: offset + text.start, end: offset + text.end)
        }
        let named = namer.lines(segments: chunk.lines.map(onTimeline), words: chunk.words.map(onTimeline), voices: voices)
        return zip(chunk.lines, named).flatMap { line, parts in
            let placed = place([line], speaker: .other, offset: offset)
            guard placed.first?.dropped == nil, !placed.isEmpty else { return placed }
            return parts.map {
                TranscriptSegment(speaker: .other, start: $0.line.start, end: $0.line.end, text: $0.line.text, name: $0.name)
            }
        }
    }

    /// How many letters of `text` are in no filler. The model writes 「えいと」 for some 「えーと」, and 「えーとですね」 is one too.
    static func lettersBesideFillers(_ text: String) -> Int {
        fillers.union(["えいと", "まあ", "その", "なんか", "ですね"]).sorted { ($0.count, $0) > ($1.count, $1) }
            .reduce(text) { $0.replacingOccurrences(of: $1, with: "") }
            .filter { $0.isLetter || $0.isNumber }.count
    }

    private static func dropReason(_ text: String) -> TranscriptSegment.DropReason? {
        let normalized = text.filter { !$0.isPunctuation && !$0.isWhitespace && !$0.isSymbol }
        if normalized.isEmpty { return .noSpeech }
        if normalized.count == 1 || fillers.contains(normalized) { return .filler }
        return nil
    }
}

/// Hides "me" segments that repeat what "other" said at the same time: echo that the
/// canceller left behind and the model wrote down.
public enum EchoDeduper {
    static let slack = 1.5
    static let threshold = 0.5

    public static func apply(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        let others = segments.filter { $0.speaker == .other && $0.dropped == nil }
        return segments.map { segment in
            guard segment.speaker == .me, segment.dropped == nil else { return segment }
            let overlapping = others.filter { $0.start < segment.end + slack && segment.start < $0.end + slack }
            // Compare against the joined overlapping text so one "me" line spanning two "other" lines still matches.
            let otherText = overlapping.map(\.text).joined()
            guard !overlapping.isEmpty, similarity(segment.text, otherText) >= threshold else { return segment }
            var echoed = segment
            echoed.dropped = .echo
            return echoed
        }
    }

    /// Share of `a`'s character bigrams that also appear in `b` (containment, so a short echo
    /// of a long line still scores high).
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = bigrams(a), y = bigrams(b)
        guard !x.isEmpty else { return 0 }
        return Double(x.intersection(y).count) / Double(x.count)
    }

    private static func bigrams(_ text: String) -> Set<String> {
        let chars = Array(text.filter { !$0.isPunctuation && !$0.isWhitespace && !$0.isSymbol })
        guard chars.count >= 2 else { return Set(chars.map(String.init)) }
        return Set((0..<chars.count - 1).map { String(chars[$0...$0 + 1]) })
    }
}

enum TranscriptMarkdown {
    static func render(_ transcript: Transcript, record: MeetingRecord, cues: [SpeakerCue] = []) -> String {
        let date = DateFormatter()
        date.locale = Locale(identifier: "ja_JP")
        date.dateFormat = "yyyy-MM-dd HH:mm"
        var lines = ["# 会議 \(date.string(from: record.startedAt))", ""]
        if let ended = record.endedAt {
            lines.append("- 長さ: \(timestamp(ended.timeIntervalSince(record.startedAt)))")
        }
        lines.append("- 文字起こし: \(transcript.model)（\(transcript.pass == .final ? "清書" : "録音中")）")
        for gap in transcript.missing {
            lines.append("- 未完了: \(gap.speaker == .me ? "自分" : "相手") \(timestamp(gap.start))〜\(timestamp(gap.end))")
        }
        lines.append("")
        for passage in JoinedSegments.join(transcript.visibleSegments, cues: cues) {
            lines.append("")
            if passage.startsRun { lines.append("**\(SpeakerStyle.name(passage.first))** [\(timestamp(passage.first.start))]") }
            lines.append(passage.text)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func timestamp(_ seconds: Double) -> String {
        let s = max(Int(seconds), 0)
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
}

/// The text of one chunk. Times are from the start of the chunk.
public struct ChunkText: Equatable, Sendable {
    public var lines: [TimedText] = []
    /// The same text in pieces of a few letters, to cut the lines where the speaker changes.
    public var words: [TimedText] = []

    public init(lines: [TimedText] = [], words: [TimedText] = []) { (self.lines, self.words) = (lines, words) }
}
