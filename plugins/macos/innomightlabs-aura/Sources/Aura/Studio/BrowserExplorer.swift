import AppKit

/// The browser the agent explores a site with, kept apart from the recorder's, which opens its own
/// on the same profile once this one is closed.
///
/// When the person has to do something themselves, or chooses to, they use its page inside Aura,
/// and the agent can neither look nor act meanwhile.
@MainActor
final class BrowserExplorer {
    private let makeBrowser: () throws -> any BrowserExploring
    private let profileURL: () -> URL
    /// The person's own browser, or nil when there is only the test browser.
    private let personalBrowser: () -> WebBrowser?
    private let leases: ProfileLeases
    private var lease: (profile: URL, id: UUID)?
    private var screen: BrowserScreen?
    private var process: Int32?
    /// Commands under way: the browser is not given up to someone else while there are any.
    private var working = 0
    /// What the page showed when last looked at, to know a button by its name.
    private var seen: [PageInspection.Element] = []
    private let pages: URL
    private let preview: URL?
    private var browser: (any BrowserExploring)?
    /// The person has the browser.
    private(set) var isHandedOver = false
    private var lastURL: URL?
    private var signInPage: URL?
    /// Called with each site visited.
    var onVisit: (String) -> Void = { _ in }

    /// Quick: the person may be watching, but this is not the take.
    private static let pacing = ActionPacing(moveSeconds: 0.25, steps: 8, typeDelayMs: 10)
    /// Long enough for a click's page change to begin, so the next look sees the new page.
    private static let settle: Duration = .milliseconds(1_200)

    init(profile: @autoclosure @escaping () -> URL, pages: URL, preview: URL? = nil,
         personalBrowser: @escaping () -> WebBrowser? = { nil },
         leases: ProfileLeases = .shared,
         makeBrowser: @escaping () throws -> any BrowserExploring) {
        profileURL = profile
        self.personalBrowser = personalBrowser
        self.leases = leases
        self.pages = pages
        self.preview = preview
        self.makeBrowser = makeBrowser
    }

    func open(_ url: URL) async throws -> PageInspection {
        try refuseWhileHandedOver()
        let origin = try DemoSpec.origin(of: url)
        if browser == nil {
            let profile = profileURL()
            try await claim(profile)
            let created = try makeBrowser()
            working += 1
            defer { working -= 1 }
            // One pixel per point is enough to explore with, and keeps screenshots small.
            let session = try await created.launch(BrowserLaunch(
                profileDirectory: profile, startURL: url, window: SceneScript.window,
                allowedOrigins: [origin], openWeb: true, scale: 1, pagesDirectory: pages, preview: preview
            ))
            browser = created
            process = session.chromeProcessID
        }
        return try await perform(.goto(url))
    }

    /// Gives the person the page, inside Aura, as it stands.
    func handOver() async throws -> BrowserScreen {
        if browser == nil {
            guard let page = signInPage ?? lastURL else {
                throw StoryboardError.invalid("No page is open. Call browser_open first.")
            }
            _ = try await open(page)
        }
        guard let browser else { throw StoryboardError.invalid("The browser was closed. Call browser_open again.") }
        isHandedOver = true
        do {
            let screen = BrowserScreen(events: try await browser.startSteering()) { await browser.steer($0) }
            self.screen = screen
            return screen
        } catch {
            await close()
            throw error
        }
    }

    /// The name of the person's browser while it is open, for when they need its window: a passkey
    /// prompt or a file picker shows there and not on the page.
    var windowName: String? { browser == nil ? nil : personalBrowser()?.name }

    func showWindow() {
        guard let process, let app = NSRunningApplication(processIdentifier: process) else { return }
        NSApp.yieldActivation(to: app)
        app.activate()
    }

    /// The person is done: the agent carries on from where they are.
    func handBack() async throws -> PageInspection {
        isHandedOver = false
        signInPage = nil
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

    func codeForm() async throws -> CodeForm? {
        try await guarded { try await $0.codeForm() }
    }

    /// Types the code and gives the page a moment to move on.
    func enterCode(_ code: String, host: String) async throws {
        try await guarded { try await $0.enterCode(code, host: host) }
        try await Task.sleep(for: .seconds(3))
        _ = try await look()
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

    /// A browser the person was given does not stay theirs after the agent has finished.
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
        await browser?.close()
        browser = nil
        process = nil
        releaseProfile()
        if let preview { LiveBrowser.forget(preview) }
    }

    /// While the person has the browser, what is on it is theirs: the agent may not so much as look.
    private func refuseWhileHandedOver() throws {
        if isHandedOver {
            throw StoryboardError.invalid("They have the browser. Wait until they hand it back.")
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
