import CoreMedia
import Foundation

/// Records what the filmed page plays as the system-audio track, from the browser's own audio.
final class BrowserSoundSource: CaptureSource, @unchecked Sendable {
    let kinds: [TrackKind] = [.systemAudio]
    private(set) var writers: [TrackKind: TrackWriter] = [:]
    var onFailure: (@Sendable (Error) -> Void)?

    private let tap: ProcessAudioTap
    private let pictureDelay: @Sendable () -> TimeInterval

    /// - Parameter pictureDelay: how late the filmed picture runs, which the sound is moved to match.
    init(tap: ProcessAudioTap, pictureDelay: @escaping @Sendable () -> TimeInterval) {
        self.tap = tap
        self.pictureDelay = pictureDelay
    }

    var startDelay: TimeInterval { pictureDelay() }

    func prepare() async throws {}

    func start(context: CaptureContext) async throws {
        let writers = try makeWriters(
            [.audio(kind: .systemAudio, url: context.outputURL(for: .systemAudio))], context: context)
        self.writers = writers
        let writer = writers[.systemAudio]
        try tap.start { writer?.append($0) }
    }

    func stop() async {
        tap.stop()
    }

    func cancel() {
        tap.stop()
    }
}
