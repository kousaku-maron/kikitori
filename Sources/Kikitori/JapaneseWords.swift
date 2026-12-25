import Foundation

/// The words of Japanese text as macOS divides them, on this Mac. Signs and spaces are left out.
enum JapaneseWords {
    @Sendable static func divide(_ text: String) -> [String] {
        let whole = CFRange(location: 0, length: text.utf16.count)
        guard let tokenizer = CFStringTokenizerCreate(nil, text as CFString, whole, kCFStringTokenizerUnitWord,
                                                      Locale(identifier: "ja_JP") as CFLocale) else { return [] }
        var words: [String] = []
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            words.append((text as NSString).substring(with: NSRange(location: token.location, length: token.length)))
        }
        return words
    }
}
