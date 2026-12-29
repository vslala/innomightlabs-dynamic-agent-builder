import AgentKit
import XCTest
@testable import Aura

private final class FakeBackend: AgentBackend, @unchecked Sendable {
    let id: String
    let displayName: String
    var state: AgentReadiness

    init(_ id: String, _ state: AgentReadiness = .ready) {
        self.id = id
        displayName = id.capitalized
        self.state = state
    }

    func readiness() async -> AgentReadiness { state }
    func signIn() async throws { state = .ready }
    func openSession(_ request: SessionRequest) async throws -> any AgentSession { throw AgentError.notInstalled }
}

final class AgentSelectionTests: XCTestCase {
    private let suite = "AgentSelectionTests"
    private var defaults: UserDefaults!

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func selection(_ backends: [any AgentBackend]) -> AgentSelection {
        AgentSelection(backends: backends, defaults: defaults)
    }

    func testDefaultsToTheFirstAgentAndRemembersAChoice() {
        let backends = [FakeBackend("one"), FakeBackend("two")]
        XCTAssertEqual(selection(backends).backend?.id, "one")

        selection(backends).select("two")

        XCTAssertEqual(selection(backends).backend?.id, "two")
    }

    func testAChoiceThatNoLongerExistsFallsBack() {
        selection([FakeBackend("gone")]).select("gone")

        XCTAssertEqual(selection([FakeBackend("one")]).backend?.id, "one")
    }

    func testCursorIsOfferedByDefault() {
        XCTAssertEqual(AgentSelection(defaults: defaults).backends.map(\.id), ["cursor", "innomightlabs"])
    }

    @MainActor
    func testSigningInRechecksTheAgent() async {
        let model = AgentPickerViewModel(selection: selection([FakeBackend("one", .needsSignIn(hint: "Sign in."))]))
        await model.refresh()
        XCTAssertEqual(model.agents.first?.readiness, .needsSignIn(hint: "Sign in."))

        await model.signIn("one")

        XCTAssertEqual(model.agents.first?.readiness, .ready)
        XCTAssertEqual(model.agents.first?.isSigningIn, false)
    }
}
