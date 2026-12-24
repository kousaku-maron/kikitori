// Modified by kikitori (see README.md).
import Foundation

/// haas_asr's guards on boosting (`haas_asr.boosting`). The bonus does not depend on how
/// sure the model is, so on its own it can write a listed word where the audio says
/// little, and where it forces a token the audio does not support the decoder can skip the
/// speech after it. So audio with no speech is not boosted, and each audio is also decoded
/// without the words, a boosted change being kept only where it makes a bounded
/// whole-word edit for a listed word.
enum BoostingGuard {
    static let speechRMS: Float = 0.012  // a 30 ms frame this loud (about -38 dBFS) is speech

    /// Whether any 30 ms frame of `audio` (the last one zero-padded) is at least
    /// `speechRMS` loud.
    static func hasSpeech(_ audio: ArraySlice<Float>, sampleRate: Int) -> Bool {
        let frame = Int(0.03 * Double(sampleRate))
        guard !audio.isEmpty, frame > 0 else { return false }
        var start = audio.startIndex
        while start < audio.endIndex {
            let end = min(start + frame, audio.endIndex)
            var sum: Float = 0
            for x in audio[start..<end] { sum += x * x }
            if (sum / Float(frame)).squareRoot() >= speechRMS { return true }
            start = end
        }
        return false
    }

    private static let guardPunct: Set<Unicode.Scalar> = Set("、。？！?!,.".unicodeScalars)
    private static let guardMaxWholeInsert = 2
    private static let guardMaxExtraBoost = 3
    private static let guardMaxExtraPlain = 4

    private static func isAsciiDigit(_ c: Unicode.Scalar) -> Bool {
        (0x30...0x39).contains(c.value)
    }

    private static func hasInteriorPunct(_ s: ArraySlice<Unicode.Scalar>) -> Bool {
        guard s.count >= 3 else { return false }
        for idx in (s.startIndex + 1)..<(s.endIndex - 1) {
            let c = s[idx]
            if guardPunct.contains(c) {
                if (c == "." || c == ",") && isAsciiDigit(s[idx - 1]) && isAsciiDigit(s[idx + 1]) {
                    continue
                }
                return true
            }
        }
        return false
    }

    private static func scriptLen(_ s: ArraySlice<Unicode.Scalar>) -> Int {
        var total = 0
        for c in s {
            let v = c.value
            if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
                || (0xFF21...0xFF3A).contains(v) || (0xFF41...0xFF5A).contains(v) {
                total += 3
            } else if (0x3400...0x9FFF).contains(v) || v == 0x3005 {
                total += 2
            } else {
                total += 1
            }
        }
        return total
    }

    /// How long the plain text may be that `hs` replaces. What is known of how a word is read
    /// counts, and only without a reading its script, which gives a Latin letter three characters:
    /// a word of seven could take the place of a sentence.
    private static func spokenLenBudget(
        _ hs: ArraySlice<Unicode.Scalar>,
        readingsByWritten: [String: [String]],
        spans: [(start: Int, end: Int, written: String)]
    ) -> Int {
        var budget = scriptLen(hs)
        for sp in spans {
            guard let reading = readingsByWritten[sp.written]?.map(\.unicodeScalars.count).max() else { continue }
            let word = hs[max(sp.start, hs.startIndex)..<min(sp.end, hs.endIndex)]
            budget += max(reading, sp.end - sp.start) - scriptLen(word)
        }
        return max(hs.count, budget)
    }

    private static func sentenceEnds(_ s: ArraySlice<Unicode.Scalar>) -> Int {
        s.reduce(0) { $0 + ("。？！?!".unicodeScalars.contains($1) ? 1 : 0) }
    }

    /// A part of the guarded text: text of the plain decode, or text of the boosted one in its place.
    private enum Part {
        case plain(Range<Int>)
        case boosted(Range<Int>, over: Range<Int>)
    }

    /// `boosted` where it agrees with `plain` or makes a bounded whole-word edit containing a
    /// listed word; elsewhere `plain`. Decides all-or-nothing per found word so partial edits
    /// never mix both decodes.
    static func guarded(plain: String, boosted: String, vocabulary: Vocabulary) -> String {
        guarded(plain: TimedLine(untimed: plain), boosted: TimedLine(untimed: boosted), vocabulary: vocabulary).string
    }

    /// The same with times. Text of `boosted` takes the time of the plain text it stands for. Where
    /// the plain decode wrote nothing, it takes its own time, no earlier than what is before it
    /// (`settled`: the end of what came before `plain`) and no later than what is after it.
    static func guarded(plain: TimedLine, boosted: TimedLine, vocabulary: Vocabulary, settled: Double = 0) -> TimedLine {
        let a = plain.letters, b = boosted.letters
        var out = TimedLine()
        for part in parts(plain: plain.scalars, boosted: boosted.scalars, found: vocabulary.find(boosted.string), vocabulary: vocabulary) {
            switch part {
            case .plain(let range):
                out.append(a[range])
            case .boosted(let range, let over):
                guard !range.isEmpty else { continue }
                var start: Double, end: Double
                if over.isEmpty {
                    let before = over.lowerBound > 0 ? a[over.lowerBound - 1].end : settled
                    let after = over.upperBound < a.count ? a[over.upperBound].start : .infinity
                    start = min(max(b[range.lowerBound].start, before), after)
                    end = min(max(b[range.upperBound - 1].end, start), after)
                } else {
                    (start, end) = (a[over.lowerBound].start, a[over.upperBound - 1].end)
                }
                out.append(b[range].map(\.scalar), from: start, to: end) { b[range.lowerBound + $0].source }
            }
        }
        return out
    }

    private static func parts(
        plain a: [Unicode.Scalar], boosted b: [Unicode.Scalar],
        found: [(start: Int, end: Int, written: String)], vocabulary: Vocabulary
    ) -> [Part] {
        let ops = SequenceMatcher(a, b).opcodes()
        var intervals: [(lo: Int, hi: Int, spans: [(start: Int, end: Int, written: String)])] = []
        for f in found {
            var lo = -1, hi = -1
            for (k, op) in ops.enumerated() {
                let touches =
                    ((op.tag == .replace || op.tag == .insert) && f.start < op.j2 && f.end > op.j1)
                    || (op.tag == .delete && f.start < op.j1 && op.j1 < f.end)
                    || (op.tag == .delete && (op.i2 - op.i1) <= 1 && (op.j1 == f.start || op.j1 == f.end))
                if touches {
                    if lo < 0 { lo = k }
                    hi = k
                }
            }
            if lo >= 0 { intervals.append((lo, hi, [f])) }
        }
        intervals.sort { $0.lo < $1.lo }
        var merged: [(lo: Int, hi: Int, spans: [(start: Int, end: Int, written: String)])] = []
        for item in intervals {
            if !merged.isEmpty && item.lo <= merged[merged.count - 1].hi {
                merged[merged.count - 1].hi = max(merged[merged.count - 1].hi, item.hi)
                merged[merged.count - 1].spans.append(contentsOf: item.spans)
            } else {
                merged.append(item)
            }
        }
        var byStart: [Int: (hi: Int, spans: [(start: Int, end: Int, written: String)])] = [:]
        for m in merged { byStart[m.lo] = (m.hi, m.spans) }
        var out: [Part] = []
        var k = 0
        while k < ops.count {
            if let group = byStart[k] {
                let i1 = ops[k].i1, i2 = ops[group.hi].i2
                let j1 = ops[k].j1, j2 = ops[group.hi].j2
                let ps = a[i1..<i2], hs = b[j1..<j2]
                let crossPunct = hasInteriorPunct(ps) && !hs.contains(where: { guardPunct.contains($0) })
                let pureWholeInsert =
                    i1 == i2 && (j2 - j1) > guardMaxWholeInsert
                    && group.spans.contains(where: { $0.start >= j1 && $0.end <= j2 })
                let tooMuchBoost = (hs.count - scriptLen(ps)) > guardMaxExtraBoost
                let budget = spokenLenBudget(hs, readingsByWritten: vocabulary.readingsByWritten, spans: group.spans)
                let tooMuchPlain = (ps.count - budget) > guardMaxExtraPlain
                let losesSentenceEnd = sentenceEnds(ps) > sentenceEnds(hs)
                if !crossPunct && !losesSentenceEnd && !pureWholeInsert && !tooMuchBoost && !tooMuchPlain {
                    let last = group.spans[group.spans.count - 1]
                    let endsWithWord = last.end <= j2 && b[last.end..<j2].allSatisfy(isSpace)
                    let kept = endsWithWord ? AfterWord.start(in: ps, after: last.written, readings: vocabulary.readingsByWritten) : i2
                    out.append(.boosted(j1..<(kept < i2 ? max(last.end, j1) : j2), over: i1..<kept))
                    if kept < i2 { out.append(.plain(kept..<i2)) }
                } else {
                    out.append(.plain(i1..<i2))
                }
                k = group.hi + 1
            } else {
                out.append(.plain(ops[k].i1..<ops[k].i2))  // where both agree, or an edit not for a listed word
                k += 1
            }
        }
        return out
    }

    /// The text of one audio from its two decodes, in the words' written forms: the plain
    /// one where boosting changed nothing or the audio has no speech (`speech`: see
    /// `hasSpeech`), else `guarded`.
    static func choose(plain: String, boosted: String, speech: Bool, vocabulary: Vocabulary) -> String {
        choose(plain: TimedLine(untimed: plain), boosted: TimedLine(untimed: boosted), speech: speech, vocabulary: vocabulary).string
    }

    /// The same with times (`settled`: see `guarded`).
    static func choose(
        plain: TimedLine, boosted: TimedLine, speech: Bool, vocabulary: Vocabulary, settled: Double = 0
    ) -> TimedLine {
        let line = boosted.scalars == plain.scalars || !speech
            ? plain : guarded(plain: plain, boosted: boosted, vocabulary: vocabulary, settled: settled)
        return vocabulary.format(line)
    }
}

/// The short words that follow a name. The boosted decode often says the end of a listed word over
/// one of them, so that it is missing there and looks like a part of what the word replaced.
private enum AfterWord {
    /// Each with its sound.
    private static let nouns = ["側": "ガワ", "内": "ナイ", "上": "ジョウ", "中": "チュウ", "用": "ヨウ", "外": "ガイ", "間": "カン", "前": "マエ", "後": "ゴ"]
    private static let particles = [
        "とか": "トカ", "から": "カラ", "まで": "マデ", "より": "ヨリ", "って": "ッテ", "では": "デワ", "には": "ニワ", "とは": "トワ", "でも": "デモ", "にも": "ニモ",
        "の": "ノ", "に": "ニ", "で": "デ", "を": "オ", "は": "ワ", "が": "ガ", "も": "モ", "と": "ト", "へ": "エ", "や": "ヤ",
    ]

    /// Where the short words at the end of `plain` start, which stay after `written`; the end of
    /// `plain` when there are none, or when the word itself may end in that sound.
    static func start(in plain: ArraySlice<Unicode.Scalar>, after written: String, readings: [String: [String]]) -> Int {
        let sounds = ((readings[written] ?? []) + [written]).map(sound)
        var start = plain.endIndex
        for list in [particles, nouns] {
            let left = String(String.UnicodeScalarView(plain[..<start]))
            guard let word = list.keys.filter(left.hasSuffix).max(by: { $0.count < $1.count }),
                  !sounds.contains(where: { $0.hasSuffix(list[word]!) }) else { continue }
            start -= word.unicodeScalars.count
        }
        return start
    }

    private static func sound(_ reading: String) -> String {
        let kana = String(String.UnicodeScalarView(reading.unicodeScalars.map {
            (0x3041...0x3096).contains($0.value) ? Unicode.Scalar($0.value + 0x60)! : $0
        }))
        return kana.replacingOccurrences(of: "ー", with: "")
    }
}

/// Monotonic streaming guard matching `haas_asr.boosting.StreamGuard`.
final class StreamGuard {
    private static let agreed = 3
    private let vocabulary: Vocabulary
    /// What is settled so far. It only grows.
    private(set) var line = TimedLine()
    var text: String { line.string }
    private var settledPlain = 0
    private var settledBoosted = 0
    private var settledEnd = 0.0

    init(vocabulary: Vocabulary) {
        self.vocabulary = vocabulary
    }

    @discardableResult
    func update(plain: TimedLine, boosted: TimedLine, speech: Bool) -> String {
        let rp = plain.letters.dropFirst(settledPlain), rb = boosted.letters.dropFirst(settledBoosted)
        if let (cp, cb) = settledCut(rp.map(\.scalar), rb.map(\.scalar)) {
            settle(rp.prefix(cp), rb.prefix(cb), speech: speech)
        }
        return text
    }

    @discardableResult
    func finish(plain: TimedLine, boosted: TimedLine, speech: Bool) -> String {
        settle(plain.letters.dropFirst(settledPlain), boosted.letters.dropFirst(settledBoosted), speech: speech)
        return text
    }

    private func settle(_ plain: ArraySlice<TimedLine.Letter>, _ boosted: ArraySlice<TimedLine.Letter>, speech: Bool) {
        line.append(BoostingGuard.choose(plain: TimedLine(plain), boosted: TimedLine(boosted), speech: speech,
                                         vocabulary: vocabulary, settled: settledEnd).letters)
        settledPlain += plain.count
        settledBoosted += boosted.count
        settledEnd = max(settledEnd, line.letters.last?.end ?? 0)
    }

    private func openFrom(_ scalars: [Unicode.Scalar], _ string: String) -> Int {
        var limit = vocabulary.unfinished(string)
        if let half = scalars.firstIndex(of: "\u{FFFD}"), half < limit { limit = half }
        return limit
    }

    private func settledCut(_ rp: [Unicode.Scalar], _ rb: [Unicode.Scalar]) -> (Int, Int)? {
        let rps = String(String.UnicodeScalarView(rp))
        let rbs = String(String.UnicodeScalarView(rb))
        let texts = [rp, rb]
        let limits = [openFrom(rp, rps), openFrom(rb, rbs)]
        let spans = [vocabulary.find(rps), vocabulary.find(rbs)]

        func before(_ pos: Int, side: Int) -> Int {
            var p = min(pos, limits[side])
            while true {
                var moved = wordRunStart(texts[side], at: p)
                if let match = spans[side].first(where: { $0.start < moved && moved < $0.end }) {
                    moved = match.start
                }
                if moved == p { return p }
                p = moved
            }
        }

        for (i, j, size) in SequenceMatcher(rp, rb).matchingBlocks().reversed() {
            if (i > 0 || j > 0) && size < Self.agreed { continue }
            var end = j + size
            while true {
                let b1 = before(end, side: 1)
                if b1 < j { end = j; break }
                let b0 = before(i + (b1 - j), side: 0)
                if b0 < i { end = j; break }
                let moved = (b0 - i) + j
                if moved == end { break }
                end = moved
            }
            if end > j { return (i + end - j, end) }
        }
        return nil
    }
}

/// Python's `difflib.SequenceMatcher(None, a, b, autojunk=False)`: its matching blocks and
/// opcodes, the same algorithm, so the same edits.
struct SequenceMatcher<T: Hashable> {
    enum Tag { case replace, delete, insert, equal }
    struct Opcode { let tag: Tag; let i1, i2, j1, j2: Int }

    private let a: [T], b: [T]
    private let b2j: [T: [Int]]

    init(_ a: [T], _ b: [T]) {
        self.a = a
        self.b = b
        var b2j: [T: [Int]] = [:]
        for (j, x) in b.enumerated() { b2j[x, default: []].append(j) }
        self.b2j = b2j
    }

    func longestMatch(_ alo: Int, _ ahi: Int, _ blo: Int, _ bhi: Int) -> (i: Int, j: Int, k: Int) {
        var besti = alo, bestj = blo, bestsize = 0
        var j2len: [Int: Int] = [:]
        for i in alo..<max(alo, ahi) {
            var newj2len: [Int: Int] = [:]
            for j in b2j[a[i]] ?? [] {
                if j < blo { continue }
                if j >= bhi { break }
                let k = (j2len[j - 1] ?? 0) + 1
                newj2len[j] = k
                if k > bestsize { (besti, bestj, bestsize) = (i - k + 1, j - k + 1, k) }
            }
            j2len = newj2len
        }
        while besti > alo, bestj > blo, a[besti - 1] == b[bestj - 1] {
            besti -= 1; bestj -= 1; bestsize += 1
        }
        while besti + bestsize < ahi, bestj + bestsize < bhi, a[besti + bestsize] == b[bestj + bestsize] {
            bestsize += 1
        }
        return (besti, bestj, bestsize)
    }

    func matchingBlocks() -> [(i: Int, j: Int, k: Int)] {
        var queue = [(0, a.count, 0, b.count)]
        var blocks: [(i: Int, j: Int, k: Int)] = []
        while let (alo, ahi, blo, bhi) = queue.popLast() {
            let m = longestMatch(alo, ahi, blo, bhi)
            guard m.k > 0 else { continue }
            blocks.append(m)
            if alo < m.i && blo < m.j { queue.append((alo, m.i, blo, m.j)) }
            if m.i + m.k < ahi && m.j + m.k < bhi { queue.append((m.i + m.k, ahi, m.j + m.k, bhi)) }
        }
        blocks.sort { ($0.i, $0.j, $0.k) < ($1.i, $1.j, $1.k) }
        var collapsed: [(i: Int, j: Int, k: Int)] = []
        var (i1, j1, k1) = (0, 0, 0)
        for (i2, j2, k2) in blocks {
            if i1 + k1 == i2 && j1 + k1 == j2 {
                k1 += k2
            } else {
                if k1 > 0 { collapsed.append((i1, j1, k1)) }
                (i1, j1, k1) = (i2, j2, k2)
            }
        }
        if k1 > 0 { collapsed.append((i1, j1, k1)) }
        collapsed.append((a.count, b.count, 0))
        return collapsed
    }

    func opcodes() -> [Opcode] {
        var i = 0, j = 0
        var answer: [Opcode] = []
        for (ai, bj, size) in matchingBlocks() {
            let tag: Tag? = i < ai && j < bj ? .replace : i < ai ? .delete : j < bj ? .insert : nil
            if let tag { answer.append(Opcode(tag: tag, i1: i, i2: ai, j1: j, j2: bj)) }
            (i, j) = (ai + size, bj + size)
            if size > 0 { answer.append(Opcode(tag: .equal, i1: ai, i2: i, j1: bj, j2: j)) }
        }
        return answer
    }
}
