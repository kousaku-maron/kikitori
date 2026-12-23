import Accelerate
import AVFoundation
import MeetingCore
import SpeakerCues
import Foundation

/// Builds the export zip: one mixed listening track (m4a) if there is audio, transcript.json, transcript.md.
enum MeetingExporter {
    static func makeZip(folder: URL, id: String) throws -> URL {
        let work = AppEdition.current.temporaryDirectory.appendingPathComponent("kikitori-export-\(UUID().uuidString)")
        let content = work.appendingPathComponent("kikitori-\(id)")
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        if MeetingStore.audioSize(in: folder) != nil { try writeMix(folder: folder, to: content.appendingPathComponent("\(id).m4a")) }
        if let json = transcript(as: .json, in: folder) { try json.write(to: content.appendingPathComponent(MeetingStore.transcriptFileName)) }
        if let markdown = transcript(as: .markdown, in: folder) {
            try markdown.write(to: content.appendingPathComponent(MeetingStore.transcriptMarkdownFileName))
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

    /// The Markdown is made anew, since an earlier version may have written the file with other
    /// paragraphs.
    private static func transcript(as format: ExportFormat, in folder: URL) -> Data? {
        if format == .markdown, let transcript = MeetingStore.readTranscript(in: folder), let record = try? MeetingStore.readRecord(in: folder) {
            return MeetingStore.markdown(transcript, record: record, in: folder)
        }
        let name = format == .markdown ? MeetingStore.transcriptMarkdownFileName : MeetingStore.transcriptFileName
        return try? Data(contentsOf: folder.appendingPathComponent(name))
    }

    /// Mixes "me" (echo-cancelled when available) and "other" at 16 kHz into AAC, block by block.
    /// "me" is silent while the user was muted, because the others in the call did not hear it either.
    static func writeMix(folder: URL, to url: URL) throws {
        let scratch = url.deletingLastPathComponent()
        let fm = FileManager.default
        let micAEC = folder.appendingPathComponent(MeetingStore.micEchoCancelledFileName)
        let me = try Track16k.prepare(fm.fileExists(atPath: micAEC.path) ? micAEC : folder.appendingPathComponent(MeetingStore.micFileName),
                                      scratch: scratch)
        let other = try Track16k.prepare(folder.appendingPathComponent(MeetingStore.systemFileName), scratch: scratch)
        defer { for track in [me, other] where track.deletingLastPathComponent() == scratch { try? fm.removeItem(at: track) } }

        let format = AVAudioFormat(standardFormatWithSampleRate: AudioChunk.rate, channels: 1)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioChunk.rate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48_000,
        ]
        let output = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let meFile = try AVAudioFile(forReading: me), otherFile = try AVAudioFile(forReading: other)
        let length = max(meFile.length, otherFile.length)
        let meBuffer = AVAudioPCMBuffer(pcmFormat: meFile.processingFormat, frameCapacity: Track16k.block)!
        let otherBuffer = AVAudioPCMBuffer(pcmFormat: otherFile.processingFormat, frameCapacity: Track16k.block)!
        let mix = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Track16k.block)!
        let muted = MeetingStore.readMutedTime(in: folder)
        var position: AVAudioFramePosition = 0
        while position < length {
            let n = AVAudioFrameCount(min(AVAudioFramePosition(Track16k.block), length - position))
            for (file, buffer) in [(meFile, meBuffer), (otherFile, otherBuffer)] {
                buffer.frameLength = 0
                if file.framePosition < file.length { try file.read(into: buffer, frameCount: n) }
            }
            mix.frameLength = n
            let out = mix.floatChannelData![0], a = meBuffer.floatChannelData![0], b = otherBuffer.floatChannelData![0]
            for piece in muted.cut(Int(position)..<Int(position) + Int(meBuffer.frameLength), rate: AudioChunk.rate) where piece.isMuted {
                vDSP_vclr(a + piece.frames.lowerBound - Int(position), 1, vDSP_Length(piece.frames.count))
            }
            for i in 0..<Int(n) {
                let sum = (i < Int(meBuffer.frameLength) ? a[i] : 0) + (i < Int(otherBuffer.frameLength) ? b[i] : 0)
                out[i] = max(-1, min(1, sum))  // both sides loud at once is rare; clamp instead of a second pass
            }
            try output.write(from: mix)
            position += AVAudioFramePosition(n)
        }
    }
}

/// What エクスポート can save. The zip of everything is only for `--export` (`makeZip`).
enum ExportFormat: CaseIterable, Identifiable {
    case markdown, json, audio

    var id: Self { self }

    var title: String {
        switch self {
        case .markdown: "マークダウン"
        case .json: "Jsonファイル"
        case .audio: "音声ファイル（m4a）"
        }
    }

    func fileName(id: String) -> String {
        switch self {
        case .markdown: "kikitori-\(id).md"
        case .json: "kikitori-\(id).json"
        case .audio: "kikitori-\(id).m4a"
        }
    }
}

struct ExportError: LocalizedError {
    let errorDescription: String?
}

extension MeetingExporter {
    /// Writes one format of the meeting in `folder` into `directory` and returns the new file.
    /// Never replaces a file there: a taken name gets " 2", " 3", ... before the extension.
    static func export(_ format: ExportFormat, folder: URL, id: String, into directory: URL) throws -> URL {
        let fm = FileManager.default
        let target = unusedURL(directory.appendingPathComponent(format.fileName(id: id)))
        switch format {
        case .markdown, .json:
            guard let text = transcript(as: format, in: folder) else {
                throw ExportError(errorDescription: "文字起こしがまだありません。「清書し直す」で作れます。")
            }
            try text.write(to: target, options: .withoutOverwriting)
        case .audio:
            guard MeetingStore.audioSize(in: folder) != nil else { throw ExportError(errorDescription: "この会議の音声は、もうありません。") }
            let work = AppEdition.current.temporaryDirectory.appendingPathComponent("kikitori-export-\(UUID().uuidString)")
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: work) }
            let mix = work.appendingPathComponent(target.lastPathComponent)
            try writeMix(folder: folder, to: mix)
            try fm.moveItem(at: mix, to: target)
        }
        return target
    }

    /// `url` if nothing is there, otherwise the first free "name 2.ext", "name 3.ext", ...
    static func unusedURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        let directory = url.deletingLastPathComponent()
        for n in 2... {
            let candidate = directory.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        fatalError("unreachable")
    }
}
