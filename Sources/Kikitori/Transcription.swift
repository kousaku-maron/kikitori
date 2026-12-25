import Foundation
import MeetingCore
import SpeakerCues

/// Live transcription while recording, published on the main actor. The model gets the audio as it
/// comes and writes within about a second.
@MainActor
final class LiveTranscription: ObservableObject {
    /// The lines, cut and named where the marks of the meeting page say who spoke.
    @Published private(set) var segments: [TranscriptSegment] = []
    @Published private(set) var error: Notice?
    /// False while the model loads. The audio waits for it, so nothing is lost.
    @Published private(set) var isReady = false

    private typealias Block = (audio: LiveAudio, arrived: ContinuousClock.Instant)

    let transcriber: Transcriber
    private let audio: AsyncStream<Block>.Continuation
    private var consumer: Task<Void, Never>?
    private let meetingId: String
    private let folder: URL
    private let record: () -> MeetingRecord
    /// The lines as they were transcribed.
    private var lines: [TranscriptSegment] = []
    /// The words of the other side's lines, by the start of the line.
    private var words: [Double: [TimedText]] = [:]
    /// The starts of the other side's lines that still grow.
    private var open: Set<Double> = []
    private var names = LiveNames(divider: JapaneseWords.divide)
    private var speakers: SpeakerCapture?
    private var naming: Task<Void, Never>?

    /// Runs on the pipeline queue.
    nonisolated private let gate: LiveGate

    init(transcriber: Transcriber, meetingId: String, folder: URL, mute: MuteWatch, record: @escaping () -> MeetingRecord) {
        self.transcriber = transcriber
        gate = LiveGate(mute: mute)
        self.meetingId = meetingId
        self.folder = folder
        self.record = record
        let (blocks, continuation) = AsyncStream<Block>.makeStream()
        audio = continuation
        consumer = Task { [weak self] in await self?.stream(blocks) }
    }

    /// For EchoCancelPipeline's `onAudio`; runs on the pipeline queue.
    nonisolated var onAudio: (ProcessedAudio) -> Void { { [audio, gate] in audio.yield((gate.pass($0), .now)) } }

    /// Stops writing: the final pass does everything again, so audio still waiting is dropped.
    func cancel() {
        audio.finish()
        consumer?.cancel()
        naming?.cancel()
    }

    /// Takes the names from `speakers`. A line shows at once, and gets its name when the page has
    /// told whose it is, even if no new text comes.
    func name(from speakers: SpeakerCapture) {
        self.speakers = speakers
        naming = Task { [weak self] in
            while (try? await Task.sleep(for: .milliseconds(300))) != nil {
                guard let self else { return }
                if isWaitingForNames { showLines() }
            }
        }
    }

    private var isWaitingForNames = false

    private func showLines() {
        guard let speakers else { return segments = lines }
        let cues = speakers.soFar, watched = speakers.watched
        isWaitingForNames = false
        let named = lines.flatMap { line -> [TranscriptSegment] in
            guard line.speaker == .other, line.dropped == nil else { return [line] }
            let text = TimedText(text: line.text, start: line.start, end: line.end)
            let parts = names.lines(of: text, words: words[line.start] ?? [], hasEnded: !open.contains(line.start), cues: cues, watched: watched)
            if !names.isSettled(text) { isWaitingForNames = true }
            return parts.map { TranscriptSegment(speaker: .other, start: $0.line.start, end: $0.line.end, text: $0.line.text, name: $0.name) }
        }
        if named != segments { segments = named }
    }

    var transcript: Transcript {
        Transcript(meetingId: meetingId, pass: .live, model: transcriber.model, language: "ja",
                   segments: segments.sorted { $0.start < $1.start }, missing: [])
    }

    private func stream(_ blocks: AsyncStream<Block>) async {
        do {
            let tracks = try await transcriber.startLive()
            isReady = true
            var live = LiveLines()
            var shown: Set<String> = []
            for await (block, arrived) in blocks {
                let update = try await tracks.advance(block)
                guard !Task.isCancelled else { return }
                live.apply(update)
                guard live.all != lines else { continue }
                lines = live.all
                words.merge(update.words) { $1 }
                open = Set(update.open.filter { $0.speaker == .other }.map(\.start))
                showLines()
                let heard = Double(block.otherStart + block.other.count) / AudioChunk.rate
                for line in (update.open + update.ended) where line.dropped == nil && shown.insert(line.lineStart).inserted {
                    let delay = heard - line.start + (ContinuousClock.now - arrived) / .seconds(1)
                    log.info("live \(line.speaker.rawValue, privacy: .public) line at \(line.start, format: .fixed(precision: 1))s shown \(delay, format: .fixed(precision: 2))s after it began")
                }
                if !update.ended.isEmpty { try? MeetingStore.write(transcript, record: record(), to: folder) }
            }
        } catch is CancellationError {
        } catch {
            // The recording goes on, and the final pass tries again. Without this the audio would pile up.
            audio.finish()
            isReady = true
            self.error = .whileRecording(error)
            log.error("live streaming failed: \(String(describing: error), privacy: .public)")
        }
    }
}

/// What the live transcription may hear. My side comes later than the other side while it is not
/// certain whether I was muted. Starts count 16 kHz frames from the start of the recording.
struct LiveAudio: Sendable {
    var me: [MicPiece]
    var other: [Float]
    var otherStart: Int
}

/// Takes what I said while muted out of the audio. Touched only on the echo-cancel queue.
private final class LiveGate: @unchecked Sendable {
    private let mute: MuteWatch
    private var mic = MicGate(rate: AudioChunk.rate)

    init(mute: MuteWatch) { self.mute = mute }

    func pass(_ audio: ProcessedAudio) -> LiveAudio {
        let start = Int(audio.startFrame)
        let (muted, settledUntil) = mute.status(at: Double(start + audio.me.count) / AudioChunk.rate)
        return LiveAudio(me: mic.pass(audio.me, muted: muted, settledUntil: settledUntil), other: audio.other, otherStart: start)
    }
}

/// The final pass after recording: re-splits both tracks at silences and transcribes them again.
/// A chunk that fails is recorded in `missing` instead of discarding the rest; "清書し直す" can run
/// the pass again. The other side gets names from speakers.jsonl, where the separated voices are
/// added first, and the sound of each line checks them.
enum FinalTranscription {
    /// Which voice spoke when on a 16 kHz track, given how many people speak on it at least.
    typealias VoiceSeparator = (_ track: URL, _ people: Int) async throws -> [SpeakerCue]

    /// What a stretch of a 16 kHz track sounds like, for `KnownVoices`.
    typealias VoiceprintMaker = @Sendable (_ track: URL) throws -> KnownVoices.Print

    struct Progress { var done: Int; var total: Int }

    /// What the user said while muted is left out, unless `includeMuted`.
    static func run(folder: URL, meetingId: String, transcriber: Transcriber, includeMuted: Bool = false,
                    separateVoices: VoiceSeparator? = VoiceSeparation.bundled?.voices,
                    voiceprints: VoiceprintMaker? = VoiceSeparation.bundled?.voiceprints,
                    progress: @escaping @MainActor (Progress) -> Void) async throws -> Transcript {
        // Without it, App Nap makes the pass several times slower when another app is in front.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Transcribing a meeting")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        try await transcriber.prepare()
        let scratch = AppEdition.current.temporaryDirectory.appendingPathComponent("kikitori-final-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let others = try Track16k.prepare(folder.appendingPathComponent(MeetingStore.systemFileName), scratch: scratch)
        let me = try Track16k.prepare(folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName), scratch: scratch)
        let otherLevels = try Track16k.levels(others)
        let myLevels = try Track16k.levels(me)
        let muted = (includeMuted ? MutedTime() : MeetingStore.readMutedTime(in: folder))
            .windows(count: myLevels.count, width: SpeechActivity.frame, rate: AudioChunk.rate)
        let jobs: [(speaker: Speaker, url: URL, frames: Range<Int>)] =
            FinalSplitter.split(levels: myLevels, others: SpeechActivity.speechFrames(track: otherLevels), muted: muted).map { (.me, me, $0) }
            + FinalSplitter.split(levels: otherLevels).map { (.other, others, $0) }
        let seconds = Double(jobs.map(\.frames.count).reduce(0, +)) / AudioChunk.rate
        log.info("final pass: \(jobs.count) chunks, \(seconds, format: .fixed(precision: 1)) s of audio")
        await progress(Progress(done: 0, total: jobs.count))

        let cues = await speakerCues(in: folder, others: others, separateVoices: separateVoices)
        // Comparing the voices takes time, so the lines get their names beside the transcription.
        let (texts, toName) = AsyncStream.makeStream(of: (start: Double, text: ChunkText).self)
        defer { toName.finish() }
        async let named = name(texts, cues: cues, on: others, voiceprints: voiceprints)
        var placed: [TranscriptSegment] = []
        var missing: [TranscriptGap] = []
        for (index, job) in jobs.enumerated() {
            let chunk = AudioChunk(speaker: job.speaker, startFrame: Int64(job.frames.lowerBound),
                                   samples: (try? Track16k.read(job.url, frames: job.frames)) ?? [])
            do {
                let text = try await transcriber.transcribe(chunk)
                switch chunk.speaker {
                case .me: placed += SegmentFilter.place(text.lines, speaker: .me, offset: chunk.start)
                case .other: toName.yield((chunk.start, text))
                }
            } catch {
                log.error("final chunk \(chunk.start, format: .fixed(precision: 1))s failed: \(String(describing: error), privacy: .public)")
                missing.append(TranscriptGap(speaker: chunk.speaker, start: chunk.start, end: chunk.start + chunk.duration))
            }
            await progress(Progress(done: index + 1, total: jobs.count))
        }
        toName.finish()
        placed += await named
        // Cut short by a quit, chunks have failed and lines are left out. That must not replace what is there.
        try Task.checkCancellation()
        return Transcript(meetingId: meetingId, pass: .final, model: transcriber.model, language: "ja",
                          segments: EchoDeduper.apply(placed).sorted { $0.start < $1.start },
                          missing: missing.sorted { $0.start < $1.start })
    }

    /// The lines of the other side, with names when there are cues.
    private static func name(_ texts: AsyncStream<(start: Double, text: ChunkText)>, cues: [SpeakerCue], on track: URL,
                             voiceprints: VoiceprintMaker?) async -> [TranscriptSegment] {
        let namer = SpeakerNamer(cues: cues, divider: JapaneseWords.divide)
        let voices = namer.isEmpty ? nil : knownVoices(cues, on: track, voiceprints: voiceprints)
        var placed: [TranscriptSegment] = []
        for await (start, text) in texts {
            placed += namer.isEmpty ? SegmentFilter.place(text.lines, speaker: .other, offset: start)
                : SegmentFilter.place(text, offset: start, namer: namer, voices: voices)
        }
        return placed
    }

    /// Without it the names are what the page and the separated voices say.
    private static func knownVoices(_ cues: [SpeakerCue], on track: URL, voiceprints: VoiceprintMaker?) -> KnownVoices? {
        guard let voiceprints else { return nil }
        do {
            return KnownVoices(cues: cues, print: try voiceprints(track))
        } catch {
            log.error("voiceprints failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// What speakers.jsonl says, with the voices added to it the first time. Without them, names
    /// still come from the meeting page alone.
    private static func speakerCues(in folder: URL, others: URL, separateVoices: VoiceSeparator?) async -> [SpeakerCue] {
        let cues = MeetingStore.readSpeakerCues(in: folder)
        let people = SpeakerNamer.peopleToMatch(cues)
        guard let separateVoices, people > 0 else { return cues }
        do {
            let started = ContinuousClock.now
            let voices = try await separateVoices(others, people)
            log.info("voices: \(Set(voices.map(\.who)).count) in \((ContinuousClock.now - started) / .seconds(1), format: .fixed(precision: 1)) s")
            try MeetingStore.addSpeakerCues(voices, to: folder)
            return cues + voices
        } catch {
            log.error("voice separation failed: \(String(describing: error), privacy: .public)")
            return cues
        }
    }
}
