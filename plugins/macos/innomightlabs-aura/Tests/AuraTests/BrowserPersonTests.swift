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
    private var frames: AsyncStream<BrowserFrame>.Continuation?
    var host = "app.example.com"
    var restored: URL?
    private(set) var visited: [String] = []
    private var page = "https://app.example.com/"
    static let send = LocatorCandidate(css: "#compose > button")

    func launch(_ configuration: BrowserLaunch) async throws -> BrowserSession {
        launches += 1
        return BrowserSession(chromeProcessID: 1, restored: restored)
    }
    func perform(_ action: DemoAction, pacing: ActionPacing) async throws -> ActionOutcome {
        if case .goto(let url) = action {
            page = url.absoluteString
            visited.append(page)
        }
        if case .click = action { clicked += 1 }
        return ActionOutcome()
    }
    func startSteering() async throws -> AsyncStream<BrowserFrame> {
        let stream = AsyncStream<BrowserFrame>.makeStream()
        (steering, frames) = (true, stream.continuation)
        frames?.yield(BrowserFrame(jpeg: Data(), address: URL(string: page)!))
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
            .init(target: Self.send, role: "button", name: "Send"),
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
private final class FakeWindow: PlainWindow {
    private(set) var opened: [URL] = []
    private(set) var closed = 0
    func open(_ url: URL) throws { opened.append(url) }
    func close() async { closed += 1 }
}

@MainActor
final class BrowserPersonTests: XCTestCase {
    private var store: ProjectStore!
    private let site = SiteBrowser()
    private let window = FakeWindow()
    private let vault = FakeVault()
    private var sessions: [ProjectSession] = []

    override func setUp() async throws {
        store = ProjectStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-person-\(UUID().uuidString)"))
    }

    override func tearDown() async throws {
        for session in sessions { await session.close() }
        try? FileManager.default.removeItem(at: store.root)
    }

    private func toolbox(personal: WebBrowser? = nil) throws -> StudioToolbox {
        let project = try store.create(title: "Person")
        let store = store!, site = site, window = window, vault = vault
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
                        showsWindow: { false }, personalBrowser: { personal }, makePlainWindow: { _ in window },
                        leases: ProfileLeases()) { site },
                    timeline: timeline,
                    animator: AnimationProducer(browser: { throw BrowserHostError.unavailable }, recordings: store.root))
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

    func testAClickThatSendsIsAskedAboutAndRefusedMeansNoClick() async throws {
        let toolbox = try toolbox()
        _ = try await call(toolbox, "browser_open", ["url": "https://app.example.com/"])

        _ = try await call(toolbox, "browser_click", ["target": ["css": "#compose > button"]])
        guard case .approve(let action, let onSite, let answer) = try await waiting(toolbox) else { return XCTFail("not asked") }
        XCTAssertEqual([action, onSite], ["Send", "app.example.com"], "known by the button's name, not its selector")
        answer(false)
        let refused = await finished(toolbox)
        XCTAssertEqual(site.clicked, 0)
        XCTAssertTrue(refused.contains("did not allow"), refused)

        _ = try await call(toolbox, "browser_click", ["target": ["css": "#compose > button"]])
        guard case .approve(_, _, let again) = try await waiting(toolbox) else { return XCTFail("not asked") }
        again(true)
        _ = await finished(toolbox)
        XCTAssertEqual(site.clicked, 1)
    }

    func testThePersonUsesThePageInsideAuraWhileTheAgentCannotLook() async throws {
        let toolbox = try toolbox(personal: WebBrowser.known[1])
        _ = try await call(toolbox, "browser_open", ["url": "https://app.example.com/"])

        _ = try await call(toolbox, "browser_hand_over", ["reason": "Enter the code."])
        guard case .takeOver(let handOver) = try await waiting(toolbox) else { return XCTFail("not handed over") }
        let screen = try XCTUnwrap(handOver.screen, "the page is shown inside Aura")
        let looked = site.looks
        for name in ["browser_look", "browser_sign_out"] {
            do {
                _ = try await call(toolbox, name)
                XCTFail("\(name) ran while they had the browser")
            } catch { XCTAssertTrue(error.localizedDescription.contains("They have the browser"), "\(error)") }
        }
        XCTAssertEqual(site.looks, looked)
        XCTAssertEqual(window.opened, [])

        screen.send(.type("4"))
        screen.send(.type("2"))
        for _ in 0..<300 where site.inputs.count < 2 || screen.host.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(site.inputs.map(\.text), ["4", "2"], "in the order typed")
        XCTAssertEqual(screen.host, "app.example.com")

        handOver.resume()
        let outcome = await finished(toolbox)
        XCTAssertTrue(outcome.contains("handed the browser back"), outcome)
        XCTAssertFalse(site.steering)
        XCTAssertEqual(site.launches, 1, "the same page carries on")
        _ = try await call(toolbox, "browser_look")
    }

    func testAPageThatWillNotWorkInsideMovesToAWindow() async throws {
        let toolbox = try toolbox(personal: WebBrowser.known[1])
        _ = try await call(toolbox, "browser_open", ["url": "https://app.example.com/"])
        _ = try await call(toolbox, "browser_hand_over", ["reason": "Solve the puzzle."])
        guard case .takeOver(let inside) = try await waiting(toolbox) else { return XCTFail("not handed over") }

        try XCTUnwrap(inside.openWindow)()
        for _ in 0..<300 where window.opened.isEmpty || toolbox.request == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .takeOver(let outside) = toolbox.request else { return XCTFail("no longer waiting") }
        XCTAssertNil(outside.screen)
        XCTAssertNil(outside.openWindow)
        XCTAssertEqual(window.opened.map(\.absoluteString), ["https://app.example.com/"])

        outside.resume()
        _ = await finished(toolbox)
        XCTAssertEqual([window.closed, site.launches], [1, 2])
    }

    func testAWindowOpensTheWholeAddressAndTheAgentCarriesOnWhereTheyLeftIt() async throws {
        site.host = "accounts.google.com"
        let consent = "https://accounts.google.com/consent?client_id=1&state=abc"
        let toolbox = try toolbox(personal: WebBrowser.known[1])
        let opened = try await call(toolbox, "browser_open", ["url": .string(consent)])
        XCTAssertFalse(opened.contains("state=abc"), "the query is not the agent's to see")

        _ = try await call(toolbox, "browser_hand_over", ["reason": "Allow access."])
        guard case .takeOver(let handOver) = try await waiting(toolbox) else { return XCTFail("not handed over") }
        XCTAssertEqual(window.opened.map(\.absoluteString), [consent])

        site.restored = URL(string: "https://app.example.com/connectors?connected=mail")
        handOver.resume()
        _ = await finished(toolbox)
        XCTAssertEqual(site.visited.last, "https://app.example.com/connectors?connected=mail")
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

    func testGoogleGoesToAPlainWindowUntilItIsHandedBack() async throws {
        site.host = "accounts.google.com"
        let toolbox = try toolbox(personal: WebBrowser.known[1])
        _ = try await call(toolbox, "browser_open", ["url": "https://accounts.google.com/"])

        _ = try await call(toolbox, "browser_sign_in")
        guard case .takeOver(let handOver) = try await waiting(toolbox) else { return XCTFail("not handed over") }
        XCTAssertNil(handOver.screen, "Google accepts nothing inside Aura")
        XCTAssertEqual(window.opened.map(\.host), ["accounts.google.com"])
        XCTAssertNil(site.signedInWith, "Aura types nothing there")
        handOver.resume()
        let outcome = await finished(toolbox)

        XCTAssertEqual(window.closed, 1)
        XCTAssertEqual(site.launches, 2, "the agent's browser came back")
        XCTAssertTrue(outcome.contains("handed the browser back"), outcome)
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
        for label in ["Send", "Delete forever", "Pay now", "Place order", "Send ‪(⌘Enter)‬", "delete-account"] {
            XCTAssertTrue(RiskyAction.isRisky(label), label)
        }
        for label in ["Blog post", "Sort order", "Sender", "Sign in", "Order history", "Next", ""] {
            XCTAssertFalse(RiskyAction.isRisky(label), label)
        }
    }

    func testTheFirstInstalledBrowserUnlessTheyChoseOtherwise() {
        let installed = Array(WebBrowser.known.dropFirst())
        XCTAssertEqual(WebBrowser.chosen(nil, from: installed)?.id, "brave")
        XCTAssertEqual(WebBrowser.chosen("edge", from: installed)?.id, "edge")
        XCTAssertEqual(WebBrowser.chosen("chrome", from: installed)?.id, "brave", "it was removed")
        XCTAssertNil(WebBrowser.chosen(WebBrowser.testBrowser, from: installed))
        XCTAssertNil(WebBrowser.chosen(nil, from: []))
        XCTAssertNil(SignInForm(host: "a").credential(from: [:]), "nothing typed")
    }
}
