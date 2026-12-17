import Foundation

/// Live transcription while recording. Chunking runs on the echo-cancel queue; requests run
/// one at a time in arrival order; results are published on the main actor.
@MainActor
final class LiveTranscription: ObservableObject {
    @Published private(set) var segments: [TranscriptSegment] = []
    @Published private(set) var error: String?

    let transcriber: Transcriber
    private let feeder: ChunkFeeder
    private var consumer: Task<Void, Never>?
    private let meetingId: String
    private let folder: URL
    private let record: () -> MeetingRecord

    init(transcriber: Transcriber, meetingId: String, folder: URL, record: @escaping () -> MeetingRecord) {
        self.transcriber = transcriber
        self.meetingId = meetingId
        self.folder = folder
        self.record = record
        let (stream, continuation) = AsyncStream<AudioChunk>.makeStream()
        feeder = ChunkFeeder(continuation: continuation)
        consumer = Task { [weak self] in
            for await chunk in stream {
                await self?.transcribe(chunk)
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
                   segments: EchoDeduper.apply(segments).sorted { $0.start < $1.start })
    }

    private func transcribe(_ chunk: AudioChunk) async {
        let emitted = ContinuousClock.now
        do {
            let result = try await transcriber.transcribe(chunk)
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

/// Owns the two chunkers; touched only on the echo-cancel queue.
private final class ChunkFeeder: @unchecked Sendable {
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
enum FinalTranscription {
    struct Progress { var done: Int; var total: Int }

    static func run(folder: URL, meetingId: String, transcriber: Transcriber,
                    progress: @escaping @Sendable (Progress) -> Void) async throws -> Transcript {
        let me = try readMonoTrack(folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName))
        let system = try readMonoTrack(folder.appendingPathComponent(MeetingStore.systemFileName))
        let other = try StreamResampler(from: system.rate, to: AudioChunk.rate).convert(system.samples, final: true)
        let chunks = FinalSplitter.split(me.samples, speaker: .me) + FinalSplitter.split(other, speaker: .other)
        let seconds = chunks.map(\.duration).reduce(0, +)
        log.info("final pass: \(chunks.count) chunks, \(seconds, format: .fixed(precision: 1)) s of audio")
        progress(Progress(done: 0, total: chunks.count))

        var placed: [TranscriptSegment] = []
        var done = 0
        try await withThrowingTaskGroup(of: [TranscriptSegment].self) { group in
            var pending = chunks.makeIterator()
            func next() {
                guard let chunk = pending.next() else { return }
                group.addTask {
                    SegmentFilter.place(try await transcriber.transcribe(chunk), speaker: chunk.speaker, offset: chunk.start)
                }
            }
            next(); next()  // two requests in flight
            for try await segments in group {
                placed += segments
                done += 1
                progress(Progress(done: done, total: chunks.count))
                next()
            }
        }
        return Transcript(meetingId: meetingId, pass: .final, model: transcriber.model, language: "ja",
                          segments: EchoDeduper.apply(placed).sorted { $0.start < $1.start })
    }
}
