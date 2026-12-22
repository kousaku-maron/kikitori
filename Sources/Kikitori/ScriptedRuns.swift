import AppKit
import Foundation

/// Unattended test modes that act on an existing meeting folder, then quit:
///   --export <meeting folder> <zip path>
///   --retranscribe <meeting folder> [--include-muted]
///   --install-model [seconds]   downloads the model that runs on this Mac; stops after the seconds, to go on later
/// and one that saves what Groq says about a track, for a replayed call (Packages/MeetingSpeakers/Scenes/README.md):
///   --groq-replies <audio> <json path>
@MainActor
enum ScriptedRuns {
    /// Any flag that drives the app by itself, so nothing else should come up.
    static var isRequested: Bool {
        !Set(["--groq-replies", "--install-model", "--export", "--retranscribe", "--record-seconds"]).isDisjoint(with: CommandLine.arguments)
    }

    static func runIfRequested(library: MeetingLibrary) async {
        let args = CommandLine.arguments
        func value(after flag: String, offset: Int = 1) -> String? {
            guard let index = args.firstIndex(of: flag), index + offset < args.count else { return nil }
            return args[index + offset]
        }
        if let track = value(after: "--groq-replies"), let json = value(after: "--groq-replies", offset: 2) {
            do {
                try await saveReplies(to: URL(fileURLWithPath: track), in: URL(fileURLWithPath: json))
                log.info("groq replies saved")
            } catch {
                log.error("groq replies failed: \(String(describing: error), privacy: .public)")
            }
            NSApplication.shared.terminate(nil)
            return
        }
        if args.contains("--install-model") {
            let installer = HaasModelInstaller.shared
            let started = ContinuousClock.now
            installer.start()
            if let seconds = value(after: "--install-model").flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(seconds))
                installer.pause()
            }
            await installer.finishWork()
            log.info("model install: \(String(describing: installer.state), privacy: .public), \(installer.receivedBytes) bytes after \((ContinuousClock.now - started) / .seconds(1), format: .fixed(precision: 1)) s")
            NSApplication.shared.terminate(nil)
            return
        }
        guard let folder = value(after: "--export") ?? value(after: "--retranscribe") else { return }
        library.refresh()
        let id = URL(fileURLWithPath: folder).lastPathComponent
        guard let item = library.items.first(where: { $0.id == id }) else {
            log.error("scripted run: no meeting \(id, privacy: .public)")
            NSApplication.shared.terminate(nil)
            return
        }
        if let zip = value(after: "--export", offset: 2) {
            await library.export(item, to: URL(fileURLWithPath: zip))
        } else {
            let started = ContinuousClock.now
            library.retranscribe(item, includeMuted: args.contains("--include-muted"))
            await library.finalPassEnded(id)
            log.info("retranscribe took \((ContinuousClock.now - started) / .seconds(1), format: .fixed(precision: 1)) s")
        }
        log.info("scripted run: \(library.messages[id]?.spoken ?? "ok", privacy: .public)")
        NSApplication.shared.terminate(nil)
    }

    /// Asks in the pieces the final pass uses, with word times, and writes one reply whose times
    /// are from the start of the track.
    private static func saveReplies(to track: URL, in json: URL) async throws {
        let transcriber = try TranscriptionSettings.makeTranscriber().get()
        var all = WhisperResult(segments: [])
        for frames in FinalSplitter.split(levels: try Track16k.levels(track)) {
            let chunk = AudioChunk(speaker: .other, startFrame: Int64(frames.lowerBound), samples: try Track16k.read(track, frames: frames))
            let reply = try await transcriber.transcribe(chunk, wordTimes: true)
            all.segments += reply.segments.map { var s = $0; s.start += chunk.start; s.end += chunk.start; return s }
            all.words += reply.words.map { WhisperWord(word: $0.word, start: $0.start + chunk.start, end: $0.end + chunk.start) }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(all).write(to: json)
    }
}
