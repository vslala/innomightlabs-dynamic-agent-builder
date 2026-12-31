import AgentKit
import SwiftUI

/// The pages of the settings window. The sidebar is built from this list.
enum SettingsPage: String, CaseIterable, Identifiable {
    case agent
    case browser
    case voice

    var id: String { rawValue }

    var title: String {
        switch self {
        case .agent: "Agent"
        case .browser: "Browser"
        case .voice: "Voice"
        }
    }

    var symbol: String {
        switch self {
        case .agent: "sparkles"
        case .browser: "globe"
        case .voice: "waveform"
        }
    }
}

/// Which page the settings window shows, so it can be sent to one while open.
@MainActor
final class SettingsRoute: ObservableObject {
    @Published var page = SettingsPage.agent
}

struct SettingsView: View {
    @ObservedObject var route: SettingsRoute
    let voice: VoiceStudioViewModel
    let speech: SpeechEngineHub
    @StateObject private var agents = AgentPickerViewModel()
    @StateObject private var browser = BrowserSettingsModel()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            ScrollView {
                Group {
                    switch route.page {
                    case .agent: AgentSettingsPage(model: agents)
                    case .browser: BrowserSettingsPage(model: browser)
                    case .voice:
                        VStack(alignment: .leading, spacing: AuraTheme.Space.lg) {
                            VoiceSettingsPage(model: voice, installer: voice.engine.installer)
                            Divider()
                            SpeechSettingsView(installer: speech.installer)
                        }
                    }
                }
                .padding(AuraTheme.Space.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 620, minHeight: 400)
        .background(AuraTheme.background)
        .environment(\.colorScheme, .dark)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.xs) {
            ForEach(SettingsPage.allCases) { item in
                Button {
                    route.page = item
                } label: {
                    Label(item.title, systemImage: item.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(item == route.page ? AuraTheme.textPrimary : AuraTheme.textSecondary)
                        .padding(.horizontal, AuraTheme.Space.sm)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            item == route.page ? AuraTheme.accentFill() : .clear,
                            in: RoundedRectangle(cornerRadius: AuraTheme.Radius.sm)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(AuraTheme.Space.sm)
        .frame(width: 160)
        .background(AuraTheme.surface)
    }
}

struct AgentSettingsPage: View {
    @ObservedObject var model: AgentPickerViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.md) {
            VStack(alignment: .leading, spacing: AuraTheme.Space.xs) {
                Text("Agent")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(AuraTheme.textPrimary)
                Text("""
                Who answers the chat in the studio. Cursor and InnomightLabs both make and edit videos. \
                Cursor can also see the pictures it makes; InnomightLabs goes by Aura's reports.
                """)
                .font(.system(size: 12))
                .foregroundStyle(AuraTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(model.agents) { agent in
                card(agent)
            }
            Text("""
            An agent on your Mac runs as you, with its own tools and file access. Aura does not \
            control what it can do outside Aura.
            """)
            .font(.system(size: 11))
            .foregroundStyle(AuraTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

            Button("Check Again") { Task { await model.refresh() } }
                .disabled(model.agents.contains { $0.readiness == nil || $0.isSigningIn })
        }
        .task { await model.refresh() }
    }

    private func card(_ agent: AgentPickerViewModel.Agent) -> some View {
        let isSelected = agent.id == model.selectedID
        return VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            Button {
                model.select(agent.id)
            } label: {
                HStack(spacing: AuraTheme.Space.sm) {
                    Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(isSelected ? AuraTheme.accent : AuraTheme.textSecondary)
                    Text(agent.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AuraTheme.textPrimary)
                    Spacer()
                    status(agent.readiness)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if case .needsSignIn(let hint) = agent.readiness {
                detail(hint)
                HStack(spacing: AuraTheme.Space.sm) {
                    Button("Sign In…") { Task { await model.signIn(agent.id) } }
                        .disabled(agent.isSigningIn)
                    if agent.isSigningIn {
                        ProgressView().controlSize(.small)
                        detail("Finish signing in in your browser.")
                    }
                }
            }
            if case .needsSetup(let hint) = agent.readiness { detail(hint) }
            if case .failed(let message) = agent.readiness { detail(message) }
            if let failure = agent.signInFailure { detail(failure) }
            if agent.id == InnomightLabsAgent().id {
                InnomightLabsKeysForm { Task { await model.refresh() } }
            }
        }
        .padding(AuraTheme.Space.md)
        .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
        .overlay {
            RoundedRectangle(cornerRadius: AuraTheme.Radius.md)
                .stroke(isSelected ? AuraTheme.accent : AuraTheme.border, lineWidth: 1)
        }
    }

    @ViewBuilder
    private func status(_ readiness: AgentReadiness?) -> some View {
        switch readiness {
        case nil: ProgressView().controlSize(.small)
        case .ready: badge("Ready", "checkmark.circle.fill", .green)
        case .notInstalled: badge("Not installed", "xmark.circle", AuraTheme.textSecondary)
        case .needsSignIn: badge("Sign-in needed", "person.crop.circle.badge.exclamationmark", .orange)
        case .needsSetup: badge("Keys needed", "key", .orange)
        case .failed: badge("Not working", "exclamationmark.triangle.fill", .orange)
        }
    }

    private func badge(_ text: String, _ symbol: String, _ colour: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 12))
            .foregroundStyle(colour)
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(AuraTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
