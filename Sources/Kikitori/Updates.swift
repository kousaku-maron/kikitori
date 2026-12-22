import Combine
import Foundation
import Sparkle

/// Keeps updates away from a recording and its final pass: nothing is checked or installed until
/// they end, and then whatever was held back goes on by itself.
@MainActor
final class UpdateGate {
    private enum State {
        case open
        /// A check came while busy; it runs again when the work ends.
        case missedCheck
        /// The user agreed to an update while busy; this installs it.
        case waiting(() -> Void)
        /// Sparkle is about to quit the app to replace it.
        case relaunching
    }

    private var state = State.open
    private let checkAgain: () -> Void

    init(checkAgain: @escaping () -> Void) { self.checkAgain = checkAgain }

    /// Recording, or running a final pass or an export.
    var isBusy = false {
        didSet {
            guard !isBusy else { return }
            switch state {
            case .open, .relaunching: break
            case .missedCheck:
                state = .open
                checkAgain()
            case .waiting(let install):
                state = .relaunching
                install()
            }
        }
    }

    func mayCheck() -> Bool {
        if isBusy, case .open = state { state = .missedCheck }
        return !isBusy
    }

    /// Returns whether the update has to wait; `install` then runs when the work ends.
    func postpones(_ install: @escaping () -> Void) -> Bool {
        state = isBusy ? .waiting(install) : .relaunching
        return isBusy
    }

    /// Sparkle asks to postpone only once, a moment before it quits the app, and a recording can
    /// start in between. Returns false for that quit, and `quit` runs when the work ends.
    func mayQuit(orLater quit: @escaping () -> Void) -> Bool {
        guard isBusy, case .relaunching = state else { return true }
        state = .waiting(quit)
        return false
    }

    /// The update was installed, dismissed, or failed, so a later quit is the user's own.
    func updateEnded() {
        if case .missedCheck = state { return }
        state = .open
    }
}

/// Looks for a new version when the app starts and once a day, and on request (docs/release.md).
/// Sparkle shows its own windows. It checks nothing before `start`, so tests and scripted runs stay offline.
@MainActor
final class Updates: NSObject, ObservableObject {
    @Published private(set) var isBusy: Bool
    @Published private var sparkleIsReady: Bool
    @Published var checksAutomatically = true {
        didSet { controller?.updater.automaticallyChecksForUpdates = checksAutomatically }
    }

    /// What this build is, for the settings.
    let version: String
    private var controller: SPUStandardUpdaterController?
    private(set) lazy var gate = UpdateGate(checkAgain: { [weak self] in self?.checkInBackground() })
    private var subscriptions: Set<AnyCancellable> = []

    /// The values are for previews; `start` takes over.
    init(isReady: Bool = false, isBusy: Bool = false, version: String = Updates.bundleVersion) {
        self.version = version
        sparkleIsReady = isReady
        self.isBusy = isBusy
    }

    nonisolated static var bundleVersion: String {
        func value(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "—" }
        return "\(value("CFBundleShortVersionString"))（\(value("CFBundleVersion"))）"
    }

    var canCheck: Bool { sparkleIsReady && !isBusy }

    func start(recorder: Recorder, library: MeetingLibrary) {
        Self.work(of: recorder, and: library)
            .sink { [weak self] busy in
                self?.isBusy = busy
                self?.gate.isBusy = busy
            }
            .store(in: &subscriptions)

        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        do {
            try controller.updater.start()
        } catch {
            log.error("updates are off: \(error.localizedDescription, privacy: .public)")
            return
        }
        checksAutomatically = controller.updater.automaticallyChecksForUpdates
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] in self?.sparkleIsReady = $0 }
            .store(in: &subscriptions)
        // Sparkle's own schedule waits for a day since the last check, across launches.
        checkInBackground()
    }

    /// Whether anything runs that a quit would cut short. It never says no between a recording and
    /// its final pass.
    static func work(of recorder: Recorder, and library: MeetingLibrary) -> AnyPublisher<Bool, Never> {
        recorder.$phase.map { !$0.isIdle }
            .combineLatest(library.$activity.map { !$0.isEmpty }) { $0 || $1 }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    func check() { controller?.updater.checkForUpdates() }

    private func checkInBackground() {
        if checksAutomatically { controller?.updater.checkForUpdatesInBackground() }
    }
}

// Sparkle calls its delegate on the main thread.
extension Updates: SPUUpdaterDelegate {
    private struct Busy: LocalizedError {
        var errorDescription: String? { "録音か清書の途中です。終わってから確かめます。" }
    }

    nonisolated func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard MainActor.assumeIsolated({ gate.mayCheck() }) else { throw Busy() }
    }

    /// A recording may have started while the background check was on its way. Its window must not come up then.
    nonisolated func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard updateCheck != .updatesInBackground || MainActor.assumeIsolated({ gate.mayCheck() }) else { throw Busy() }
    }

    nonisolated func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                             untilInvokingBlock install: @escaping () -> Void) -> Bool {
        MainActor.assumeIsolated {
            let waits = gate.postpones(install)
            log.info("update to \(item.displayVersionString, privacy: .public): \(waits ? "waits for the meeting" : "installing", privacy: .public)")
            return waits
        }
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        MainActor.assumeIsolated { gate.updateEnded() }
    }
}
