import AVFoundation

/// Experiment only (`--vpio default|min`): records Apple's voice-processed mic to vpio.caf
/// next to the raw tracks, to compare its echo removal and ducking with the system-audio AEC.
final class VoiceProcessingProbe {
    private let engine = AVAudioEngine()
    private let file: AVAudioFile

    init(url: URL, minimalDucking: Bool) throws {
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        if minimalDucking {
            input.voiceProcessingOtherAudioDuckingConfiguration =
                .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let format = input.outputFormat(forBus: 0)
        let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1)!
        file = try AVAudioFile(forWriting: url, settings: mono.settings)
        log.info("vpio input format \(format, privacy: .public), minimal ducking \(minimalDucking)")
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [file] buffer, _ in
            guard let channel = buffer.floatChannelData?[0],
                  let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength) else { return }
            out.frameLength = buffer.frameLength
            out.floatChannelData![0].update(from: channel, count: Int(buffer.frameLength))
            try? file.write(from: out)
        }
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}
