import AVFoundation

/// Raises or lowers a spoken clip without changing how fast it is said, so characters who share
/// one voice sound like different people.
enum VoicePitch {
    static func shift(_ input: URL, semitones: Double, to output: URL) throws {
        let source = try AVAudioFile(forReading: input)
        let engine = AVAudioEngine(), player = AVAudioPlayerNode(), pitch = AVAudioUnitTimePitch()
        pitch.pitch = Float(semitones * 100)
        engine.attach(player)
        engine.attach(pitch)
        let format = source.processingFormat
        engine.connect(player, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        defer { engine.stop() }
        player.scheduleFile(source, at: nil)
        player.play()
        let written = try AVAudioFile(forWriting: output, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
        ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else {
            throw CocoaError(.fileWriteUnknown)
        }
        // The unit delays what goes through it, so a little more than the clip is taken.
        let total = source.length + AVAudioFramePosition(format.sampleRate * 0.15)
        while engine.manualRenderingSampleTime < total {
            let frames = min(4096, AVAudioFrameCount(total - engine.manualRenderingSampleTime))
            guard try engine.renderOffline(frames, to: buffer) == .success else { throw CocoaError(.fileWriteUnknown) }
            try written.write(from: buffer)
        }
    }
}
