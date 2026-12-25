import CoreMedia
import Foundation
import SoundAnalysis

/// Says, window by window, where a recording has speech and music.
protocol SoundScanning: Sendable {
    /// - Parameter progress: fraction of the file heard, 0...1.
    func scan(_ file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [SoundWindow]
}

/// The classifier built into macOS. It runs on the Mac and reads the file as it goes, so a long
/// podcast is never held in memory.
struct SystemSoundScanner: SoundScanning {
    func scan(_ file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [SoundWindow] {
        let duration = try SpeechAudioFile.duration(of: file)
        // Unsafe only because the type isn't marked Sendable: cancelling from another thread is
        // what `cancelAnalysis` is for.
        nonisolated(unsafe) let analyzer = try SNAudioFileAnalyzer(url: file)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: 1, preferredTimescale: 1_000)
        request.overlapFactor = 0.5
        let collector = Collector(duration: duration, progress: progress)
        try analyzer.add(request, withObserver: collector)

        let finished = await withTaskCancellationHandler {
            await analyzer.analyze()
        } onCancel: {
            analyzer.cancelAnalysis()
        }
        try Task.checkCancellation()
        if let error = collector.error { throw error }
        guard finished else { throw SpeechAudioFileError.unreadable }
        return collector.windows
    }

    /// Unchecked: the analyzer calls it from one queue, and it is read only after analysis ends.
    private final class Collector: NSObject, SNResultsObserving, @unchecked Sendable {
        private(set) var windows: [SoundWindow] = []
        private(set) var error: Error?
        private let duration: TimeInterval
        private let progress: @Sendable (Double) -> Void

        init(duration: TimeInterval, progress: @escaping @Sendable (Double) -> Void) {
            self.duration = duration
            self.progress = progress
        }

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            let window = SoundWindow(
                start: result.timeRange.start.seconds,
                duration: result.timeRange.duration.seconds,
                speech: result.classification(forIdentifier: "speech")?.confidence ?? 0,
                music: result.classification(forIdentifier: "music")?.confidence ?? 0
            )
            windows.append(window)
            // Every 50 windows is every 25 seconds of audio: often enough to show movement.
            if windows.count % 50 == 0 { progress(min(1, window.end / duration)) }
        }

        func request(_ request: SNRequest, didFailWithError error: Error) {
            self.error = error
        }
    }
}
