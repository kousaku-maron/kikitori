import AppKit
import Combine
import Foundation
import MeetingCore
import Network

/// Tells the receivers the user registered what happened to the meetings. `WebhookState` decides what
/// is sent; this keeps it on disk and sends it. Each receiver has a task of its own, so a slow one
/// holds up neither the others nor the app.
@MainActor
final class WebhookService: ObservableObject {
    @Published private(set) var state: WebhookState { didSet { if state != oldValue { store.save(state) } } }
    /// The URLs with their secret part hidden, for the settings. Never on disk.
    @Published private(set) var maskedURLs: [WebhookEndpoint.ID: String] = [:]
    @Published private(set) var signed: Set<WebhookEndpoint.ID> = []
    @Published private(set) var testing: Set<WebhookEndpoint.ID> = []

    private let store: WebhookStore
    private let addresses: WebhookAddressStorage
    private let sender: WebhookSending
    private let now: () -> Date
    private var sending: [WebhookEndpoint.ID: Task<Void, Never>] = [:]
    private var alarm: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var activation: AnyCancellable?

    init(store: WebhookStore = WebhookStore(), addresses: WebhookAddressStorage = KeychainWebhookAddresses(),
         sender: WebhookSending = HTTPWebhookSender(), now: @escaping () -> Date = Date.init) {
        (self.store, self.addresses, self.sender, self.now) = (store, addresses, sender, now)
        state = store.load()
    }

    deinit {
        pathMonitor?.cancel()
        alarm?.cancel()
        sending.values.forEach { $0.cancel() }
    }

    /// Hears from the sync and, through the hooks it returns, from the library.
    func listening(to sync: R2SyncService) -> MeetingSyncHooks {
        change { state, _ in state.begin(places: sync.knownPlaces) }
        sync.published = { [weak self] news, contents in self?.change { $0.published(news, in: contents, now: $1) } }
        sync.learned = { [weak self] meetings in self?.change { state, _ in state.learned(meetings) } }
        sync.forgotten = { [weak self] ids in self?.change { state, _ in state.forgetForGood(ids) } }
        var hooks = sync.hooks
        let delete = hooks.deleteMeeting
        hooks.deleteMeeting = { [weak self] id in
            self?.change { state, _ in state.forget(id) }
            delete(id)
        }
        let foldersChanged = hooks.foldersChanged
        hooks.foldersChanged = { [weak self] old, new in
            // First, so that the sync cannot be done before it is known who moved them.
            self?.change { $0.moved(from: old, to: new, now: $1) }
            foldersChanged(old, new)
        }
        hooks.transcribedMeeting = { [weak self, weak sync] record, folder in
            // Its own Mac tells about a meeting that another one recorded.
            if sync?.isRecordedElsewhere(record) == true { return }
            self?.change { $0.transcribed(record.id, endedAt: record.endedAt ?? record.startedAt, folder: folder, now: $1) }
        }
        return hooks
    }

    /// Goes on with what the last launch left, and again when the network or the user is back.
    func start() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.networkCameBack() }
        }
        monitor.start(queue: DispatchQueue(label: "app.kikitori.webhooks.network"))
        pathMonitor = monitor
        activation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sendDue() } }
        sendDue()
    }

    func networkCameBack() { change { $0.networkCameBack(now: $1) } }

    // MARK: - The settings

    func readAddresses() {
        for endpoint in state.endpoints { show(addresses.load(endpoint.id), of: endpoint.id) }
    }

    /// What `add` would refuse, before the label is typed too.
    @discardableResult
    func check(newURL typed: String) throws(WebhookInputError) -> WebhookAddress {
        let address = try WebhookAddress(url: typed)
        try checkIsNew(address)
        return address
    }

    func add(url: String, label: String = "") throws(WebhookInputError) {
        let address = try check(newURL: url)
        var endpoint = WebhookEndpoint(id: UUID(), registeredAt: now())
        endpoint.setLabel(label)
        try save(address, for: endpoint.id)
        state.endpoints.append(endpoint)
    }

    func replaceURL(of id: WebhookEndpoint.ID, with typed: String) throws(WebhookInputError) {
        // The keychain may have lost the old one.
        var address: WebhookAddress
        if let old = addresses.load(id) {
            address = old
            try address.replaceURL(typed)
        } else {
            address = try WebhookAddress(url: typed)
        }
        if address.url != addresses.load(id)?.url { try checkIsNew(address) }
        try save(address, for: id)
        sendAnew(id)
    }

    /// nil sends without a signature.
    func replaceKey(of id: WebhookEndpoint.ID, with key: WebhookKey?) throws(WebhookInputError) {
        guard var address = addresses.load(id) else { throw .notSaved }
        address.replaceKey(key)
        try save(address, for: id)
        sendAnew(id)
    }

    func key(of id: WebhookEndpoint.ID) -> String? { addresses.load(id)?.key }

    func setOn(_ isOn: Bool, _ id: WebhookEndpoint.ID) {
        edit(id) { endpoint, now in
            endpoint.turn(on: isOn, now: now)
            endpoint.pausedUntil = nil
            if isOn { endpoint.trouble = nil }
        }
        if !isOn { stopSending(to: id) }
    }

    /// Leaves the sending alone, which has nothing to do with it.
    func setLabel(_ typed: String, _ id: WebhookEndpoint.ID) {
        guard let index = state.endpoints.firstIndex(where: { $0.id == id }) else { return }
        state.endpoints[index].setLabel(typed)
    }

    func setEvents(_ events: Set<WebhookEvent>, _ id: WebhookEndpoint.ID) { edit(id) { $0.listen(to: events, in: $0.folders, now: $1) } }

    /// nil for all meetings.
    func setFolders(_ folders: Set<MeetingFolders.Folder.ID>?, _ id: WebhookEndpoint.ID) { edit(id) { $0.listen(to: $0.events, in: folders, now: $1) } }

    func remove(_ id: WebhookEndpoint.ID) {
        stopSending(to: id)
        change { state, _ in
            state.endpoints.removeAll { $0.id == id }
            state.dropUnwanted()
        }
        addresses.delete(id)
        show(nil, of: id)
    }

    /// Sends `webhook.test` once, now, also to a receiver that is off.
    func test(_ id: WebhookEndpoint.ID) async {
        guard testing.insert(id).inserted else { return }
        let result = await attempt(.test(at: now()), to: id)
        testing.remove(id)
        change { $0.note(result, from: id, now: $1) }
    }

    private func edit(_ id: WebhookEndpoint.ID, _ change: (inout WebhookEndpoint, Date) -> Void) {
        self.change { state, now in
            guard let index = state.endpoints.firstIndex(where: { $0.id == id }) else { return }
            change(&state.endpoints[index], now)
            state.dropUnwanted()
        }
    }

    private func checkIsNew(_ address: WebhookAddress) throws(WebhookInputError) {
        if state.endpoints.contains(where: { addresses.load($0.id)?.url == address.url }) { throw .alreadyThere }
    }

    private func save(_ address: WebhookAddress, for id: WebhookEndpoint.ID) throws(WebhookInputError) {
        guard addresses.save(address, for: id) else { throw .notSaved }
        show(address, of: id)
    }

    private func show(_ address: WebhookAddress?, of id: WebhookEndpoint.ID) {
        maskedURLs[id] = address?.masked
        if address?.key == nil { signed.remove(id) } else { signed.insert(id) }
    }

    // MARK: - Sending

    private func change(_ change: (inout WebhookState, Date) -> Void) {
        var changed = state
        change(&changed, now())
        state = changed
        sendDue()
    }

    private func stopSending(to id: WebhookEndpoint.ID) { sending.removeValue(forKey: id)?.cancel() }

    /// An attempt with the old address must not count for the new one.
    private func sendAnew(_ id: WebhookEndpoint.ID) {
        stopSending(to: id)
        change { $0.addressChanged(id, now: $1) }
    }

    func sendDue() {
        var current = state
        current.dropExpired(now: now())
        if current != state { state = current }
        for endpoint in state.endpoints where sending[endpoint.id] == nil {
            guard let delivery = state.nextDelivery(to: endpoint, now: now()) else { continue }
            state.began(delivery.id)
            sending[endpoint.id] = Task { [weak self] in
                guard let result = await self?.attempt(delivery.message, to: endpoint.id), !Task.isCancelled, let self else { return }
                sending[endpoint.id] = nil
                log.info("webhook \(delivery.event.rawValue, privacy: .public), attempt \(delivery.attempts + 1): \(String(describing: result), privacy: .public)")
                change { $0.finish(delivery.id, result, now: $1) }
            }
        }
        setAlarm()
    }

    private func setAlarm() {
        alarm?.cancel()
        alarm = nil
        guard let next = state.nextAttempt(without: Set(sending.keys)) else { return }
        let wait = max(next.timeIntervalSince(now()), 0.01)
        alarm = Task { [weak self] in
            // This clock goes on while the Mac sleeps.
            try? await Task.sleep(for: .seconds(wait), clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.sendDue()
        }
    }

    private nonisolated func attempt(_ message: WebhookMessage, to id: WebhookEndpoint.ID) async -> WebhookResult {
        guard let address = addresses.load(id) else { return .failed(.noAddress) }
        return await sender.send(message, to: address)
    }
}
