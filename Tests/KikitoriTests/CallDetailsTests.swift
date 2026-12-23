import AVFoundation
import MeetAX
import MeetModel
import SpeakerCues
import XCTest
@testable import Kikitori
@testable import MeetingCore

/// A call of three that the test changes as it goes.
private final class CallPage: MeetPageSource, @unchecked Sendable {
    private let lock = NSLock()
    private var readings: [Reading] = []

    func show(_ readings: Reading...) { lock.withLock { self.readings = readings } }
    func look() -> [Reading] { lock.withLock { readings } }
    func close() {}
}

private func page(_ title: String? = nil, _ people: [String] = ["Participant A", "Participant B", "Participant C"], me: String? = nil,
                  call: String = "one") -> Reading {
    Reading(participants: people, speaking: [], me: me, inCall: true, tiles: people.map { Tile(name: $0, bounds: nil) },
            people: people, title: title, call: call)
}

/// The title and the people of the call, from the page to the meeting folder.
@MainActor
final class CallDetailsTests: XCTestCase {
    private var root: URL!
    private var library: MeetingLibrary!
    private let call = CallPage()
    private let settingsBefore = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)

    /// Settings for this process alone: other tests may run at the same time.
    private func set(_ settings: [String: Any]) { UserDefaults.standard.setVolatileDomain(settings, forName: UserDefaults.argumentDomain) }

    override func setUp() async throws {
        set(["speakerSelfName": "Participant A"])
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-call-\(UUID().uuidString)")
        let earlier = root.appendingPathComponent("earlier")
        try FileManager.default.createDirectory(at: earlier, withIntermediateDirectories: true)
        for name in [MeetingStore.micFileName, MeetingStore.systemFileName] {
            let file = try createMonoCAF(url: earlier.appendingPathComponent(name), sampleRate: AudioChunk.rate)
            writeMono(file, [Float](repeating: 0, count: Int(20 * AudioChunk.rate)))
            ExtAudioFileDispose(file)
        }
        library = MeetingLibrary(root: root.appendingPathComponent("meetings"), folderStore: MeetingFolderStore(directory: root),
                                 makeTranscriber: { .failure(.missingModel) })
    }

    override func tearDown() async throws {
        set(settingsBefore)
        try FileManager.default.removeItem(at: root)
    }

    private func record() async throws -> (Recorder, MeetingLibrary.Item) {
        let earlier = root.appendingPathComponent("earlier")
        let recorder = Recorder(library: library, source: { try ReplaySource(from: earlier, into: $0) }, page: call)
        await recorder.toggle()
        let id = try XCTUnwrap(recorder.recording?.id)
        return (recorder, try XCTUnwrap(library.items.first { $0.id == id }))
    }

    private func title(_ item: MeetingLibrary.Item) -> String? { try? MeetingStore.readRecord(in: item.folder).title }

    private func wait(_ isTrue: () -> Bool) async throws {
        for _ in 0..<150 where !isTrue() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(isTrue())
    }

    /// Long enough for a title to be read and for a person to count.
    private func looks() async throws { try await Task.sleep(for: .seconds(1.6)) }

    func testJoiningACallGivesTheMeetingItsTitleAndItsSilentPeople() async throws {
        let (recorder, item) = try await record()
        XCTAssertNil(title(item))
        call.show(page("架空の定例"))
        try await wait { title(item) == "架空の定例" && !library.callParticipants(of: item).isEmpty }
        XCTAssertEqual(library.items.first?.record.title, "架空の定例", "the window shows it at once")
        XCTAssertEqual(library.callParticipants(of: item), ["Participant B", "Participant C"], "without the user")
        // The same recording goes on into another call.
        call.show(page("次の会議", ["Participant A", "Participant Z"], call: "two"))
        try await looks()
        recorder.stop()
        XCTAssertEqual(title(item), "架空の定例", "the writes at the end keep it")
        XCTAssertEqual(library.callParticipants(of: item), ["Participant B", "Participant C"])
        try await wait { library.participants[item.id] != nil }
        XCTAssertEqual(library.participants[item.id], "Participant B、Participant C")
    }

    func testTheNextRecordingStartsWithoutTheLastCall() async throws {
        call.show(page("架空の定例"))
        let (first, one) = try await record()
        try await wait { title(one) != nil }
        first.stop()
        call.show(page(nil, ["Participant A", "Participant Z"], call: "two"))
        let (second, two) = try await record()
        try await wait { !library.callParticipants(of: two).isEmpty }
        second.stop()
        XCTAssertNil(title(two))
        XCTAssertEqual(library.callParticipants(of: two), ["Participant Z"])
        XCTAssertEqual(title(one), "架空の定例")
    }

    func testTheTitleOfTheUserStays() async throws {
        let (recorder, item) = try await record()
        library.rename(item, to: "自分の題名")
        call.show(page("架空の定例"))
        try await looks()
        XCTAssertEqual(title(item), "自分の題名")
        recorder.stop()
    }

    func testATitleTheUserTookAwayDoesNotComeBack() async throws {
        let (recorder, item) = try await record()
        library.rename(item, to: "自分の題名")
        library.rename(item, to: nil)
        call.show(page("架空の定例"))
        try await looks()
        XCTAssertNil(title(item))
        library.fillTitle("架空の定例", of: item.id)
        XCTAssertNil(title(item))
        recorder.stop()
    }

    func testWithTheNamesTurnedOffNothingIsRead() async throws {
        set([SpeakerNameSettings.namesKey: false, "speakerSelfName": "Participant A"])
        call.show(page("架空の定例"))
        let (recorder, item) = try await record()
        try await looks()
        recorder.stop()
        XCTAssertNil(title(item))
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.folder.appendingPathComponent(MeetingStore.participantsFileName).path))
    }

    func testNobodyIsSavedUntilItIsKnownWhoTheUserIs() throws {
        let folder = root.appendingPathComponent("x")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let capture = SpeakerCapture(folder: folder, started: .now, knownSelf: nil)
        func look(me: String?, from start: Double) {
            for i in 0..<10 {
                capture.look(page(me: me), at: start + Double(i) * 0.2)
                capture.follow([page(me: me)])
            }
        }
        look(me: nil, from: 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(MeetingStore.participantsFileName).path))
        look(me: "Participant C", from: 2)
        XCTAssertEqual(MeetingStore.readParticipants(in: folder), ["Participant A", "Participant B"])
    }

    func testNamesCanBeCorrectedAndTakenOffWithoutALine() throws {
        let (samples, ids) = try DesignSnapshots.sampleLibrary(in: root.appendingPathComponent("samples"))
        let item = try XCTUnwrap(samples.items.first { $0.id == ids[0] })
        let before = try Data(contentsOf: item.folder.appendingPathComponent(MeetingStore.recordFileName))
        try MeetingStore.writeParticipants(["佐藤 花子", "Participant B", "Participant C"], to: item.folder)
        _ = samples.renameSpeaker("Participant B", to: "Participant D", in: item)
        XCTAssertEqual(samples.participants[item.id], "佐藤 花子、Tanaka Ken、Participant D ほか 1 人")
        _ = samples.renameSpeaker("Participant C", to: nil, in: item)
        XCTAssertEqual(samples.callParticipants(of: item), ["佐藤 花子", "Participant D"])
        // Their lines were someone else's, but they were there.
        _ = samples.renameSpeaker("佐藤 花子", to: nil, in: item)
        XCTAssertEqual(samples.participants[item.id], "Tanaka Ken、佐藤 花子、Participant D")
        _ = samples.renameSpeaker("Tanaka Ken", to: "Participant D", in: item)
        XCTAssertEqual(samples.participants[item.id], "Participant D、佐藤 花子")
        XCTAssertEqual(try Data(contentsOf: item.folder.appendingPathComponent(MeetingStore.recordFileName)), before)
    }
}
