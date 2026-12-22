#if os(macOS)
import AVFoundation
import Foundation
import SpeakerScenes

/// Turns a recording of `record-scene`, which has letters for names already, into a scene: what was
/// seen, and the other side's audio mixed from the synthetic lines. The model's reply and the limits are
/// added by scene.sh.
enum MakeScene {
    static func run(raw folder: URL, to scene: URL) throws {
        let raw = try JSONDecoder().decode(Raw.self, from: Data(contentsOf: folder.appendingPathComponent("raw.json")))
        let log = try Data(contentsOf: folder.appendingPathComponent("ax.jsonl"))
        try check(log)

        var mix = [Float](repeating: 0, count: Int(raw.seconds * rate))
        var truth: [Scene.Turn] = []
        // A is the one at this Mac, so A's voice is not on the other track.
        for line in raw.lines where line.who != "A" {
            let samples = try read(folder.appendingPathComponent(line.wav))
            let at = Int(line.start * rate)
            for (i, sample) in samples.enumerated() where at + i < mix.count { mix[at + i] += sample * 0.7 }
            // `say` leaves silence around the words.
            let loud = samples.indices.filter { abs(samples[$0]) > 0.01 }
            guard let first = loud.first, let last = loud.last else { continue }
            truth.append(.init(start: round(line.start + Double(first) / rate), end: round(line.start + Double(last) / rate),
                               who: "Participant \(line.who)", text: line.text))
        }
        try FileManager.default.createDirectory(at: scene, withIntermediateDirectories: true)
        try log.write(to: scene.appendingPathComponent("ax.jsonl"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(truth).write(to: scene.appendingPathComponent("truth.json"))
        try Scene.About(note: raw.note, seconds: round(raw.seconds), limits: [:]).write(to: scene)
        try write(mix, to: folder.appendingPathComponent("other.wav"))
    }

    private static let rate = 16_000.0
    private static func round(_ seconds: Double) -> Double { (seconds * 1000).rounded() / 1000 }

    /// Stops when `record-scene` did not mask the recording, as before 2026-12-19.
    private static func check(_ log: Data) throws {
        let allowed = try AllowedTexts.ofRepository()
        let texts = try ViewLog.read(log).flatMap(\.views).flatMap { view in
            view.nodes.flatMap { [$0.title, $0.desc, $0.value, $0.help].compactMap { $0 } }
        }
        let unknown = Set(texts.filter { !allowed.allows($0) }).count
        if unknown > 0 { fail("ax.jsonl has \(unknown) texts that are not in allowed-texts.txt. Record it again") }
    }

    private static func read(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: input)
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(file.length) * rate / file.processingFormat.sampleRate) + 4096)!
        var given = false
        var problem: NSError?
        AVAudioConverter(from: file.processingFormat, to: format)!.convert(to: output, error: &problem) { _, status in
            status.pointee = given ? .endOfStream : .haveData
            defer { given = true }
            return given ? nil : input
        }
        if let problem { throw problem }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }

    private static func write(_ samples: [Float], to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                                               AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = buffer.frameCapacity
        for (i, sample) in samples.enumerated() { buffer.floatChannelData![0][i] = sample }
        try file.write(from: buffer)
    }
}
#endif
