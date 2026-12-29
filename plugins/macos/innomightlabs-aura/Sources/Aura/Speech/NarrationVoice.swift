import Foundation

/// Which voice narrates browser demos. One place, because the take, the script preview and the
/// review window's rewrites must all use the same one or a demo would change voice mid-sentence.
///
/// The person's own voice from Voice Studio when they have one, otherwise a macOS voice.
@MainActor
enum NarrationVoice {
    nonisolated private static let identifierKey = "Aura.narrationVoiceIdentifier"

    /// The macOS voice to use without a cloned one. Nil means the best installed voice for the
    /// person's language.
    nonisolated static var identifier: String? {
        get { UserDefaults.standard.string(forKey: identifierKey) }
        set { UserDefaults.standard.set(newValue, forKey: identifierKey) }
    }

    struct Resolved {
        /// Names the voice in the narration cache, so changing it speaks everything again.
        let cacheID: String
        let synthesizer: any SpeechSynthesizing
        let sample: VoiceSample
    }

    static func usesClone(studio: SpeechEngineHub = .voiceStudio, store: VoiceProfileStore = VoiceProfileStore()) -> Bool {
        studio.isReady && store.load()?.style != nil
    }

    /// Snapshot the actual voice once, including fallback when a saved voice is no longer installed.
    static func resolve(
        studio: SpeechEngineHub = .voiceStudio, store: VoiceProfileStore = VoiceProfileStore()
    ) throws -> Resolved {
        if studio.isReady, let profile = store.load(), let style = profile.style {
            return Resolved(
                cacheID: "clone:\(profile.createdAt.timeIntervalSince1970):\(style.rawValue):\(profile.usesLongSample)",
                synthesizer: try studio.synthesizer(),
                sample: VoiceSample(audioURL: store.reference(for: profile), text: "", style: style)
            )
        }
        let system = try SystemSpeechSynthesizer(voiceIdentifier: identifier)
        // The system voices ignore the reference; `SpeechSynthesizing` is shaped for cloning.
        return Resolved(
            cacheID: "system:\(system.voiceIdentifier)", synthesizer: system,
            sample: VoiceSample(audioURL: URL(fileURLWithPath: "/dev/null"), text: "")
        )
    }
}
