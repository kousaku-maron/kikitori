#if os(macOS)
import AVFoundation
import Foundation
import MeetModel
import SpeakerScenes

/// Turns a recording of `record-scene` into a scene that may be published: letters for names, no
/// meeting code, and the other side's audio mixed from the synthetic lines. Groq's reply and the
/// limits are added by scene.sh.
enum MakeScene {
    static func run(raw folder: URL, to scene: URL) throws {
        let raw = try JSONDecoder().decode(Raw.self, from: Data(contentsOf: folder.appendingPathComponent("raw.json")))
        // Longer names first, so that no name is replaced inside another.
        let names = raw.people.sorted { $0.value.count > $1.value.count }
        func clean(_ text: String) -> String {
            names.reduce(text) { $0.replacingOccurrences(of: $1.value, with: "Participant \($1.key)") }
                .replacingOccurrences(of: #"\b[a-z]{3}-[a-z]{4}-[a-z]{3}\b"#, with: "xxx-xxxx-xxx", options: .regularExpression)
        }
        let looks = try ViewLog.read(Data(contentsOf: folder.appendingPathComponent("ax.jsonl"))).map { look in
            (time: look.time, views: look.views.map { view in
                // The browser may draw anything around the page. Only Meet's host decides something.
                PageView(url: view.url.map(clean), labels: view.labels.filter { $0 == Scene.host }, isVisible: view.isVisible,
                         nodes: view.nodes.map { node in
                    var node = node
                    for key in [\Node.title, \.desc, \.value, \.help, \.domId] { node[keyPath: key] = node[keyPath: key].map(clean) }
                    return node
                    // Where the icon is not drawn, the picture is a piece of someone's camera image.
                }, pictures: view.pictures.mapValues { MicIcon($0) == .notDrawn ? Pixels(width: 1, height: 1, rgb: [0, 0, 0])! : $0 })
            })
        }
        let log = try ViewLog.write(looks)
        try check(String(decoding: log, as: UTF8.self), names: names.map(\.value))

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

        // Every text of the pages once, for a person to read before publishing.
        let texts = Set(looks.flatMap(\.views).flatMap(\.nodes).flatMap { [$0.title, $0.desc, $0.value, $0.help].compactMap { $0 } })
        try Data(texts.sorted().joined(separator: "\n").utf8).write(to: folder.appendingPathComponent("texts.txt"))
    }

    private static let rate = 16_000.0
    private static func round(_ seconds: Double) -> Double { (seconds * 1000).rounded() / 1000 }

    /// Stops when something personal is left.
    private static func check(_ log: String, names: [String]) throws {
        for name in names where log.contains(name) { fail("the name of a participant is left in ax.jsonl") }
        for (what, pattern) in [("an email address", #"[\w.+-]+@[\w-]+\.\w+"#), ("a home path", "/Users/"), ("an image address", "googleusercontent")] {
            if let found = log.range(of: pattern, options: .regularExpression) { fail("\(what) is left in ax.jsonl: \(log[found])") }
        }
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
