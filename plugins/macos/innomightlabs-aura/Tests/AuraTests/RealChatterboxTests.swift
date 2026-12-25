import XCTest
@testable import Aura

/// Runs the real Chatterbox model end to end: the installer downloads and verifies the pinned
/// bundle, and the engine speaks in each style from a real recording.
///
/// Skipped unless `AURA_REAL_CHATTERBOX_DIR` names a folder to keep the ~1.85 GB download in,
/// holding `voice.wav` (at least 10 s of one person speaking). The clips are written to `out/`
/// there, for listening:
///
///     TEST_RUNNER_AURA_REAL_CHATTERBOX_DIR=~/aura-chatterbox xcodebuild … test -only-testing:AuraTests/RealChatterboxTests
@MainActor
final class RealChatterboxTests: XCTestCase {
    func testTheRealModelSpeaksInEveryStyle() async throws {
        guard let value = ProcessInfo.processInfo.environment["AURA_REAL_CHATTERBOX_DIR"] else {
            throw XCTSkip("Set AURA_REAL_CHATTERBOX_DIR to run the real model (about 1.85 GB the first time).")
        }
        let directory = URL(fileURLWithPath: NSString(string: value).expandingTildeInPath, isDirectory: true)
        let defaults = UserDefaults(suiteName: "aura-real-chatterbox-\(UUID().uuidString)")!
        let installer = SpeechEngineInstaller(
            bundle: .chatterbox, engineDirectory: directory.appendingPathComponent("engine"), defaults: defaults
        )

        if !installer.isReady {
            installer.beginEnabling()
            installer.acceptLicence()
            let start = Date()
            while case .installing = installer.state {
                try await Task.sleep(for: .seconds(1))
                if Date().timeIntervalSince(start) > 1_500 { return XCTFail("download took too long") }
            }
            print("CHATTERBOX download finished in \(Int(Date().timeIntervalSince(start)))s")
        }
        XCTAssertEqual(installer.state, .ready, "every file matched the checksum pinned in SpeechModelBundle")

        let store = VoiceProfileStore(directory: directory.appendingPathComponent("voice"))
        let recording = try SpeechAudioFile.read(directory.appendingPathComponent("voice.wav"), maximumDuration: 600)
        _ = try store.create(reference: VoiceSampleCheck.prepare(recording).samples)

        let engine = ChatterboxSpeechEngine(bundleDirectory: installer.modelDirectory)
        for style in VoiceStyle.allCases {
            let started = Date()
            let samples = try await engine.synthesize(
                sentence: VoiceScript.styleSample,
                voice: VoiceSample(audioURL: store.referenceURL, text: "", style: style)
            )
            let duration = Double(samples.count) / SpeechAudio.sampleRate
            print("CHATTERBOX \(style.rawValue): \(String(format: "%.1f", duration))s of speech in "
                  + "\(String(format: "%.1f", Date().timeIntervalSince(started)))s")

            XCTAssertGreaterThan(duration, 2)
            XCTAssertLessThan(duration, 15)
            XCTAssertGreaterThan(samples.map(abs).max() ?? 0, 0.05, "not silence")
            let clip = directory.appendingPathComponent("out/\(style.rawValue).m4a")
            try SpeechAudioFile.writeAAC(samples, to: clip)
            // What was said, by ear of another model, so garbled speech shows up without a listener.
            let heard = try await SessionTranscriber().transcribe(microphoneURL: clip).plainText
            print("CHATTERBOX \(style.rawValue) heard as: \(heard)")
        }
        print("CHATTERBOX peak memory \(Self.peakFootprint() / 1_000_000) MB")
    }

    /// Includes GPU buffers, which resident-set size leaves out.
    private static func peakFootprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? info.ledger_phys_footprint_peak : -1
    }
}
