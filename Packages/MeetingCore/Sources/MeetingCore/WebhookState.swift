import Foundation
import KikitoriR2

/// One receiver, without its URL and its key: those are in the keychain under `id`.
public struct WebhookEndpoint: Codable, Equatable, Identifiable {
    public struct Trouble: Codable, Equatable {
        public var failure: WebhookFailure
        public var gaveUp = false
    }

    public let id: UUID
    /// Of meetings that ended before this it hears only when they are moved, and from then on.
    let registeredAt: Date
    /// What the user calls it, or nil; never blank. It stays on this Mac.
    public private(set) var label: String?
    public var isOn = true
    public private(set) var events: Set<WebhookEvent>
    /// The only folders whose meetings it is told about, also when they are gone; nil for all meetings.
    public private(set) var folders: Set<MeetingFolders.Folder.ID>?
    /// Moves made before this are not told about; nil for `registeredAt`.
    private(set) var hearsMovesFrom: Date?
    /// The meetings from before `registeredAt` that it has been told about, because they were moved.
    private(set) var olderMeetings: Set<String>?
    public var lastSentAt: Date?
    /// What went wrong since `lastSentAt`.
    public var trouble: Trouble?
    /// The receiver asked to be left alone until then (Retry-After).
    public var pausedUntil: Date?
}

extension WebhookEndpoint {
    public init(id: UUID, registeredAt: Date, events: Set<WebhookEvent> = [.uploaded]) {
        self.init(id: id, registeredAt: registeredAt, isOn: true, events: events)
    }

    public mutating func setLabel(_ typed: String) {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        label = text.isEmpty ? nil : text
    }

    /// What is already where it now listens is no news.
    public mutating func listen(to events: Set<WebhookEvent>, in folders: Set<MeetingFolders.Folder.ID>?, now: Date) {
        if folders != self.folders || (events.contains(.moved) && !self.events.contains(.moved)) { hearsMovesFrom = now }
        (self.events, self.folders) = (events, folders)
    }

    public mutating func turn(on isOn: Bool, now: Date) {
        if isOn && !self.isOn { hearsMovesFrom = now }
        self.isOn = isOn
    }

    func covers(_ folder: MeetingFolders.Folder.ID?) -> Bool { folders.map { chosen in folder.map(chosen.contains) ?? false } ?? true }

    func knows(_ meetingId: String, endedAt: Date) -> Bool { endedAt >= registeredAt || olderMeetings?.contains(meetingId) == true }

    fileprivate func wants(_ delivery: WebhookDelivery) -> Bool {
        guard isOn, events.contains(delivery.event) else { return false }
        return covers(delivery.folder) || (delivery.move.map { covers($0.from) } ?? false)
    }

    fileprivate mutating func heard(of older: String) { olderMeetings = (olderMeetings ?? []).union([older]) }
    fileprivate mutating func forget(_ meetingId: String) { if olderMeetings?.remove(meetingId) != nil, olderMeetings == [] { olderMeetings = nil } }
}

/// One event on its way to one receiver.
public struct WebhookDelivery: Codable, Equatable, Identifiable {
    public struct ID: Codable, Hashable {
        public let endpoint: WebhookEndpoint.ID
        /// The same for every receiver and every attempt, so that a receiver can drop a repeat.
        let message: String
    }

    struct Move: Codable, Equatable {
        let from: MeetingFolders.Folder.ID?
        /// Where the receiver may think that the meeting is, the latest last: an attempt that failed can
        /// have arrived all the same.
        var believed: [MeetingFolders.Folder.ID?]
    }

    public let id: ID
    public let event: WebhookEvent
    let meetingId: String
    let occurredAt: Date
    /// Where the meeting is; of a deleted one, where it was.
    fileprivate(set) var folder: MeetingFolders.Folder.ID?
    /// Only of `meeting.moved`.
    fileprivate(set) var move: Move?
    public var attempts = 0
    /// Whether any attempt has begun. `attempts` starts again at 0 when the receiver is back.
    fileprivate(set) var wasTried: Bool?
    var nextAttempt: Date
    var failedOffline = false

    public var message: WebhookMessage {
        WebhookMessage(id: id.message, type: event.rawValue, occurredAt: occurredAt,
                       data: move.map { ["meetingId": meetingId, "folderId": folder, "previousFolderId": $0.from] } ?? ["meetingId": meetingId, "folderId": folder])
    }
}

/// A meeting whose files and whose line in index.json are in the bucket.
public struct PublishedMeeting: Codable, Equatable {
    let id: String
    let endedAt: Date
    /// Changes with the title, the text, and the names, and with nothing else.
    let content: String
    /// Whether the text is that of a final pass.
    let isFinal: Bool
    /// Whether another Mac recorded it, and so tells that it is there. nil means no.
    var isCopy: Bool?
}

extension PublishedMeeting {
    init(record: MeetingRecord, files: SyncedFiles, isFinal: Bool, isMine: Bool) {
        var content = Data((record.title ?? "").utf8)
        for name in [MeetingStore.transcriptFileName, MeetingStore.participantsFileName] {
            guard let data = files[name] else { continue }
            content += Data("\0\(name)\0".utf8) + data
        }
        self.init(id: record.id, endedAt: record.endedAt ?? record.startedAt, content: R2Crypto.sha256Hex(content),
                  isFinal: isFinal, isCopy: isMine ? nil : true)
    }
}

/// What a reader of the bucket finds in it now.
public struct BucketContents {
    let meetings: [R2MeetingSummary]
    /// Whether that has every change of the folders that was made on this Mac.
    let hasAllMoves: Bool
}

/// Everything the webhooks remember, in one file, so that noting an event and putting it in line are
/// one write: a crash can repeat a delivery with its ID, but can neither lose an event nor make two
/// of it. The rules on what to tell whom are here; `WebhookService` does the sending.
public struct WebhookState: Codable, Equatable {
    /// Version 1 (up to 0.14) knows no folders. It would send every meeting to a receiver that chose some,
    /// so it must not read this file.
    static let currentVersion = 2
    /// How long after the event it is still sent.
    static let lifetime: TimeInterval = 86_400
    /// The waits after each failure; the last one repeats. Together they end at `lifetime`.
    static let waits: [TimeInterval] = [5, 300, 1800, 7200, 18_000, 36_000]
    /// How long a meeting must stay as it is before its change is told.
    static let quietTime: TimeInterval = 60

    private struct Meeting: Codable, Equatable {
        var endedAt: Date
        /// The content last told about, or nil while the meeting has no final text in the bucket. Empty
        /// when only its place is known.
        var told: String?
    }

    fileprivate(set) var version = currentVersion
    public var endpoints: [WebhookEndpoint] = []
    public private(set) var deliveries: [WebhookDelivery] = []
    /// The meetings in the bucket, whether anybody listened or not.
    private var bucket: [String: Meeting] = [:]
    /// Meeting → folder, as the bucket had them last. nil until that is known.
    private(set) var places: [String: MeetingFolders.Folder.ID]?
    /// The meetings that the user moved on this Mac, and when, until the bucket has them there.
    private(set) var moving: [String: Date]?

    // MARK: - What happened

    /// `folder` is where the meeting is on this Mac.
    public mutating func transcribed(_ meetingId: String, endedAt: Date, folder: MeetingFolders.Folder.ID?, now: Date) {
        enqueue(.transcribed, meetingId, endedAt: endedAt, folder: folder, now: now)
    }

    /// Call it at every start: what is somewhere already did not move there.
    public mutating func begin(places known: [String: MeetingFolders.Folder.ID]) {
        guard places == nil else { return }
        places = known
        // What version 1 left in line.
        for index in deliveries.indices { deliveries[index].folder = known[deliveries[index].meetingId] }
    }

    /// The user moved meetings on this Mac, or deleted the folder that they were in.
    public mutating func moved(from old: MeetingFolders, to new: MeetingFolders, now: Date) {
        for id in Set(old.meetings.keys).union(new.meetings.keys) where old.meetings[id] != new.meetings[id] { moving = (moving ?? [:]).merging([id: now]) { $1 } }
    }

    /// The bucket has what this Mac changed, and its index.json says so.
    public mutating func published(_ news: R2Publication, in contents: BucketContents, now: Date) {
        news.deleted.forEach { unpublished($0, now: now) }
        let there = contents.meetings.reduce(into: [:]) { $0[$1.id] = $1.folderId }
        let told = published(news.uploaded, places: there, now: now)
        for meeting in contents.meetings {
            place(meeting, movedAt: moving?[meeting.id], told: told[meeting.id] ?? [], now: now)
            // Until then it may still be where it was.
            if contents.hasAllMoves { moving?[meeting.id] = nil }
        }
        if moving == [:] { moving = nil }
    }

    /// Returns who is told that a meeting is there.
    private mutating func published(_ meetings: [PublishedMeeting], places: [String: MeetingFolders.Folder.ID], now: Date) -> [String: Set<WebhookEndpoint.ID>] {
        var all: [String: Set<WebhookEndpoint.ID>] = [:]
        for meeting in meetings {
            let folder = places[meeting.id]
            let told = bucket[meeting.id]?.told
            bucket[meeting.id] = Meeting(endedAt: meeting.endedAt, told: meeting.isFinal ? meeting.content : told)
            guard meeting.isFinal, meeting.content != told else { continue }
            if told == nil {
                // The Mac that recorded it tells that it is there.
                if meeting.isCopy == true { continue }
                all[meeting.id] = enqueue(.uploaded, meeting.id, endedAt: meeting.endedAt, folder: folder, now: now)
            } else {
                // The new one says all that an older one would.
                deliveries.removeAll { $0.event == .updated && $0.meetingId == meeting.id }
                enqueue(.updated, meeting.id, endedAt: meeting.endedAt, folder: folder, after: Self.quietTime, now: now)
            }
        }
        return all
    }

    /// The bucket has the meeting where `meeting` says. `movedAt` is nil when another Mac put it there,
    /// and tells about it.
    private mutating func place(_ meeting: R2MeetingSummary, movedAt: Date?, told: Set<WebhookEndpoint.ID>, now: Date) {
        let (id, old, new, endedAt) = (meeting.id, places?[meeting.id], meeting.folderId, meeting.endedAt ?? meeting.startedAt)
        guard old != new else { return }
        places = places ?? [:]
        places?[id] = new
        let message = WebhookMessage.makeID()
        for endpoint in endpoints {
            // What is about to be sent must neither name the old folder nor go to who chose only that one.
            deliveries.removeAll { $0.id.endpoint == endpoint.id && $0.meetingId == id && ![.moved, .deleted].contains($0.event) && !endpoint.covers(new) }
            for index in deliveries.indices where deliveries[index].id.endpoint == endpoint.id && deliveries[index].meetingId == id && deliveries[index].wasTried != true {
                deliveries[index].folder = new
            }
            let waiting = deliveries.firstIndex { $0.id.endpoint == endpoint.id && $0.meetingId == id && $0.event == .moved }.map { deliveries.remove(at: $0) }
            let isNews = movedAt.map { $0 >= endpoint.hearsMovesFrom ?? endpoint.registeredAt } == true && !told.contains(endpoint.id)
            guard isNews || waiting != nil, endpoint.isOn, endpoint.events.contains(.moved) else { continue }
            var believed = waiting?.move?.believed ?? [old]
            if let waiting, waiting.wasTried == true { believed.append(waiting.folder) }
            guard let from = believed.last(where: { $0 != new && (endpoint.covers($0) || endpoint.covers(new)) }) else { continue }
            if bucket[id] == nil { bucket[id] = Meeting(endedAt: endedAt, told: meeting.pass == "final" ? "" : nil) }
            deliveries.append(WebhookDelivery(id: .init(endpoint: endpoint.id, message: message), event: .moved, meetingId: id, occurredAt: now, folder: new,
                                              move: .init(from: from, believed: believed), nextAttempt: now.addingTimeInterval(Self.quietTime)))
        }
    }

    /// Another Mac wrote these, and tells about it.
    public mutating func learned(_ meetings: [PublishedMeeting]) {
        for meeting in meetings {
            bucket[meeting.id] = Meeting(endedAt: meeting.endedAt, told: meeting.isFinal ? meeting.content : bucket[meeting.id]?.told)
        }
    }

    /// Another Mac deleted these, and tells about it.
    public mutating func forgetForGood(_ meetingIds: [String]) {
        for id in meetingIds {
            forget(id)
            forgetTraces(of: id)
        }
    }

    private mutating func forgetTraces(of id: String) {
        bucket[id] = nil
        places?[id] = nil
        for index in endpoints.indices { endpoints[index].forget(id) }
    }

    /// The bucket no longer has this meeting, nor does its index.json.
    private mutating func unpublished(_ meetingId: String, now: Date) {
        if let meeting = bucket[meetingId] { enqueue(.deleted, meetingId, endedAt: meeting.endedAt, folder: places?[meetingId], now: now) }
        forgetTraces(of: meetingId)
    }

    /// The user deleted the meeting, so nobody should be told to go and read it. That it left the folder
    /// that a receiver chose is all that this one hears.
    public mutating func forget(_ meetingId: String) {
        moving?[meetingId] = nil
        deliveries.removeAll { delivery in
            guard delivery.meetingId == meetingId, delivery.event != .deleted else { return false }
            return delivery.move == nil || endpoints.first { $0.id == delivery.id.endpoint }?.covers(delivery.folder) != false
        }
    }

    @discardableResult
    private mutating func enqueue(_ event: WebhookEvent, _ meetingId: String, endedAt: Date, folder: MeetingFolders.Folder.ID?, after wait: TimeInterval = 0,
                                  now: Date) -> Set<WebhookEndpoint.ID> {
        let message = WebhookMessage.makeID()
        let told = endpoints.filter { $0.isOn && $0.events.contains(event) && $0.covers(folder) && $0.knows(meetingId, endedAt: endedAt) }.map(\.id)
        for id in told {
            deliveries.append(WebhookDelivery(id: .init(endpoint: id, message: message), event: event, meetingId: meetingId,
                                              occurredAt: now, folder: folder, nextAttempt: now.addingTimeInterval(wait)))
        }
        return Set(told)
    }

    // MARK: - Sending

    public func nextDelivery(to endpoint: WebhookEndpoint, now: Date) -> WebhookDelivery? {
        guard endpoint.isOn, (endpoint.pausedUntil ?? now) <= now else { return nil }
        return deliveries.first { $0.id.endpoint == endpoint.id && $0.nextAttempt <= now }
    }

    /// Call it before each attempt.
    public mutating func began(_ id: WebhookDelivery.ID) {
        guard let index = deliveries.firstIndex(where: { $0.id == id }) else { return }
        deliveries[index].wasTried = true
        let (meeting, isMove) = (deliveries[index].meetingId, deliveries[index].move != nil)
        // From now on it also hears what happens to this one.
        guard isMove, let endedAt = bucket[meeting]?.endedAt, let place = endpoints.firstIndex(where: { $0.id == id.endpoint }),
              !endpoints[place].knows(meeting, endedAt: endedAt) else { return }
        endpoints[place].heard(of: meeting)
    }

    /// When there is next something to do, without counting the receivers in `busy`.
    public func nextAttempt(without busy: Set<WebhookEndpoint.ID>) -> Date? {
        endpoints.filter { !busy.contains($0.id) }.compactMap { endpoint in
            deliveries.filter { $0.id.endpoint == endpoint.id }.map(\.nextAttempt).min().map { max($0, endpoint.pausedUntil ?? $0) }
        }.min()
    }

    /// `jitter` stretches the wait a little, so that many senders do not return at once.
    public mutating func finish(_ id: WebhookDelivery.ID, _ result: WebhookResult, jitter: Double = .random(in: 1...1.1), now: Date) {
        guard let index = deliveries.firstIndex(where: { $0.id == id }) else { return }
        switch result {
        case .delivered:
            deliveries.remove(at: index)
        case .failed(let failure, _):
            let end = deliveries[index].occurredAt.addingTimeInterval(Self.lifetime)
            let wait = Self.waits[min(deliveries[index].attempts, Self.waits.count - 1)] * jitter
            deliveries[index].attempts += 1
            deliveries[index].failedOffline = failure == .offline
            // The last attempt comes right at the end of the day.
            deliveries[index].nextAttempt = min(now.addingTimeInterval(wait), end)
            if now >= end { deliveries.remove(at: index) }
            note(result, from: id.endpoint, gaveUp: now >= end, now: now)
            return
        }
        note(result, from: id.endpoint, now: now)
    }

    /// Keeps what an attempt or a test says about its receiver.
    public mutating func note(_ result: WebhookResult, from id: WebhookEndpoint.ID, gaveUp: Bool = false, now: Date) {
        guard let index = endpoints.firstIndex(where: { $0.id == id }) else { return }
        switch result {
        case .delivered:
            endpoints[index].lastSentAt = now
            endpoints[index].trouble = nil
            endpoints[index].pausedUntil = nil
            // It is back, so what failed before need not wait for its turn.
            retry(at: now) { $0.id.endpoint == id && $0.attempts > 0 }
        case .failed(let failure, let retryAfter):
            endpoints[index].trouble = .init(failure: failure, gaveUp: gaveUp)
            endpoints[index].pausedUntil = retryAfter.map { min($0, now.addingTimeInterval(Self.lifetime)) }
            if failure == .status(410) { endpoints[index].isOn = false }
        }
        dropUnwanted()
    }

    /// Gives up on what is a day old, as after the app was closed for long.
    public mutating func dropExpired(now: Date) {
        let expired = deliveries.filter { now >= $0.occurredAt.addingTimeInterval(Self.lifetime + 3600) }
        guard !expired.isEmpty else { return }
        deliveries.removeAll(where: expired.contains)
        for index in endpoints.indices where expired.contains(where: { $0.id.endpoint == endpoints[index].id }) {
            endpoints[index].trouble = .init(failure: endpoints[index].trouble?.failure ?? .notRunning, gaveUp: true)
        }
    }

    public mutating func networkCameBack(now: Date) { retry(at: now) { $0.failedOffline } }

    /// The user corrected the address, so everything in line goes there now.
    public mutating func addressChanged(_ id: WebhookEndpoint.ID, now: Date) {
        guard let index = endpoints.firstIndex(where: { $0.id == id }) else { return }
        endpoints[index].trouble = nil
        endpoints[index].pausedUntil = nil
        retry(at: now) { $0.id.endpoint == id && $0.attempts > 0 }
    }

    private mutating func retry(at now: Date, where isMeant: (WebhookDelivery) -> Bool) {
        for index in deliveries.indices where isMeant(deliveries[index]) {
            deliveries[index].nextAttempt = min(deliveries[index].nextAttempt, now)
            deliveries[index].attempts = 0
            deliveries[index].failedOffline = false
        }
    }

    /// Takes out of the line what no receiver wants any more: it is gone or off, or lost interest.
    public mutating func dropUnwanted() {
        let endpoints = Dictionary(uniqueKeysWithValues: endpoints.map { ($0.id, $0) })
        deliveries.removeAll { endpoints[$0.id.endpoint]?.wants($0) != true }
    }
}

/// Reads and writes `webhooks.json`. A file that this version cannot read is moved aside, as
/// `terms.json` is.
public struct WebhookStore {
    static let fileName = "webhooks.json"
    static let brokenFileName = "webhooks.json.broken"

    let directory: URL

    public init(directory: URL = AppEdition.current.dataDirectory) { self.directory = directory }

    public func load() -> WebhookState {
        let file = directory.appendingPathComponent(Self.fileName)
        guard let data = try? Data(contentsOf: file) else { return WebhookState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if var state = try? decoder.decode(WebhookState.self, from: data), (1...WebhookState.currentVersion).contains(state.version) {
            state.version = WebhookState.currentVersion
            return state
        }
        log.error("webhooks.json is unreadable; moved aside to \(Self.brokenFileName, privacy: .public)")
        let broken = directory.appendingPathComponent(Self.brokenFileName)
        try? FileManager.default.removeItem(at: broken)
        try? FileManager.default.moveItem(at: file, to: broken)
        return WebhookState()
    }

    public func save(_ state: WebhookState) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try MeetingStore.writeAtomically(try encoder.encode(state), named: Self.fileName, in: directory)
        } catch {
            log.error("webhooks.json save failed: \(String(describing: error), privacy: .public)")
        }
    }
}
