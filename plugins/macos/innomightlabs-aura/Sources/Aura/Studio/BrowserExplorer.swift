import Foundation

/// Whether the person wants to see the browser the agent explores with. Off unless they ask: a
/// window taking the screen stops them doing anything else, and Aura shows a live view instead.
enum BrowserWindow {
    static let preference = "Aura.showsBrowserWindow"
}

/// The browser the agent explores a site with: hidden unless the person asked to see it, and kept
/// apart from the recorder's, which opens its own on the same profile once this one is closed.
///
/// When the person has to do something themselves, they use its page inside Aura. Where a site will
/// not accept a driven browser, it steps aside for a window of their own browser with nothing driving
/// it, and takes the profile back afterwards. Either way the agent cannot look or act meanwhile.
@MainActor
final class BrowserExplorer {
    private let makeBrowser: () throws -> any BrowserExploring
    private let profileURL: () -> URL
    /// The browser to open for the person to use, or nil when there is only the test browser.
    private let personalBrowser: () -> WebBrowser?
    private let makePlainWindow: (WebBrowser) -> any PlainWindow
    private let leases: ProfileLeases
    private var lease: (profile: URL, id: UUID)?
    private var plainWindow: (any PlainWindow)?
    private var screen: BrowserScreen?
    /// Commands under way: the browser is not given up to someone else while there are any.
    private var working = 0
    /// What the page showed when last looked at, to know a button by its name.
    private var seen: [PageInspection.Element] = []
    private let pages: URL
    private let preview: URL?
    private let showsWindow: () -> Bool
    private var browser: (any BrowserExploring)?
    private var isVisible = false
    /// The person has the browser.
    private var isHandedOver = false
    private var lastURL: URL?
    private var signInPage: URL?
    /// Called with each site visited.
    var onVisit: (String) -> Void = { _ in }

    /// Quick: the person may be watching, but this is not the take.
    private static let pacing = ActionPacing(moveSeconds: 0.25, steps: 8, typeDelayMs: 10)
    /// Long enough for a click's page change to begin, so the next look sees the new page.
    private static let settle: Duration = .milliseconds(1_200)

    init(profile: @autoclosure @escaping () -> URL, pages: URL, preview: URL? = nil,
         showsWindow: @escaping () -> Bool = { UserDefaults.standard.bool(forKey: BrowserWindow.preference) },
         personalBrowser: @escaping () -> WebBrowser? = { nil },
         makePlainWindow: @escaping (WebBrowser) -> any PlainWindow = { PlainBrowserWindow(browser: $0) },
         leases: ProfileLeases = .shared,
         makeBrowser: @escaping () throws -> any BrowserExploring) {
        profileURL = profile
        self.personalBrowser = personalBrowser
        self.makePlainWindow = makePlainWindow
        self.leases = leases
        self.pages = pages
        self.preview = preview
        self.showsWindow = showsWindow
        self.makeBrowser = makeBrowser
    }

    func open(_ url: URL) async throws -> PageInspection {
        try await open(url, resuming: false)
    }

    /// - Parameter resuming: go to wherever their browser was last instead, when it says.
    private func open(_ url: URL, resuming: Bool) async throws -> PageInspection {
        try refuseWhileHandedOver()
        var destination = url
        let origin = try DemoSpec.origin(of: url)
        if browser != nil, isVisible != showsWindow() { await shut() }
        if browser == nil {
            let profile = profileURL()
            try await claim(profile)
            let created = try makeBrowser()
            let visible = showsWindow()
            working += 1
            defer { working -= 1 }
            let session = try await created.launch(BrowserLaunch(
                profileDirectory: profile, startURL: url, window: SceneScript.window,
                allowedOrigins: [origin], openWeb: true,
                // One pixel per point is enough to explore with, and keeps screenshots small.
                scale: visible ? nil : 1, pagesDirectory: pages, preview: preview
            ))
            browser = created
            isVisible = visible
            if resuming, let restored = session.restored { destination = restored }
        }
        return try await perform(.goto(destination))
    }

    /// Reopens at the same page after the person changed whether they want the window.
    func apply() async throws {
        guard browser != nil, !isHandedOver, isVisible != showsWindow(), let lastURL else { return }
        _ = try await open(lastURL)
    }

    /// Whether there is a browser of their own to give them a window of.
    var canUseWindow: Bool { personalBrowser() != nil }

    /// Gives the person the page: inside Aura as it stands, or in a window of their own where the
    /// site accepts nothing else.
    /// - Returns: what to show them inside Aura, or nil when they have a window.
    func handOver() async throws -> BrowserScreen? {
        guard let page = signInPage ?? lastURL else {
            throw StoryboardError.invalid("No page is open. Call browser_open first.")
        }
        guard !SignInPolicy.byHandOnly(currentHost) else {
            try await moveToWindow()
            return nil
        }
        if browser == nil { _ = try await open(page) }
        guard let browser else { throw StoryboardError.invalid("The browser was closed. Call browser_open again.") }
        isHandedOver = true
        do {
            let screen = BrowserScreen(frames: try await browser.startSteering()) { await browser.steer($0) }
            self.screen = screen
            return screen
        } catch {
            await close()
            throw error
        }
    }

    /// A window of their own browser with nothing driving it. It starts the page afresh: a
    /// half-finished sign-in does not survive the move.
    func moveToWindow() async throws {
        guard let page = signInPage ?? lastURL else {
            throw StoryboardError.invalid("No page is open. Call browser_open first.")
        }
        guard let personal = personalBrowser() else {
            throw StoryboardError.invalid("\(page.host() ?? "This site") only accepts a sign-in in a normal browser. "
                                          + "Ask them to choose Brave, Chrome or Edge in Settings, under Browser, then try again.")
        }
        await shut()
        try await claim(profileURL())
        let window = makePlainWindow(personal)
        try window.open(page)
        plainWindow = window
        isHandedOver = true
    }

    /// The person is done: the agent carries on from where they are.
    func handBack() async throws -> PageInspection {
        guard let page = signInPage ?? lastURL else {
            throw StoryboardError.invalid("No page is open. Call browser_open first.")
        }
        isHandedOver = false
        signInPage = nil
        if plainWindow != nil {
            await shut()
            return try await open(page, resuming: true)
        }
        if screen != nil {
            screen?.close()
            screen = nil
            try await guarded { try await $0.stopSteering() }
        }
        return try await look()
    }

    func look() async throws -> PageInspection {
        let page = try await guarded { try await $0.inspect() }
        seen = page.elements
        let url = try await guarded { try await $0.address() }
        if let origin = try? DemoSpec.origin(of: url) {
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

    func signInForm() async throws -> SignInForm {
        try await guarded { try await $0.signInForm() }
    }

    /// What the button says, when clicking it should be asked about first.
    func riskyLabel(of target: ElementTarget) -> String? {
        guard lastURL?.absoluteString.hasPrefix(Pages.origin) != true else { return nil }
        return target.candidates.lazy.compactMap { candidate in
            RiskyAction.label(of: candidate, named: self.seen.first { $0.target == candidate }?.name)
        }.first
    }

    var currentHost: String { lastURL?.host() ?? "this site" }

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

    private func claim(_ profile: URL) async throws {
        if let lease, lease.profile == profile { return }
        releaseProfile()
        let id = try await leases.claim(profile) { [weak self] in
            guard let self, working == 0, !isHandedOver else { return false }
            await shut()
            return true
        }
        lease = (profile, id)
    }

    private func releaseProfile() {
        if let lease { leases.release(lease.profile, lease.id) }
        lease = nil
    }

    private func shut() async {
        screen?.close()
        screen = nil
        await plainWindow?.close()
        plainWindow = nil
        await browser?.close()
        browser = nil
        releaseProfile()
        if let preview { try? FileManager.default.removeItem(at: preview) }
    }

    /// While the person has the browser, what is on it is theirs: the agent may not so much as look.
    private func refuseWhileHandedOver() throws {
        if isHandedOver {
            throw StoryboardError.invalid("They have the browser. Wait with job_status until they hand it back.")
        }
    }

    private func guarded<T>(_ command: (any BrowserExploring) async throws -> T) async throws -> T {
        try refuseWhileHandedOver()
        guard let browser else { throw StoryboardError.invalid("No page is open. Call browser_open first.") }
        working += 1
        defer { working -= 1 }
        do {
            return try await command(browser)
        } catch let error as BrowserHostError where [.terminated, .notRunning, .timedOut].contains(error) {
            // The person closed the window, or it stopped answering.
            self.browser = nil
            releaseProfile()
            throw StoryboardError.invalid("The browser was closed. Call browser_open again.")
        }
    }
}
