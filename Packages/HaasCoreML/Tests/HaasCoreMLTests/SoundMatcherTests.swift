// Added by kikitori: a listed word is also found where the text only sounds like it.

import Foundation
import Testing

@testable import HaasCoreML

private func written(_ text: String, _ words: [(String, [String])]) throws -> String {
    SoundMatcher(try Vocabulary(words)).written([TimedPiece(text: text, start: 0, end: 1)]).map(\.text).joined()
}

private let names: [(String, [String])] = [("Norvexa", ["ノルベクサ"]), ("霧浜計画", ["キリハマケイカク"]), ("Zentofy", ["ゼントファイ"]), ("kikitori", ["キキトリ"]), ("OLTO", ["オルト"]), ("QRS", ["キューアールエス"])]

@Test func aWordIsFoundByItsSoundHoweverItIsSpelled() throws {
    #expect(try written("昨日、乗るべくさに送りました。", names) == "昨日、Norvexaに送りました。")
    #expect(try written("切浜計画とゼンドファイの話", names) == "霧浜計画とZentofyの話")
    #expect(try written("全土ファイ側で見ます", names) == "Zentofy側で見ます")
    #expect(try written("ゼントフィーでもqlsでも", names) == "ZentofyでもQRSでも")
}

@Test func everydayWordsStay() throws {
    for text in ["先週、聞き取り調査をしました。", "なるべく早く、ファイルを送ります。", "基本計画の話です。", "おるとは限りません。", "前と同じです。"] {
        #expect(try written(text, names) == text)
    }
    #expect(try written("ただいま、また、きっと、にも", [("TADA", ["タダ"]), ("MATA", ["マタ"]), ("KITTO", ["キット"]), ("NIMO", ["ニモ"])]) == "ただいま、また、きっと、にも")
}

@Test func aMatchIsOnePieceWithTheTimeOfWhatItReplaces() throws {
    let matcher = SoundMatcher(try Vocabulary(names))
    func pieces(_ late: Double) -> [TimedPiece] {
        [("は", 0, 1), ("全", 1, 2), ("土", 2, 3), ("ファイ", 3 + late, 4 + late), ("側", 4 + late, 5 + late)].map { TimedPiece(text: $0.0, start: $0.1, end: $0.2) }
    }
    #expect(matcher.written(pieces(0)).map { "\($0.text) \($0.start)-\($0.end)" } == ["は 0.0-1.0", "Zentofy 1.0-4.0", "側 4.0-5.0"])
    #expect(matcher.written(pieces(1.5)) == pieces(1.5))  // not across a pause
}
