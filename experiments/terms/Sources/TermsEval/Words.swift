/// Made-up names and the names of public products, with how they are read. Each is spoken in the
/// test sentences.
let spokenTerms: [(written: String, reading: String)] = [
    ("Haas", "はーす"), ("Norvexa", "のるべくさ"), ("霧浜計画", "きりはまけいかく"), ("Lumitra", "るみとら"), ("雪椋", "ゆきむく"),
    ("kikitori", "ききとり"), ("Zenlith", "ぜんりす"), ("Quorela", "くおれら"), ("灯里野", "ひりの"), ("碧峰ライン", "へきほうらいん"),
    ("ことのは便", "ことのはびん"), ("MIRAX", "みらっくす"), ("Tomoshibi", "ともしび"), ("Fuvio", "ふーびお"), ("蒼鷺システム", "あおさぎしすてむ"),
    ("K-Loom", "けーるーむ"), ("SwiftUI", "すうぃふとゆーあい"), ("Kubernetes", "くばねてす"), ("Obsidian", "おぶしでぃあん"), ("Terraform", "てらふぉーむ"),
]

/// `%` is where a term is spoken.
let carriers = ["来週の会議で、%の予定を確認します。", "%はどうなりましたか。", "この資料は、%の担当の方に送りました。"]

/// Ordinary sentences without any term, many with words that sound like one.
let ordinary = [
    "私はまだ見ていません。", "ハンスさんが来るはずです。", "ハウスの掃除は終わりました。", "バスで行きますか、それとも電車ですか。",
    "先週、聞き取り調査をしました。", "音がよく聞き取りにくいです。", "全リストを送ってください。", "霧が濃いので、浜の計画は延期です。",
    "雪がむくむくと積もりました。", "ミラーを拭いてください。", "ミックスジュースを買いました。", "灯台の灯火が見えます。",
    "青いシステム手帳を使っています。", "ケーキとルームキーを受け取りました。", "寺のフォームを直します。", "おぶって歩くのは大変です。",
    "それは昨日の話です。", "はい、そうですね。", "今日は三十人が参加します。", "駐車場は使えません。",
    "予算は五百万円で、締め切りは金曜日です。", "もう一度、最初から説明してもらえますか。", "すみません、少し遅れます。", "ノートに書いておきます。",
    "速いユーザーから順に案内します。", "比率の計算が違っています。", "黒くなったら火を止めます。", "コードの葉が落ちました。",
    "光の角度を変えてみましょう。", "のるかそるかの勝負です。", "窓を開けてもいいですか。", "机と椅子を十台ずつ運びます。",
    "お昼は何を食べましたか。", "駅前の店は、来月閉まります。", "資料の三ページを見てください。", "それでお願いします。",
    "会議は二時からに変わりました。", "写真を二枚撮りました。", "明日の天気は晴れのようです。", "名簿は夕方に送ります。",
]

/// Names whose reading is also an everyday word or a part of one, for `--short`.
let shortTerms: [(written: String, reading: String)] = [("TADA", "ただ"), ("NIMO", "にも"), ("KITTO", "きっと"), ("NOMI", "のみ"), ("MATA", "また"), ("HAMA", "はま")]

/// Those everyday words, and none of the names.
let shortOrdinary = [
    "ただし、明日は休みです。", "ただいま確認しています。", "東京にも大阪にもあります。", "きっとうまくいきます。", "参加者のみに送ります。", "またあとで連絡します。",
    "私はまだ見ていません。", "それはまた別の話です。", "誰にも言っていません。", "ただの紙です。", "飲み物は、のみません。", "またの機会にしましょう。",
    "はまだらの模様です。", "にもかかわらず、続けました。", "きっと、もっと良くなります。", "これはまったく違います。",
]

/// More public names that a list could hold. Nobody says them in the sentences.
private let publicTerms: [(written: String, reading: String)] = [
    ("Docker", "どっかー"), ("GitHub", "ぎっとはぶ"), ("Figma", "ふぃぐま"), ("Notion", "のーしょん"), ("React", "りあくと"), ("Python", "ぱいそん"),
    ("Slack", "すらっく"), ("Zoom", "ずーむ"), ("Vercel", "ばーせる"), ("Rust", "らすと"), ("Linear", "りにあ"), ("Redis", "れでぃす"),
    ("PostgreSQL", "ぽすとぐれす"), ("Swift", "すうぃふと"), ("Kotlin", "ことりん"), ("Ruby", "るびー"), ("Rails", "れいるず"), ("Next.js", "ねくすとじぇいえす"),
    ("TypeScript", "たいぷすくりぷと"), ("Cloudflare", "くらうどふれあ"), ("AWS", "えーだぶりゅーえす"), ("Azure", "あじゅーる"), ("Lambda", "らむだ"), ("Sentry", "せんとりー"),
    ("Datadog", "でーたどっぐ"), ("Grafana", "ぐらふぁな"), ("Stripe", "すとらいぷ"), ("Shopify", "しょっぴふぁい"), ("Unity", "ゆにてぃ"), ("Blender", "ぶれんだー"),
]

/// `count` terms: the spoken ones first, then public names, then made-up ones, always the same.
func terms(_ count: Int) -> [(written: String, reading: String)] {
    var all = spokenTerms + publicTerms, state: UInt64 = 11
    func pick(_ n: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int(state >> 33) % n
    }
    let sounds: [(String, String)] = [
        ("ka", "か"), ("ri", "り"), ("no", "の"), ("mo", "も"), ("ta", "た"), ("sa", "さ"), ("ne", "ね"), ("ru", "る"), ("bi", "び"), ("zo", "ぞ"), ("pa", "ぱ"),
        ("ko", "こ"), ("shi", "し"), ("ra", "ら"), ("me", "め"), ("te", "て"), ("yu", "ゆ"), ("wa", "わ"), ("ho", "ほ"), ("do", "ど"), ("ki", "き"), ("na", "な"),
    ]
    while all.count < count {
        let parts = (0..<(3 + pick(3))).map { _ in sounds[pick(sounds.count)] }
        let written = parts.map(\.0).joined().capitalized
        if !all.contains(where: { $0.written == written }) { all.append((written, parts.map(\.1).joined())) }
    }
    return Array(all.prefix(count))
}
