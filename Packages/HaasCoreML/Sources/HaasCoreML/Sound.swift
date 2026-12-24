// Added by kikitori: how a text sounds, for SoundMatcher.
import Foundation

/// The sound of a text as a row of katakana letters, without 「ー」 and 「ッ」, which the model puts in and
/// leaves out freely. A letter is its place in the katakana block.
enum Sound {
    struct Word {
        enum Script { case japanese, foreign, other }
        /// In Unicode scalar offsets.
        var range: Range<Int>
        /// Each way it may be said; empty for signs and numbers.
        var sounds: [[UInt8]]
        /// Katakana and Latin letters are foreign, hiragana and kanji Japanese.
        var script: Script
        var isKana: Bool
    }

    static func isKana(_ text: String) -> Bool { !text.isEmpty && text.unicodeScalars.allSatisfy { (0x3040...0x30FF).contains($0.value) } }

    static func of(_ kana: String) -> [UInt8] {
        kana.unicodeScalars.compactMap { scalar in
            var value = scalar.value
            if (0x3041...0x3096).contains(value) { value += 0x60 }
            guard (0x30A1...0x30FA).contains(value) else { return nil }
            switch Unicode.Scalar(value)! {
            case "ッ": return nil
            case "ヂ": return letter("ジ")
            case "ヅ": return letter("ズ")
            case "ヲ": return letter("オ")
            default: return UInt8(value - first)
            }
        }
    }

    /// The words of `text` as macOS divides them, with the readings of its dictionary.
    static func words(of text: String) -> [Word] {
        let length = text.utf16.count
        guard let tokenizer = CFStringTokenizerCreate(nil, text as CFString, CFRange(location: 0, length: length),
                                                      kCFStringTokenizerUnitWord, Locale(identifier: "ja_JP") as CFLocale) else { return [] }
        let scalars = Array(text.unicodeScalars)
        var offsets: [Int] = []  // of the scalar at each UTF-16 offset
        for (i, scalar) in scalars.enumerated() { offsets += [Int](repeating: i, count: UTF16.width(scalar)) }
        offsets.append(scalars.count)
        var words: [Word] = []
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let range = offsets[token.location]..<offsets[token.location + token.length]
            let word = String(String.UnicodeScalarView(scalars[range]))
            if isKana(word) {
                let isJapanese = word.unicodeScalars.contains { (0x3040...0x309F).contains($0.value) }
                words.append(Word(range: range, sounds: [of(word)], script: isJapanese ? .japanese : .foreign, isKana: true))
            } else if word.unicodeScalars.allSatisfy({ $0.isASCII && $0.properties.isAlphabetic }) {
                words.append(Word(range: range, sounds: English.readings(of: word.lowercased()).map(of), script: .foreign, isKana: false))
            } else if word.unicodeScalars.contains(where: { (0x3400...0x9FFF).contains($0.value) }),
                      let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String,
                      let kana = latin.applyingTransform(.latinToKatakana, reverse: false) {
                words.append(Word(range: range, sounds: [of(kana)], script: .japanese, isKana: false))
            } else {
                words.append(Word(range: range, sounds: [], script: .other, isKana: false))
            }
        }
        return words
    }

    /// How many letters differ, in halves: letters that sound alike count half. Nil above `most`.
    static func distance(_ a: [UInt8], _ b: [UInt8], atMost most: Int) -> Int? {
        guard abs(a.count - b.count) * 2 <= most else { return nil }
        if most == 0 { return a == b ? 0 : nil }
        var row = (0...b.count).map { $0 * 2 }
        for (i, x) in a.enumerated() {
            var corner = row[0], least = (i + 1) * 2
            row[0] = least
            for (j, y) in b.enumerated() {
                let changed = corner + (x == y ? 0 : alike[Int(x) * width + Int(y)] ? 1 : 2)
                corner = row[j + 1]
                row[j + 1] = min(changed, corner + 2, row[j] + 2)
                least = min(least, row[j + 1])
            }
            if least > most { return nil }
        }
        return row[b.count] <= most ? row[b.count] : nil
    }

    private static let first: UInt32 = 0x30A1
    private static let width = 0x30FA - 0x30A1 + 1
    private static func letter(_ scalar: Unicode.Scalar) -> UInt8 { UInt8(scalar.value - first) }

    /// Pairs the model often takes for each other: small and large, with and without voice, and neighbours in the mouth.
    private static let alike: [Bool] = {
        let pairs = """
            ァア ィイ ゥウ ェエ ォオ ャヤ ュユ ョヨ ヮワ カガ キギ クグ ケゲ コゴ サザ シジ スズ セゼ ソゾ タダ チジ ツズ テデ トド \
            ハバ バパ ヒビ ビピ フブ ブプ ヘベ ベペ ホボ ボポ ハフ ズジ スシ シチ ビウ キピ プピ クプ イエ ィエ イェ ウイ ウオ ゥオ ムン ヌン ムブ ミニ ヌム
            """
        var alike = [Bool](repeating: false, count: width * width)
        for pair in pairs.split(separator: " ") {
            let (a, b) = (Int(letter(pair.unicodeScalars.first!)), Int(letter(pair.unicodeScalars.last!)))
            alike[a * width + b] = true
            alike[b * width + a] = true
        }
        return alike
    }()
}

/// A guess at how an English word is said in Japanese. The model writes unknown names in Latin letters too.
private enum English {
    static func readings(of word: String) -> [String] {
        // A short one may be spelled out, as in 「aws」.
        word.count <= 4 ? [spoken(word), word.map { names[$0]! }.joined()] : [spoken(word)]
    }

    private static func spoken(_ word: String) -> String {
        var sounds = word
        for (spelling, sound) in [("th", "z"), ("sh", "S"), ("ch", "C"), ("ph", "f"), ("ck", "k"), ("qu", "kw"), ("oo", "u"), ("ee", "i"), ("ea", "i"), ("ou", "au"),
                                  ("ow", "au"), ("ai", "ei"), ("ay", "ei"), ("oa", "o"), ("x", "kus"), ("l", "r"), ("v", "b"), ("c", "k"), ("q", "k")] {
            sounds = sounds.replacingOccurrences(of: spelling, with: sound)
        }
        if sounds.hasSuffix("fy") || sounds.hasSuffix("fi") { sounds = sounds.dropLast() + "ai" }  // -ify, wifi
        if sounds.hasSuffix("y") { sounds = sounds.dropLast() + "i" }
        if sounds.count > 3, sounds.hasSuffix("e") { sounds.removeLast() }
        let letters = Array(sounds)
        var kana = "", i = 0
        while i < letters.count {
            defer { i += 1 }
            let next = i + 1 < letters.count ? letters[i + 1] : nil
            if let vowel = vowels.firstIndex(of: letters[i]) {
                kana += ["ア", "イ", "ウ", "エ", "オ"][vowel]
            } else if let row = rows[letters[i]], next != letters[i] {
                if let vowel = next.flatMap(vowels.firstIndex) {
                    kana += row[vowel]
                    i += 1
                } else {
                    kana += letters[i] == "n" || (letters[i] == "m" && next != nil) ? "ン" : "td".contains(letters[i]) ? row[4] : row[2]
                }
            }
        }
        return kana
    }

    private static let vowels: [Character] = ["a", "i", "u", "e", "o"]
    private static let rows: [Character: [String]] = [
        "k": ["カ", "キ", "ク", "ケ", "コ"], "s": ["サ", "シ", "ス", "セ", "ソ"], "t": ["タ", "ティ", "ツ", "テ", "ト"], "n": ["ナ", "ニ", "ヌ", "ネ", "ノ"],
        "h": ["ハ", "ヒ", "フ", "ヘ", "ホ"], "m": ["マ", "ミ", "ム", "メ", "モ"], "y": ["ヤ", "イ", "ユ", "イエ", "ヨ"], "r": ["ラ", "リ", "ル", "レ", "ロ"],
        "w": ["ワ", "ウィ", "ウ", "ウェ", "ウォ"], "g": ["ガ", "ギ", "グ", "ゲ", "ゴ"], "z": ["ザ", "ジ", "ズ", "ゼ", "ゾ"], "d": ["ダ", "ディ", "ドゥ", "デ", "ド"],
        "b": ["バ", "ビ", "ブ", "ベ", "ボ"], "p": ["パ", "ピ", "プ", "ペ", "ポ"], "f": ["ファ", "フィ", "フ", "フェ", "フォ"], "j": ["ジャ", "ジ", "ジュ", "ジェ", "ジョ"],
        "S": ["シャ", "シ", "シュ", "シェ", "ショ"], "C": ["チャ", "チ", "チュ", "チェ", "チョ"],
    ]
    private static let names: [Character: String] = [
        "a": "エー", "b": "ビー", "c": "シー", "d": "ディー", "e": "イー", "f": "エフ", "g": "ジー", "h": "エイチ", "i": "アイ", "j": "ジェー", "k": "ケー", "l": "エル", "m": "エム",
        "n": "エヌ", "o": "オー", "p": "ピー", "q": "キュー", "r": "アール", "s": "エス", "t": "ティー", "u": "ユー", "v": "ブイ", "w": "ダブリュー", "x": "エックス", "y": "ワイ", "z": "ゼット",
    ]
}
