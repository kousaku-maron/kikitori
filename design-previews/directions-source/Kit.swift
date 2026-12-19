// Draws the pictures of the design directions. Throwaway: the app does not use this code.
// Run ./render.sh. Every name, title, and sentence is made up.
import AppKit
import SwiftUI

extension Color {
    init(_ hex: UInt32, _ alpha: Double = 1) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

/// One direction in one appearance. Text colors are solid so that their contrast can be checked.
struct Palette {
    let dark: Bool
    let window, panel, raised, fill, hover: UInt32
    let ink, second, faint: UInt32
    let line: Double
    let strong, onStrong: UInt32
    let record: UInt32 = 0xFF2D3F

    var hairline: Color { dark ? .white.opacity(line) : .black.opacity(line) }
}

func contrast(_ a: UInt32, _ b: UInt32) -> Double {
    func luminance(_ hex: UInt32) -> Double {
        let c = [hex >> 16 & 0xFF, hex >> 8 & 0xFF, hex & 0xFF].map { v -> Double in
            let s = Double(v) / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
    }
    let (x, y) = (luminance(a), luminance(b))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

struct Line: Identifiable {
    let id: Int
    let who, time, text: String
    var isMe: Bool { who == "自分" }
}

struct Meeting: Identifiable {
    let title, time, length, excerpt, folder: String
    let people: [String]
    var id: String { title }
}

enum Sample {
    static let title = "リリース準備の打ち合わせ"
    static let hanako = "佐藤 花子", ken = "Tanaka Ken"
    static let lines: [Line] = [
        ("佐藤 花子", "00:12", "おはようございます。今日は来月のリリースの段取りを確認させてください。"),
        ("自分", "00:19", "はい、お願いします。先に、テストの進み具合から共有しますね。画面まわりは八割ほど終わっていて、残りは設定画面と書き出しの確認です。"),
        ("Tanaka Ken", "00:48", "ありがとうございます。書き出しは、大きい会議でも時間がかからないか見ておきたいです。"),
        ("自分", "01:03", "了解です。長めのサンプルで測って、金曜までに数字をお送りします。"),
        ("佐藤 花子", "01:20", "助かります。それと、案内のメールは水曜に出す予定で進めています。文面は共有フォルダに置いたので、火曜の15時までに、気になるところがあれば教えてください。"),
        ("自分", "01:41", "今日の午後に読んでおきます。"),
        ("Tanaka Ken", "01:47", "サポートの窓口にも、同じ日に知らせておいたほうがよさそうですね。"),
        ("佐藤 花子", "01:52", "たしかに。火曜の夕方に、こちらから一度まとめて共有します。"),
        ("自分", "02:03", "お願いします。窓口からの質問は、僕のほうで受けます。"),
        ("Tanaka Ken", "02:10", "助かります。返事に迷いそうなものは、先に言い回しをそろえておきたいです。"),
    ].enumerated().map { Line(id: $0.offset, who: $0.element.0, time: $0.element.1, text: $0.element.2) }
    static let live = Line(id: 99, who: "佐藤 花子", time: "02:21", text: "そうですね。では、よくある質問を先にまとめて、窓口の方と")

    static let days: [(day: String, date: String, meetings: [Meeting])] = [
        ("今日", "12月18日 金曜日", [
            Meeting(title: "新機能のアイデア出し", time: "14:00", length: "28分", excerpt: "まずは小さく試して、反応を見てから広げる形がよさそうです。", folder: "未分類", people: [hanako]),
            Meeting(title: title, time: "10:15", length: "42分", excerpt: "案内のメールは水曜に出す予定で進めています。", folder: "週次定例", people: [hanako, ken]),
        ]),
        ("昨日", "12月17日 木曜日", [
            Meeting(title: "デザインの方向を決める会", time: "16:00", length: "35分", excerpt: "一覧は、開いた瞬間に今日の予定が分かるようにしたいです。", folder: "未分類", people: [ken]),
            Meeting(title: "週次定例", time: "9:30", length: "1時間5分", excerpt: "先週の宿題から順に確認していきましょう。", folder: "週次定例", people: [hanako, ken]),
        ]),
        ("12月15日", "火曜日", [
            Meeting(title: "問い合わせ対応の見直し", time: "13:00", length: "27分", excerpt: "返信の型を三つに絞ると、迷う時間が減ると思います。", folder: "週次定例", people: [ken]),
            Meeting(title: "採用の進め方", time: "11:00", length: "18分", excerpt: "面談の前に、聞きたいことを一枚にまとめておきます。", folder: "採用", people: [hanako]),
        ]),
    ]
    static let folders = [("すべての会議", 6), ("未分類", 2), ("週次定例", 3), ("採用", 1)]
}

extension View {
    /// Sans text: SF Pro, with Hiragino Sans for Japanese. `leading` is the space between lines.
    func t(_ size: CGFloat, _ weight: Font.Weight = .regular, _ color: UInt32, leading: CGFloat = 0) -> some View {
        font(.system(size: size, weight: weight)).foregroundStyle(Color(color)).lineSpacing(leading)
    }
}

/// New York for Latin and digits, Hiragino Mincho for Japanese. Both ship with macOS.
func serif(_ size: CGFloat) -> Font {
    let base = NSFont.systemFont(ofSize: size, weight: .medium).fontDescriptor.withDesign(.serif)!
    let mincho = NSFontDescriptor(name: "HiraMinProN-W6", size: size)
    return Font(NSFont(descriptor: base.addingAttributes([.cascadeList: [mincho]]), size: size)!)
}

struct Lights: View {
    var body: some View {
        HStack(spacing: 8) {
            ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) { Circle().fill(Color($0)).frame(width: 12, height: 12) }
        }
    }
}

/// The words being heard right now, with a thin red cursor.
func heard(_ text: String, _ color: UInt32) -> Text { Text(text) + Text("▏").foregroundColor(Color(color)) }

/// A short level meter. `seed` varies the shape; `quiet` flattens it.
struct Wave: View {
    let color: Color
    var bars = 12
    var seed = 1.0
    var height: CGFloat = 16
    var quiet = false
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<bars, id: \.self) { i in
                let x = abs(sin(Double(i) * 1.7 + seed) * cos(Double(i) * 0.6 + seed * 2))
                Capsule().fill(color).frame(width: 2, height: quiet ? 2 : max(3, height * x))
            }
        }.frame(height: height)
    }
}

struct Switch: View {
    let on: Bool
    let tint, off: Color
    var knob: Color = .white
    var body: some View {
        Capsule().fill(on ? tint : off).frame(width: 36, height: 22)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(on ? knob : .white).padding(2.5).shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
            }
    }
}

func icon(_ name: String, _ size: CGFloat, _ color: UInt32, _ weight: Font.Weight = .regular) -> some View {
    Image(systemName: name).font(.system(size: size, weight: weight)).foregroundStyle(Color(color))
}

/// A window on a desk: rounded, with a fine edge and one soft shadow.
struct Desk<Content: View>: View {
    let palette: Palette
    let size: CGSize
    var desk: UInt32
    @ViewBuilder let content: Content
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content.frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(Color(palette.window)).clipShape(shape)
            .overlay(shape.strokeBorder(palette.dark ? .white.opacity(0.12) : .black.opacity(0.1), lineWidth: 0.5))
            .background(shape.fill(Color(palette.window)).shadow(color: .black.opacity(palette.dark ? 0.55 : 0.18), radius: 28, y: 14))
            .padding(48).background(Color(desk))
    }
}
