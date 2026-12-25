import AppKit
import MeetingCore
import SwiftUI

@main
struct KikitoriApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        // One window. Scripted runs start from the delegate, so they work even when
        // window restoration brings the app back without a window.
        Window(AppEdition.current.name, id: "main") {
            MainView(recorder: delegate.recorder, library: delegate.library, guide: delegate.guide, terms: delegate.terms)
                .appTypography()
                .frame(minWidth: 640, minHeight: 480)
        }
        .defaultSize(width: 1000, height: 720)
        // The page has its own title. The development app keeps its name in sight.
        .windowToolbarStyle(.unified(showsTitle: AppEdition.current == .development))
        .commands { AppCommands(recorder: delegate.recorder, library: delegate.library, guide: delegate.guide, updates: delegate.updates) }
        Settings {
            SettingsView(updates: delegate.updates, library: delegate.library, r2Sync: delegate.r2Sync, webhooks: delegate.webhooks, terms: delegate.terms).appTypography()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let r2Sync = AppEdition.trialDirectory == nil ? R2SyncService() : R2SyncService(credentials: EnvironmentR2Keys())
    let webhooks = WebhookService()
    let library: MeetingLibrary
    let recorder: Recorder
    let guide: SetupGuide
    let updates = Updates()
    let terms = TermBook()

    override init() {
        TranscriptionSettings.moveToHaas()
        library = MeetingLibrary(syncHooks: webhooks.listening(to: r2Sync))
        r2Sync.target = library
        recorder = Recorder(library: library)
        guide = SetupGuide(access: SystemSetupAccess())
        super.init()
    }

    /// Before the first window, so that none shows in the other theme first.
    func applicationWillFinishLaunching(_ notification: Notification) { AppTheme.current().apply() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        library.markInterruptedMeetings()
        if !ScriptedRuns.isRequested { library.resumeFinalPasses() }
        // Permissions must survive an update, and this line shows whether they did.
        let permissions = [SetupStep.microphone, .systemAudio, .meetPage, .screenReading]
            .map { "\($0) \(guide.state(of: $0))" }.joined(separator: ", ")
        log.info("\(AppEdition.current.name, privacy: .public) \(self.updates.version, privacy: .public): \(permissions, privacy: .public)")
        if AppEdition.current.updatesItself, !ScriptedRuns.isRequested { updates.start(recorder: recorder, library: library) }
        if !ScriptedRuns.isRequested {
            library.startDeletingExpiredAudio(recorder: recorder)
            r2Sync.start()
            webhooks.start()
        }
        Task {
            await ScriptedRuns.runIfRequested(library: library)
            await recorder.runScriptedRecordingIfRequested()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard updates.gate.mayQuit(orLater: { sender.terminate(nil) }) else { return .terminateCancel }
        recorder.stop()
        library.prepareToQuit()
        return .terminateNow
    }

    /// Closing the window must not stop a recording.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
