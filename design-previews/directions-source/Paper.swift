import SwiftUI

/// A. Paper: one quiet column, a serif title, and the meeting read as a conversation on a page.
struct Paper {
    let p: Palette
    static let light = Palette(dark: false, window: 0xFBFAF6, panel: 0xF4F2EB, raised: 0xFFFFFF, fill: 0xEFEDE5, hover: 0xF3F1EA,
                               ink: 0x1C1B18, second: 0x57544C, faint: 0x6E6A60, line: 0.08, strong: 0x1C1B18, onStrong: 0xFFFFFF)
    static let dark = Palette(dark: true, window: 0x1A1917, panel: 0x211F1C, raised: 0x2A2825, fill: 0x2B2926, hover: 0x24221F,
                              ink: 0xF3F0E8, second: 0xBDB8AC, faint: 0x969184, line: 0.09, strong: 0xF3F0E8, onStrong: 0x1C1B18)
    static let size = CGSize(width: 1040, height: 740)
    static let column: CGFloat = 680
    var desk: UInt32 { p.dark ? 0x0F0E0D : 0xE9E6DD }

    func sheet(_ content: some View) -> some View { sheet(Paper.size, content) }
    func sheet(_ size: CGSize, _ content: some View) -> some View { Desk(palette: p, size: size, desk: desk) { content } }

    func round(_ name: String) -> some View {
        icon(name, 14, p.second).frame(width: 32, height: 32)
    }

    /// The floating pill at the bottom of the window. Only this floats.
    func dock(_ content: some View) -> some View {
        content.frame(height: 48)
            .background(Capsule().fill(Color(p.dark ? 0x35322E : 0x1C1B18))
                .shadow(color: .black.opacity(p.dark ? 0.45 : 0.22), radius: 16, y: 8))
            .overlay(Capsule().strokeBorder(.white.opacity(p.dark ? 0.1 : 0), lineWidth: 0.5))
            .padding(.bottom, 28)
    }

    var list: some View {
        sheet(ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                HStack(spacing: 4) { Lights(); Spacer(); round("magnifyingglass"); round("gearshape") }
                    .padding(.leading, 20).padding(.trailing, 14).frame(height: 52)
                VStack(alignment: .leading, spacing: 0) {
                    Text("会議").font(serif(32)).foregroundStyle(Color(p.ink)).padding(.top, 20)
                    HStack(spacing: 22) {
                        ForEach(Array(Sample.folders.enumerated()), id: \.offset) { i, f in
                            Text(i == 0 ? "すべて" : f.0).t(13, i == 0 ? .semibold : .regular, i == 0 ? p.ink : p.faint)
                        }
                        icon("plus", 12, p.faint)
                    }.padding(.top, 14).padding(.bottom, 14)
                    ForEach(Sample.days, id: \.day) { day in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(day.day).t(13, .semibold, p.ink)
                            Text(day.date).t(12, .regular, p.faint)
                        }.padding(.top, 20).padding(.bottom, 6)
                        ForEach(day.meetings) { m in
                            let on = m.title == Sample.title
                            HStack(alignment: .firstTextBaseline, spacing: 0) {
                                Text(m.time).t(13, .regular, p.faint).monospacedDigit().frame(width: 60, alignment: .leading)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(m.title).t(15, .medium, p.ink)
                                    Text(m.excerpt).t(13, .regular, p.second).lineLimit(1)
                                }
                                Spacer(minLength: 24)
                                Text(m.length).t(12, .regular, p.faint).monospacedDigit()
                            }
                            .padding(.horizontal, 16).padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(on ? Color(p.fill) : .clear))
                            .padding(.horizontal, -16)
                        }
                    }
                }.frame(width: Paper.column, alignment: .leading)
                Spacer(minLength: 0)
            }.frame(width: Paper.size.width, height: Paper.size.height, alignment: .top).clipped()
            LinearGradient(colors: [Color(p.window, 0), Color(p.window)], startPoint: .top, endPoint: .bottom).frame(height: 130)
            dock(HStack(spacing: 10) {
                Circle().fill(Color(p.record)).frame(width: 10, height: 10)
                Text("録音開始").t(15, .semibold, 0xFFFFFF)
                Text("space").t(12, .regular, 0xB9B5AB).padding(.leading, 2)
            }.padding(.horizontal, 24))
        })
    }

    func head(_ meta: String, trailing: some View) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) { Lights(); trailing }
                .padding(.leading, 20).padding(.trailing, 14).frame(height: 52)
            VStack(alignment: .leading, spacing: 12) {
                Text(Sample.title).font(serif(30)).kerning(-0.6).foregroundStyle(Color(p.ink))
                Text(meta).t(13, .regular, p.faint).monospacedDigit()
            }.frame(width: Paper.column, alignment: .leading).padding(.top, 20).padding(.bottom, 30)
        }
    }

    /// The name stands in the margin, as in a printed interview; the words keep one left edge.
    func turn(_ line: Line, size: CGFloat = 15, color: UInt32? = nil, showTime: Bool = true) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(line.who).t(13, .semibold, line.isMe ? p.ink : p.second).frame(width: 104, alignment: .leading)
            Text(line.text).t(size, .regular, color ?? p.ink, leading: size * 0.62).fixedSize(horizontal: false, vertical: true)
                .frame(width: 500, alignment: .leading)
            Spacer(minLength: 0)
            if showTime { Text(line.time).t(12, .regular, p.faint).monospacedDigit() }
        }.frame(width: Paper.column)
    }

    var detailBar: some View {
        Group {
            HStack(spacing: 5) { icon("chevron.left", 12, p.second, .medium); Text("会議").t(13, .regular, p.second) }.padding(.leading, 18)
            Spacer()
            HStack(spacing: 6) { icon("square.and.arrow.up", 13, p.second); Text("エクスポート").t(13, .medium, p.ink) }
                .padding(.horizontal, 14).frame(height: 32).background(Capsule().fill(Color(p.fill)))
            round("ellipsis")
        }
    }

    var detail: some View {
        sheet(VStack(spacing: 0) {
            head("12月18日 金曜日 10:15　 42分　 佐藤 花子、Tanaka Ken", trailing: detailBar)
            VStack(spacing: 24) { ForEach(Sample.lines) { turn($0) } }
        }.frame(width: Paper.size.width, height: Paper.size.height, alignment: .top))
    }

    /// The same page with the speech bubbles kept.
    var bubbles: some View {
        sheet(VStack(spacing: 0) {
            head("12月18日 金曜日 10:15　 42分　 佐藤 花子、Tanaka Ken", trailing: detailBar)
            VStack(spacing: 18) {
                ForEach(Sample.lines) { l in
                    VStack(alignment: l.isMe ? .trailing : .leading, spacing: 7) {
                        if !l.isMe { Text(l.who).t(12, .semibold, p.second) }
                        Text(l.text).t(15, .regular, l.isMe ? p.onStrong : p.ink, leading: 7.5).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(l.isMe ? p.strong : p.fill)))
                            .frame(maxWidth: 500, alignment: l.isMe ? .trailing : .leading)
                    }.frame(width: Paper.column, alignment: l.isMe ? .trailing : .leading)
                }
            }
        }.frame(width: Paper.size.width, height: Paper.size.height, alignment: .top))
    }

    var recording: some View {
        sheet(ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                head("録音中　 佐藤 花子、Tanaka Ken", trailing: Spacer())
                VStack(spacing: 22) {
                    ForEach(Sample.lines.suffix(8)) { turn($0, color: p.second, showTime: false) }
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(Sample.live.who).t(13, .semibold, p.ink).frame(width: 104, alignment: .leading)
                        heard(Sample.live.text, p.record)
                            .t(20, .medium, p.ink, leading: 12).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }.frame(width: Paper.column).padding(.top, 8)
                }
            }.frame(width: Paper.size.width, height: Paper.size.height, alignment: .top)
            dock(HStack(spacing: 18) {
                HStack(spacing: 9) {
                    Circle().fill(Color(p.record)).frame(width: 9, height: 9)
                    Text("12:38").t(15, .medium, 0xFFFFFF).monospacedDigit()
                }
                HStack(spacing: 8) { Text("自分").t(12, .regular, 0xB9B5AB); Wave(color: .white.opacity(0.45), bars: 10, quiet: true) }
                HStack(spacing: 8) { Text("相手").t(12, .regular, 0xB9B5AB); Wave(color: .white, bars: 10, seed: 2) }
                HStack(spacing: 7) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(0x1C1B18)).frame(width: 9, height: 9)
                    Text("停止").t(14, .semibold, 0x1C1B18)
                }.padding(.horizontal, 16).frame(height: 36).background(Capsule().fill(.white))
            }.padding(.leading, 20).padding(.trailing, 6))
        })
    }

    func settings(haas: Bool) -> some View {
        sheet(CGSize(width: 600, height: 560), VStack(alignment: .leading, spacing: 0) {
            Lights().padding(.leading, 20).frame(height: 52)
            VStack(alignment: .leading, spacing: 0) {
                Text("設定").font(serif(26)).foregroundStyle(Color(p.ink)).padding(.bottom, 24)
                group("文字起こし")
                row("モデル") { menu(haas ? "Haas（この Mac）" : "Groq Whisper v3 turbo") }
                rule
                if haas {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack { Text("ダウンロード中").t(14, .regular, p.ink); Spacer(); Text("412 / 666 MB").t(13, .regular, p.faint).monospacedDigit(); icon("pause.fill", 11, p.second).padding(.leading, 6) }
                        Capsule().fill(Color(p.fill)).frame(height: 4).overlay(alignment: .leading) { Capsule().fill(Color(p.ink)).frame(width: 315) }
                        Text("音声はこの Mac の外に出ません。").t(12, .regular, p.faint)
                    }.padding(.vertical, 13)
                } else {
                    row("API キー", note: "音声を Groq に送って文字にします。") {
                        Text("••••••••••••").t(13, .regular, p.second)
                            .padding(.horizontal, 12).frame(width: 210, height: 32, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(p.fill)))
                    }
                }
                group("話している人").padding(.top, 26)
                row("Google Meet から名前を付ける") { sw(true) }
                rule
                row("カメラがオンの人も見分ける", note: "Meet のウィンドウだけを見ます。画像は残しません。") { sw(true) }
                group("表示").padding(.top, 26)
                row("文字の大きさ") { HStack(spacing: 18) {
                    Text("小").t(13, .regular, p.faint)
                    Text("中").t(13, .semibold, p.ink).padding(.horizontal, 14).frame(height: 28).background(Capsule().fill(Color(p.fill)))
                    Text("大").t(13, .regular, p.faint) } }
            }.padding(.horizontal, 52).padding(.top, 8)
        })
    }

    func sw(_ on: Bool) -> some View { Switch(on: on, tint: Color(p.ink), off: Color(p.fill), knob: Color(p.onStrong)) }
    func group(_ s: String) -> some View { Text(s).t(12, .semibold, p.faint).padding(.bottom, 4) }
    var rule: some View { Rectangle().fill(p.hairline).frame(height: 1) }
    func menu(_ s: String) -> some View {
        HStack(spacing: 8) { Text(s).t(13, .medium, p.ink); icon("chevron.up.chevron.down", 10, p.faint, .medium) }
            .padding(.horizontal, 12).frame(height: 32).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(p.fill)))
    }
    func row(_ s: String, note: String? = nil, @ViewBuilder _ control: () -> some View) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) { Text(s).t(14, .regular, p.ink); if let note { Text(note).t(12, .regular, p.faint) } }
            Spacer(); control()
        }.padding(.vertical, 8).frame(minHeight: 50)
    }
}
