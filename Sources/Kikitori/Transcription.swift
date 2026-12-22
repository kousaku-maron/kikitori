import Foundation
import SpeakerCues

/// Live transcription while recording, published on the main actor. Groq gets chunks of about 15 s,
/// cut on the echo-cancel queue and sent one at a time in arrival order. The model on this Mac
/// gets the audio as it comes and writes within about a second.
@MainActor
final class LiveTranscription: ObservableObject {
    /// The lines, cut and named where the marks of the meeting page say who spoke.
    @Published private(set) var segments: [TranscriptSegment] = []
    @Published private(set) var error: Notice?
    /// False while the model on this Mac loads. The audio waits for it, so nothing is lost.
    @Published private(set) var isReady = true

    let transcriber: Transcriber
    private let feeder: LiveFeeder
    private var consumer: Task<Void, Never>?
    private let meetingId: String
    private let folder: URL
    private let record: () -> MeetingRecord
    private let liveFirst: LiveFirst
    /// The lines as they were transcribed.
    private var lines: [TranscriptSegment] = []
    /// The words of the other side's lines, by the start of the line, where their times are known.
    private var words: [Double: [TimedText]] = [:]
    /// The starts of the other side's lines that still grow.
    private var open: Set<Double> = []
    private var names = LiveNames()
    private var speakers: SpeakerCapture?
    private var naming: Task<Void, Never>?

    /// Runs on the pipeline queue.
    nonisolated private let gate: LiveGate

    init(transcriber: Transcriber, meetingId: String, folder: URL, mute: MuteWatch, liveFirst: LiveFirst = LiveFirst(),
         record: @escaping () -> MeetingRecord) {
        self.transcriber = transcriber
        self.liveFirst = liveFirst
        gate = LiveGate(mute: mute)
        self.meetingId = meetingId
        self.folder = folder
        self.record = record
        if let streaming = transcriber as? StreamingTranscriber {
            let (audio, continuation) = AsyncStream<StreamFeeder.Block>.makeStream()
            feeder = StreamFeeder(continuation: continuation)
            isReady = false
            consumer = Task { [weak self] in await self?.stream(audio, with: streaming) }
        } else {
            let (chunks, continuation) = AsyncStream<AudioChunk>.makeStream()
            feeder = ChunkFeeder(continuation: continuation)
            consumer = Task { [weak self] in
                for await chunk in chunks {
                    await self?.transcribe(chunk)
                }
            }
        }
    }

    /// For EchoCancelPipeline's `onAudio`; runs on the pipeline queue.
    nonisolated var onAudio: (ProcessedAudio) -> Void { { [feeder, gate] in feeder.feed(gate.pass($0)) } }

    /// Stops sending: the final pass re-transcribes everything, so pending live chunks are dropped.
    func cancel() {
        feeder.close()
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

    private func stream(_ audio: AsyncStream<StreamFeeder.Block>, with transcriber: StreamingTranscriber) async {
        do {
            let tracks = try await transcriber.startLive()
            isReady = true
            var live = LiveLines()
            var shown: Set<String> = []
            for await (block, arrived) in audio {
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
            feeder.close()
            isReady = true
            self.error = .whileRecording(error)
            log.error("live streaming failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func transcribe(_ chunk: AudioChunk) async {
        let emitted = ContinuousClock.now
        do {
            let result = try await liveFirst.live { try await transcriber.transcribe(chunk, wordTimes: false).segments }
            guard !Task.isCancelled else { return }
            lines = EchoDeduper.apply(lines + SegmentFilter.place(result, speaker: chunk.speaker, offset: chunk.start))
            showLines()
            error = nil
            let latency = (ContinuousClock.now - emitted) / .seconds(1)
            log.info("live \(chunk.speaker.rawValue, privacy: .public) chunk \(chunk.start, format: .fixed(precision: 1))s +\(chunk.duration, format: .fixed(precision: 1))s shown \(latency, format: .fixed(precision: 2))s after the chunk closed")
            try? MeetingStore.write(transcript, record: record(), to: folder)
        } catch is CancellationError {
        } catch {
            self.error = .whileRecording(error)
            log.error("live transcription failed: \(String(describing: error), privacy: .public)")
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

/// Takes the audio on the echo-cancel queue.
private protocol LiveFeeder: Sendable {
    func feed(_ audio: LiveAudio)
    func close()
}

private struct StreamFeeder: LiveFeeder {
    typealias Block = (audio: LiveAudio, arrived: ContinuousClock.Instant)
    let continuation: AsyncStream<Block>.Continuation
    func feed(_ audio: LiveAudio) { continuation.yield((audio, .now)) }
    func close() { continuation.finish() }
}

/// Owns the two chunkers; touched only on the echo-cancel queue.
private final class ChunkFeeder: LiveFeeder, @unchecked Sendable {
    private var me = SpeechChunker(speaker: .me)
    private var other = SpeechChunker(speaker: .other)
    private let continuation: AsyncStream<AudioChunk>.Continuation

    init(continuation: AsyncStream<AudioChunk>.Continuation) { self.continuation = continuation }

    func feed(_ audio: LiveAudio) {
        for piece in audio.me {
            switch piece {
            case .heard(let samples, let start): send(me.append(samples, startFrame: Int64(start)))
            case .muted: send(me.flush())
            }
        }
        send(other.append(audio.other, startFrame: Int64(audio.otherStart)))
    }

    private func send(_ chunks: [AudioChunk]) { for chunk in chunks { continuation.yield(chunk) } }

    func close() { continuation.finish() }
}

/// The final pass after recording: re-splits both tracks at silences and transcribes them again.
/// A chunk that still fails after the transcriber's retries is recorded in `missing` instead
/// of discarding the rest; "清書し直す" can run the pass again. The other side gets names from
/// speakers.jsonl, where the separated voices are added first.
enum FinalTranscription {
    /// Which voice spoke when on a 16 kHz track, given how many people speak on it at least.
    typealias VoiceSeparator = (_ track: URL, _ people: Int) async throws -> [SpeakerCue]

    struct Progress { var done: Int; var total: Int }

    /// What the user said while muted is left out, unless `includeMuted`.
    static func run(folder: URL, meetingId: String, transcriber: Transcriber, includeMuted: Bool = false,
                    separateVoices: VoiceSeparator? = VoiceSeparation.bundled?.voices,
                    liveFirst: LiveFirst = LiveFirst(),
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

        let namer = SpeakerNamer(cues: await speakerCues(in: folder, others: others, separateVoices: separateVoices))
        var placed: [TranscriptSegment] = []
        var missing: [TranscriptGap] = []
        await withTaskGroup(of: Result<[TranscriptSegment], TranscriptGap>.self) { group in
            var pending = jobs[...]
            var running = 0
            for done in 1...max(jobs.count, 1) {
                while running < (await liveFirst.chunksAtOnce), let job = pending.popFirst() {
                    await liveFirst.turn()
                    running += 1
                    group.addTask {
                        let chunk = AudioChunk(speaker: job.speaker, startFrame: Int64(job.frames.lowerBound),
                                               samples: (try? Track16k.read(job.url, frames: job.frames)) ?? [])
                        do {
                            let named = chunk.speaker == .other && !namer.isEmpty
                            let result = try await transcriber.transcribe(chunk, wordTimes: named && namer.needsWordTimes)
                            return .success(named
                                ? SegmentFilter.place(result, offset: chunk.start, namer: namer)
                                : SegmentFilter.place(result.segments, speaker: chunk.speaker, offset: chunk.start))
                        } catch {
                            log.error("final chunk \(chunk.start, format: .fixed(precision: 1))s failed: \(String(describing: error), privacy: .public)")
                            return .failure(TranscriptGap(speaker: chunk.speaker, start: chunk.start, end: chunk.start + chunk.duration))
                        }
                    }
                }
                switch await group.next() {
                case .success(let segments): placed += segments
                case .failure(let gap): missing.append(gap)
                case nil: return
                }
                running -= 1
                await progress(Progress(done: done, total: jobs.count))
            }
        }
        // Cut short by a quit, every chunk left has failed. That must not replace what is there.
        try Task.checkCancellation()
        return Transcript(meetingId: meetingId, pass: .final, model: transcriber.model, language: "ja",
                          segments: EchoDeduper.apply(placed).sorted { $0.start < $1.start },
                          missing: missing.sorted { $0.start < $1.start })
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
