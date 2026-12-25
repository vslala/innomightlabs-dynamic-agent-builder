import AVFoundation
import Foundation

enum SpeechAudioFileError: Error, LocalizedError, Equatable {
    case unreadable
    case tooLong(minutes: Int)

    var errorDescription: String? {
        switch self {
        case .unreadable: "That file could not be read as audio."
        case .tooLong(let minutes): "That file is longer than \(minutes) minutes. Choose a shorter one."
        }
    }
}

/// Speech on disk. In memory it is always mono samples at `SpeechAudio.sampleRate`; this is
/// where other rates and layouts are turned into that, and back into files.
enum SpeechAudioFile {
    private static let chunkFrames = 32_768

    static func duration(of url: URL) throws -> TimeInterval {
        let input = try open(url)
        return Double(input.length) / input.processingFormat.sampleRate
    }

    static func read(_ url: URL, maximumDuration: TimeInterval) throws -> [Float] {
        let duration = try duration(of: url)
        guard duration <= maximumDuration else {
            throw SpeechAudioFileError.tooLong(minutes: max(1, Int(maximumDuration / 60)))
        }
        return try read(url, span: TimeSpan(start: 0, end: duration))
    }

    /// Only this part of the file is decoded, so it can be taken from hours of audio.
    static func read(_ url: URL, span: TimeSpan) throws -> [Float] {
        let input = try open(url)
        let inputFormat = input.processingFormat
        let first = min(input.length, max(0, AVAudioFramePosition(span.start * inputFormat.sampleRate)))
        let frames = min(input.length - first, AVAudioFramePosition(span.duration * inputFormat.sampleRate))
        guard frames > 0 else { throw SpeechAudioFileError.unreadable }

        let format = try speechFormat()
        guard let converter = AVAudioConverter(from: inputFormat, to: format),
              let source = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frames)),
              let output = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(Double(frames) / inputFormat.sampleRate * SpeechAudio.sampleRate) + 4_096
              )
        else { throw SpeechAudioFileError.unreadable }
        converter.downmix = true
        input.framePosition = first
        try input.read(into: source, frameCount: AVAudioFrameCount(frames))

        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .endOfStream
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return source
        }
        guard status != .error, let channel = output.floatChannelData, output.frameLength > 0 else {
            throw conversionError ?? SpeechAudioFileError.unreadable
        }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
    }

    static func buffer(_ samples: ArraySlice<Float>) throws -> AVAudioPCMBuffer {
        let format = try speechFormat()
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { throw SpeechAudioFileError.unreadable }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer {
            buffer.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count)
        }
        return buffer
    }

    /// Lossless, for the reference a voice is learnt from.
    static func writeWAV(_ samples: [Float], to destination: URL) throws {
        try write(samples, to: destination, fileExtension: "wav", settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: SpeechAudio.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false
        ])
    }

    static func writeAAC(_ samples: [Float], to destination: URL) throws {
        try write(samples, to: destination, fileExtension: "m4a", settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: SpeechAudio.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ])
    }

    /// Atomic: a failed write leaves nothing at `destination`.
    private static func write(
        _ samples: [Float], to destination: URL, fileExtension: String, settings: [String: Any]
    ) throws {
        let folder = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension)
        defer { try? FileManager.default.removeItem(at: partial) }

        // The scope ends the file's life, which finalizes it: `AVAudioFile` has no close().
        do {
            let file = try AVAudioFile(
                forWriting: partial, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false
            )
            var position = 0
            while position < samples.count {
                let end = min(position + chunkFrames, samples.count)
                try file.write(from: buffer(samples[position..<end]))
                position = end
            }
        }

        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: partial, to: destination)
    }

    private static func open(_ url: URL) throws -> AVAudioFile {
        guard let input = try? AVAudioFile(forReading: url), input.length > 0 else {
            throw SpeechAudioFileError.unreadable
        }
        return input
    }

    private static func speechFormat() throws -> AVAudioFormat {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: SpeechAudio.sampleRate, channels: 1, interleaved: false
        ) else { throw SpeechAudioFileError.unreadable }
        return format
    }
}
