import Foundation

/// The browser the agent explores a site with. Visible, so the person can watch, and kept apart
/// from the recorder's: a take opens its own on the same profile once this one is closed.
@MainActor
final class BrowserExplorer {
    private let makeBrowser: () throws -> any BrowserExploring
    private let profile: URL
    private var browser: (any BrowserExploring)?
    /// Called with each site visited.
    var onVisit: (String) -> Void = { _ in }

    /// Quick: the person is watching, but this is not the take.
    private static let pacing = ActionPacing(moveSeconds: 0.25, steps: 8, typeDelayMs: 10)
    /// Long enough for a click's page change to begin, so the next look sees the new page.
    private static let settle: Duration = .milliseconds(1_200)

    init(profile: URL, makeBrowser: @escaping () throws -> any BrowserExploring) {
        self.profile = profile
        self.makeBrowser = makeBrowser
    }

    func open(_ url: URL) async throws -> PageInspection {
        let origin = try DemoSpec.origin(of: url)
        if browser == nil {
            let created = try makeBrowser()
            _ = try await created.launch(BrowserLaunch(
                profileDirectory: profile, startURL: url, window: StoryboardDraft.window,
                allowedOrigins: [origin], openWeb: true
            ))
            browser = created
        }
        return try await perform(.goto(url))
    }

    func look() async throws -> PageInspection {
        let page = try await guarded { try await $0.inspect() }
        if let url = URL(string: page.url), let origin = try? DemoSpec.origin(of: url) { onVisit(origin) }
        return page
    }

    func perform(_ action: DemoAction) async throws -> PageInspection {
        _ = try await guarded { try await $0.perform(action, pacing: Self.pacing) }
        try await Task.sleep(for: Self.settle)
        return try await look()
    }

    func screenshot() async throws -> Data {
        try await guarded { try await $0.screenshot() }
    }

    func signInHost() async throws -> String {
        try await guarded { try await $0.signInHost() }
    }

    /// Fills the form and waits for the password field to go.
    /// - Returns: false when it is still there, so the sign-in did not work.
    func signIn(_ credential: Credential, host: String) async throws -> Bool {
        try await guarded { try await $0.signIn(credential, host: host) }
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(750))
            if try await !look().signInForm { return true }
        }
        return false
    }

    func signOut() async throws {
        try await guarded { try await $0.clearSession() }
    }

    func close() async {
        await browser?.close()
        browser = nil
    }

    private func guarded<T>(_ command: (any BrowserExploring) async throws -> T) async throws -> T {
        guard let browser else { throw StoryboardError.invalid("No page is open. Call browser_open first.") }
        do {
            return try await command(browser)
        } catch let error as BrowserHostError where [.terminated, .notRunning, .timedOut].contains(error) {
            // The person closed the window, or it stopped answering.
            self.browser = nil
            throw StoryboardError.invalid("The browser was closed. Call browser_open again.")
        }
    }
}
