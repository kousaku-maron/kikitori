import AppKit
import SwiftUI
import XCTest
@testable import Kikitori

/// Renders the main screens with made-up meetings to PNG files, for reviewing the design.
/// The app icon has its own renderer: `swift scripts/make-icon.swift icon-1024.png icon-32.png`.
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
            title: "リリース準備の打ち合わせ", stage: .listening(since: Date().addingTimeInterval(-756)),
            segments: Self.segments, meLevel: { 0.55 }, otherLevel: { 0.8 }, rename: { _ in }, stop: {})
        let recordingTitleEditing = RecordingScreen(
            title: "リリース準備の打ち合わせ", stage: .listening(since: Date().addingTimeInterval(-756)),
            segments: Self.segments, meLevel: { 0.55 }, otherLevel: { 0.8 }, rename: { _ in }, editingTitle: true, stop: {})
        let finishing = RecordingScreen(
            title: meetingTitle(Self.start), stage: .finishing(done: 7, total: 12), segments: Self.segments, stop: {})
        let waiting = RecordingScreen(
            title: meetingTitle(Self.start), stage: .listening(since: Date().addingTimeInterval(-4)), segments: [],
            emptyText: "聞き取り中… 話し始めると、ここに文字が流れます", meLevel: { 0.2 }, otherLevel: { 0 }, stop: {})
        let list = MainView(recorder: Recorder(), library: library)
        let detail = MainView(recorder: Recorder(), library: library, selection: SidebarSelection(meetings: [ids[0]]))
        let exportMenu = MainView(recorder: Recorder(), library: library, selection: SidebarSelection(meetings: [ids[0]]),
                                  detailPreview: .exportMenu)
        let titleEditing = MainView(recorder: Recorder(), library: library, selection: SidebarSelection(meetings: [ids[0]]),
                                    detailPreview: .editingTitle)
        let folders = MainView(recorder: Recorder(), library: renamingLibrary,
                               selection: SidebarSelection(meetings: [renamingIDs[1], renamingIDs[2]]), renaming: newFolder)
        let settings = SettingsView(hasKey: true)
        let recordButtons = HStack(spacing: Space.xxl) {
            ForEach([("通常", false), ("ホバー", true)], id: \.0) { label, hover in
                VStack(alignment: .leading, spacing: Space.m) {
                    Eyebrow(text: label)
                    RecordButton(action: {}, previewHover: hover).frame(width: 232)
                }
            }
        }
        .padding(Space.xxl)
        let renders: [(String, AnyView, CGSize, Bool)] = [
            ("recording-dark", AnyView(recording), Self.window, true),
            ("recording-light", AnyView(recording), Self.window, false),
            ("recording-empty-dark", AnyView(waiting), Self.window, true),
            ("finishing-dark", AnyView(finishing), Self.window, true),
            ("detail-dark", AnyView(detail), Self.window, true),
            ("detail-light", AnyView(detail), Self.window, false),
            ("detail-export-menu-dark", AnyView(exportMenu), Self.window, true),
            ("detail-title-editing-dark", AnyView(titleEditing), Self.window, true),
            ("recording-title-editing-dark", AnyView(recordingTitleEditing), Self.window, true),
            ("list-dark", AnyView(list), Self.window, true),
            ("folders-rename-multiselect-dark", AnyView(folders), Self.window, true),
            ("settings-dark", AnyView(settings), CGSize(width: 420, height: 280), true),
            ("record-button-states-dark", AnyView(recordButtons), CGSize(width: 600, height: 170), true),
            ("record-button-states-light", AnyView(recordButtons), CGSize(width: 600, height: 170), false),
        ]
        for (name, view, size, dark) in renders {
            try render(view, size: size, dark: dark, to: output.appendingPathComponent("\(name).png"))
        }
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
        let items = library.items
        library.rename(items.first { $0.id == ids[0] }!, to: "リリース準備の打ち合わせ")
        library.rename(items.first { $0.id == ids[3] }!, to: "週次定例")
        return (library, ids)
    }
}
