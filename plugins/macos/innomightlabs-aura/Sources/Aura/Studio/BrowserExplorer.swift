import Foundation

/// Whether the person wants to see the browser the agent explores with. Off unless they ask: a
/// window taking the screen stops them doing anything else, and Aura shows a live view instead.
enum BrowserWindow {
    static let preference = "Aura.showsBrowserWindow"
}

/// The browser the agent explores a site with: hidden unless the person asked to see it, and kept
/// apart from the recorder's, which opens its own on the same profile once this one is closed.
@MainActor
final class BrowserExplorer {
    private let makeBrowser: () throws -> any BrowserExploring
    private let profile: URL
    private let pages: URL
    private let preview: URL?
    private let showsWindow: () -> Bool
    private var browser: (any BrowserExploring)?
    private var isVisible = false
    /// The person has to use the window, whatever their preference.
    private var isHandedOver = false
    private var lastURL: URL?
    private var signInPage: URL?
    /// Called with each site visited.
    var onVisit: (String) -> Void = { _ in }

    /// Quick: the person may be watching, but this is not the take.
    private static let pacing = ActionPacing(moveSeconds: 0.25, steps: 8, typeDelayMs: 10)
    /// Long enough for a click's page change to begin, so the next look sees the new page.
    private static let settle: Duration = .milliseconds(1_200)

    init(profile: URL, pages: URL, preview: URL? = nil,
         showsWindow: @escaping () -> Bool = { UserDefaults.standard.bool(forKey: BrowserWindow.preference) },
         makeBrowser: @escaping () throws -> any BrowserExploring) {
        self.profile = profile
        self.pages = pages
        self.preview = preview
        self.showsWindow = showsWindow
        self.makeBrowser = makeBrowser
    }

    private var wantsWindow: Bool { isHandedOver || showsWindow() }

    func open(_ url: URL) async throws -> PageInspection {
        let origin = try DemoSpec.origin(of: url)
        if browser != nil, isVisible != wantsWindow { await shut() }
        if browser == nil {
            let created = try makeBrowser()
            let visible = wantsWindow
            _ = try await created.launch(BrowserLaunch(
                profileDirectory: profile, startURL: url, window: SceneScript.window,
                allowedOrigins: [origin], openWeb: true,
                // One pixel per point is enough to explore with, and keeps screenshots small.
                scale: visible ? nil : 1, pagesDirectory: pages, preview: preview
            ))
            browser = created
            isVisible = visible
        }
        return try await perform(.goto(url))
    }

    /// Reopens at the same page after the person changed whether they want the window.
    func apply() async throws {
        guard browser != nil, isVisible != wantsWindow, let lastURL else { return }
        _ = try await open(lastURL)
    }

    /// Puts the window on screen at the sign-in (or current) page for the person to use. It starts
    /// that page afresh: a half-finished sign-in would not survive the move.
    func handOver() async throws {
        guard let page = signInPage ?? lastURL else {
            throw StoryboardError.invalid("No page is open. Call browser_open first.")
        }
        await shut()
        isHandedOver = true
        _ = try await open(page)
    }

    func look() async throws -> PageInspection {
        let page = try await guarded { try await $0.inspect() }
        if let url = URL(string: page.url), let origin = try? DemoSpec.origin(of: url) {
            lastURL = url
            onVisit(origin)
        }
        return page
    }

    func perform(_ action: DemoAction) async throws -> PageInspection {
        _ = try await guarded { try await $0.perform(action, pacing: Self.pacing) }
        try await Task.sleep(for: Self.settle)
        return try await look()
    }

    func drawing() async throws -> PageDrawing {
        try await guarded { try await $0.drawing() }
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
        signInPage = lastURL
        try await guarded { try await $0.signIn(credential, host: host) }
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(750))
            if try await !look().signInForm { return true }
        }
        return false
    }

    /// A window put on screen for the person does not stay there after the agent has finished.
    func endHandOver() async {
        if isHandedOver { await close() }
    }

    func signOut() async throws {
        try await guarded { try await $0.clearSession() }
    }

    func close() async {
        await shut()
        isHandedOver = false
    }

    private func shut() async {
        await browser?.close()
        browser = nil
        if let preview { try? FileManager.default.removeItem(at: preview) }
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
