import AVFoundation
import Combine
import MeetingCore
import SwiftUI

/// Where a clip is heard. Tests put a silent one here.
@MainActor
protocol VoiceOutput: AnyObject {
    /// Plays a clip in place of the one before. `ended` comes once, unless `stop` or another clip does first.
    func play(_ clip: VoiceClip, ended: @escaping @MainActor () -> Void) throws
    func stop()
}

/// Plays what was said in one bubble at a time. Never during a recording, which would record it too.
@MainActor
final class VoicePlayer: ObservableObject {
    struct Bubble: Equatable {
        let meeting: String
        /// `ChatLine.id`
        let line: String
    }

    struct Playing: Equatable {
        let bubble: Bubble
        /// The line of the bubble it started from.
        let from: Int
    }

    @Published private(set) var playing: Playing?
    /// The last bubble that could not be played.
    @Published private(set) var failed: Bubble?
    @Published private(set) var isRecording = false

    private let output: VoiceOutput
    private var subscriptions: Set<AnyCancellable> = []

    init(recorder: Recorder, library: MeetingLibrary, output: VoiceOutput = SpeakerOutput()) {
        self.output = output
        // Both come at once and not with the next drawing: the recorder has not opened the microphone yet.
        recorder.$phase.map { !$0.isIdle }.removeDuplicates().sink { [weak self] isRecording in
            MainActor.assumeIsolated {
                self?.isRecording = isRecording
                if isRecording { self?.stop() }
            }
        }
        .store(in: &subscriptions)
        library.$items.sink { [weak self] items in
            MainActor.assumeIsolated {
                guard let meeting = self?.playing?.bubble.meeting else { return }
                if items.first(where: { $0.id == meeting })?.audioSize == nil { self?.stop() }
            }
        }
        .store(in: &subscriptions)
    }

    /// Stops the bubble when it plays, and otherwise plays it from one of its lines.
    func toggle(_ line: ChatLine, from index: Int = 0, of meeting: String, in folder: URL) {
        let bubble = Bubble(meeting: meeting, line: line.id)
        let isStop = playing?.bubble == bubble
        stop()
        guard !isStop, !isRecording else { return }
        do {
            guard let clip = VoiceClip(of: line.joined, from: index, in: folder) else { throw CocoaError(.fileNoSuchFile) }
            try output.play(clip) { [weak self] in self?.playing = nil }
            playing = Playing(bubble: bubble, from: index)
        } catch {
            log.error("a bubble was not played: \(String(describing: error), privacy: .public)")
            failed = bubble
        }
    }

    func stop() {
        if failed != nil { failed = nil }
        guard playing != nil else { return }
        output.stop()
        playing = nil
    }
}

/// The Mac's own output. Reads the file while it plays, so the length of the meeting does not matter.
@MainActor
final class SpeakerOutput: VoiceOutput {
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var outputChange: NSObjectProtocol?

    nonisolated init() {}

    func play(_ clip: VoiceClip, ended: @escaping @MainActor () -> Void) throws {
        stop()
        let engine = AVAudioEngine()
        let finish: @Sendable () -> Void = { [weak self, weak engine] in
            Task { @MainActor in
                // `stop` ends the clip too.
                guard let self, let engine, self.engine === engine else { return }
                self.stop()
                ended()
            }
        }
        let node = try Self.schedule(clip, on: engine, ended: finish)
        try engine.start()
        node.play()
        (self.engine, self.node) = (engine, node)
        // Other headphones, for example: the engine has stopped by itself.
        outputChange = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in finish() }
    }

    func stop() {
        outputChange.map(NotificationCenter.default.removeObserver)
        let (engine, node) = (engine, node)
        (self.engine, self.node, outputChange) = (nil, nil, nil)
        node?.stop()
        engine?.stop()
    }

    /// Puts the frames of the clip, and no others, in line on `engine`.
    static func schedule(_ clip: VoiceClip, on engine: AVAudioEngine, ended: @escaping @Sendable () -> Void) throws -> AVAudioPlayerNode {
        let file = try AVAudioFile(forReading: clip.file)
        guard let frames = clip.frames(rate: file.processingFormat.sampleRate, length: file.length) else { throw CocoaError(.fileReadCorruptFile) }
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
        node.scheduleSegment(file, startingFrame: frames.lowerBound, frameCount: AVAudioFrameCount(frames.count), at: nil,
                             completionCallbackType: .dataPlayedBack) { _ in ended() }
        return node
    }
}

extension View {
    /// Stops the player when another page comes up, and when the window closes.
    func stops(_ player: VoicePlayer, leaving page: String) -> some View {
        onChange(of: page) { player.stop() }.background(WindowCloseWatch { player.stop() })
    }
}

/// `onDisappear` does not come when the window closes, since the app keeps its page.
private struct WindowCloseWatch: NSViewRepresentable {
    let closed: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = Watch()
        view.closed = closed
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Watch: NSView {
        var closed: (() -> Void)?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window { NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window) }
            if let newWindow { NotificationCenter.default.addObserver(self, selector: #selector(windowCloses), name: NSWindow.willCloseNotification, object: newWindow) }
        }

        @objc private func windowCloses() { closed?() }
    }
}
