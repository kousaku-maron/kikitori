import SwiftUI

/// C. Air: speech bubbles, one vivid blue, and a white sheet resting on a tinted frame.
struct Air {
    let p: Palette
    static let light = Palette(dark: false, window: 0xE4E9FF, panel: 0xFFFFFF, raised: 0xFFFFFF, fill: 0xF0F1F5, hover: 0xF6F7FA,
                               ink: 0x14151A, second: 0x50535E, faint: 0x676A76, line: 0.06, strong: 0x2B4BFF, onStrong: 0xFFFFFF)
    static let dark = Palette(dark: true, window: 0x131A3D, panel: 0x101116, raised: 0x1C1E26, fill: 0x23252F, hover: 0x191B22,
                              ink: 0xF4F5F8, second: 0xB4B7C3, faint: 0x9093A0, line: 0.08, strong: 0x3F5CFF, onStrong: 0xFFFFFF)
    static let size = CGSize(width: 1080, height: 740)
    var desk: UInt32 { p.dark ? 0x08090D : 0xF3F4F8 }
    var onFrame: UInt32 { p.dark ? 0xB9C2F2 : 0x414B80 }

    func face(_ who: String, _ size: CGFloat) -> some View {
        let color: UInt32 = who == Sample.hanako ? 0xFF6B2C : who == Sample.ken ? 0x00A86B : p.strong
        return Text(who == Sample.hanako ? "佐" : who == Sample.ken ? "T" : "自").font(.system(size: size * 0.44, weight: .bold)).foregroundStyle(.white)
            .frame(width: size, height: size).background(Circle().fill(Color(color)))
    }
    func sheet(_ content: some View) -> some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(p.panel))
                .shadow(color: .black.opacity(p.dark ? 0.3 : 0.06), radius: 8, y: 2))
    }
    func sidebar(_ selected: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Lights(); Spacer(); icon("magnifyingglass", 13, onFrame, .medium) }.frame(height: 46).padding(.horizontal, 8)
            ForEach(Array(Sample.folders.enumerated()), id: \.offset) { i, f in
                HStack(spacing: 10) {
                    icon(i == 0 ? "tray.full.fill" : i == 1 ? "tray.fill" : "folder.fill", 13, i == selected ? p.strong : onFrame).frame(width: 18)
                    Text(f.0).t(14, i == selected ? .semibold : .medium, i == selected ? p.ink : onFrame); Spacer()
                    Text("\(f.1)").t(12, .medium, onFrame).monospacedDigit()
                }.padding(.horizontal, 12).frame(height: 38)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(i == selected ? Color(p.panel) : .clear))
            }
            HStack(spacing: 10) { icon("plus", 12, onFrame, .medium).frame(width: 18); Text("新しいフォルダ").t(14, .medium, onFrame) }.padding(.horizontal, 12).frame(height: 38)
            Spacer()
            HStack(spacing: 10) { icon("gearshape.fill", 13, onFrame).frame(width: 18); Text("設定").t(14, .medium, onFrame) }.padding(.horizontal, 12).frame(height: 38)
        }.padding(.leading, 12).padding(.trailing, 4).padding(.bottom, 12).frame(width: 220)
    }

    var list: some View {
        Desk(palette: p, size: Air.size, desk: desk) {
            HStack(spacing: 0) {
                sidebar(0)
                sheet(VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("今日の会議").t(26, .bold, p.ink)
                            Text("12月18日 金曜日").t(13, .regular, p.faint)
                        }
                        Spacer()
                        HStack(spacing: 9) { Circle().fill(.white).frame(width: 9, height: 9); Text("録音開始").t(15, .semibold, 0xFFFFFF) }
                            .padding(.horizontal, 22).frame(height: 44)
                            .background(Capsule().fill(Color(p.strong)).shadow(color: Color(p.strong, 0.35), radius: 12, y: 6))
                    }.padding(.bottom, 22)
                    cards(Sample.days[0].meetings)
                    Text("昨日").t(15, .semibold, p.ink).padding(.top, 28).padding(.bottom, 12)
                    cards(Sample.days[1].meetings)
                    Text("12月15日").t(15, .semibold, p.ink).padding(.top, 28).padding(.bottom, 12)
                    cards(Sample.days[2].meetings)
                }.padding(.horizontal, 36).padding(.top, 34)).padding(8)
            }
        }
    }
    func cards(_ ms: [Meeting]) -> some View {
        HStack(spacing: 14) {
            ForEach(ms) { m in
                VStack(alignment: .leading, spacing: 0) {
                    Text(m.title).t(15, .semibold, p.ink)
                    Text(m.excerpt).t(13, .regular, p.second, leading: 5).lineLimit(2).padding(.top, 8)
                    Spacer(minLength: 10)
                    HStack(spacing: 0) {
                        Text("\(m.time)　\(m.length)").t(12, .medium, p.faint).monospacedDigit(); Spacer()
                        HStack(spacing: 4) { ForEach(m.people, id: \.self) { face($0, 22) } }
                    }
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading).frame(height: 132)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(p.fill)))
            }
        }
    }

    func bubble(_ l: Line, first: Bool = true, live: Bool = false) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            if l.isMe { Spacer(minLength: 120) } else { face(l.who, 30) }
            VStack(alignment: l.isMe ? .trailing : .leading, spacing: 6) {
                if !l.isMe { HStack(spacing: 8) { Text(l.who).t(12, .semibold, p.second); Text(l.time).t(12, .regular, p.faint).monospacedDigit() }.padding(.leading, 4) }
                (live ? heard(l.text, p.record) : Text(l.text))
                    .t(14.5, .regular, l.isMe ? p.onStrong : p.ink, leading: 7).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(l.isMe ? p.strong : p.fill)))
            }.frame(maxWidth: 480, alignment: l.isMe ? .trailing : .leading)
            if !l.isMe { Spacer(minLength: 80) }
        }
    }

    var detail: some View {
        Desk(palette: p, size: Air.size, desk: desk) {
            HStack(spacing: 0) {
                sidebar(2)
                sheet(VStack(spacing: 0) {
                    HStack(alignment: .center, spacing: 14) {
                        icon("chevron.left", 13, p.second, .semibold).frame(width: 34, height: 34).background(Circle().fill(Color(p.fill)))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(Sample.title).t(19, .bold, p.ink)
                            Text("12月18日 金曜日 10:15　42分").t(12.5, .regular, p.faint).monospacedDigit()
                        }
                        Spacer()
                        HStack(spacing: 5) { face(Sample.hanako, 28); face(Sample.ken, 28) }
                        HStack(spacing: 7) { icon("square.and.arrow.up", 13, p.ink, .medium); Text("エクスポート").t(13, .semibold, p.ink) }
                            .padding(.horizontal, 16).frame(height: 36).background(Capsule().fill(Color(p.fill)))
                    }.padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 22)
                    VStack(spacing: 16) { ForEach(Sample.lines) { bubble($0) } }.padding(.horizontal, 32)
                }).padding(8)
            }
        }
    }

    var recording: some View {
        Desk(palette: p, size: Air.size, desk: desk) {
            sheet(ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    ZStack { HStack { Lights(); Spacer() }; Text(Sample.title).t(14, .semibold, p.ink) }.padding(.horizontal, 14).frame(height: 48)
                    VStack(spacing: 16) { ForEach(Sample.lines.suffix(6)) { bubble($0) }; bubble(Sample.live, live: true) }
                        .frame(width: 780).padding(.top, 16)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 18) {
                    HStack(spacing: 8) { face("自分", 28); Wave(color: Color(p.faint), bars: 12, quiet: true) }
                    HStack(spacing: 8) { face(Sample.hanako, 28); Wave(color: Color(p.ink), bars: 12, seed: 2, height: 20) }
                    Text("12:38").t(16, .semibold, p.ink).monospacedDigit()
                    HStack(spacing: 8) { RoundedRectangle(cornerRadius: 2.5).fill(.white).frame(width: 10, height: 10); Text("停止").t(14, .semibold, 0xFFFFFF) }
                        .padding(.horizontal, 18).frame(height: 40).background(Capsule().fill(Color(0xD9142A)))
                }.padding(.leading, 16).padding(.trailing, 8).frame(height: 56)
                    .background(Capsule().fill(Color(p.raised)).shadow(color: .black.opacity(p.dark ? 0.5 : 0.16), radius: 18, y: 8))
                    .overlay(Capsule().strokeBorder(p.hairline)).padding(.bottom, 22)
            }).padding(8)
        }
    }

    func settings(haas: Bool) -> some View {
        Desk(palette: p, size: CGSize(width: 600, height: 580), desk: desk) {
            VStack(spacing: 0) {
                ZStack { HStack { Lights(); Spacer() }; Text("設定").t(14, .semibold, p.ink) }.padding(.horizontal, 20).frame(height: 48)
                sheet(VStack(alignment: .leading, spacing: 0) {
                    group("文字起こし")
                    card {
                        row("waveform", 0x2B4BFF, "モデル") { HStack(spacing: 7) { Text(haas ? "Haas（この Mac）" : "Groq Whisper v3 turbo").t(13, .medium, p.second); icon("chevron.up.chevron.down", 10, p.faint, .semibold) } }
                        if haas {
                            VStack(spacing: 10) {
                                HStack { Text("ダウンロード中").t(13, .medium, p.ink); Spacer(); Text("412 / 666 MB").t(12, .regular, p.faint).monospacedDigit() }
                                Capsule().fill(p.hairline).frame(height: 6).overlay(alignment: .leading) { Capsule().fill(Color(p.strong)).frame(width: 285) }
                            }.padding(.vertical, 12)
                        } else {
                            row("key.fill", 0xFF8A00, "API キー") { Text("••••••••••••").t(13, .regular, p.second) }
                        }
                    }
                    group("話している人").padding(.top, 24)
                    card {
                        row("person.2.fill", 0x00A86B, "Google Meet から名前を付ける") { Switch(on: true, tint: Color(p.strong), off: Color(p.fill)) }
                        row("video.fill", 0xFF4D6A, "カメラがオンの人も見分ける") { Switch(on: true, tint: Color(p.strong), off: Color(p.fill)) }
                    }
                    group("表示").padding(.top, 24)
                    card { row("textformat.size", 0x7A5CFF, "文字の大きさ") { HStack(spacing: 2) {
                        seg("小", false); seg("中", true); seg("大", false) }.padding(3).background(Capsule().fill(p.hairline)) } }
                    Spacer()
                }.padding(28)).padding([.horizontal, .bottom], 8)
            }
        }
    }
    func seg(_ s: String, _ on: Bool) -> some View {
        Text(s).t(13, on ? .semibold : .regular, on ? p.ink : p.second).frame(width: 40, height: 26).background(Capsule().fill(on ? Color(p.dark ? 0x3A3D4A : 0xFFFFFF) : .clear))
    }
    func group(_ s: String) -> some View { Text(s).t(13, .semibold, p.second).padding(.leading, 6).padding(.bottom, 8) }
    func card(@ViewBuilder _ c: () -> some View) -> some View {
        VStack(spacing: 0) { c() }.padding(.horizontal, 16).padding(.vertical, 4).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(p.fill)))
    }
    func row(_ symbol: String, _ color: UInt32, _ s: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 12) {
            icon(symbol, 12, 0xFFFFFF, .semibold).frame(width: 28, height: 28).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(color)))
            Text(s).t(14, .medium, p.ink); Spacer(); control()
        }.frame(height: 50)
    }
}
