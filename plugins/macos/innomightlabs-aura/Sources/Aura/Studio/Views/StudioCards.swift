import AgentKit
import SwiftUI

struct CardFrame<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) { content }
            .padding(AuraTheme.Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: AuraTheme.Radius.md).stroke(AuraTheme.accent, lineWidth: 1))
    }
}

/// The agent wants to do something outside Aura's tools. Shown in full before anything runs.
struct PermissionCard: View {
    let agent: String
    let request: PermissionRequest
    let answer: (String?) -> Void

    var body: some View {
        CardFrame {
            Text("\(agent) wants to: \(request.title)").font(.system(size: 13, weight: .semibold))
            if !request.detail.isEmpty {
                ScrollView {
                    Text(request.detail).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
            }
            HStack {
                Button("Allow Once") { answer(request.options.first { $0.kind == "allow_once" }?.id) }
                Button("Don't Allow") { answer(request.options.first { $0.kind == "reject_once" }?.id) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

/// Asks for the sign-in for a host with nothing saved. The host is read from the browser and shown
/// large, because a page that redirected somewhere unexpected is the thing to notice.
struct SignInCard: View {
    let host: String
    let submit: (Credential) -> Void

    @State private var username = ""
    @State private var password = ""

    var body: some View {
        CardFrame {
            Text("Sign in to \(host)").font(.system(size: 16, weight: .bold)).textSelection(.enabled)
            Text("Check this is the site you expect. Saved in your Keychain if it works, and never shown to the agent.")
                .font(.system(size: 11)).foregroundStyle(AuraTheme.textSecondary)
            TextField("Email or username", text: $username).textContentType(.username)
            SecureField("Password", text: $password).textContentType(.password).onSubmit(send)
            Button("Sign In and Save", action: send)
                .buttonStyle(.borderedProminent)
                .disabled(username.isEmpty || password.isEmpty)
        }
    }

    private func send() {
        guard !username.isEmpty, !password.isEmpty else { return }
        submit(Credential(username: username, password: password))
        password = ""
    }
}

/// What stands between the person and a video: the agent, and the browser engine.
struct SetupBanner: View {
    @ObservedObject var studio: StudioModel
    @ObservedObject var engine: BrowserEngineInstaller

    var body: some View {
        VStack(spacing: AuraTheme.Space.sm) {
            agent
            browser
        }
        .frame(maxWidth: 860)
        .padding(.horizontal, AuraTheme.Space.lg)
    }

    @ViewBuilder private var agent: some View {
        switch studio.agentReadiness {
        case .needsSignIn(let hint):
            CardFrame {
                Text(hint)
                Button(studio.isSigningIn ? "Signing in…" : "Sign In to \(studio.agentName)") {
                    Task { await studio.signInToAgent() }
                }
                .disabled(studio.isSigningIn)
            }
        case .needsSetup(let hint):
            CardFrame { Text("\(hint) Open Settings, at the bottom left.") }
        case .notInstalled:
            CardFrame { Text("\(studio.agentName) is not installed. Install its CLI, then reopen Aura.") }
        case .failed(let message):
            CardFrame {
                Text(message)
                Button("Check Again") { Task { await studio.checkAgent() } }
            }
        case .ready, nil:
            EmptyView()
        }
    }

    @ViewBuilder private var browser: some View {
        if !engine.isReady {
            CardFrame {
                Text("Set up Aura's browser").font(.system(size: 13, weight: .semibold))
                switch engine.state {
                case .off, .ready:
                    Text("The agent explores and records with its own browser.")
                        .font(.system(size: 12)).foregroundStyle(AuraTheme.textSecondary)
                    Button("Set Up…") { engine.beginEnabling() }.buttonStyle(.borderedProminent)
                case .awaitingConsent:
                    Text("""
                    Downloads Node.js, Playwright and a Chromium browser (about \
                    \(engine.bundle.totalBytes / 1_000_000) MB) from nodejs.org, registry.npmjs.org and \
                    cdn.playwright.dev. Files are pinned and verified.
                    """)
                    .font(.system(size: 12))
                    HStack {
                        Button("Agree and Download") { engine.acceptConsent() }.buttonStyle(.borderedProminent)
                        Button("Not Now") { engine.declineConsent() }
                    }
                case .installing(let fraction):
                    ProgressView(value: fraction)
                    Button("Cancel") { engine.cancelInstall() }
                case .failed(let message), .unavailable(let message):
                    Text(message).foregroundStyle(.orange)
                    Button("Try Again") { engine.retry() }
                }
            }
        }
    }
}
