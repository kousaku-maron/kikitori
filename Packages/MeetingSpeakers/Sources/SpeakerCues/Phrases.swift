/// Cuts Japanese text into words, in order. Signs and spaces may be left out.
public typealias WordDivider = @Sendable (String) -> [String]

/// Which words of a Japanese sentence hang on the one before: nobody else says 「です」 of 「机です」.
/// The transcriber's own pieces are no words. They end anywhere, also inside one.
struct Phrases {
    enum Link { case startsPhrase, hangsOnWordBefore, insideWord }

    /// Where each word starts in the text, and whether it hangs on the one before.
    private let starts: [Int: Link]

    init(_ text: [Character], words: [String]) {
        var starts: [Int: Link] = [:]
        var end = 0
        var before = ""
        for word in words {
            let letters = Array(word)
            guard !letters.isEmpty, let at = Self.find(letters, in: text, from: end) else { continue }
            let hangs = at == end && at > 0 && Self.hangs(word, on: before)
            starts[at] = hangs ? .hangsOnWordBefore : .startsPhrase
            (end, before) = (at + letters.count, word)
        }
        self.starts = starts
    }

    func link(at offset: Int) -> Link { starts[offset] ?? .insideWord }

    private static func find(_ word: [Character], in text: [Character], from start: Int) -> Int? {
        guard text.count >= word.count, start <= text.count - word.count else { return nil }
        return (start...(text.count - word.count)).first { text[$0..<($0 + word.count)].elementsEqual(word) }
    }

    private static func hangs(_ word: String, on before: String) -> Bool {
        if replies.contains(before) { return false }
        if particles.contains(word) || endings.contains(word) || suffixes.contains(word) { return true }
        if helpers.contains(word) { return ["て", "で"].contains { before.hasSuffix($0) } }
        if prefixes.contains(before) { return true }
        return counters.contains(word) && before.last?.isNumber == true
    }

    private static let particles: Set = [
        "が", "を", "に", "へ", "と", "で", "や", "の", "は", "も", "か", "な", "ね", "よ", "わ", "ぞ", "さ", "ば", "て", "し",
        "から", "まで", "より", "だけ", "しか", "ばかり", "ほど", "くらい", "ぐらい", "など", "なんて", "とか", "って", "でも",
        "けど", "けれど", "けども", "けれども", "ので", "のに", "ながら", "たり", "だり", "てっ", "つつ", "かな", "かね", "よね", "もん", "もの",
        "という", "といった", "として", "について", "による", "によって",
    ]
    /// The rest of a verb or of an adjective, and what makes a sentence of a noun.
    private static let endings: Set = [
        "だ", "だっ", "だろ", "だろう", "です", "でし", "でしょ", "でしょう", "ます", "まし", "ませ", "ましょう", "た", "たら", "たい", "たく", "たかっ",
        "ない", "なかっ", "なく", "なけれ", "ん", "ぬ", "ず", "う", "よう", "らしい", "らしく", "みたい", "れ", "れる", "られ", "られる",
        "せ", "せる", "させ", "させる", "ちゃ", "ちゃっ", "ちゃう", "じゃ", "っす", "なら", "すぎ", "すぎる", "しれ", "ござい",
        "し", "する", "すれ", "さ", "でき", "できる", "いう", "いっ", "てる", "てい", "でる",
    ]
    /// Whole on their own, so what comes after them may be somebody else's.
    private static let replies: Set = ["はい", "はあ", "うん", "ええ", "ああ", "あ", "え", "おお", "へえ", "ほう", "いや", "いいえ", "なるほど", "了解", "オッケー", "ok"]
    private static let suffixes: Set = ["さん", "ちゃん", "くん", "君", "様", "さま", "たち", "達", "ら", "辺", "的", "側"]
    /// Verbs of their own, but not after 「て」: 「見ています」.
    private static let helpers: Set = [
        "い", "いる", "います", "おき", "おく", "おり", "おる", "くる", "き", "いく", "いっ", "いき", "み", "みる", "しまう", "しまっ", "しまい", "ある", "あり", "あっ",
        "くれ", "くれる", "もらう", "もらっ", "もらい", "もらえ", "いただき", "いただく", "いただい", "いただけ", "ください", "下さい", "ほしい", "欲しい",
    ]
    private static let prefixes: Set = ["お", "ご"]
    private static let counters: Set = [
        "回", "円", "日", "月", "年", "時", "分", "秒", "人", "個", "枚", "件", "本", "つ", "番", "割", "倍", "万", "千", "億", "歳", "週", "度", "階", "台", "点",
    ]
}
