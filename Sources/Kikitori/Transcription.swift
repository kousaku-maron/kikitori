import Foundation
import SpeakerCues

/// Live transcription while recording, published on the main actor. Groq gets chunks of about 15 s,
/// cut on the echo-cancel queue and sent one at a time in arrival order. The model on this Mac
/// gets the audio as it comes and writes within about a second.
@MainActor
final class LiveTranscription: ObservableObject {
    @Published private(set) var segments: [TranscriptSegment] = []
    @Published private(set) var error: String?
    /// False while the model on this Mac loads. The audio waits for it, so nothing is lost.
    @Published private(set) var isReady = true

    let transcriber: Transcriber
    private let feeder: LiveFeeder
    private var consumer: Task<Void, Never>?
    private let meetingId: String
    private let folder: URL
    private let record: () -> MeetingRecord

    init(transcriber: Transcriber, meetingId: String, folder: URL, record: @escaping () -> MeetingRecord) {
        self.transcriber = transcriber
        self.meetingId = meetingId
        self.folder = folder
        self.record = record
        if let streaming = transcriber as? StreamingTranscriber {
            let (audio, continuation) = AsyncStream<ProcessedAudio>.makeStream()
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
    nonisolated var onAudio: (ProcessedAudio) -> Void { { [feeder] in feeder.feed($0) } }

    /// Stops sending: the final pass re-transcribes everything, so pending live chunks are dropped.
    func cancel() {
        feeder.close()
        consumer?.cancel()
    }

    var transcript: Transcript {
        Transcript(meetingId: meetingId, pass: .live, model: transcriber.model, language: "ja",
                   segments: segments.sorted { $0.start < $1.start }, missing: [])
    }

    private func stream(_ audio: AsyncStream<ProcessedAudio>, with transcriber: StreamingTranscriber) async {
        do {
            let tracks = try await transcriber.startLive()
            isReady = true
            var lines = LiveLines()
            var started: ContinuousClock.Instant?
            for await block in audio {
                // Real time of the meeting's start, for the log: the first block ends now.
                let begin = started ?? .now - .seconds(Double(block.me.count) / AudioChunk.rate)
                started = begin
                let update = try await tracks.advance(block)
                guard !Task.isCancelled else { return }
                let before = Set(segments.map(\.lineStart))
                lines.apply(update)
                guard lines.all != segments else { continue }
                segments = lines.all
                for line in segments where line.dropped == nil && !before.contains(line.lineStart) {
                    let delay = (ContinuousClock.now - begin) / .seconds(1) - line.start
                    log.info("live \(line.speaker.rawValue, privacy: .public) line at \(line.start, format: .fixed(precision: 1))s shown \(delay, format: .fixed(precision: 2))s after it began")
                }
                if !update.ended.isEmpty { try? MeetingStore.write(transcript, record: record(), to: folder) }
            }
        } catch is CancellationError {
        } catch {
            // The recording goes on, and the final pass tries again. Without this the audio would pile up.
            feeder.close()
            isReady = true
            self.error = "\(error) 録音は続けます。"
            log.error("live streaming failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func transcribe(_ chunk: AudioChunk) async {
        let emitted = ContinuousClock.now
        do {
            let result = try await transcriber.transcribe(chunk, wordTimes: false).segments
            guard !Task.isCancelled else { return }
            segments += SegmentFilter.place(result, speaker: chunk.speaker, offset: chunk.start)
            segments = EchoDeduper.apply(segments)
            error = nil
            let latency = (ContinuousClock.now - emitted) / .seconds(1)
            log.info("live \(chunk.speaker.rawValue, privacy: .public) chunk \(chunk.start, format: .fixed(precision: 1))s +\(chunk.duration, format: .fixed(precision: 1))s shown \(latency, format: .fixed(precision: 2))s after the chunk closed")
            try? MeetingStore.write(transcript, record: record(), to: folder)
        } catch is CancellationError {
        } catch {
            self.error = "\(error)"
            log.error("live transcription failed: \(String(describing: error), privacy: .public)")
        }
    }
}

/// Takes the audio on the echo-cancel queue.
private protocol LiveFeeder: Sendable {
    func feed(_ audio: ProcessedAudio)
    func close()
}

private struct StreamFeeder: LiveFeeder {
    let continuation: AsyncStream<ProcessedAudio>.Continuation
    func feed(_ audio: ProcessedAudio) { continuation.yield(audio) }
    func close() { continuation.finish() }
}

/// Owns the two chunkers; touched only on the echo-cancel queue.
private final class ChunkFeeder: LiveFeeder, @unchecked Sendable {
    private var chunkers = [Speaker.me: SpeechChunker(speaker: .me), .other: SpeechChunker(speaker: .other)]
    private let continuation: AsyncStream<AudioChunk>.Continuation

    init(continuation: AsyncStream<AudioChunk>.Continuation) { self.continuation = continuation }

    func feed(_ audio: ProcessedAudio) {
        for (speaker, samples) in [(Speaker.me, audio.me), (.other, audio.other)] {
            for chunk in chunkers[speaker]!.append(samples, startFrame: audio.startFrame) {
                continuation.yield(chunk)
            }
        }
    }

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

    static func run(folder: URL, meetingId: String, transcriber: Transcriber,
                    separateVoices: VoiceSeparator? = VoiceSeparation.bundled?.voices,
                    progress: @escaping @MainActor (Progress) -> Void) async throws -> Transcript {
        try await transcriber.prepare()
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-final-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let others = try Track16k.prepare(folder.appendingPathComponent(MeetingStore.systemFileName), scratch: scratch)
        let me = try Track16k.prepare(folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName), scratch: scratch)
        let otherLevels = try Track16k.levels(others)
        let jobs: [(speaker: Speaker, url: URL, frames: Range<Int>)] =
            FinalSplitter.split(levels: try Track16k.levels(me), others: SpeechActivity.speechFrames(track: otherLevels)).map { (.me, me, $0) }
            + FinalSplitter.split(levels: otherLevels).map { (.other, others, $0) }
        let seconds = Double(jobs.map(\.frames.count).reduce(0, +)) / AudioChunk.rate
        log.info("final pass: \(jobs.count) chunks, \(seconds, format: .fixed(precision: 1)) s of audio")
        await progress(Progress(done: 0, total: jobs.count))

        let namer = SpeakerNamer(cues: await speakerCues(in: folder, others: others, separateVoices: separateVoices))
        var placed: [TranscriptSegment] = []
        var missing: [TranscriptGap] = []
        var done = 0
        await withTaskGroup(of: Result<[TranscriptSegment], TranscriptGap>.self) { group in
            var pending = jobs.makeIterator()
            func next() {
                guard let job = pending.next() else { return }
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
            next(); next()  // two requests in flight
            for await result in group {
                switch result {
                case .success(let segments): placed += segments
                case .failure(let gap): missing.append(gap)
                }
                done += 1
                await progress(Progress(done: done, total: jobs.count))
                next()
            }
        }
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
