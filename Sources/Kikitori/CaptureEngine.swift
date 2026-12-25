import AudioToolbox
import Foundation
import MeetingCore
import os

let log = Logger(subsystem: AppEdition.current.identifier, category: "capture")

/// Peak level written by the IO thread and read by the UI. The IO side never blocks.
final class LevelMeter: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: Float(0))

    var peak: Float { lock.withLock { $0 } }

    func update(_ value: Float) { _ = lock.withLockIfAvailable { $0 = value } }
}

/// One mono CAF file. `ExtAudioFileWriteAsync` is safe to call from the IO queue.
private final class TrackWriter {
    private let file: ExtAudioFileRef
    private(set) var framesWritten: Int64 = 0
    /// Frames that found no room because the disk was slow. Silence takes their place.
    private var owed = 0

    init(url: URL, sampleRate: Double) throws {
        file = try createMonoCAF(url: url, sampleRate: sampleRate)
        // Priming call: allocates the async buffers off the IO queue.
        try check(ExtAudioFileWriteAsync(file, 0, nil), "prime async writer")
    }

    func write(_ samples: UnsafePointer<Float>, frames: Int, silence: UnsafeBufferPointer<Float>) {
        while owed > 0 {
            let count = min(owed, silence.count)
            guard append(silence.baseAddress!, count) else { break }
            owed -= count
        }
        if owed > 0 || !append(samples, frames) { owed += frames }
    }

    /// False when there was no room for it.
    private func append(_ samples: UnsafePointer<Float>, _ frames: Int) -> Bool {
        var list = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: UnsafeMutableRawPointer(mutating: samples)))
        let status = ExtAudioFileWriteAsync(file, UInt32(frames), &list)
        if status == noErr { framesWritten += Int64(frames) }
        return status != kExtAudioFileError_AsyncWriteBufferOverflow
    }

    func close() { ExtAudioFileDispose(file) }
}

/// What the devices give now, for telling the user what is missing. Times are seconds from the start
/// of the recording.
struct CaptureStatus {
    var at = 0.0
    /// When any sound last came, zeros included.
    var lastSound = 0.0
    /// The microphone in use.
    var micName: String?
    /// nil for a side that no device records now.
    var mic: RecordingHealth.Track?
    var system: RecordingHealth.Track?
}

/// Writes both tracks for as long as the meeting lasts, whatever happens to the devices. They come as
/// rigs. When macOS changes the devices, or no sound arrives, the engine opens a new rig beside the
/// old one and changes over at its first sound. A side that no device records, and time without any,
/// become silence, so both tracks keep the time of the meeting. The files keep the rate of the first
/// rig, and sound at another rate is converted.
final class CaptureEngine: AudioSource, @unchecked Sendable {
    let sampleRate: Double
    let micName: String
    let systemName = "All other apps (Core Audio process tap)"
    let micMeter = LevelMeter()
    let systemMeter = LevelMeter()

    /// A rig, and how its sound gets into the tracks.
    private final class Line {
        let rig: CaptureRig
        let resamplers: (mic: StreamResampler, system: StreamResampler)?
        let opened: Double
        var hasSound = false
        /// Frames at its start that the rig before it has recorded already.
        var skip = 0
        var mic: RecordingHealth.Track?
        var system: RecordingHealth.Track?

        init(_ rig: CaptureRig, rate: Double, opened: Double) throws {
            self.rig = rig
            self.opened = opened
            resamplers = rig.sampleRate == rate ? nil
                : (try StreamResampler(from: rig.sampleRate, to: rate), try StreamResampler(from: rig.sampleRate, to: rate))
            if rig.sides != .system { mic = .init() }
            if rig.sides != .mic { system = .init() }
        }
    }

    private let devices: CaptureDevices
    private let now: () -> Double
    /// Keeps the time of the tracks. It never waits for a device.
    private let ioQueue = DispatchQueue(label: "app.kikitori.io", qos: .userInteractive)
    /// Opens and closes devices, which can take long. It may wait for `ioQueue`, never the other way.
    private let control = DispatchQueue(label: "app.kikitori.devices", qos: .userInitiated)
    private let published = OSAllocatedUnfairLock(initialState: CaptureStatus())
    private let silence = UnsafeMutableBufferPointer<Float>.allocate(capacity: 4096)

    // Touched only on `ioQueue`, once the recording has started.
    private let micWriter: TrackWriter
    private let systemWriter: TrackWriter
    private var pipeline: EchoCancelPipeline?
    private var timer: DispatchSourceTimer?
    private var isStopped = false
    private var started = 0.0
    private var timeline = RecordingTimeline(start: 0)
    private var lastSound = 0.0
    private var live: Line?
    /// Takes over at its first sound.
    private var next: Line?
    private var isOpening = false
    private var lastOpening = 0.0
    /// The devices when a rig was last opened, and at the last look.
    private var openedFor: CaptureSetup
    private var seen: CaptureSetup?
    private var isLooking = false
    private var lastLook = 0.0
    /// Openings since sound last came from a new rig.
    private var fruitless = 0

    /// The best first. A dead microphone, which is the clock of `both`, takes the other side with it.
    private static let ladder: [CaptureSides] = [.both, .system, .mic]

    /// `now` is the clock of the blocks. A test keeps its own and calls `step`.
    init(folder: URL, devices: CaptureDevices = SystemCaptureDevices(), now: @escaping () -> Double = { hostSeconds() }) throws {
        self.devices = devices
        self.now = now
        silence.initialize(repeating: 0)
        openedFor = devices.setup
        let rig = try Self.open(Self.ladder, from: devices)
        do {
            // Transcription wants 16 kHz, and a better microphone may follow a poor one.
            sampleRate = max(rig.sampleRate, EchoCancelPipeline.rate)
            micName = rig.micName ?? "なし"
            live = try Line(rig, rate: sampleRate, opened: now())
            micWriter = try TrackWriter(url: folder.appendingPathComponent(MeetingStore.micFileName), sampleRate: sampleRate)
            systemWriter = try TrackWriter(url: folder.appendingPathComponent(MeetingStore.systemFileName), sampleRate: sampleRate)
        } catch {
            rig.stop()
            throw error
        }
    }

    deinit { silence.deallocate() }

    /// The first that opens, or the error of the best.
    private static func open(_ ladder: [CaptureSides], from devices: CaptureDevices) throws -> CaptureRig {
        var first: Error?
        for sides in ladder {
            do { return try devices.open(sides) } catch {
                log.error("opening \(String(describing: sides), privacy: .public) failed: \(String(describing: error), privacy: .public)")
                first = first ?? error
            }
        }
        throw first ?? CoreAudioError(status: kAudioHardwareBadDeviceError, operation: "open devices")
    }

    var status: CaptureStatus? { published.withLock { $0 } }

    func start(pipeline: EchoCancelPipeline) throws { try start(pipeline: pipeline, keepsTime: true) }

    /// Without `keepsTime`, somebody else calls `step`.
    func start(pipeline: EchoCancelPipeline, keepsTime: Bool) throws {
        let first = ioQueue.sync {
            self.pipeline = pipeline
            started = now()
            timeline = RecordingTimeline(start: started)
            (lastSound, lastOpening, lastLook) = (started, started, started)
            return live!
        }
        do {
            try begin(first)
        } catch {
            ioQueue.sync { live = nil }
            first.rig.stop()
            do { try control.sync { try launch(Self.ladder) } } catch _ {
                stop()
                throw error
            }
        }
        guard keepsTime else { return }
        let timer = DispatchSource.makeTimerSource(queue: ioQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    /// The sound until now is safe before any device is asked for anything, because one that is gone
    /// may not answer.
    func stop() {
        timer?.cancel()
        let rigs: [CaptureRig] = ioQueue.sync {
            guard !isStopped else { return [] }
            isStopped = true
            pipeline = nil
            log.info("capture stopped: mic \(self.micWriter.framesWritten) frames, system \(self.systemWriter.framesWritten) frames")
            micWriter.close()
            systemWriter.close()
            return [live, next].compactMap { $0?.rig }
        }
        let closed = DispatchSemaphore(value: 0)
        control.async {
            rigs.forEach { $0.stop() }
            closed.signal()
        }
        if closed.wait(timeout: .now() + 2) == .timedOut { log.error("the devices do not close") }
    }

    /// Does what is due now, and waits for the devices.
    func step() {
        ioQueue.sync { tick() }
        control.sync {}
        ioQueue.sync {}
    }

    // MARK: On `ioQueue`

    private func tick() {
        guard !isStopped else { return }
        let time = now()
        write(silenceFor: timeline.wait(until: time))
        if let line = next, time - line.opened > 3 {
            log.error("the new devices give no sound")
            next = nil
            retire(line)
        }
        if !isOpening, next == nil {
            if time - lastSound > 2, time - lastOpening > 2 {
                // The best may open and stay silent, so each comes first in turn.
                let turn = fruitless % Self.ladder.count
                fruitless += 1
                open(Array(Self.ladder[turn...] + Self.ladder[..<turn]))
            } else if live?.rig.sides != .both, time - lastOpening > 10 {
                open([.both])
            }
        }
        if !isLooking, time - lastLook >= 0.5 { look(at: time) }
        publish()
    }

    /// Asks which devices macOS uses. Asking needs no listener that a restart of the sound system loses.
    private func look(at time: Double) {
        isLooking = true
        lastLook = time
        control.async { [weak self] in
            guard let self else { return }
            let setup = devices.setup
            ioQueue.async { self.saw(setup) }
        }
    }

    /// A headset changes several things one after another, so a change counts when it stays, or at once
    /// when the sound has stopped.
    private func saw(_ setup: CaptureSetup) {
        isLooking = false
        defer { seen = setup }
        guard !isStopped, !isOpening, setup != openedFor, setup == seen || now() - lastSound > 0.3 else { return }
        log.info("the devices changed")
        open(Self.ladder)
    }

    private func open(_ ladder: [CaptureSides]) {
        isOpening = true
        control.async { [weak self] in
            guard let self else { return }
            let setup = devices.setup
            do { try launch(ladder) } catch { log.error("no devices: \(String(describing: error), privacy: .public)") }
            ioQueue.async {
                self.isOpening = false
                self.openedFor = setup
                self.lastOpening = self.now()
            }
        }
    }

    private func retire(_ line: Line) { control.async { line.rig.stop() } }

    private func take(_ block: CaptureBlock, from line: Line) {
        guard !isStopped else { return }
        if line === next {
            if let live {
                finish(live)
                retire(live)
            }
            (live, next, fruitless) = (line, nil, 0)
            log.info("recording from \(line.rig.micName ?? "no microphone", privacy: .public), \(String(describing: line.rig.sides), privacy: .public)")
        }
        guard line === live else { return }
        let time = now(), rate = line.rig.sampleRate, seconds = Double(block.frames) / rate
        // A stamp from another time would move everything after it.
        let start = abs(time - block.start) < 2 ? block.start : time - seconds
        let (gap, written) = timeline.take(from: start, seconds: seconds, isFirst: !line.hasSound)
        line.hasSound = true
        lastSound = time
        write(silenceFor: gap)
        Self.note(peak(block.mic, block.frames), in: &line.mic, at: time - started)
        Self.note(peak(block.system, block.frames), in: &line.system, at: time - started)
        line.skip += Int((written * rate).rounded())
        let skip = min(line.skip, block.frames)
        line.skip -= skip
        write(block, from: skip, of: line)
    }

    private static func note(_ peak: Float, in track: inout RecordingHealth.Track?, at time: Double) {
        if peak > 0 { track? = .init(silentSince: nil, wasHeard: true) } else if track?.silentSince == nil { track?.silentSince = time }
    }

    private func peak(_ samples: UnsafeMutablePointer<Float>?, _ frames: Int) -> Float {
        UnsafeBufferPointer(start: samples, count: samples == nil ? 0 : frames).reduce(0) { max($0, abs($1)) }
    }

    private func write(_ block: CaptureBlock, from first: Int, of line: Line) {
        let frames = block.frames - first
        guard frames > 0 else { return }
        func samples(_ side: UnsafeMutablePointer<Float>?) -> [Float] {
            side.map { Array(UnsafeBufferPointer(start: $0 + first, count: frames)) } ?? [Float](repeating: 0, count: frames)
        }
        let (mic, system) = (samples(block.mic), samples(block.system))
        if let resamplers = line.resamplers {
            write(resamplers.mic.convert(mic, final: false), resamplers.system.convert(system, final: false))
        } else {
            write(mic, system)
        }
    }

    /// Writes what the conversion still holds.
    private func finish(_ line: Line) {
        guard let resamplers = line.resamplers, line.hasSound else { return }
        write(resamplers.mic.convert([], final: true), resamplers.system.convert([], final: true))
    }

    private func write(silenceFor seconds: Double) {
        var frames = Int((seconds * sampleRate).rounded())
        while frames > 0 {
            let count = min(frames, silence.count)
            let zeros = [Float](repeating: 0, count: count)
            write(zeros, zeros)
            frames -= count
        }
    }

    private func write(_ mic: [Float], _ system: [Float]) {
        let frames = min(mic.count, system.count), zeros = UnsafeBufferPointer(silence)
        guard frames > 0 else { return }
        mic.withUnsafeBufferPointer { mic in
            system.withUnsafeBufferPointer { system in
                micMeter.update(mic.reduce(0) { max($0, abs($1)) })
                systemMeter.update(system.reduce(0) { max($0, abs($1)) })
                micWriter.write(mic.baseAddress!, frames: frames, silence: zeros)
                systemWriter.write(system.baseAddress!, frames: frames, silence: zeros)
                pipeline?.push(mic: mic.baseAddress!, system: system.baseAddress!, frames: frames)
            }
        }
    }

    private func publish() {
        let status = CaptureStatus(at: now() - started, lastSound: lastSound - started, micName: live?.rig.micName, mic: live?.mic, system: live?.system)
        published.withLock { $0 = status }
    }

    // MARK: On `control`

    /// Starts the first rig that starts. It takes over at its first sound.
    private func launch(_ ladder: [CaptureSides]) throws {
        var first: Error?
        for sides in ladder {
            do {
                let rig = try devices.open(sides)
                do {
                    let line = try Line(rig, rate: sampleRate, opened: now())
                    let isWanted = ioQueue.sync {
                        if !isStopped { next = line }
                        return !isStopped
                    }
                    guard isWanted else { return rig.stop() }
                    try begin(line)
                    return
                } catch {
                    ioQueue.sync { if next?.rig === rig { next = nil } }
                    rig.stop()
                    throw error
                }
            } catch {
                log.error("starting \(String(describing: sides), privacy: .public) failed: \(String(describing: error), privacy: .public)")
                first = first ?? error
            }
        }
        if let first { throw first }
    }

    private func begin(_ line: Line) throws {
        try line.rig.start(on: ioQueue) { [weak self, weak line] block in
            guard let self, let line else { return }
            take(block, from: line)
        }
    }
}
