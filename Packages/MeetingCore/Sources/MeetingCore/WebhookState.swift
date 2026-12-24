import Foundation
import KikitoriR2

/// One receiver, without its URL and its key: those are in the keychain under `id`.
public struct WebhookEndpoint: Codable, Equatable, Identifiable {
    public struct Trouble: Codable, Equatable {
        public var failure: WebhookFailure
        public var gaveUp = false
    }

    public let id: UUID
    /// Meetings that ended before this are never told about.
    let registeredAt: Date
    /// What the user calls it, or nil; never blank. It stays on this Mac.
    public private(set) var label: String?
    public var isOn = true
    public var events: Set<WebhookEvent>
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
}

/// One event on its way to one receiver.
public struct WebhookDelivery: Codable, Equatable, Identifiable {
    public struct ID: Codable, Hashable {
        public let endpoint: WebhookEndpoint.ID
        /// The same for every receiver and every attempt, so that a receiver can drop a repeat.
        let message: String
    }

    public let id: ID
    public let event: WebhookEvent
    let meetingId: String
    let occurredAt: Date
    public var attempts = 0
    var nextAttempt: Date
    var failedOffline = false

    public var message: WebhookMessage { WebhookMessage(id: id.message, type: event.rawValue, occurredAt: occurredAt, meetingId: meetingId) }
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

/// Everything the webhooks remember, in one file, so that noting an event and putting it in line are
/// one write: a crash can repeat a delivery with its ID, but can neither lose an event nor make two
/// of it. The rules on what to tell whom are here; `WebhookService` does the sending.
public struct WebhookState: Codable, Equatable {
    static let currentVersion = 1
    /// How long after the event it is still sent.
    static let lifetime: TimeInterval = 86_400
    /// The waits after each failure; the last one repeats. Together they end at `lifetime`.
    static let waits: [TimeInterval] = [5, 300, 1800, 7200, 18_000, 36_000]
    /// How long a meeting must stay as it is before its change is told.
    static let quietTime: TimeInterval = 60

    private struct Meeting: Codable, Equatable {
        var endedAt: Date
        /// The content last told about, or nil while the meeting has no final text in the bucket.
        var told: String?
    }

    private(set) var version = currentVersion
    public var endpoints: [WebhookEndpoint] = []
    public private(set) var deliveries: [WebhookDelivery] = []
    /// The meetings in the bucket, whether anybody listened or not.
    private var bucket: [String: Meeting] = [:]

    // MARK: - What happened

    public mutating func transcribed(_ meetingId: String, endedAt: Date, now: Date) {
        enqueue(.transcribed, meetingId, endedAt: endedAt, now: now)
    }

    /// The bucket has these meetings, and its index.json names them.
    public mutating func published(_ meetings: [PublishedMeeting], now: Date) {
        for meeting in meetings {
            let told = bucket[meeting.id]?.told
            bucket[meeting.id] = Meeting(endedAt: meeting.endedAt, told: meeting.isFinal ? meeting.content : told)
            guard meeting.isFinal, meeting.content != told else { continue }
            if told == nil {
                // The Mac that recorded it tells that it is there.
                if meeting.isCopy == true { continue }
                enqueue(.uploaded, meeting.id, endedAt: meeting.endedAt, now: now)
            } else {
                // The new one says all that an older one would.
                deliveries.removeAll { $0.event == .updated && $0.meetingId == meeting.id }
                enqueue(.updated, meeting.id, endedAt: meeting.endedAt, after: Self.quietTime, now: now)
            }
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
            bucket[id] = nil
            forget(id)
        }
    }

    /// The bucket no longer has this meeting, nor does its index.json.
    public mutating func unpublished(_ meetingId: String, now: Date) {
        guard let meeting = bucket.removeValue(forKey: meetingId) else { return }
        enqueue(.deleted, meetingId, endedAt: meeting.endedAt, now: now)
    }

    /// The user deleted the meeting, so nobody should be told to go and read it.
    public mutating func forget(_ meetingId: String) { deliveries.removeAll { $0.meetingId == meetingId && $0.event != .deleted } }

    private mutating func enqueue(_ event: WebhookEvent, _ meetingId: String, endedAt: Date, after wait: TimeInterval = 0, now: Date) {
        let message = WebhookMessage.makeID()
        for endpoint in endpoints where endpoint.isOn && endpoint.events.contains(event) && endedAt >= endpoint.registeredAt {
            deliveries.append(WebhookDelivery(id: .init(endpoint: endpoint.id, message: message), event: event, meetingId: meetingId,
                                              occurredAt: now, nextAttempt: now.addingTimeInterval(wait)))
        }
    }

    // MARK: - Sending

    public func nextDelivery(to endpoint: WebhookEndpoint, now: Date) -> WebhookDelivery? {
        guard endpoint.isOn, (endpoint.pausedUntil ?? now) <= now else { return nil }
        return deliveries.first { $0.id.endpoint == endpoint.id && $0.nextAttempt <= now }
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
        let wanted = Dictionary(uniqueKeysWithValues: endpoints.filter(\.isOn).map { ($0.id, $0.events) })
        deliveries.removeAll { wanted[$0.id.endpoint]?.contains($0.event) != true }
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
        if let state = try? decoder.decode(WebhookState.self, from: data), state.version == WebhookState.currentVersion { return state }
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
