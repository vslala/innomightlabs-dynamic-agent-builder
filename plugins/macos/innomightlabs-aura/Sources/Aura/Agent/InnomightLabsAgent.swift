import AgentKit
import Foundation

/// An agent that cannot use Aura's tools: it proposes edits to the video on screen, and Aura makes
/// them.
protocol EditingAgent: AgentBackend {
    @MainActor func openSession(editing video: SharedTimeline) -> any AgentSession
}

/// The person's InnomightLabs agent. It edits; making a video needs an agent that can use tools.
struct InnomightLabsAgent: EditingAgent {
    let id = "innomightlabs"
    let displayName = "InnomightLabs"
    var suggester: any EditSuggesting = InnomightLabsEditSuggester()

    func readiness() async -> AgentReadiness {
        AgentSettings.isConfigured ? .ready : .needsSetup(hint: "Add your agent's keys to use it.")
    }

    func signIn() async throws {}

    func openSession(_ request: SessionRequest) async throws -> any AgentSession {
        throw AgentError.refused(code: 0, message: "InnomightLabs can only edit a video that already exists.")
    }

    @MainActor func openSession(editing video: SharedTimeline) -> any AgentSession {
        EditingSession(suggester: suggester, video: video)
    }
}

/// One conversation: each message is answered with edits, which are made straight away.
@MainActor
final class EditingSession: AgentSession {
    /// How often the agent may ask for more of the transcript before it must answer.
    private static let maximumFollowUps = 3

    private let suggester: any EditSuggesting
    private let video: SharedTimeline
    private var turn: Task<Void, Never>?

    init(suggester: any EditSuggesting, video: SharedTimeline) {
        self.suggester = suggester
        self.video = video
    }

    nonisolated var resumeToken: String? { nil }

    nonisolated func send(_ prompt: AgentPrompt) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            Task { @MainActor in
                self.turn = Task {
                    do {
                        try await self.answer(prompt.text) { continuation.yield(.text($0)) }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
            }
        }
    }

    func cancel() async {
        turn?.cancel()
    }

    func close() async {
        turn?.cancel()
    }

    private func answer(_ message: String, say: (String) -> Void) async throws {
        let review = try await video.editor().review
        var instruction = message
        var wanted: TimeSpan?
        for followUp in 0...Self.maximumFollowUps {
            guard let document = review.document else { return say("There is nothing to edit yet.") }
            let result = try await suggester.suggest(instruction: instruction, context: EditSuggestionContext(
                sessionID: review.folder.id, duration: review.recordingDuration, transcript: review.transcript,
                document: document,
                markers: review.markers.map { (time: $0.mediaTs, label: $0.event.label ?? "Marker") },
                digest: review.buildDigest(detailRange: wanted), fulfilling: wanted
            ))
            try Task.checkCancellation()
            if !result.reply.isEmpty { say(result.reply) }

            let operations = result.suggestions.map(\.operation) + fillerSweeps(result.requests, in: review)
            if !operations.isEmpty {
                let problems = try await video.agentEdit { try await $0.apply(operations) }
                let made = operations.map { "- \(EditOperationDescription.summary($0))" }.joined(separator: "\n")
                return say("\n\nMade these edits (⌘Z undoes them):\n\(made)"
                           + problems.map { "\n\n\($0)" }.joined())
            }
            let asked = result.requests.lazy.compactMap { if case .transcript(let span) = $0 { span } else { nil } }.first
            guard followUp < Self.maximumFollowUps, let asked else { return }
            wanted = asked
            instruction = "Here is the word detail you asked for. Continue with the original request."
        }
    }

    /// The agent names the words; Aura, which has them all, finds every one.
    private func fillerSweeps(_ requests: [AgentRequest], in review: ReviewViewModel) -> [EditOperation] {
        requests.compactMap { request in
            guard case .fillerSweep(let words, let span, let why) = request else { return nil }
            return AgentRequestResolver.resolveFillerSweep(
                words: words, span: span, why: why, transcript: review.transcript,
                micTimeOffset: review.transcriptOffset,
                alreadyExcluded: Set(review.document?.excludedWords.map(\.id) ?? [])
            )?.operation
        }
    }
}
