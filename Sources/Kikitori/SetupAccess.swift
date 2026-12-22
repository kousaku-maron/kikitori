import AppKit
import AVFoundation

/// One thing kikitori needs before it can record and transcribe, in the order it asks.
enum SetupStep: CaseIterable, Identifiable {
    case microphone, systemAudio
    /// A way to turn speech into words: a Groq API key, or the model on this Mac.
    case transcription
    /// Permission to read the Google Meet page, for muting and names. The user may do without it.
    case meetPage
    /// Permission to capture the meeting window, for people whose camera is on. Optional too.
    case screenReading

    var id: Self { self }
    /// The user may do without it.
    var isOptional: Bool { self == .meetPage || self == .screenReading }
}

enum SetupState: Equatable {
    /// Not asked yet, so the app can ask.
    case needed
    /// Turned off; only the user can turn it on, in System Settings.
    case denied
    case done
    /// The user chose to do without it, in kikitori.
    case declined
    /// This macOS does not say. Never blocks the guide.
    case unknown

    var isPending: Bool { self == .needed || self == .denied }
}

/// Where permission states come from. Tests pass a fake.
@MainActor
protocol SetupAccess {
    func state(of step: SetupStep) -> SetupState
    /// Shows the macOS dialog, and returns when it is answered.
    func request(_ step: SetupStep) async
    func openSettings(for step: SetupStep)
    func saveKey(_ key: String) -> Bool
    /// Turns an optional step on or off.
    func use(_ step: SetupStep, _ use: Bool)
}

@MainActor
struct SystemSetupAccess: SetupAccess {
    func state(of step: SetupStep) -> SetupState {
        switch step {
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: .done
            case .notDetermined: .needed
            case .denied, .restricted: .denied
            @unknown default: .unknown
            }
        case .systemAudio: SystemAudioPermission.state
        case .transcription:
            switch TranscriptionSettings.model.need {
            case .apiKey: APIKeyStore.exists ? .done : .needed
            case .download: HaasModelFolder.current.isInstalled ? .done : .needed
            }
        case .meetPage: MeetPageAccess.isAllowed ? .done : MeetPageAccess.isDeclined ? .declined : .denied
        case .screenReading:
            !SpeakerNameSettings.readsScreen || state(of: .meetPage) == .declined ? .declined : CGPreflightScreenCaptureAccess() ? .done
                : SpeakerNameSettings.askedForScreen ? .denied : .needed
        }
    }

    func request(_ step: SetupStep) async {
        switch step {
        case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .systemAudio: await SystemAudioPermission.request()
        case .screenReading:
            // Returns before the user answers.
            _ = CGRequestScreenCaptureAccess()
            SpeakerNameSettings.askedForScreen = true
        case .transcription, .meetPage: break
        }
    }

    func openSettings(for step: SetupStep) {
        let pane = switch step {
        case .microphone: "Privacy_Microphone"
        case .systemAudio, .screenReading: "Privacy_ScreenCapture"
        case .meetPage: "Privacy_Accessibility"
        case .transcription: ""
        }
        guard !pane.isEmpty,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    func saveKey(_ key: String) -> Bool { APIKeyStore.save(key) }

    func use(_ step: SetupStep, _ use: Bool) {
        switch step {
        case .meetPage: MeetPageAccess.isDeclined = !use
        case .screenReading:
            SpeakerNameSettings.readsScreen = use
            if use {
                SpeakerNameSettings.isOn = true
                MeetPageAccess.isDeclined = false
            }
        case .microphone, .systemAudio, .transcription: break
        }
    }
}

/// The permission to record other apps' audio. macOS has no public call to read it: without
/// it, a process tap simply delivers silence. These two TCC functions are private, so they are
/// looked up at run time, and the state is `unknown` if a macOS release drops them.
private enum SystemAudioPermission {
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    private static func function<T>(_ name: String, as type: T.Type) -> T? {
        tcc.flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: type) }
    }

    static var state: SetupState {
        guard let preflight = function("TCCAccessPreflight", as: Preflight.self) else { return .unknown }
        return switch preflight(service, nil) {
        case 0: .done
        case 1: .denied
        default: .needed
        }
    }

    static func request() async {
        guard let request = function("TCCAccessRequest", as: Request.self) else { return }
        await withCheckedContinuation { continuation in
            request(service, nil) { _ in continuation.resume() }
        }
    }
}
