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
        let (library, newest) = try Self.sampleLibrary(in: scratch)

        let recording = RecordingScreen(
            title: meetingTitle(Self.start), stage: .listening(since: Date().addingTimeInterval(-756)),
            segments: Self.segments, meLevel: { 0.55 }, otherLevel: { 0.8 }, stop: {})
        let finishing = RecordingScreen(
            title: meetingTitle(Self.start), stage: .finishing(done: 7, total: 12), segments: Self.segments, stop: {})
        let waiting = RecordingScreen(
            title: meetingTitle(Self.start), stage: .listening(since: Date().addingTimeInterval(-4)), segments: [],
            emptyText: "聞き取り中… 話し始めると、ここに文字が流れます", meLevel: { 0.2 }, otherLevel: { 0 }, stop: {})
        let list = MainView(recorder: Recorder(), library: library)
        let detail = MainView(recorder: Recorder(), library: library, selection: .meeting(newest))

        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            try render(recording, dark: dark, to: output.appendingPathComponent("recording\(suffix).png"))
            try render(finishing, dark: dark, to: output.appendingPathComponent("finishing\(suffix).png"))
            try render(waiting, dark: dark, to: output.appendingPathComponent("recording-empty\(suffix).png"))
            try render(list, dark: dark, to: output.appendingPathComponent("list\(suffix).png"))
            try render(detail, dark: dark, to: output.appendingPathComponent("detail\(suffix).png"))
        }
    }

    /// Hosts the view in an offscreen window and draws the window's content to a PNG.
    private func render(_ view: some View, dark: Bool, to url: URL) throws {
        let size = CGSize(width: 1000, height: 680)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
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

    /// Three made-up meetings, two folders, the newest meeting filed in one.
    private static func sampleLibrary(in root: URL) throws -> (MeetingLibrary, String) {
        let meetings = root.appendingPathComponent("meetings")
        var ids: [String] = []
        for (index, minutes) in [(0, 42.0), (1, 18.0), (3, 65.0)] {
            let started = start.addingTimeInterval(Double(-index) * 86_400 - Double(index) * 5400)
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
            folders.create(named: "採用")
            folders.move(ids[0], to: weekly)
        }
        library.refresh()
        return (library, ids[0])
    }
}
