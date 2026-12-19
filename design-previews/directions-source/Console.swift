import SwiftUI

/// B. Console: dense rows, keys shown in place, and an action bar along the bottom.
struct Console {
    let p: Palette
    static let light = Palette(dark: false, window: 0xF6F6F7, panel: 0xFFFFFF, raised: 0xFFFFFF, fill: 0xEDEDEF, hover: 0xF3F3F5,
                               ink: 0x17181A, second: 0x55575D, faint: 0x696B72, line: 0.08, strong: 0x17181A, onStrong: 0xFFFFFF)
    static let dark = Palette(dark: true, window: 0x09090A, panel: 0x111113, raised: 0x1A1A1D, fill: 0x1F1F23, hover: 0x18181B,
                              ink: 0xF2F2F4, second: 0xA9ABB2, faint: 0x868890, line: 0.07, strong: 0xF2F2F4, onStrong: 0x111113)
    static let size = CGSize(width: 1160, height: 740)
    var desk: UInt32 { p.dark ? 0x1B1B1E : 0xE3E3E7 }
    func tone(_ who: String) -> UInt32 {
        switch who {
        case Sample.hanako: p.dark ? 0x4DA3FF : 0x0062D6
        case Sample.ken: p.dark ? 0xFFA023 : 0xA85700
        default: p.ink
        }
    }

    func key(_ s: String) -> some View {
        Text(s).t(11, .medium, p.second).padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(p.fill)))
    }
    func hint(_ s: String, _ k: String) -> some View { HStack(spacing: 7) { Text(s).t(12, .medium, p.second); key(k) } }
    var rule: some View { Rectangle().fill(p.hairline).frame(height: 1) }

    func sidebar(selected: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Lights().frame(height: 46).padding(.leading, 8)
            HStack(spacing: 8) {
                Circle().fill(Color(p.record)).frame(width: 8, height: 8)
                Text("録音開始").t(13, .semibold, p.onStrong)
                Spacer()
                Text("space").t(11, .regular, p.dark ? 0x55575D : 0xB8BAC1)
            }.padding(.horizontal, 12).frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(p.strong))
                    .shadow(color: .black.opacity(p.dark ? 0.5 : 0.16), radius: 6, y: 3))
                .padding(.bottom, 12)
            item("magnifyingglass", "検索", AnyView(key("⌘F")))
            Text("フォルダ").t(11, .medium, p.faint).padding(.leading, 10).padding(.top, 18).padding(.bottom, 4)
            ForEach(Array(Sample.folders.enumerated()), id: \.offset) { i, f in
                item(i == 0 ? "tray.full" : i == 1 ? "tray" : "folder", f.0, AnyView(Text("\(f.1)").t(12, .regular, p.faint).monospacedDigit()), on: i == selected)
            }
            Spacer()
            item("gearshape", "設定", AnyView(key("⌘,")))
        }.padding(.horizontal, 10).padding(.bottom, 10).frame(width: 212)
    }
    func item(_ symbol: String, _ s: String, _ trailing: AnyView, on: Bool = false) -> some View {
        HStack(spacing: 9) {
            icon(symbol, 12, on ? p.ink : p.faint).frame(width: 16)
            Text(s).t(13, .medium, on ? p.ink : p.second); Spacer(); trailing
        }.padding(.leading, 10).padding(.trailing, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Color(p.fill) : .clear))
    }

    func frame(_ content: some View, bar: some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).clipped()
            rule
            bar.padding(.horizontal, 14).frame(height: 42)
        }.background(Color(p.panel)).clipShape(shape).overlay(shape.strokeBorder(p.hairline)).padding(8)
    }

    var list: some View {
        Desk(palette: p, size: Console.size, desk: desk) {
            HStack(spacing: 0) {
                sidebar(selected: 0)
                frame(VStack(alignment: .leading, spacing: 0) {
                    HStack { Text("すべての会議").t(13, .semibold, p.ink); Spacer(); icon("line.3.horizontal.decrease", 13, p.second) }
                        .padding(.horizontal, 20).frame(height: 46)
                    rule
                    ForEach(Sample.days, id: \.day) { day in
                        HStack(spacing: 8) { Text(day.day).t(12, .semibold, p.ink); Text(day.date).t(12, .regular, p.faint) }
                            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 6)
                        ForEach(day.meetings) { m in
                            let on = m.title == Sample.title
                            HStack(spacing: 14) {
                                Text(m.time).t(12, .regular, p.faint).monospacedDigit().frame(width: 38, alignment: .trailing)
                                Text(m.title).t(13, .medium, p.ink).fixedSize()
                                Text(m.excerpt).t(13, .regular, p.second).lineLimit(1)
                                Spacer(minLength: 12)
                                if m.folder != "未分類" {
                                    Text(m.folder).t(11, .medium, p.second).fixedSize().padding(.horizontal, 8).frame(height: 20)
                                        .overlay(Capsule().strokeBorder(p.hairline))
                                }
                                HStack(spacing: 4) { ForEach(m.people, id: \.self) { Circle().fill(Color(tone($0))).frame(width: 7, height: 7) } }.frame(width: 20)
                                Text(m.length).t(12, .regular, p.faint).monospacedDigit().frame(width: 66, alignment: .trailing)
                            }
                            .padding(.horizontal, 12).frame(height: 38)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Color(p.fill) : .clear))
                            .padding(.horizontal, 8)
                        }
                    }
                }, bar: HStack(spacing: 18) {
                    Text("6 件").t(12, .regular, p.faint); Spacer()
                    hint("開く", "↵"); hint("エクスポート", "⌘E"); hint("操作", "⌘K")
                })
            }
        }
    }

    func crumb(_ trailing: some View) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("週次定例").t(13, .regular, p.faint); icon("chevron.right", 9, p.faint, .medium)
                Text(Sample.title).t(13, .semibold, p.ink); Spacer(); trailing
            }.padding(.horizontal, 20).frame(height: 46)
            rule
        }
    }
    func turn(_ l: Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(l.time).t(12, .regular, p.faint).monospacedDigit().frame(width: 52, alignment: .leading)
            HStack(spacing: 8) {
                Circle().fill(Color(tone(l.who))).frame(width: 7, height: 7)
                Text(l.who).t(13, .semibold, p.ink)
            }.frame(width: 116, alignment: .leading)
            Text(l.text).t(14, .regular, p.ink, leading: 7.5).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    var detail: some View {
        Desk(palette: p, size: Console.size, desk: desk) {
            HStack(spacing: 0) {
                sidebar(selected: 2)
                frame(VStack(spacing: 0) {
                    crumb(HStack(spacing: 16) { icon("square.and.arrow.up", 13, p.second); icon("ellipsis", 13, p.second) })
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 18) { ForEach(Sample.lines) { turn($0) }; Spacer(minLength: 0) }
                            .padding(.horizontal, 24).padding(.top, 24).frame(maxWidth: .infinity, alignment: .leading)
                        Rectangle().fill(p.hairline).frame(width: 1)
                        VStack(alignment: .leading, spacing: 14) {
                            prop("日時", "12月18日 10:15"); prop("長さ", "42分"); prop("フォルダ", "週次定例"); prop("文字起こし", "Haas")
                            rule.padding(.vertical, 4)
                            Text("話している人").t(12, .medium, p.faint)
                            ForEach(["佐藤 花子", "Tanaka Ken", "自分"], id: \.self) { n in
                                HStack(spacing: 8) { Circle().fill(Color(tone(n))).frame(width: 7, height: 7); Text(n).t(13, .regular, p.ink) }
                            }
                            Spacer()
                        }.padding(20).frame(width: 224)
                    }
                }, bar: HStack(spacing: 18) {
                    hint("戻る", "esc"); Spacer(); hint("検索", "⌘F"); hint("エクスポート", "⌘E"); hint("操作", "⌘K")
                })
            }
        }
    }
    func prop(_ k: String, _ v: String) -> some View {
        HStack { Text(k).t(12, .regular, p.faint).frame(width: 72, alignment: .leading); Text(v).t(13, .regular, p.ink).monospacedDigit(); Spacer(minLength: 0) }
    }

    var recording: some View {
        Desk(palette: p, size: Console.size, desk: desk) {
            frame(VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Lights().padding(.trailing, 8)
                    Text(Sample.title).t(13, .semibold, p.ink); Spacer()
                }.padding(.horizontal, 16).frame(height: 46)
                rule
                VStack(alignment: .leading, spacing: 20) {
                    Spacer(minLength: 0)
                    ForEach(Sample.lines) { turn($0) }
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(Sample.live.time).t(12, .regular, p.faint).monospacedDigit().frame(width: 52, alignment: .leading)
                        HStack(spacing: 8) { Circle().fill(Color(tone(Sample.live.who))).frame(width: 7, height: 7); Text(Sample.live.who).t(13, .semibold, p.ink) }.frame(width: 116, alignment: .leading)
                        heard(Sample.live.text, p.record).t(14, .regular, p.ink)
                        Spacer(minLength: 0)
                    }.padding(.vertical, 12).padding(.horizontal, 14)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(p.hover))).padding(.horizontal, -14)
                }.frame(width: 820).padding(.bottom, 24)
            }, bar: HStack(spacing: 22) {
                HStack(spacing: 8) { Circle().fill(Color(p.record)).frame(width: 8, height: 8); Text("12:38").t(13, .semibold, p.ink).monospacedDigit() }
                HStack(spacing: 8) { Text("自分").t(12, .regular, p.faint); Wave(color: Color(p.faint), bars: 22, quiet: true) }
                HStack(spacing: 8) { Text("相手").t(12, .regular, p.faint); Wave(color: Color(p.ink), bars: 22, seed: 2) }
                Spacer()
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(p.record)).frame(width: 9, height: 9)
                    Text("停止").t(13, .semibold, p.onStrong)
                    Text("space").t(11, .regular, p.dark ? 0x55575D : 0xB8BAC1)
                }.padding(.horizontal, 12).frame(height: 30).background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(p.strong)))
            })
        }
    }

    func settings(haas: Bool) -> some View {
        Desk(palette: p, size: CGSize(width: 800, height: 560), desk: desk) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Lights().frame(height: 46).padding(.leading, 8)
                    item("waveform", "文字起こし", AnyView(EmptyView()), on: true)
                    item("person.2", "話している人", AnyView(EmptyView()))
                    item("textformat.size", "表示", AnyView(EmptyView()))
                    item("arrow.triangle.2.circlepath", "更新", AnyView(EmptyView()))
                    Spacer()
                }.padding(.horizontal, 10).frame(width: 190)
                frame(VStack(alignment: .leading, spacing: 0) {
                    Text("文字起こし").t(18, .semibold, p.ink).padding(.bottom, 20)
                    Text("モデル").t(12, .medium, p.faint).padding(.bottom, 8)
                    VStack(spacing: 2) {
                        model("Whisper large v3 turbo", "Groq　速い", on: !haas)
                        model("Whisper large v3", "Groq　正確", on: false)
                        model("Haas", "この Mac　音声を外に送らない", on: haas)
                    }.padding(.horizontal, -12)
                    rule.padding(.vertical, 18)
                    if haas {
                        HStack { Text("ダウンロード中").t(13, .medium, p.ink); Spacer(); Text("412 / 666 MB").t(12, .regular, p.faint).monospacedDigit(); hint("", "一時停止") }
                        Capsule().fill(Color(p.fill)).frame(height: 4).overlay(alignment: .leading) { Capsule().fill(Color(p.ink)).frame(width: 340) }.padding(.top, 12)
                    } else {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) { Text("API キー").t(13, .medium, p.ink); Text("キーチェーンに保存します。").t(12, .regular, p.faint) }
                            Spacer()
                            Text("••••••••••••••••").t(13, .regular, p.second).padding(.horizontal, 10).frame(width: 230, height: 32, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(p.fill)))
                        }
                    }
                }.padding(28), bar: HStack(spacing: 18) { Text("バージョン 0.4.0").t(12, .regular, p.faint); Spacer(); hint("選ぶ", "↑↓"); hint("閉じる", "esc") })
            }
        }
    }
    func model(_ name: String, _ note: String, on: Bool) -> some View {
        HStack(spacing: 10) {
            icon("checkmark", 11, p.ink, .semibold).opacity(on ? 1 : 0).frame(width: 14)
            Text(name).t(13, .medium, p.ink); Text(note).t(12, .regular, p.faint); Spacer()
        }.padding(.horizontal, 12).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Color(p.fill) : .clear))
    }
}
