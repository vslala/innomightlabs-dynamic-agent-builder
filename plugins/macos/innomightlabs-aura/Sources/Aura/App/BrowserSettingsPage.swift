import SwiftUI

/// Which browser websites are opened in, and signing into sites ahead of time.
@MainActor
final class BrowserSettingsModel: ObservableObject {
    let installed = WebBrowser.installed()
    @Published var choice: String {
        didSet { UserDefaults.standard.set(choice, forKey: WebBrowser.preference) }
    }
    @Published var address = "https://mail.google.com"
    @Published private(set) var isOpen = false
    @Published private(set) var message: String?

    private var window: PlainBrowserWindow?
    private var lease: (profile: URL, id: UUID)?

    init() {
        let saved = UserDefaults.standard.string(forKey: WebBrowser.preference)
        choice = WebBrowser.chosen(saved, from: WebBrowser.installed())?.id ?? WebBrowser.testBrowser
    }

    var browser: WebBrowser? { installed.first { $0.id == choice } }

    func openSignInWindow() async {
        guard let browser else { return }
        var typed = address.trimmingCharacters(in: .whitespaces)
        if !typed.contains("://") { typed = "https://\(typed)" }
        guard let url = URL(string: typed), url.scheme == "https", url.host() != nil else {
            message = "Type a secure web address, such as mail.google.com."
            return
        }
        do {
            let id = try await ProfileLeases.shared.claim(browser.profile)
            lease = (browser.profile, id)
            let window = PlainBrowserWindow(browser: browser)
            try window.open(url)
            self.window = window
            isOpen = true
            message = "Sign in in that window, then press Done."
        } catch {
            release()
            message = error.localizedDescription
        }
    }

    func done() async {
        await window?.close()
        window = nil
        isOpen = false
        release()
        message = "Saved in Aura's profile."
    }

    func forgetSignIns() async {
        guard let browser else { return }
        do {
            // Not while something has the profile open.
            let id = try await ProfileLeases.shared.claim(browser.profile)
            defer { ProfileLeases.shared.release(browser.profile, id) }
            try? FileManager.default.removeItem(at: browser.profile)
            message = "Signed out of everything in Aura's \(browser.name) profile."
        } catch {
            message = error.localizedDescription
        }
    }

    private func release() {
        if let lease { ProfileLeases.shared.release(lease.profile, lease.id) }
        lease = nil
    }
}

struct BrowserSettingsPage: View {
    @ObservedObject var model: BrowserSettingsModel
    @State private var confirmingForget = false

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.md) {
            VStack(alignment: .leading, spacing: AuraTheme.Space.xs) {
                Text("Browser")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(AuraTheme.textPrimary)
                note("""
                Where the agent opens websites. Your own browser is used with a separate profile that belongs to \
                Aura, so it sees only what you sign into there, never your everyday browsing.
                """)
            }
            Picker("Browser", selection: $model.choice) {
                ForEach(model.installed) { Text($0.name).tag($0.id) }
                Text("Aura's test browser").tag(WebBrowser.testBrowser)
            }
            .labelsHidden()
            .fixedSize()
            .disabled(model.isOpen)

            if model.browser != nil {
                Text("Sign in to a site").font(.system(size: 14, weight: .semibold))
                HStack {
                    TextField("Address", text: $model.address).textFieldStyle(.roundedBorder).disabled(model.isOpen)
                    if model.isOpen {
                        Button("Done") { Task { await model.done() } }.buttonStyle(.borderedProminent)
                    } else {
                        Button("Open") { Task { await model.openSignInWindow() } }
                    }
                }
                note("""
                Opens a normal window with nothing controlling it. What the agent reads on sites you sign into goes \
                to the agent you chose.
                """)
                Button("Forget All Sign-Ins…") { confirmingForget = true }.disabled(model.isOpen)
            } else {
                note("Some sites, including Google, do not allow signing in with the test browser.")
            }
            if let message = model.message { note(message) }
        }
        .confirmationDialog("Sign out of everything in Aura's browser profile?", isPresented: $confirmingForget) {
            Button("Forget All Sign-Ins", role: .destructive) { Task { await model.forgetSignIns() } }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(AuraTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
