import Foundation
import SpeakerCues

/// The on-disk contract for `<meetings>/<id>/transcript.json` (see docs/meeting-folder.md).
struct Transcript: Codable, Equatable {
    enum Pass: String, Codable { case live, final }

    var version = 1
    var meetingId: String
    var pass: Pass
    var model: String
    var language: String
    var segments: [TranscriptSegment]
    /// Stretches of audio that could not be transcribed (empty when complete).
    var missing: [TranscriptGap] = []

    enum CodingKeys: String, CodingKey { case version, meetingId, pass, model, language, segments, missing }

    init(meetingId: String, pass: Pass, model: String, language: String, segments: [TranscriptSegment], missing: [TranscriptGap] = []) {
        (self.meetingId, self.pass, self.model, self.language, self.segments, self.missing) = (meetingId, pass, model, language, segments, missing)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        meetingId = try c.decode(String.self, forKey: .meetingId)
        pass = try c.decode(Pass.self, forKey: .pass)
        model = try c.decode(String.self, forKey: .model)
        language = try c.decode(String.self, forKey: .language)
        segments = try c.decode([TranscriptSegment].self, forKey: .segments)
        missing = try c.decodeIfPresent([TranscriptGap].self, forKey: .missing) ?? []
    }

    var visibleSegments: [TranscriptSegment] { segments.filter { $0.dropped == nil } }

    /// Who was there, for the list of meetings: the others' names when any are known, or else
    /// which sides spoke. nil when nobody did. `inCall` are the others the call showed.
    static func participants(of transcript: Transcript?, inCall: [String]) -> String? {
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
    static func names(of transcript: Transcript?, inCall: [String]) -> [String] {
        let speakers = transcript?.speakerNames ?? []
        return speakers + inCall.filter { !speakers.contains($0) }
    }

    /// The named speakers, in the order they first speak.
    var speakerNames: [String] {
        visibleSegments.sorted { $0.start < $1.start }.compactMap(\.name)
            .reduce(into: []) { names, name in if !names.contains(name) { names.append(name) } }
    }
}

enum Speaker: String, Codable { case me, other }

struct TranscriptGap: Codable, Equatable, Error {
    var speaker: Speaker
    var start: Double
    var end: Double
}

struct TranscriptSegment: Codable, Equatable, Identifiable {
    enum DropReason: String, Codable {
        case noSpeech = "no_speech"
        case hallucination
        case filler
        case echo
    }

    var speaker: Speaker
    /// Seconds from the start of the recording.
    var start: Double
    var end: Double
    var text: String
    /// Set when the segment is kept for review but hidden from transcript.md and the UI.
    var dropped: DropReason?
    /// Who it was among the others. Nil for 自分, and when nothing says who.
    var name: String?

    var id: String { "\(speaker.rawValue)-\(start)-\(end)-\(name ?? "")" }
    /// Stays the same while a live line grows and gets its name.
    var lineStart: String { "\(speaker.rawValue)-\(start)" }
}

/// The segments that read as one, in one bubble or one paragraph (`Passage` has the rule).
struct JoinedSegments: Equatable {
    /// In order of time; never empty.
    let segments: [TranscriptSegment]
    let text: String
    /// Whether another person, or the same one after a pause, starts here.
    let startsRun: Bool
    /// The short replies of others that did not end it, only with `overReplies`. None are in `text`.
    var replies: [JoinedSegments] = []
    var first: TranscriptSegment { segments[0] }

    /// `segments` are the ones to show, in any order. `cues` keep two others without names apart.
    static func join(_ segments: [TranscriptSegment], cues: [SpeakerCue], overReplies: Bool = false) -> [JoinedSegments] {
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

/// One segment of Whisper's `verbose_json`, times relative to the uploaded chunk.
struct WhisperSegment: Codable, Equatable {
    var start: Double
    var end: Double
    var text: String
    var noSpeechProb: Double
    var avgLogprob: Double
    var compressionRatio: Double

    enum CodingKeys: String, CodingKey {
        case start, end, text
        case noSpeechProb = "no_speech_prob"
        case avgLogprob = "avg_logprob"
        case compressionRatio = "compression_ratio"
    }
}

struct WhisperWord: Codable, Equatable {
    var word: String
    var start: Double
    var end: Double
}

/// What one request returns. Times are relative to the uploaded chunk.
struct WhisperResult: Codable, Equatable {
    var segments: [WhisperSegment]
    /// Empty unless word times were asked for.
    var words: [WhisperWord]

    enum CodingKeys: String, CodingKey { case segments, words }

    init(segments: [WhisperSegment], words: [WhisperWord] = []) { (self.segments, self.words) = (segments, words) }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        segments = try c.decodeIfPresent([WhisperSegment].self, forKey: .segments) ?? []
        words = try c.decodeIfPresent([WhisperWord].self, forKey: .words) ?? []
    }
}

enum SegmentFilter {
    /// Phrases Whisper produces from silence or noise (Japanese YouTube-subtitle artifacts).
    static let hallucinations: Set<String> = [
        "ご視聴ありがとうございました", "ご清聴ありがとうございました", "ありがとうございました",
        "チャンネル登録よろしくお願いします", "チャンネル登録お願いします", "おやすみなさい",
        "字幕視聴ありがとうございました", "最後までご視聴いただきありがとうございました",
        "次回もお楽しみに", "お疲れ様でした",
    ]

    /// Lines that carry no words. Whisper writes these over breathing and room noise, often "ん".
    static let fillers: Set<String> = [
        "あー", "あの", "あのー", "うーん", "えー", "えーと", "えーっと", "ええと", "えっと", "んー", "んん",
    ]

    /// Places chunk-relative segments on the meeting timeline and marks the ones to hide.
    static func place(_ segments: [WhisperSegment], speaker: Speaker, offset: Double) -> [TranscriptSegment] {
        segments.compactMap { segment in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return TranscriptSegment(speaker: speaker, start: offset + segment.start, end: offset + segment.end,
                                     text: text, dropped: dropReason(segment, text: text))
        }
    }

    /// The same for the other side, with names. A segment in which the speaker changes becomes one
    /// line per speaker.
    static func place(_ result: WhisperResult, offset: Double, namer: SpeakerNamer) -> [TranscriptSegment] {
        let texts = result.segments.map {
            TimedText(text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), start: offset + $0.start, end: offset + $0.end)
        }
        let words = result.words.map { TimedText(text: $0.word, start: offset + $0.start, end: offset + $0.end) }
        return zip(result.segments, namer.lines(segments: texts, words: words)).flatMap { segment, lines in
            let placed = place([segment], speaker: .other, offset: offset)
            guard placed.first?.dropped == nil, !placed.isEmpty else { return placed }
            return lines.map {
                TranscriptSegment(speaker: .other, start: $0.line.start, end: $0.line.end, text: $0.line.text, name: $0.name)
            }
        }
    }

    static func dropReason(_ segment: WhisperSegment, text: String) -> TranscriptSegment.DropReason? {
        if segment.noSpeechProb > 0.9 || (segment.noSpeechProb > 0.6 && segment.avgLogprob < -1.0) { return .noSpeech }
        if segment.compressionRatio > 2.4 { return .hallucination }
        let normalized = text.filter { !$0.isPunctuation && !$0.isWhitespace && !$0.isSymbol }
        // Short stock phrases only count when Whisper is unsure, so a real "ありがとうございました" survives.
        if hallucinations.contains(normalized), segment.noSpeechProb > 0.2 || segment.avgLogprob < -0.5 { return .hallucination }
        if normalized.isEmpty { return .noSpeech }
        if normalized.count == 1 || fillers.contains(normalized) { return .filler }
        return nil
    }
}

/// Hides "me" segments that repeat what "other" said at the same time: echo that the
/// canceller left behind and Whisper transcribed.
enum EchoDeduper {
    static let slack = 1.5
    static let threshold = 0.5

    static func apply(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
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
