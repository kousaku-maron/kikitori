import AVFoundation
import Foundation

/// Builds the export zip: one mixed listening track (m4a), transcript.json, transcript.md.
enum MeetingExporter {
    static func makeZip(folder: URL, id: String) throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("kikitori-export-\(UUID().uuidString)")
        let content = work.appendingPathComponent("kikitori-\(id)")
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        try writeMix(folder: folder, to: content.appendingPathComponent("\(id).m4a"))
        for name in [MeetingStore.transcriptFileName, MeetingStore.transcriptMarkdownFileName] {
            let source = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: source.path) {
                try FileManager.default.copyItem(at: source, to: content.appendingPathComponent(name))
            }
        }
        // Coordinated reading "for uploading" hands back a zip of the directory.
        var zipped: URL?
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: content, options: .forUploading, error: &coordinatorError) { zip in
            do {
                let target = work.appendingPathComponent("kikitori-\(id).zip")
                try FileManager.default.copyItem(at: zip, to: target)
                zipped = target
            } catch { copyError = error }
        }
        if let coordinatorError { throw coordinatorError }
        if let copyError { throw copyError }
        return zipped!
    }

    /// Mixes "me" (echo-cancelled when available) and "other" at 16 kHz into AAC.
    static func writeMix(folder: URL, to url: URL) throws {
        let rate = AudioChunk.rate
        func load(_ name: String) throws -> [Float]? {
            let url = folder.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let track = try readMonoTrack(url)
            return track.rate == rate ? track.samples
                : try StreamResampler(from: track.rate, to: rate).convert(track.samples, final: true)
        }
        let me = try load(MeetingStore.micEchoCancelledFileName) ?? load(MeetingStore.micFileName) ?? []
        let other = try load(MeetingStore.systemFileName) ?? []
        let count = max(me.count, other.count)
        var mix = [Float](repeating: 0, count: count)
        for i in 0..<count { mix[i] = (i < me.count ? me[i] : 0) + (i < other.count ? other[i] : 0) }
        let peak = mix.map(abs).max() ?? 0
        if peak > 0.98 { mix = mix.map { $0 * 0.98 / peak } }

        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48_000,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let block = 16_384
        for start in stride(from: 0, to: count, by: block) {
            let n = min(block, count - start)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
            buffer.frameLength = AVAudioFrameCount(n)
            mix.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress! + start, count: n) }
            try file.write(from: buffer)
        }
    }
}
