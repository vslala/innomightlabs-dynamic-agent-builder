import AudioCommon
import ChatterboxTTS
import Foundation
import MLX

/// Speaks with Chatterbox Multilingual, running on the user's Mac through MLX.
///
/// Chatterbox learns a voice from the reference audio alone, on every call: there is nothing to
/// train, and `VoiceSample.text` is not used.
actor ChatterboxSpeechEngine: SpeechSynthesizing, SpeakerComparing {
    /// Voice Studio speaks English only for now; the model itself covers 23 languages.
    private static let language = "en"
    /// Far longer than any reference Voice Studio stores, so it only stops a wrong file.
    private static let longestReference: TimeInterval = 120

    private let bundleDirectory: URL
    private var model: ChatterboxTTSModel?
    private var idle = IdleTimer()

    init(bundleDirectory: URL) {
        self.bundleDirectory = bundleDirectory
    }

    func synthesize(sentence: String, voice: VoiceSample) async throws -> [Float] {
        idle.cancel()
        defer { idle.restart { [weak self] in await self?.unload() } }

        let reference = try SpeechAudioFile.read(voice.audioURL, maximumDuration: Self.longestReference)
        return try loadedModel().clone(
            referenceSamples: reference,
            sampleRate: Int(SpeechAudio.sampleRate),
            text: sentence,
            languageId: Self.language,
            exaggeration: voice.style.exaggeration,
            cfgWeight: voice.style.cfgWeight
        )
    }

    /// The voice fingerprint the model itself uses, so "same speaker" means what it will hear.
    func similarities(of others: [[Float]], to reference: [Float]) async throws -> [Float] {
        idle.cancel()
        defer { idle.restart { [weak self] in await self?.unload() } }

        let encoder = try loadedModel().voiceEncoder
        func fingerprint(_ samples: [Float]) -> MLXArray {
            encoder.embed(samples: AudioFileLoader.resample(
                samples, from: Int(SpeechAudio.sampleRate), to: ChatterboxVoiceEncoder.sampleRate
            ))
        }
        let target = fingerprint(reference)
        // Fingerprints are unit length, so their dot product is the cosine of the angle.
        return others.map { MLX.sum(fingerprint($0) * target).item(Float.self) }
    }

    /// Loaded from the files the installer verified, so the library downloads nothing itself.
    private func loadedModel() throws -> ChatterboxTTSModel {
        if let model { return model }
        let loaded = try ChatterboxTTSModel.fromPretrained(
            localDir: bundleDirectory,
            s3TokenizerWeights: bundleDirectory.appendingPathComponent("s3_tokenizer.safetensors")
        )
        model = loaded
        return loaded
    }

    private func unload() {
        model = nil
    }
}
