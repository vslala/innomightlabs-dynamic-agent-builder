import SwiftUI
import UniformTypeIdentifiers

/// Which browser websites are opened in, adding Aura's extension to one that needs it, and
/// forgetting what was signed into there.
@MainActor
final class BrowserSettingsModel: ObservableObject {
    @Published private(set) var installed = WebBrowser.installed()
    let defaultApp = WebBrowser.defaultApp
    @Published var choice: String {
        didSet { UserDefaults.standard.set(choice, forKey: WebBrowser.preference) }
    }
    @Published private(set) var message: String?
    /// Set while the window for adding the extension is open.
    @Published private(set) var isAdding = false
    @Published private(set) var isAdded = false
    private var window: ExtensionSetupWindow?
    private var lease: (profile: URL, id: UUID)?
    private var watch: Task<Void, Never>?

    init() {
        choice = WebBrowser.current?.id ?? ""
    }

    var browser: WebBrowser? { installed.first { $0.id == choice } }

    func refresh() {
        installed = WebBrowser.installed()
        isAdded = browser.map { AuraExtension.isAdded(to: $0.profile) } ?? false
    }

    func chooseAnother() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Use This Browser"
        guard panel.runModal() == .OK, let app = panel.url else { return }
        guard let found = WebBrowser.at(app) else {
            message = "Aura needs a browser built on Chromium, such as Chrome, Edge or Brave. Safari and Firefox cannot be used."
            return
        }
        if !WebBrowser.known.contains(found) {
            UserDefaults.standard.set(app.path, forKey: WebBrowser.customPreference)
        }
        message = nil
        refresh()
        choice = found.id
        refresh()
    }

    func startAdding() async {
        guard let browser else { return }
        do {
            lease = (browser.profile, try await ProfileLeases.shared.claim(browser.profile))
            let window = ExtensionSetupWindow(browser: browser)
            try window.open()
            self.window = window
            isAdding = true
            message = nil
            // The browser records it a few seconds after it is added.
            watch = Task {
                while !Task.isCancelled {
                    refresh()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } catch {
            release()
            message = error.localizedDescription
        }
    }

    func showExtension() {
        do {
            _ = try BrowserExtension.bundled()
            NSWorkspace.shared.activateFileViewerSelecting([AuraExtension.folder])
        } catch {
            message = error.localizedDescription
        }
    }

    func finishAdding() async {
        watch?.cancel()
        await window?.close()
        window = nil
        isAdding = false
        release()
        refresh()
        message = isAdded ? "Added. Aura can use this browser now." : "The extension is not there yet."
    }

    private func release() {
        if let lease { ProfileLeases.shared.release(lease.profile, lease.id) }
        lease = nil
    }

    private let allowedClicks = AllowedClicks()
    var hasAllowedClicks: Bool { !allowedClicks.isEmpty }

    func askAboutClicksAgain() {
        allowedClicks.forget()
        message = "Aura will ask again before paying or deleting."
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
                Where the agent opens websites, behind Aura. Your default browser is used if it can be, with a \
                separate profile that belongs to Aura: it sees only what you sign into there, never your everyday \
                browsing.
                """)
            }
            Picker("Browser", selection: $model.choice) {
                ForEach(model.installed) { browser in
                    Text(browser.isDefault(model.defaultApp) ? "\(browser.name) (your default)" : browser.name)
                        .tag(browser.id)
                }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(model.isAdding)
            Button("Choose Another Browser…", action: model.chooseAnother).disabled(model.isAdding)

            if let browser = model.browser, !browser.loadsExtension { extensionSetup(browser) }
            if model.browser != nil {
                note("What the agent reads on sites you sign into goes to the agent you chose.")
                Button("Forget All Sign-Ins…") { confirmingForget = true }.disabled(model.isAdding)
            } else {
                note("There is no browser to use yet. Press Set Up… in a project's chat to download Aura's own.")
            }
            if model.hasAllowedClicks {
                Button("Ask Again Before Allowed Clicks", action: model.askAboutClicksAgain)
            }
            if let message = model.message { note(message) }
        }
        .onAppear(perform: model.refresh)
        .onChange(of: model.choice) { _, _ in model.refresh() }
        .confirmationDialog("Sign out of everything in Aura's browser profile?", isPresented: $confirmingForget) {
            Button("Forget All Sign-Ins", role: .destructive) { Task { await model.forgetSignIns() } }
        }
    }

    private func extensionSetup(_ browser: WebBrowser) -> some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.xs) {
            Text(model.isAdded ? "Aura's extension is added to \(browser.name)." : "Add Aura's extension to \(browser.name)")
                .font(.system(size: 14, weight: .semibold))
            if !model.isAdded {
                note("""
                \(browser.name) does not let Aura load it, so add it once. It goes into Aura's profile only, not your \
                everyday browsing. The window that opens says how.
                """)
            }
            HStack {
                if model.isAdding {
                    Button("Show Extension Folder", action: model.showExtension)
                    Button("Done") { Task { await model.finishAdding() } }.buttonStyle(.borderedProminent)
                } else {
                    Button(model.isAdded ? "Open \(browser.name) Again" : "Open \(browser.name)") {
                        Task { await model.startAdding() }
                    }
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(AuraTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
