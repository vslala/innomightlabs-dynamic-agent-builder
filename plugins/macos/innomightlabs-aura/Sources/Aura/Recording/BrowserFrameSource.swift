import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import VideoToolbox

/// Where a hidden browser writes its picture: numbered JPEG files, one whenever the page changes.
struct BrowserFrames: Equatable, Sendable {
    var directory: URL
    var pixelSize: CGSize
}

/// Records those frames as the screen track, in place of a screen capture. The newest frame is
/// written at a steady rate, because a page that is not changing sends none, and timed by the same
/// clock as the rest of the recording, so pauses and the pointer's path line up.
final class BrowserFrameSource: CaptureSource, @unchecked Sendable {
    static let frameRate = 60
    /// High enough that small text stays sharp through a zoom.
    private static let bitRate = 45_000_000

    let kinds: [TrackKind] = [.screen]
    private(set) var writers: [TrackKind: TrackWriter] = [:]
    var onFailure: (@Sendable (Error) -> Void)?
    var latestVideoFrame: CVPixelBuffer? { queue.sync { latest } }
    /// How long after the browser draws a frame it is written, typically. Whatever else is recorded
    /// with the picture is this much ahead of it.
    var pictureDelay: TimeInterval {
        queue.sync { delays.isEmpty ? 0 : delays.sorted()[delays.count / 2] }
    }

    private let frames: BrowserFrames
    private let queue = DispatchQueue(label: "com.innomightlabs.aura.browserframes", qos: .userInteractive)
    // Below: only on `queue`.
    private var timer: DispatchSourceTimer?
    private var latest: CVPixelBuffer?
    private var decoder: JPEGDecoder?
    private var delays: [TimeInterval] = []

    init(frames: BrowserFrames) {
        self.frames = frames
    }

    func prepare() async throws {}

    func start(context: CaptureContext) async throws {
        var spec = TrackSpec.video(
            kind: .screen, url: context.outputURL(for: .screen), pixelSize: frames.pixelSize, frameRate: Self.frameRate)
        var compression = spec.outputSettings[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
        compression[AVVideoAverageBitRateKey] = Self.bitRate
        var settings = spec.outputSettings
        settings[AVVideoCompressionPropertiesKey] = compression
        spec = TrackSpec(kind: spec.kind, outputURL: spec.outputURL, outputFileType: spec.outputFileType,
                         outputSettings: settings)

        // The picture must be there before recording is said to have started.
        let deadline = ContinuousClock.now + .seconds(8)
        while queue.sync(execute: { takeNewest(); return latest == nil }) {
            guard ContinuousClock.now < deadline else {
                throw RecordingError.writerSetupFailed("The browser sent no picture.")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        writers = try makeWriters([spec], context: context)

        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: 1 / Double(Self.frameRate), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.tick() }
        queue.sync { self.timer = timer }
        timer.resume()
    }

    func stop() async {
        end()
    }

    func cancel() {
        end()
    }

    private func end() {
        queue.sync {
            timer?.cancel()
            timer = nil
            decoder = nil
        }
        try? FileManager.default.removeItem(at: frames.directory)
    }

    private func tick() {
        if let drawn = takeNewest(), delays.count < 600 {
            delays.append(max(0, min(1, Date().timeIntervalSince1970 - drawn)))
        }
        guard timer != nil, let latest, let sample = Self.sample(latest, at: CMClockGetTime(CMClockGetHostTimeClock()))
        else { return }
        writers[.screen]?.append(sample)
    }

    /// Decodes the newest frame waiting, and drops the ones it replaces.
    /// - Returns: when the browser drew it, in seconds since 1970, if one was waiting.
    @discardableResult
    private func takeNewest() -> TimeInterval? {
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: frames.directory.path)) ?? [])
            .filter { $0.hasSuffix(".jpg") }
            .sorted()
        guard let newest = files.last else { return nil }
        if let data = try? Data(contentsOf: frames.directory.appendingPathComponent(newest)) {
            if decoder == nil { decoder = JPEGDecoder() }
            if let picture = decoder?.decode(data) { latest = picture }
        }
        for file in files { try? FileManager.default.removeItem(at: frames.directory.appendingPathComponent(file)) }
        return newest.dropLast(".jpg".count).split(separator: "-").last.flatMap { Double($0) }.map { $0 / 1000 }
    }

    private static func sample(_ picture: CVPixelBuffer, at time: CMTime) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: picture, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(frameRate)), presentationTimeStamp: time,
            decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: picture, formatDescription: format, sampleTiming: &timing,
            sampleBufferOut: &sample)
        return sample
    }
}

/// The Mac's JPEG hardware: a 4K frame must be decoded well inside a sixtieth of a second.
private final class JPEGDecoder {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var size = CGSize.zero

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    func decode(_ data: Data) -> CVPixelBuffer? {
        guard let found = Self.size(of: data), prepare(found), let session, let format else { return nil }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { return nil }
        let copied = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: data.count)
        }
        guard copied == noErr else { return nil }
        var sample: CMSampleBuffer?
        var length = data.count
        CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
            sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &length, sampleBufferOut: &sample)
        guard let sample else { return nil }
        var picture: CVPixelBuffer?
        // With no asynchronous flag the handler has run by the time this returns.
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, buffer, _, _ in
            picture = buffer
        }
        return picture
    }

    private func prepare(_ wanted: CGSize) -> Bool {
        if session != nil, wanted == size { return true }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        CMVideoFormatDescriptionCreate(
            allocator: nil, codecType: kCMVideoCodecType_JPEG, width: Int32(wanted.width), height: Int32(wanted.height),
            extensions: nil, formatDescriptionOut: &format)
        guard let format else { return false }
        let pixels = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                      kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: nil, imageBufferAttributes: pixels,
            outputCallback: nil, decompressionSessionOut: &session)
        size = wanted
        return session != nil
    }

    private static func size(of data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }
}
