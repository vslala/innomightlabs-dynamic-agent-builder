import AgentKit
import Foundation

/// The person's InnomightLabs agent, reached over Agent2Agent: text in, text out, with Aura's tools
/// offered to it that way.
struct InnomightLabsAgent: TextAgent {
    let id = "innomightlabs"
    let displayName = "InnomightLabs"
    var chat: any TextChat = InnomightLabsChat()

    func readiness() async -> AgentReadiness {
        AgentSettings.isConfigured ? .ready : .needsSetup(hint: "Add your agent's keys to use it.")
    }

    func signIn() async throws {}

    /// It has no process to open: a conversation with it is a `TextToolSession`.
    func openSession(_ request: SessionRequest) async throws -> any AgentSession {
        throw AgentError.refused(code: 0, message: "InnomightLabs is talked to through Aura's text tools.")
    }
}
