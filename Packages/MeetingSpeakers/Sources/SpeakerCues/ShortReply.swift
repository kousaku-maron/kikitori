/// The short words that people say while somebody else goes on talking.
enum ShortReply {
    /// They only show that somebody listens, so they may stand below the bubble they fell into.
    private static let listening = [
        "はい", "はあ", "うん", "ええ", "ああ", "あ", "え", "おお", "へえ", "へー", "ほう", "うーん", "そう", "そっか", "そうか",
        "そうです", "そうですね", "そうなんですね", "そうなんだ", "なるほど", "なるほどですね", "なるほどね", "確かに", "たしかに",
        "了解", "了解です", "わかりました", "分かりました", "承知しました", "承知です", "オッケー", "オッケーです", "ok",
    ]
    /// These say something, but they are replies as well.
    private static let answers = ["いや", "いいえ", "大丈夫です", "お願いします", "すみません", "すいません", "ありがとうございます", "どうも"]

    /// Whether `text` is nothing but words that show somebody listens.
    static func isListening(_ text: String) -> Bool { isMade(text, of: listening) }

    /// Whether `text` is nothing but words that may be somebody else's.
    static func isReply(_ text: String) -> Bool { isMade(text, of: listening + answers) }

    private static func isMade(_ text: String, of words: [String]) -> Bool {
        let letters = Array(text.lowercased().filter { !$0.isPunctuation && !$0.isWhitespace && !$0.isSymbol })
        guard !letters.isEmpty else { return false }
        var ends: Set<Int> = [0]
        for at in letters.indices where ends.contains(at) {
            for word in words where letters[at...].starts(with: word) { ends.insert(at + word.count) }
        }
        return ends.contains(letters.count)
    }
}

/// How a piece of text ends.
enum Sentence {
    static func ends(_ text: String) -> Bool { text.last { !$0.isWhitespace }.map("。．？！?!".contains) ?? false }

    /// Whether `text` ends like a sentence, though without a mark, and `next` does not go on in it.
    static func isWhole(_ text: String, before next: String) -> Bool {
        let endings = ["です", "ます", "ました", "でした", "ません", "ください", "でしょう", "ましょう"]
        return endings.contains { ending in ["", "ね", "よ", "よね", "か", "かね"].contains { text.hasSuffix(ending + $0) } }
            && !["が", "けど", "けれど", "ので", "のに", "から", "し、", "って", "と", "よ", "ね", "か"].contains(where: next.hasPrefix)
    }

    /// Whether the next words are an answer. 「とか」 and the like end in か and ask nothing.
    static func asks(_ text: String) -> Bool {
        let marks = "。．、？！?!, "
        if let last = text.last(where: { !$0.isWhitespace }), "？?".contains(last) { return true }
        var words = text[...]
        while let last = words.last, marks.contains(last) || last.isWhitespace { words.removeLast() }
        if ["ですか", "ますか", "ましたか", "でしょうか", "ませんか"].contains(where: { words.hasSuffix($0) || words.hasSuffix($0 + "ね") }) { return true }
        guard ends(text), ["か", "かね", "かな", "っけ"].contains(where: words.hasSuffix) else { return false }
        return !["とか", "いうか", "なんか"].contains(where: words.hasSuffix)
    }
}
