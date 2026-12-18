import AppKit
import SwiftUI
import XCTest
@testable import Kikitori

/// Renders the main screens with made-up meetings to PNG files, for reviewing the design.
/// Runs only when asked: `KIKITORI_SNAPSHOT_DIR=/tmp/kikitori-snapshots swift test --filter DesignSnapshots`
@MainActor
final class DesignSnapshots: XCTestCase {
    func testRenderScreens() throws {
        guard let path = ProcessInfo.processInfo.environment["KIKITORI_SNAPSHOT_DIR"] else {
            throw XCTSkip("set KIKITORI_SNAPSHOT_DIR to render the screens")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-snapshots-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let (library, ids) = try Self.sampleLibrary(in: scratch.appendingPathComponent("a"))
        let (renamingLibrary, renamingIDs) = try Self.sampleLibrary(in: scratch.appendingPathComponent("b"))
        let newFolder = renamingLibrary.folders.folders.last!.id

        let recording = RecordingScreen(
            title: meetingTitle(Self.start), stage: .listening(since: Date().addingTimeInterval(-756)),
            segments: Self.segments, meLevel: { 0.55 }, otherLevel: { 0.8 }, stop: {})
        let finishing = RecordingScreen(
            title: meetingTitle(Self.start), stage: .finishing(done: 7, total: 12), segments: Self.segments, stop: {})
        let waiting = RecordingScreen(
            title: meetingTitle(Self.start), stage: .listening(since: Date().addingTimeInterval(-4)), segments: [],
            emptyText: "聞き取り中… 話し始めると、ここに文字が流れます", meLevel: { 0.2 }, otherLevel: { 0 }, stop: {})
        let list = MainView(recorder: Recorder(), library: library)
        let detail = MainView(recorder: Recorder(), library: library, selection: SidebarSelection(meetings: [ids[0]]))
        let folders = MainView(recorder: Recorder(), library: renamingLibrary,
                               selection: SidebarSelection(meetings: [renamingIDs[1], renamingIDs[2]]), renaming: newFolder)
        let settings = SettingsView(hasKey: true)
        let screens: [(String, AnyView, CGSize)] = [
            ("recording", AnyView(recording), Self.window),
            ("list", AnyView(list), Self.window),
            ("detail", AnyView(detail), Self.window),
            ("folders-rename-multiselect", AnyView(folders), Self.window),
            ("settings", AnyView(settings), CGSize(width: 420, height: 280)),
        ]

        for accent in Accent.allCases {
            for (name, view, size) in screens {
                try render(view.accent(accent), size: size, dark: true, to: output.appendingPathComponent("dark-\(accent)-\(name).png"))
            }
        }
        for (name, view, size) in screens {
            try render(view.accent(.default), size: size, dark: false, to: output.appendingPathComponent("light-\(Accent.default)-\(name).png"))
        }
        try render(finishing.accent(.default), dark: true, to: output.appendingPathComponent("dark-\(Accent.default)-finishing.png"))
        try render(waiting.accent(.default), dark: true, to: output.appendingPathComponent("dark-\(Accent.default)-recording-empty.png"))
        try render(LogoDrafts(), size: CGSize(width: 640, height: 340), dark: true, to: output.appendingPathComponent("logo-drafts.png"))
    }

    private nonisolated static let window = CGSize(width: 1000, height: 680)

    /// Hosts the view in an offscreen window and draws the window's content to a PNG.
    private func render(_ view: some View, size: CGSize = window, dark: Bool, to url: URL) throws {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Theme.canvas))
        window.contentView = host
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        window.orderOut(nil)
    }

    private static let start: Date = {
        var components = DateComponents(year: 2026, month: 12, day: 18, hour: 10, minute: 15)
        components.timeZone = .current
        return Calendar(identifier: .gregorian).date(from: components)!
    }()

    private static let segments: [TranscriptSegment] = [
        (Speaker.other, 12.0, "おはようございます。今日は来月のリリースの段取りを確認させてください。"),
        (.me, 19.5, "はい、お願いします。先に、テストの進み具合から共有しますね。"),
        (.me, 31.2, "画面まわりは八割ほど終わっていて、残りは設定画面と書き出しの確認です。"),
        (.other, 48.8, "ありがとうございます。書き出しは、大きい会議でも時間がかからないか見ておきたいです。"),
        (.me, 63.0, "了解です。長めのサンプルで測って、金曜までに数字をお送りします。"),
        (.other, 80.4, "助かります。それと、案内のメールは水曜に出す予定で進めています。"),
    ].map { TranscriptSegment(speaker: $0.0, start: $0.1, end: $0.1 + 6, text: $0.2) }

    /// Five made-up meetings and two folders, the newest meeting filed in one. The library at
    /// a path ending in "b" also has a third folder, still named 新しいフォルダ.
    private static func sampleLibrary(in root: URL) throws -> (MeetingLibrary, [String]) {
        let meetings = root.appendingPathComponent("meetings")
        var ids: [String] = []
        for (days, minutes) in [(0, 42.0), (1, 18.0), (1, 27.0), (3, 65.0), (6, 9.0)] {
            let started = start.addingTimeInterval(Double(-days) * 86_400 - Double(ids.count) * 7200)
            let (id, folder) = try MeetingStore.createFolder(id: MeetingStore.makeID(startedAt: started), in: meetings)
            let record = MeetingRecord(id: id, state: .done, startedAt: started,
                                       endedAt: started.addingTimeInterval(minutes * 60), sampleRate: 48_000,
                                       devices: .init(mic: "Sample Mic", system: "Sample Output"))
            try MeetingStore.write(record, to: folder)
            let transcript = Transcript(meetingId: id, pass: .final, model: "sample", language: "ja", segments: segments)
            try MeetingStore.write(transcript, record: record, to: folder)
            ids.append(id)
        }
        let library = MeetingLibrary(root: meetings, folderStore: MeetingFolderStore(directory: root))
        library.updateFolders { folders in
            let weekly = folders.create(named: "週次定例")
            let hiring = folders.create(named: "採用")
            folders.move(ids[0], to: weekly)
            folders.move(ids[3], to: weekly)
            folders.move(ids[4], to: hiring)
            if root.lastPathComponent == "b" { folders.create(named: "") }
        }
        library.refresh()
        return (library, ids)
    }
}

/// Two simple app icon ideas, drawn with shapes only. Not used by the app.
private struct LogoDrafts: View {
    var body: some View {
        HStack(spacing: 60) {
            tile(Theme.dynamic(light: 0x151518, dark: 0x151518)) {
                HStack(alignment: .center, spacing: 14) {
                    ForEach([0.35, 0.65, 1, 0.65, 0.35], id: \.self) { height in
                        Capsule().fill(Color.white.opacity(0.9)).frame(width: 18, height: 120 * height)
                    }
                }
            }
            tile(Theme.dynamic(light: 0x151518, dark: 0x151518)) {
                VStack(alignment: .leading, spacing: 22) {
                    line(SpeakerStyle.palette[0], width: 130)
                    line(SpeakerStyle.palette[1], width: 90)
                    line(SpeakerStyle.palette[0], width: 110)
                }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }

    private func tile(_ fill: Color, @ViewBuilder content: () -> some View) -> some View {
        RoundedRectangle(cornerRadius: 56, style: .continuous).fill(fill)
            .overlay(RoundedRectangle(cornerRadius: 56, style: .continuous).strokeBorder(Theme.hairline))
            .frame(width: 240, height: 240)
            .overlay(content())
    }

    private func line(_ color: Color, width: CGFloat) -> some View {
        HStack(spacing: 12) {
            Circle().fill(color).frame(width: 14, height: 14)
            Capsule().fill(Color.white.opacity(0.85)).frame(width: width, height: 14)
        }
    }
}
