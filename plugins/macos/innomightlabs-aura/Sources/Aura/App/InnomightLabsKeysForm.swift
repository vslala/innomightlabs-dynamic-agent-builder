import SwiftUI

/// Connection details for the InnomightLabs agent. Both credentials are stored in the Keychain.
struct InnomightLabsKeysForm: View {
    let saved: () -> Void

    @State private var baseURL = AgentSettings.baseURL
    @State private var agentID = AgentSettings.agentID ?? ""
    @State private var apiKey = AgentSettings.apiKey ?? ""
    @State private var a2aSecret = AgentSettings.a2aSecret ?? ""
    @State private var isTesting = false
    @State private var outcome: AgentConnectionCheck.Outcome?

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            Form {
                TextField("API base URL", text: $baseURL)
                SecureField("Agent API key (pk_live_…)", text: $apiKey)
                SecureField("A2A client secret (a2a_live_…)", text: $a2aSecret)
                TextField("Agent ID (discovered from the key)", text: $agentID)
            }
            .textFieldStyle(.roundedBorder)

            HStack(spacing: AuraTheme.Space.sm) {
                Button("Save") { save() }
                Button("Test Connection") { test() }
                    .disabled(isTesting || trimmed(apiKey).isEmpty || trimmed(a2aSecret).isEmpty)
                if isTesting {
                    ProgressView().controlSize(.small)
                } else if let outcome {
                    Label(outcome.message,
                          systemImage: outcome.isUsable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(outcome.isUsable ? .green : .orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text("""
            Create an API key for your agent in the InnomightLabs dashboard, enable Agent2Agent \
            sharing, and generate the key's A2A client secret (it's shown once). Testing the \
            connection fills in the agent ID. Both secrets are stored in your Keychain.
            """)
            .font(.system(size: 11))
            .foregroundStyle(AuraTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces)
    }

    private func test() {
        isTesting = true
        outcome = nil
        Task {
            let result = await AgentConnectionCheck.run(
                baseURL: trimmed(baseURL), agentID: trimmed(agentID), apiKey: trimmed(apiKey),
                a2aSecret: trimmed(a2aSecret))
            isTesting = false
            outcome = result
            if let discovered = result.agentID, agentID.isEmpty { agentID = discovered }
        }
    }

    private func save() {
        AgentSettings.baseURL = trimmed(baseURL)
        AgentSettings.agentID = trimmed(agentID)
        AgentSettings.apiKey = trimmed(apiKey)
        AgentSettings.a2aSecret = trimmed(a2aSecret)
        NotificationCenter.default.post(name: AgentSelection.changed, object: nil)
        saved()
    }
}
