import AudioToolbox
import CoreAudio
import CoreMedia
import Foundation

/// The sound of one process and the processes it started, and nothing else on the Mac, taken with
/// a Core Audio process tap. While the tap exists that sound does not reach the speakers.
final class ProcessAudioTap: @unchecked Sendable {
    struct TapError: LocalizedError {
        let what: String
        let status: OSStatus
        var errorDescription: String? { "The browser's sound could not be captured: \(what) (\(status))." }
    }

    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var procedure: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "com.innomightlabs.aura.processtap", qos: .userInteractive)
    private let format: CMAudioFormatDescription

    /// The audio processes among `root` and its descendants. A process appears once it has opened
    /// an audio stream.
    static func audioProcesses(under root: pid_t) -> [AudioObjectID] {
        processObjects().filter { object in
            var pid: pid_t = read(object, kAudioProcessPropertyPID, default: 0)
            while pid > 1 {
                if pid == root { return true }
                pid = parent(of: pid)
            }
            return false
        }
    }

    init(processes: [AudioObjectID]) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "Aura browser sound"
        description.isPrivate = true
        description.muteBehavior = .muted
        var created = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &created)
        guard status == noErr else { throw TapError(what: "no tap", status: status) }

        var stream = Self.read(created, kAudioTapPropertyFormat, default: AudioStreamBasicDescription())
        var format: CMAudioFormatDescription?
        status = CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &stream, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &format)
        guard status == noErr, let format else {
            AudioHardwareDestroyProcessTap(created)
            throw TapError(what: "unknown sound format", status: status)
        }
        self.format = format
        tap = created

        // A tap is read through a device of its own, seen by nothing but Aura.
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Aura browser sound",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device)
        guard status == noErr else {
            close()
            throw TapError(what: "no device", status: status)
        }
    }

    deinit { close() }

    /// Delivers the sound as it plays, timed by the host clock the rest of a recording uses.
    func start(_ deliver: @escaping @Sendable (CMSampleBuffer) -> Void) throws {
        let format = format
        var status = AudioDeviceCreateIOProcIDWithBlock(&procedure, device, queue) { _, input, time, _, _ in
            if let sample = Self.sample(input, at: time.pointee, format: format) { deliver(sample) }
        }
        guard status == noErr, let procedure else { throw TapError(what: "no reader", status: status) }
        status = AudioDeviceStart(device, procedure)
        guard status == noErr else { throw TapError(what: "it would not start", status: status) }
    }

    func stop() {
        guard let procedure else { return }
        AudioDeviceStop(device, procedure)
        AudioDeviceDestroyIOProcID(device, procedure)
        self.procedure = nil
        // Nothing is delivered after this returns.
        queue.sync {}
    }

    func close() {
        stop()
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        (device, tap) = (AudioObjectID(kAudioObjectUnknown), AudioObjectID(kAudioObjectUnknown))
    }

    private static func sample(
        _ list: UnsafePointer<AudioBufferList>, at time: AudioTimeStamp, format: CMAudioFormatDescription
    ) -> CMSampleBuffer? {
        guard let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              stream.mBytesPerFrame > 0 else { return nil }
        let frames = CMItemCount(list.pointee.mBuffers.mDataByteSize / stream.mBytesPerFrame)
        guard frames > 0 else { return nil }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format, sampleCount: frames,
            presentationTimeStamp: CMClockMakeHostTimeFromSystemUnits(time.mHostTime),
            packetDescriptions: nil, sampleBufferOut: &sample)
        // This copies, so the sample outlives the callback that owns the buffers.
        guard let sample, CMSampleBufferSetDataBufferFromAudioBufferList(
            sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: list) == noErr
        else { return nil }
        return sample
    }

    private static func processObjects() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return objects
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<Value>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, default value: Value) -> Value {
        var address = address(selector)
        var size = UInt32(MemoryLayout<Value>.size)
        var result = value
        _ = withUnsafeMutablePointer(to: &result) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return result
    }

    private static func parent(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? pid_t(info.pbi_ppid) : 0
    }
}
