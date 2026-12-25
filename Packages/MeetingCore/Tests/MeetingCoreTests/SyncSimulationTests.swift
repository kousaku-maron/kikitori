import KikitoriR2
import SpeakerCues
import XCTest
@testable import MeetingCore
@testable import MeetingFakes

/// Lets two or three Macs do things in a random order, with their requests to one bucket interleaved,
/// lost, or cut off by a quit. At the end all must be in step, and nothing may be lost or come back.
/// `SYNC_SEEDS=1000..<2000` runs other seeds than the usual ones.
@MainActor
final class SyncSimulationTests: XCTestCase {
    // One test would keep one processor busy while the others wait.
    func testMacsAlwaysEndInStep1() async throws { try await simulate(part: 0) }
    func testMacsAlwaysEndInStep2() async throws { try await simulate(part: 1) }
    func testMacsAlwaysEndInStep3() async throws { try await simulate(part: 2) }
    func testMacsAlwaysEndInStep4() async throws { try await simulate(part: 3) }
    func testMacsAlwaysEndInStep5() async throws { try await simulate(part: 4) }
    func testMacsAlwaysEndInStep6() async throws { try await simulate(part: 5) }
    func testMacsAlwaysEndInStep7() async throws { try await simulate(part: 6) }
    func testMacsAlwaysEndInStep8() async throws { try await simulate(part: 7) }

    /// Runs every eighth seed.
    private func simulate(part: Int) async throws {
        let asked = ProcessInfo.processInfo.environment["SYNC_SEEDS"].flatMap(Self.range)
        let all = asked.map(Array.init) ?? Self.onceBroken + Array(0..<50) + (0..<50).map { SyncSimulation.firstHarshSeed + $0 }
        let seeds = stride(from: part, to: all.count, by: 8).map { all[$0] }
        var bad: [String] = []
        for seed in seeds {
            let world = try SyncSimulation(seed: UInt64(seed))
            // The last one in the log is the one that hangs, if one does.
            if asked != nil { FileHandle.standardError.write(Data("seed \(seed) starts\n".utf8)) }
            do {
                try await world.run()
                try world.check()
            } catch {
                bad.append("seed \(seed): \(error)\n\(world.trace.suffix(400).joined(separator: "\n"))")
            }
            world.cleanUp()
        }
        XCTAssertTrue(bad.isEmpty, "\(bad.count) of \(seeds.count) failed: \(bad.map { $0.prefix(90) }.joined(separator: "\n"))\n\n\(bad.first ?? "")")
    }

    /// Each of these found a defect once.
    private static let onceBroken = [421, 492, 712, 894, 912, 933, 935, 939, 2633, 2638, 2650, 5927, 6158, 11221,
                                     1_001_008, 1_001_143, 1_001_433, 1_001_470, 1_001_586, 1_001_665, 1_001_938, 1_002_034, 1_001_309, 1_002_632, 1_002_653, 1_002_838, 1_010_713, 60_121, 60_604, 60_767, 61_262, 61_316, 1_021_621, 73_897]

    private static func range(_ text: String) -> Range<Int>? {
        let ends = text.components(separatedBy: "..<").compactMap(Int.init)
        return ends.count == 2 ? ends[0]..<ends[1] : nil
    }
}

private struct Broken: Error, CustomStringConvertible {
    let description: String
}

@MainActor
private final class SyncSimulation {
    /// A Mac over all its restarts.
    @MainActor
    private final class Machine {
        let name: String
        var directory: URL
        var mac: FakeMac?
        /// Grows with every start, so that what a quit cut off is not taken for what runs now.
        var starts = 0
        var isOnline = true
        var isRunning = false
        /// Waiting at a request.
        var parked: UnsafeContinuation<Void, Error>?
        /// How many more files it writes before it quits. nil when it does not.
        var writesLeft: Int?
        /// The disk is full.
        var isFull = false
        /// Has the settings of another bucket for a while, which no other Mac uses.
        var isElsewhere = false
        var wasElsewhere = false
        let elsewhere = FakeBucket()
        var takes = 0
        /// Set while it still has version 0.10.
        var old: OldMac?
        init(name: String, directory: URL) { (self.name, self.directory) = (name, directory) }
    }

    /// What people wrote in one place, one after another: what each value replaced.
    private struct History {
        var replaced: [String: String?] = [:]
        /// Some value was taken away, so nothing may be there.
        var wasCleared = false
        /// A write reached the bucket, but the Mac could not know, and sent it again later.
        var isUncertain = false
        /// The values that nobody replaced after having seen them.
        var latest: Set<String> { Set(replaced.keys).subtracting(replaced.values.compactMap { $0 }) }
    }

    private(set) var trace: [String] = []
    private var random: SeededRandom
    private let root: URL
    private let bucket = FakeBucket()
    private var time = Date(timeIntervalSince1970: 1_798_000_000)
    private var machines: [Machine] = []
    private var active: Machine?
    private var count = 0
    private var snapshots = 0

    private var recorded: [String: Int] = [:]
    private var deleted: Set<String> = []
    private var titles: [String: History] = [:]
    /// By meeting, and then by the name that the person had first.
    private var people: [String: [String: History]] = [:]
    private var folderNames: [String: History] = [:]
    private var deletedFolders: Set<String> = []
    /// Sent by a Mac that did not hear whether they arrived. When another Mac deletes one of these, the
    /// sender cannot tell that from a write that never arrived, and keeps it.
    private var unheardFolders: [String: Set<String>] = [:]
    private var deleters: [String: String] = [:]
    private var places: [String: History] = [:]
    /// Which machines moved each meeting.
    private var movers: [String: Set<Int>] = [:]
    /// Message → event and meeting, of what any Mac told.
    private var told: [String: (event: WebhookEvent, meeting: String, machine: Int)] = [:]
    private var usesOldMac = false
    /// The later kinds of trouble. The seeds below keep what they found.
    private let isHarsh: Bool
    private var hadFullDisk = false

    static let firstHarshSeed = 1_000_000

    init(seed: UInt64) throws {
        isHarsh = seed >= Self.firstHarshSeed
        random = SeededRandom(seed: seed &+ 1)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-sync-simulation-\(UUID().uuidString)")
        for name in ["aaaa", "bbbb", "cccc"].prefix(Int.random(in: 2...3, using: &random)) {
            machines.append(Machine(name: name, directory: root.appendingPathComponent("\(name)-0")))
        }
        if chance(0.3) {
            usesOldMac = true
            let last = machines[machines.count - 1]
            last.old = OldMac(directory: last.directory)
        }
        for machine in machines { try start(machine) }
        MeetingStore.beforeWrite = { [unowned self] in try MainActor.assumeIsolated { try willWrite() } }
    }

    func cleanUp() {
        MeetingStore.beforeWrite = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func chance(_ share: Double) -> Bool { Double.random(in: 0..<1, using: &random) < share }
    private func next(_ what: String) -> String {
        count += 1
        return "\(what)\(count)"
    }
    private func note(_ text: String) { trace.append(text) }

    // MARK: - The Macs

    private func start(_ machine: Machine) throws {
        machine.starts += 1
        let remote = FakeRemote(bucket: machine.isElsewhere ? machine.elsewhere : bucket) { [unowned self, machine, start = machine.starts] moment in try await pass(machine, start, moment) }
        machine.mac = try FakeMac(machine.name, in: machine.directory, remote: remote, bucketName: machine.isElsewhere ? "other" : "test",
                                  now: { [unowned self] in time })
        machine.isRunning = false
        machine.parked = nil
        machine.writesLeft = nil
    }

    /// Every request waits here for its turn.
    private func pass(_ machine: Machine, _ start: Int, _ moment: FakeRemote.Moment) async throws {
        // It has quit, and nothing that it still does counts.
        if machine.mac == nil || machine.starts != start { try await withUnsafeThrowingContinuation { (_: UnsafeContinuation<Void, Error>) in } }
        try await withUnsafeThrowingContinuation { machine.parked = $0 }
        if case .after(let isWrite, let key) = moment, isWrite, !machine.isOnline {
            note("  \(machine.name) does not hear that \(key) is written")
            markUncertain(key)
            if let mac = machine.mac { noteUnheardFolders(mac, of: machine) }
        }
        guard machine.isOnline else { throw R2Error.network("offline") }
    }

    private func noteUnheardFolders(_ mac: FakeMac, of machine: Machine) {
        for folder in mac.sync.state.shared.foldersSent?.folders ?? [] { unheardFolders[folder.id, default: []].insert(machine.name) }
    }

    private func markUncertain(_ key: String) {
        guard let (id, _) = R2Layout.meetingFile(key: key) else { return }
        titles[id]?.isUncertain = true
        for person in people[id]?.keys ?? [:].keys { people[id]?[person]?.isUncertain = true }
    }

    private func markAllUncertain(_ mac: FakeMac) {
        for id in mac.sync.state.pendingUpserts + mac.sync.state.shared.sending.keys { markUncertain(R2Layout.objectKey(meetingId: id, fileName: "meeting.json")) }
        for key in folderNames.keys { folderNames[key]?.isUncertain = true }
        for key in places.keys { places[key]?.isUncertain = true }
    }

    /// A quit between two writes leaves the files as they are right now.
    private func willWrite() throws {
        // Something small may still fit.
        if active?.isFull == true, chance(0.7) { throw POSIXError(.ENOSPC) }
        guard let machine = active, let left = machine.writesLeft else { return }
        machine.writesLeft = left - 1
        guard left == 0, let mac = machine.mac else { return }
        snapshots += 1
        let copy = root.appendingPathComponent("\(machine.name)-\(snapshots)")
        try! FileManager.default.copyItem(at: machine.directory, to: copy)
        note("  \(machine.name) quits between two files")
        markAllUncertain(mac)
        noteUnheardFolders(mac, of: machine)
        machine.directory = copy
        machine.mac = nil
        machine.parked = nil
    }

    private func quit(_ machine: Machine) {
        guard let mac = machine.mac else { return }
        note("\(machine.name) quits")
        markAllUncertain(mac)
        noteUnheardFolders(mac, of: machine)
        machine.mac = nil
        machine.parked = nil
    }

    private func startSync(_ machine: Machine, isFull: Bool = false) async {
        guard let mac = machine.mac, !machine.isRunning else { return }
        note("\(machine.name) syncs\(isFull ? " everything" : "")")
        machine.isRunning = true
        active = machine
        Task {
            do {
                try await mac.run(isFull: isFull)
                note("  \(machine.name) is done")
            } catch {
                if machine.mac === mac { mac.sync.failed("\(error)") }
                note("  \(machine.name) failed: \(error)")
            }
            if machine.mac === mac { machine.isRunning = false }
        }
        await settle(machine)
    }

    /// Until the Mac waits at a request, is done, or has quit.
    private func settle(_ machine: Machine) async {
        while machine.mac != nil, machine.isRunning, machine.parked == nil { await Task.yield() }
        active = nil
        hear(machine)
        if machine.mac == nil { try! start(machine) }
    }

    private func step(_ machine: Machine) async {
        guard let parked = machine.parked else { return }
        machine.parked = nil
        active = machine
        parked.resume()
        await settle(machine)
    }

    private func finish(_ machine: Machine) async { while machine.isRunning { await step(machine) } }

    /// Only what is on disk counts: the rest is gone with a quit.
    private func hear(_ machine: Machine) {
        guard let mac = machine.mac else { return }
        for delivery in mac.webhooks.deliveries {
            told[delivery.id.message] = (delivery.event, delivery.meetingId, machines.firstIndex { $0 === machine }!)
        }
    }

    // MARK: - What happens

    func run() async throws {
        for _ in 0..<Int.random(in: 40...140, using: &random) {
            let machine = machines.randomElement(using: &random)!
            if machine.old != nil { try await oldAct(machine) } else { try await act(machine) }
        }
        note("--- all come online")
        for machine in machines {
            machine.isOnline = true
            machine.writesLeft = nil
            machine.isFull = false
            if machine.isElsewhere {
                quit(machine)
                machine.isElsewhere = false
                try start(machine)
            }
            if var old = machine.old {
                try await old.upload(to: bucket) {}
                old.pending = []
                machine.old = nil
                note("\(machine.name) gets this version")
                quit(machine)
                try start(machine)
            }
            await finish(machine)
            let mac = machine.mac!
            for id in mac.passes.keys.sorted() { try mac.endPass(id, take: 99) }
        }
        for round in 0..<8 {
            time += round == 3 ? MeetingSync.fullCheckInterval + 1 : MeetingSync.patience + 1
            bucket.forgetCalls()
            for machine in machines {
                await startSync(machine)
                await finish(machine)
            }
            if round > 4, bucket.writes.isEmpty { return }
        }
        throw Broken(description: "never at rest: \(bucket.writes)")
    }

    private func act(_ machine: Machine) async throws {
        time += Double.random(in: 0...40, using: &random)
        if isHarsh, chance(0.08) {
            machine.isFull.toggle()
            hadFullDisk = true
            return note("the disk of \(machine.name) is \(machine.isFull ? "full" : "not full any more")")
        }
        if isHarsh, chance(0.03) {
            quit(machine)
            machine.isElsewhere.toggle()
            machine.wasElsewhere = true
            note("\(machine.name) uses \(machine.isElsewhere ? "another" : "the") bucket")
            return try start(machine)
        }
        switch Int.random(in: 0..<100, using: &random) {
        case 0..<45:
            if machine.isRunning { await step(machine) } else { await startSync(machine, isFull: chance(0.1)) }
        case 45..<50: await finish(machine)
        case 50..<54:
            machine.isOnline.toggle()
            note("\(machine.name) is \(machine.isOnline ? "online" : "offline")")
        case 54..<56:
            quit(machine)
            try start(machine)
        case 56..<59: machine.writesLeft = Int.random(in: 0...12, using: &random)
        case 59..<61: time += Double.random(in: 300...900, using: &random)
        default:
            // The user does nothing while the test counts the writes of the sync.
            let writesLeft = machine.writesLeft
            machine.writesLeft = nil
            if machine.isFull { try useFull(machine) } else { try use(machine) }
            machine.writesLeft = writesLeft
        }
    }

    /// What the user can still do on a full disk. It either works or says that it does not.
    private func useFull(_ machine: Machine) throws {
        let mac = machine.mac!
        guard let id = mac.ids.randomElement(using: &random), mac.record(id) != nil, mac.passes[id] == nil else { return }
        active = machine
        defer { active = nil }
        if chance(0.3) {
            do { try mac.delete(id) } catch is POSIXError {}
            note("\(machine.name) deletes \(id) on a full disk: \(!mac.ids.contains(id))")
            if !mac.ids.contains(id) { deleted.insert(id) }
        } else {
            let (old, new) = (mac.title(id), next("T"))
            do { try mac.setTitle(new, of: id) } catch is POSIXError {}
            note("\(machine.name) titles \(id) \(new) on a full disk: \(mac.title(id) == new)")
            if mac.title(id) == new { titles[id, default: History()].replaced[new] = .some(old) }
        }
    }

    private func use(_ machine: Machine) throws {
        let mac = machine.mac!
        let choice = Int.random(in: 0..<100, using: &random)
        if choice < 18 || mac.ids.isEmpty { return try record(machine) }
        if choice < 34 { return try changeFolders(mac, machine) }
        guard let id = mac.ids.randomElement(using: &random), mac.record(id) != nil else { return }
        switch choice {
        case 34..<56:
            let (old, new) = (mac.title(id), chance(0.12) ? nil : next("T"))
            note("\(machine.name) titles \(id) \(new ?? "nothing"), was \(old ?? "nothing")")
            try mac.setTitle(new, of: id)
            if let new { titles[id, default: History()].replaced[new] = .some(old) } else { clear(&titles[id, default: History()], old) }
        case 56..<76:
            guard mac.passes[id] == nil, let old = mac.people(id).sorted().randomElement(using: &random),
                  let person = people[id]?.first(where: { $0.value.replaced[old] != nil })?.key else { return }
            let new = chance(0.12) ? nil : next("P")
            note("\(machine.name) names \(old) in \(id) \(new ?? "nobody")")
            let speaks = mac.transcript(id)!.speakerNames.contains(old)
            try mac.rename(old, to: new, in: id)
            if let new {
                people[id]![person]!.replaced[new] = .some(old)
            } else if speaks {
                // Loses the lines, and stays among those who were there.
                people[id]![person]!.wasCleared = true
            } else {
                clear(&people[id]![person]!, old)
            }
        case 76..<84:
            note("\(machine.name) transcribes \(id) again")
            try mac.startPass(id)
        case 84..<92:
            guard let busy = mac.passes.keys.sorted().first else { return }
            machine.takes += 1
            note("\(machine.name) is done with \(busy)")
            try mac.endPass(busy, take: machine.takes)
        default:
            guard mac.passes[id] == nil else { return }
            note("\(machine.name) deletes \(id)")
            try mac.delete(id)
            deleted.insert(id)
        }
    }

    private func clear(_ history: inout History, _ old: String?) {
        history.wasCleared = true
        // It counts as replaced by nothing.
        history.replaced["nothing\(next(""))"] = .some(old)
    }

    private func record(_ machine: Machine, isOld: Bool = false) throws {
        let names = [next("P"), next("P")], silent = chance(0.5) ? [next("P")] : []
        let id = try machine.mac!.record(people: names, silent: silent, isOld: isOld)
        note("\(machine.name) records \(id) with \(names + silent)")
        recorded[id] = machines.firstIndex { $0 === machine }!
        people[id] = Dictionary(uniqueKeysWithValues: (names + silent).map { ($0, History(replaced: [$0: nil])) })
        titles[id] = History()
    }

    private func changeFolders(_ mac: FakeMac, _ machine: Machine) throws {
        let folder = mac.folders.folders.randomElement(using: &random)
        switch Int.random(in: 0..<10, using: &random) {
        case 0..<3:
            let (id, name) = (next("F"), next("N"))
            note("\(machine.name) makes the folder \(id), \(name)")
            try mac.changeFolders { $0.create(named: name, id: id) }
            folderNames[id] = History(replaced: [name: nil])
        case 3..<5:
            guard let folder else { return }
            let name = next("N")
            note("\(machine.name) names the folder \(folder.id) \(name)")
            try mac.changeFolders { $0.rename(folder.id, to: name) }
            folderNames[folder.id]!.replaced[name] = .some(folder.name)
        case 5..<9:
            guard let id = mac.ids.randomElement(using: &random) else { return }
            let old = mac.folders.meetings[id]
            let new = chance(0.2) ? nil : folder?.id
            guard new != old else { return }
            note("\(machine.name) puts \(id) into \(new ?? "no folder")")
            try mac.changeFolders { $0.move(id, to: new) }
            movers[id, default: []].insert(machines.firstIndex { $0 === machine }!)
            // A place can come back, so that only a single change is sure to stay.
            if places[id] != nil || new == nil { places[id, default: History()].isUncertain = true } else { places[id] = History(replaced: [new!: nil]) }
        default:
            guard let folder else { return }
            note("\(machine.name) deletes the folder \(folder.id)")
            try mac.changeFolders { $0.delete(folder.id) }
            deletedFolders.insert(folder.id)
            deleters[folder.id] = machine.name
        }
    }

    /// The Mac with version 0.10, whose sync runs in one go but not alone.
    private func oldAct(_ machine: Machine) async throws {
        time += Double.random(in: 1...40, using: &random)
        let mac = machine.mac!
        switch Int.random(in: 0..<10, using: &random) {
        case 0..<3:
            try record(machine, isOld: true)
            machine.old!.pending.insert(mac.ids.last!)
        case 3..<6:
            guard let id = mac.ids.randomElement(using: &random) else { return }
            let (old, new) = (mac.title(id), next("T"))
            note("\(machine.name) (old) titles \(id) \(new)")
            try MeetingStore.setTitle(new, in: mac.folder(id))
            titles[id, default: History()].replaced[new] = .some(old)
            // It writes over what it has not seen.
            markUncertain(R2Layout.objectKey(meetingId: id, fileName: "meeting.json"))
            machine.old!.pending.insert(id)
        default:
            note("\(machine.name) (old) writes everything")
            try await machine.old!.upload(to: bucket) { [self] in
                let other = machines.randomElement(using: &random)!
                if other.old == nil, chance(0.3) { if other.isRunning { await step(other) } else { await startSync(other) } }
            }
            for id in machine.old!.pending { markUncertain(R2Layout.objectKey(meetingId: id, fileName: "meeting.json")) }
            machine.old!.pending = []
        }
    }

    // MARK: - What must hold

    private func expect(_ holds: Bool, _ what: @autoclosure () -> String) throws { if !holds { throw Broken(description: what()) } }

    func check() throws {
        let alive = Set(recorded.keys).subtracting(deleted)
        let index = bucket.index
        try expect(Set(index?.meetings.map(\.id) ?? []) == alive, "index.json lists \(index?.meetings.map(\.id) ?? []), not \(alive)")
        for key in bucket.everWritten {
            try expect(!key.contains("caf") && !key.contains("mic-state"), "\(key) is in the bucket")
        }
        for id in deleted { try expect(bucket.files(of: id).isEmpty, "\(id) is deleted and in the bucket") }
        for (position, machine) in machines.enumerated() {
            let mac = machine.mac!
            try expect(Set(mac.ids) == alive, "\(machine.name) has \(mac.ids), not \(alive.sorted())")
            for id in alive {
                try expect(mac.files(id) == bucket.files(of: id), "\(id) on \(machine.name) differs from the bucket\(Self.dump(mac.files(id)))\n--- in the bucket\(Self.dump(bucket.files(of: id)))\n--- \(mac.sync.state.shared.meetings[id] as Any) \(index?.meetings.first { $0.id == id }?.etags as Any)")
                try expect(mac.hasAudio(id) == (recorded[id] == position), "the audio of \(id) on \(machine.name)")
            }
            try expect(mac.folders == machines[0].mac!.folders, "\(machine.name) has the folders \(mac.folders), not \(machines[0].mac!.folders)")
            try expect(mac.sync.state.hasPendingWork == false, "\(machine.name) still has something to send")
            // What another bucket has or was sent is kept for the day it comes back there.
            let elsewhere = mac.sync.state.others.values
            let left = (try? FileManager.default.subpathsOfDirectory(atPath: machine.directory.appendingPathComponent(SyncedMeetingFiles.directoryName).path)) ?? []
            let known = ["deleted/"] + elsewhere.flatMap { $0.sending.keys.map { "sent/\($0)/" } + $0.meetings.keys.map { "aside/\($0)/" } }
            try expect(!left.contains { file in file.hasSuffix("json") && !known.contains { file.hasPrefix($0) } }, "\(machine.name) still keeps \(left)")
        }
        try checkMeetings(alive, index)
        try checkFolders(alive, index)
        try checkPlacesTold(alive)
        // On a full disk nobody can remember what was told.
        if hadFullDisk { return }
        for event in [WebhookEvent.uploaded, .deleted] {
            for (id, all) in Dictionary(grouping: told.values.filter { $0.event == event }, by: \.meeting) {
                try expect(all.count == 1, "\(event) of \(id) is told \(all.count) times, by \(all.map { machines[$0.machine].name })")
                if event == .uploaded { try expect(all[0].machine == recorded[id], "another Mac tells that \(id) is uploaded") }
            }
        }
        if !usesOldMac { for id in alive { try expect(told.values.contains { $0.event == .uploaded && $0.meeting == id }, "nobody tells that \(id) is uploaded") } }
    }

    /// Nothing is ever delivered here, so what waits says how the receiver will see each meeting.
    private func checkPlacesTold(_ alive: Set<String>) throws {
        for (position, machine) in machines.enumerated() where !machine.wasElsewhere {
            let (mac, name) = (machine.mac!, machine.name)
            for id in alive {
                let place = mac.folders.meetings[id]
                try expect(mac.webhooks.places?[id] == place, "the webhooks of \(name) have \(id) in \(mac.webhooks.places?[id] ?? "no folder"), not \(place ?? "no folder")")
                try expect(mac.webhooks.moving?[id] == nil, "\(name) still waits for \(id) to move")
                let waiting = mac.webhooks.deliveries.filter { $0.meetingId == id }
                try expect(waiting.allSatisfy { $0.folder == place }, "\(name) tells of \(id) in \(waiting.map { $0.folder ?? "no folder" }), not \(place ?? "no folder")")
                try expect(waiting.filter { $0.event == .moved }.count <= 1, "\(name) tells the way of \(id) in parts")
                if movers[id]?.contains(position) != true, !usesOldMac {
                    try expect(!waiting.contains { $0.event == .moved } || !deletedFolders.isEmpty, "\(name) tells of a move of \(id) that it did not make")
                }
                if place != nil, movers[id] == [position], !usesOldMac, !hadFullDisk { try expect(!waiting.isEmpty, "nobody tells that \(id) is in \(place!)") }
            }
        }
    }

    private func checkMeetings(_ alive: Set<String>, _ index: R2Index?) throws {
        let mac = machines[0].mac!
        for id in alive {
            let files = bucket.files(of: id)
            let line = index?.meetings.first { $0.id == id }
            try expect(line?.etags == files.mapValues(\.md5), "the ETags of \(id) in index.json")
            try expect(line?.title == mac.title(id), "the title of \(id) in index.json")
            try expect(line?.recordedBy == machines[recorded[id]!].mac!.identity.id, "who recorded \(id)")
            try expect(MeetingStore.markdown(of: files) == files[MeetingStore.transcriptMarkdownFileName], "transcript.md of \(id)")
            try check(titles[id]!, mac.title(id).map { [$0] } ?? [], "the title of \(id)")
            let transcript = Set(mac.transcript(id)!.segments.compactMap(\.name))
            let cues = Set(MeetingStore.readSpeakerCues(in: mac.folder(id)).compactMap(\.name))
            for (person, history) in people[id]! {
                let names = mac.people(id).filter { history.replaced[$0] != nil }
                try check(history, names.sorted(), "\(person) in \(id)")
                // Taken off one voice, a person is still in the call, and can get a name there and another here.
                try expect(names.count <= 1 || history.wasCleared, "\(person) in \(id) has the names \(names)\(Self.dump(files))")
                try expect(transcript.isDisjoint(with: names) == cues.isDisjoint(with: names), "\(person) in \(id) has a name in one file only")
            }
            try expect(mac.people(id).allSatisfy { name in people[id]!.values.contains { $0.replaced[name] != nil } }, "somebody unknown in \(id)")
        }
    }

    private static func dump(_ files: SyncedFiles) -> String {
        files.filter { $0.key != "transcript.md" }.map { "\n== \($0.key)\n\(String(decoding: $0.value, as: UTF8.self))" }.joined()
    }

    private func check(_ history: History, _ found: [String], _ what: String) throws {
        if found.isEmpty { return try expect(history.wasCleared || history.replaced.isEmpty, "\(what) is gone, and was \(history.latest)") }
        if history.isUncertain { return }
        for value in found { try expect(history.latest.contains(value), "\(what) is \(value), not one of \(history.latest)") }
    }

    private func checkFolders(_ alive: Set<String>, _ index: R2Index?) throws {
        let folders = machines[0].mac!.folders
        try expect(bucket.folders == folders || (bucket.folders == nil && folders == MeetingFolders()), "folders.json in the bucket")
        try expect(Set(folders.folders.map(\.id)).isSuperset(of: Set(folderNames.keys).subtracting(deletedFolders)), "a folder is gone")
        let gone = deletedFolders.filter { id in unheardFolders[id]?.contains { $0 != deleters[id] } != true }
        if !usesOldMac { try expect(gone.isDisjoint(with: folders.folders.map(\.id)), "a deleted folder is back") }
        for folder in folders.folders { try check(folderNames[folder.id]!, [folder.name], "the folder \(folder.id)") }
        for (id, place) in places where alive.contains(id) && !place.isUncertain {
            if let only = place.replaced.keys.first, !deletedFolders.contains(only) { try expect(folders.meetings[id] == only, "\(id) is not in \(only)") }
        }
        try expect(folders.meetings.keys.allSatisfy(alive.contains), "a place for a deleted meeting")
        try expect((index?.folders.map(\.name) ?? []) == folders.folders.map(\.name), "the folders in index.json")
        for line in index?.meetings ?? [] { try expect(line.folderId == folders.meetings[line.id], "the folder of \(line.id) in index.json") }
    }
}
