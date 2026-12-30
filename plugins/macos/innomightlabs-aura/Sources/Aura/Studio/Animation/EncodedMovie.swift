import AVFoundation

/// Puts H.264 frames encoded elsewhere into a movie, without encoding them again.
enum EncodedMovie {
    enum MovieError: LocalizedError {
        case unreadable, unwritable

        var errorDescription: String? {
            switch self {
            case .unreadable: "The rendered frames could not be read."
            case .unwritable: "The rendered video could not be written."
            }
        }
    }

    struct Frame: Equatable {
        var isKey: Bool
        var bytes: Range<Int>
    }

    /// The frames of a sample file: each a big-endian length, a key-frame byte, then the data.
    static func frames(in data: Data) throws -> [Frame] {
        var frames: [Frame] = []
        var at = data.startIndex
        while at < data.endIndex {
            guard data.endIndex - at >= 5 else { throw MovieError.unreadable }
            let length = data[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
            let start = at + 5
            guard length > 0, length <= data.endIndex - start else { throw MovieError.unreadable }
            frames.append(Frame(isKey: data[at + 4] == 1, bytes: start..<start + length))
            at = start + length
        }
        return frames
    }

    static func write(samples: URL, configuration: URL, width: Int, height: Int, fps: Int, to url: URL) async throws {
        let data = try Data(contentsOf: samples, options: .mappedIfSafe)
        let frames = try frames(in: data)
        guard !frames.isEmpty else { throw MovieError.unreadable }
        let format = try description(try Data(contentsOf: configuration), width: width, height: height)

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(url: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw MovieError.unwritable }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? MovieError.unwritable }
        writer.startSession(atSourceTime: .zero)
        for (index, frame) in frames.enumerated() {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            let sample = try sample(
                data.subdata(in: frame.bytes), format: format, index: index, fps: fps, isKey: frame.isKey)
            guard input.append(sample) else { throw writer.error ?? MovieError.unwritable }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames.count), timescale: CMTimeScale(fps)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MovieError.unwritable }
    }

    private static func description(_ avcC: Data, width: Int, height: Int) throws -> CMFormatDescription {
        let atoms = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: ["avcC": avcC]] as CFDictionary
        var format: CMFormatDescription?
        CMVideoFormatDescriptionCreate(
            allocator: nil, codecType: kCMVideoCodecType_H264, width: Int32(width), height: Int32(height),
            extensions: atoms, formatDescriptionOut: &format)
        guard let format else { throw MovieError.unreadable }
        return format
    }

    private static func sample(
        _ bytes: Data, format: CMFormatDescription, index: Int, fps: Int, isKey: Bool
    ) throws -> CMSampleBuffer {
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { throw MovieError.unwritable }
        let copied = bytes.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count)
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            presentationTimeStamp: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps)),
            decodeTimeStamp: .invalid)
        var size = bytes.count
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard copied == kCMBlockBufferNoErr, let sample else { throw MovieError.unwritable }
        if !isKey, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                first, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}
