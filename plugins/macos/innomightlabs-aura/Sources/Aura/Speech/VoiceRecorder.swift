import AVFoundation
import Foundation

/// Records the person reading, from the Mac's default microphone.
@MainActor
protocol VoiceRecording: AnyObject {
    func start() async throws
    /// - Returns: the recording, which the caller deletes when done with it.
    func stop() -> URL?
    /// Stops and throws the audio away.
    func discard()
    /// How loud the microphone is now, 0...1.
    var level: Double { get }
}

@MainActor
final class VoiceRecorder: VoiceRecording {
    /// Bounds a recording someone walked away from.
    static let maximumDuration: TimeInterval = 90

    private var recorder: AVAudioRecorder?
    private let meter = InputLevelMeter()

    func start() async throws {
        try await CaptureAuthorization.request(.audio, denied: .microphonePermissionDenied)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-voice-\(UUID().uuidString).wav")
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false
        ])
        recorder.isMeteringEnabled = true
        guard recorder.record(forDuration: Self.maximumDuration) else {
            throw RecordingError.writerSetupFailed("The microphone could not be started.")
        }
        self.recorder = recorder
    }

    func stop() -> URL? {
        guard let recorder else { return nil }
        recorder.stop()
        self.recorder = nil
        return recorder.url
    }

    func discard() {
        if let url = stop() { try? FileManager.default.removeItem(at: url) }
    }

    var level: Double {
        guard let recorder else { return 0 }
        recorder.updateMeters()
        return meter.normalized(dbFS: Double(recorder.averagePower(forChannel: 0)))
    }
}
