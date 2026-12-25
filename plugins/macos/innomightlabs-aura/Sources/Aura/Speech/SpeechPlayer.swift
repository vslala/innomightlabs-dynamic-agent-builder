import AVFoundation
import Foundation

/// Plays one piece of speech at a time.
@MainActor
protocol SpeechPlaying: AnyObject {
    /// Stops whatever is playing and plays this from the start.
    func play(_ samples: [Float]) throws
    func stop()
    /// Called when the audio has been heard to the end. Not called after `stop()`.
    var onFinished: (() -> Void)? { get set }
}

@MainActor
final class SpeechPlayer: SpeechPlaying {
    var onFinished: (() -> Void)?

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var isConnected = false
    /// Stopping the node still calls the completion of what it held; this tells them apart.
    private var generation = 0

    func play(_ samples: [Float]) throws {
        stop()
        let buffer = try SpeechAudioFile.buffer(samples[...])
        if !isConnected {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: buffer.format)
            isConnected = true
        }
        try engine.start()

        let generation = generation
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.finished(generation) }
        }
        node.play()
    }

    /// The node is stopped as well as the engine: one left "playing" on a stopped engine plays
    /// nothing when the engine next starts.
    func stop() {
        generation += 1
        node.stop()
        engine.stop()
    }

    private func finished(_ generation: Int) {
        guard generation == self.generation else { return }
        stop()
        onFinished?()
    }
}
