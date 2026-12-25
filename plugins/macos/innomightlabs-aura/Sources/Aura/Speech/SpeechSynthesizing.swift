import Foundation

/// A recording of the speaker, with what is said in it, that the model learns their voice from.
struct VoiceSample: Equatable, Sendable {
    let audioURL: URL
    let text: String
    /// How it is to be said, by a model that can vary that.
    var style: VoiceStyle = .natural
}

/// The deliveries a voice can be given. Each is a pair of Chatterbox settings; the pairs follow
/// its authors' advice that more exaggeration speeds speech up and a lower weight slows it.
enum VoiceStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case steady, natural, expressive

    var id: String { rawValue }

    var title: String { rawValue.capitalized }

    var summary: String {
        switch self {
        case .steady: "Calm and even. Good for instructions."
        case .natural: "Close to how you read it."
        case .expressive: "Livelier. Good for introductions."
        }
    }

    var exaggeration: Float {
        switch self {
        case .steady: 0.3
        case .natural: 0.5
        case .expressive: 0.7
        }
    }

    var cfgWeight: Float {
        switch self {
        case .steady, .natural: 0.5
        case .expressive: 0.3
        }
    }
}

/// Turns a sentence into speech in a given voice.
///
/// The seam between Aura and whichever model does the speaking: `F5SpeechEngine` for Speech
/// Replacement and `ChatterboxSpeechEngine` for Voice Studio. Tests substitute their own. Everything above this — splitting, fitting, writing the clip,
/// placing it on the timeline — works the same whatever speaks.
protocol SpeechSynthesizing: Sendable {
    /// One sentence, spoken at the voice's natural pace.
    /// - Returns: mono samples at `SpeechAudio.sampleRate`.
    func synthesize(sentence: String, voice: VoiceSample) async throws -> [Float]
}

enum SpeechAudio {
    /// What the speech model produces, and so what every replacement clip is stored at.
    static let sampleRate: Double = 24_000
}
