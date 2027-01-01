import AgentKit
import XCTest
@testable import Aura

/// A site with a sign-in form and a Send button.
private final class SiteBrowser: BrowserExploring, @unchecked Sendable {
    let events = AsyncStream<BrowserEvent> { $0.finish() }
    private(set) var clicked = 0
    private(set) var signedInWith: Credential?
    private(set) var launches = 0
    private(set) var looks = 0
    private(set) var inputs: [BrowserInput] = []
    private(set) var steering = false
    private var frames: AsyncStream<SteeringEvent>.Continuation?
    var host = "app.example.com"
    var asksForCode = false
    private(set) var codes: [String] = []
    func codeForm() async throws -> CodeForm? {
        asksForCode && signedInWith != nil && codes.isEmpty ? CodeForm(host: host, label: "Code") : nil
    }
    func enterCode(_ code: String, host: String) async throws { codes.append(code) }
    private var page = "https://app.example.com/"
    static let remove = LocatorCandidate(css: "#compose > button")

    func launch(_ configuration: BrowserLaunch) async throws -> BrowserSession {
        launches += 1
        return BrowserSession(chromeProcessID: 1)
    }
    func perform(_ action: DemoAction, pacing: ActionPacing) async throws -> ActionOutcome {
        if case .goto(let url) = action { page = url.absoluteString }
        if case .click = action { clicked += 1 }
        return ActionOutcome()
    }
    func startSteering() async throws -> AsyncStream<SteeringEvent> {
        let stream = AsyncStream<SteeringEvent>.makeStream()
        (steering, frames) = (true, stream.continuation)
        frames?.yield(.frame(BrowserFrame(jpeg: Data(), address: URL(string: page)!)))
        frames?.yield(.ask(.choose(options: ["One", "Two"], selected: 0, at: .zero)))
        return stream.stream
    }
    func steer(_ input: BrowserInput) async { inputs.append(input) }
    func stopSteering() async throws {
        steering = false
        frames?.finish()
    }
    func address() async throws -> URL { URL(string: page)! }
    func inspect() async throws -> PageInspection {
        looks += 1
        return PageInspection(url: String(page.prefix { $0 != "?" }), title: "App", headings: [], text: "", elements: [
            .init(target: Self.remove, role: "button", name: "Delete"),
        ], signInForm: signedInWith == nil, scrollY: 0, maxScrollY: 0)
    }
    func signInForm() async throws -> SignInForm {
        SignInForm(host: host, fields: [.init(kind: .text, label: "Workspace"), .username])
    }
    func signInHost() async throws -> String { host }
    func signIn(_ credential: Credential, host: String) async throws { signedInWith = credential }
    func check(_ expectation: Expectation, timeout: TimeInterval) async throws -> Bool { true }
    func startFrames(into directory: URL) async throws {}
    func play() async throws {}
    func stage(shown: [String], drawn: [String]) async throws {}
    func drawing() async throws -> PageDrawing { PageDrawing(ids: [], problems: []) }
    func screenshot() async throws -> Data { Data() }
    func clearSession() async throws {}
    func close() async {}
}

@MainActor
final class BrowserPersonTests: XCTestCase {
    private var store: ProjectStore!
    private let site = SiteBrowser()
    private let vault = FakeVault()
    private let suite = "aura-person-\(UUID().uuidString)"
    private var clicks: AllowedClicks { AllowedClicks(defaults: UserDefaults(suiteName: suite)!) }
    private var sessions: [ProjectSession] = []

    override func setUp() async throws {
        store = ProjectStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-person-\(UUID().uuidString)"))
    }

    override func tearDown() async throws {
        for session in sessions { await session.close() }
        try? FileManager.default.removeItem(at: store.root)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    private func toolbox(personal: WebBrowser? = nil) throws -> StudioToolbox {
        let project = try store.create(title: "Person")
        let store = store!, site = site, vault = vault, clicks = clicks
        let session = ProjectSession(
            project: project, store: store, takes: TakeLibrary(speech: SpeechEngineHub(), directory: store.root),
            backend: { nil },
            makeToolbox: { current, timeline in
                StudioToolbox(
                    project: current, store: store,
                    producer: VideoProducer(engine: BrowserEngineInstaller(), recorder: RecordingController(), vault: vault),
                    vault: vault,
                    explorer: BrowserExplorer(
                        profile: store.browserProfile(project.id), pages: store.pagesFolder(project.id),
                        personalBrowser: { personal }, leases: ProfileLeases()) { site },
                    timeline: timeline,
                    animator: AnimationProducer(browser: { throw BrowserHostError.unavailable }, recordings: store.root),
                    allowedClicks: clicks)
            },
            changed: { _ in })
        sessions.append(session)
        return session.toolbox
    }

    private func call(_ toolbox: StudioToolbox, _ name: String, _ arguments: JSONValue = [:]) async throws -> String {
        let result = try await XCTUnwrap(toolbox.tool(named: name)).call(arguments)
        return result.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
    }

    private func waiting(_ toolbox: StudioToolbox) async throws -> PersonRequest {
        for _ in 0..<300 where toolbox.request == nil { try await Task.sleep(for: .milliseconds(10)) }
        return try XCTUnwrap(toolbox.request)
    }

    private func finished(_ toolbox: StudioToolbox) async -> String {
        await toolbox.outcomes(of: toolbox.runningJobs)
    }

    func testAsksForWhatTheFormAsksAndFillsItWithoutTellingTheAgent() async throws {
        let toolbox = try toolbox()
        _ = try await call(toolbox, "browser_open", ["url": "https://app.example.com/"])

        let started = try await call(toolbox, "browser_sign_in")
        guard case .signIn(let form, let answer) = try await waiting(toolbox) else { return XCTFail("no form") }
        XCTAssertEqual(form.asked.map(\.label), ["Workspace", "Email or username", "Password"])
        let values = [form.asked[0].id: "acme", form.asked[1].id: "me@example.com", form.asked[2].id: "s3cret-value"]
        answer(.filled(try XCTUnwrap(form.credential(from: values))))
        let outcome = await finished(toolbox)

        XCTAssertEqual(site.signedInWith?.others, ["Workspace": "acme"])
        XCTAssertEqual(try vault.credential(for: "app.example.com")?.username, "me@example.com")
        XCTAssertTrue(outcome.contains("Signed in on app.example.com"), outcome)
        XCTAssertFalse((started + outcome).contains("s3cret-value"))
    }

    func testAClickThatDeletesIsAskedAboutUntilAlwaysAllowed() async throws {
        let toolbox = try toolbox()
        _ = try await call(toolbox, "browser_open", ["url": "https://app.example.com/"])
        let press = { try await self.call(toolbox, "browser_click", ["target": ["css": "#compose > button"]]) }

        _ = try await press()
        guard case .approve(let action, let onSite, let answer) = try await waiting(toolbox) else { return XCTFail("not asked") }
        XCTAssertEqual([action, onSite], ["Delete", "app.example.com"], "known by the button's name, not its selector")
        answer(.refused)
        let refused = await finished(toolbox)
        XCTAssertEqual(site.clicked, 0)
        XCTAssertTrue(refused.contains("did not allow"), refused)

        _ = try await press()
        guard case .approve(_, _, let once) = try await waiting(toolbox) else { return XCTFail("not asked") }
        once(.once)
        _ = await finished(toolbox)
        XCTAssertEqual(site.clicked, 1)

        _ = try await press()
        guard case .approve(_, _, let always) = try await waiting(toolbox) else { return XCTFail("once is once") }
        always(.always)
        _ = await finished(toolbox)

        _ = try await press()
        XCTAssertNil(toolbox.request, "not asked again")
        XCTAssertEqual(site.clicked, 3)
        XCTAssertTrue(clicks.contains("delete", on: "app.example.com"))
        XCTAssertFalse(clicks.contains("Delete", on: "other.example.com"), "only on that site")
    }

    func testThePersonUsesThePageInsideAuraWhileTheAgentCannotLook() async throws {
        let toolbox = try toolbox(personal: WebBrowser.known[0])
        _ = try await call(toolbox, "browser_open", ["url": "https://app.example.com/"])

        _ = try await call(toolbox, "browser_hand_over", ["reason": "Enter the code."])
        guard case .takeOver(let handOver) = try await waiting(toolbox) else { return XCTFail("not handed over") }
        let screen = handOver.screen
        XCTAssertEqual(handOver.windowName, "Brave")
        let looked = site.looks
        for name in ["browser_look", "browser_sign_out"] {
            do {
                _ = try await call(toolbox, name)
                XCTFail("\(name) ran while they had the browser")
            } catch { XCTAssertTrue(error.localizedDescription.contains("They have the browser"), "\(error)") }
        }
        XCTAssertEqual(site.looks, looked)

        screen.send(.type("4"))
        screen.send(.type("2"))
        for _ in 0..<300 where site.inputs.count < 2 || screen.host.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(site.inputs.map(\.text), ["4", "2"], "in the order typed")
        XCTAssertEqual(screen.host, "app.example.com")
        XCTAssertEqual(screen.ask, .choose(options: ["One", "Two"], selected: 0, at: .zero), "asked inside Aura")
        screen.asked()
        XCTAssertNil(screen.ask)

        handOver.resume()
        let outcome = await finished(toolbox)
        XCTAssertTrue(outcome.contains("handed the browser back"), outcome)
        XCTAssertFalse(site.steering)
        XCTAssertEqual(site.launches, 1, "the same page carries on")
        _ = try await call(toolbox, "browser_look")
    }

    func testThePersonTakesTheBrowserWheneverTheyLikeAndTheAgentWaits() async throws {
        let toolbox = try toolbox()
        _ = try await call(toolbox, "browser_open", ["url": "https://app.example.com/"])

        let taken = Task { await toolbox.takeOver() }
        guard case .takeOver(let handOver) = try await waiting(toolbox) else { return XCTFail("not theirs") }
        do {
            _ = try await call(toolbox, "browser_click", ["target": ["css": "#compose > button"]])
            XCTFail("the agent clicked while they had it")
        } catch { XCTAssertTrue(error.localizedDescription.contains("They have the browser"), "\(error)") }
        await toolbox.turnEnded()
        XCTAssertTrue(site.steering, "the agent finishing does not take it back")

        handOver.resume()
        await taken.value
        XCTAssertFalse(site.steering)
        XCTAssertNil(toolbox.request)
        _ = try await call(toolbox, "browser_look")
    }

    func testAuraFillsGoogleTooFromTheSignInCard() async throws {
        site.host = "accounts.google.com"
        let toolbox = try toolbox(personal: WebBrowser.known[0])
        _ = try await call(toolbox, "browser_open", ["url": "https://accounts.google.com/"])

        _ = try await call(toolbox, "browser_sign_in")
        guard case .signIn(let form, let answer) = try await waiting(toolbox) else { return XCTFail("no card") }
        let values = Dictionary(uniqueKeysWithValues: form.asked.map { ($0.id, "v") })
        answer(.filled(try XCTUnwrap(form.credential(from: values))))
        _ = await finished(toolbox)

        XCTAssertNotNil(site.signedInWith)
    }

    func testAnExtensionAddedByHandIsSeenInTheProfile() throws {
        let profile = store.root.appendingPathComponent("profile")
        try FileManager.default.createDirectory(at: profile.appendingPathComponent("Default"), withIntermediateDirectories: true)
        func record(_ entry: String) throws {
            try #"{"extensions":{"settings":{"\#(AuraExtension.id)":\#(entry)}}}"#
                .write(to: profile.appendingPathComponent("Default/Secure Preferences"), atomically: true, encoding: .utf8)
        }
        XCTAssertFalse(AuraExtension.isAdded(to: profile))
        try record(#"{"location":4,"disable_reasons":[]}"#)
        XCTAssertTrue(AuraExtension.isAdded(to: profile))
        try record(#"{"location":4,"disable_reasons":[1]}"#)
        XCTAssertFalse(AuraExtension.isAdded(to: profile), "switched off")
        try record(#"{"location":8}"#)
        XCTAssertFalse(AuraExtension.isAdded(to: profile), "only loaded for that one start")
    }

    func testOnlyAChromiumBrowserCanBeChosen() throws {
        let app = store.root.appendingPathComponent("Other.app")
        XCTAssertFalse(WebBrowser.isChromium(app))
        XCTAssertFalse(WebBrowser.isChromium(URL(fileURLWithPath: "/System/Applications/Calculator.app")))
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("Contents/Frameworks/Other Framework.framework/Helpers/Other Helper (Renderer).app"),
            withIntermediateDirectories: true)
        XCTAssertTrue(WebBrowser.isChromium(app))
    }

    func testACodeAskedForAfterThePasswordIsTypedByAuraAndNeverReachesTheAgent() async throws {
        site.asksForCode = true
        let toolbox = try toolbox()
        var signedIn: [String] = []
        toolbox.onSignedIn = { signedIn.append($0) }
        _ = try await call(toolbox, "browser_open", ["url": "https://app.example.com/"])

        let started = try await call(toolbox, "browser_sign_in")
        guard case .signIn(let form, let answer) = try await waiting(toolbox) else { return XCTFail("no card") }
        answer(.filled(try XCTUnwrap(form.credential(from: Dictionary(uniqueKeysWithValues: form.asked.map { ($0.id, "v") })))))
        for _ in 0..<300 {
            if case .code = toolbox.request { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard case .code(let asked, let give) = toolbox.request else { return XCTFail("the code was not asked for") }
        XCTAssertEqual(asked.host, "app.example.com")
        give(.entered("483920"))
        let outcome = await finished(toolbox)

        XCTAssertEqual(site.codes, ["483920"])
        XCTAssertFalse((started + outcome).contains("483920"))
        XCTAssertEqual(signedIn, ["app.example.com"])
    }

    func testKeysReachThePageAndAurasOwnStayWithAura() {
        func input(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) -> BrowserInput? {
            BrowserSurfaceView.input(keyCode: code, characters: characters, typed: characters, modifiers: flags)
        }
        XCTAssertEqual(input(0, "a"), .type("a"))
        XCTAssertEqual(input(19, "@", .shift), .type("@"))
        XCTAssertEqual(input(49, " "), .type(" "))
        XCTAssertEqual(input(48, "\t", .shift), .key("Shift+Tab"))
        XCTAssertEqual(input(36, "\r"), .key("Enter"))
        XCTAssertEqual(input(0, "a", .command), .key("Meta+a"))
        XCTAssertNil(input(12, "q", .command))
        XCTAssertNil(input(13, "w", .command))
        XCTAssertNil(input(8, "c", .control))
        XCTAssertNil(input(122, "\u{F704}"), "a function key")
    }

    func testThePictureKeepsItsShape() {
        let fitted = BrowserSurfaceView.fit(CGSize(width: 1440, height: 810), in: CGRect(x: 0, y: 0, width: 720, height: 600))
        XCTAssertEqual(fitted, CGRect(x: 0, y: 97.5, width: 720, height: 405))
    }

    func testOneBrowserHoldsAProfileAtATime() async throws {
        let leases = ProfileLeases()
        let profile = URL(fileURLWithPath: "/tmp/aura-profile")
        var idle = false
        _ = try await leases.claim(profile) { idle }

        do {
            _ = try await leases.claim(profile)
            XCTFail("the holder was busy")
        } catch { XCTAssertTrue(error is ProfileLeases.Busy) }
        idle = true
        let second = try await leases.claim(profile)
        leases.release(profile, second)
        _ = try await leases.claim(profile)
    }

    func testRiskyButtonsAreKnownByWhatTheySayFirst() {
        for label in ["Delete forever", "Pay now", "Place order", "Remove (x)", "delete-account"] {
            XCTAssertTrue(RiskyAction.isRisky(label), label)
        }
        for label in ["Send message", "Publish", "Post", "Blog post", "Sort order", "Payments", "Sign in", "Order history", "Next", ""] {
            XCTAssertFalse(RiskyAction.isRisky(label), label)
        }
    }

    func testTheFirstInstalledBrowserUnlessTheyChoseOtherwise() {
        let installed = Array(WebBrowser.known.prefix(2))
        XCTAssertEqual(WebBrowser.chosen(nil, from: installed)?.id, "brave")
        XCTAssertEqual(WebBrowser.chosen("edge", from: installed)?.id, "edge")
        XCTAssertEqual(WebBrowser.chosen("chrome", from: installed)?.id, "brave", "not offered")
        XCTAssertEqual(WebBrowser.chosen(nil, from: installed, defaultApp: installed[1].app)?.id, "edge", "their default")
        XCTAssertEqual(WebBrowser.chosen("brave", from: installed, defaultApp: installed[1].app)?.id, "brave")
        XCTAssertEqual(WebBrowser.chosen(nil, from: installed, defaultApp: URL(fileURLWithPath: "/Applications/Safari.app"))?.id,
                       "brave", "a default that cannot be used")
        XCTAssertEqual(WebBrowser.chosen(nil, from: [WebBrowser.builtIn]), WebBrowser.builtIn, "rather than a hidden one")
        XCTAssertEqual(WebBrowser.chosen("aura-own", from: installed + [WebBrowser.builtIn]), WebBrowser.builtIn)
        XCTAssertNil(WebBrowser.chosen(nil, from: []))

        let chrome = WebBrowser.known[2], all = installed + [chrome]
        let loads: (WebBrowser) -> Bool = \.loadsExtension
        XCTAssertEqual(WebBrowser.chosen(nil, from: all, defaultApp: chrome.app, isReady: loads)?.id, "brave",
                       "Chrome waits until the extension is added")
        XCTAssertEqual(WebBrowser.chosen(nil, from: all, defaultApp: chrome.app, isReady: { _ in true })?.id, "chrome")
        XCTAssertEqual(WebBrowser.chosen("chrome", from: all, isReady: loads)?.id, "chrome", "asked for")
        XCTAssertNil(SignInForm(host: "a").credential(from: [:]), "nothing typed")
    }
}
