import XCTest
@testable import Aura

/// A vault in memory, so tests never touch the Keychain.
final class FakeVault: CredentialStoring, @unchecked Sendable {
    var saved: [String: Credential] = [:]
    func credential(for host: String) throws -> Credential? { saved[host] }
    func save(_ credential: Credential, for host: String) throws { saved[host] = credential }
    func forget(host: String) throws { saved[host] = nil }
}

final class CredentialTests: XCTestCase {
    func testASecretCannotBePrintedByAccident() {
        let credential = Credential(username: "me@example.com", password: "hunter2")

        for printed in ["\(credential)", String(reflecting: credential), "\([credential])"] {
            XCTAssertFalse(printed.contains("hunter2"), printed)
            XCTAssertFalse(printed.contains("me@example.com"), printed)
        }
        XCTAssertTrue(Mirror(reflecting: credential).children.isEmpty)
    }

    func testTheKeychainKeepsOneSignInPerHost() throws {
        let store = KeychainCredentialStore(service: "com.innomightlabs.aura.tests.\(UUID().uuidString)")
        defer { try? store.forget(host: "a.example.com") }
        XCTAssertNil(try store.credential(for: "a.example.com"))

        try store.save(Credential(username: "u", password: "old"), for: "a.example.com")
        try store.save(Credential(username: "u", password: "new"), for: "a.example.com")

        XCTAssertEqual(try store.credential(for: "a.example.com"), Credential(username: "u", password: "new"))
        XCTAssertNil(try store.credential(for: "b.a.example.com"), "a sign-in belongs to exactly one host")
        try store.forget(host: "a.example.com")
        XCTAssertNil(try store.credential(for: "a.example.com"))
    }
}

final class NarrationTranscriptTests: XCTestCase {
    func testCaptionsFollowTheNarrationLines() {
        let transcript = NarrationTranscript.build([
            NarrationLine(at: 5, text: "Open Agents now.", duration: 2, stepID: "b"),
            NarrationLine(at: 1, text: "Hello there.", duration: 1, stepID: nil)
        ])

        XCTAssertEqual(transcript.segments.map(\.text), ["Hello there.", "Open Agents now."])
        XCTAssertEqual(transcript.allWords.map(\.id), [0, 1, 2, 3, 4])
        XCTAssertEqual(transcript.segments[1].words.first?.start, 5)
        XCTAssertEqual(transcript.segments[1].words.last!.end, 7, accuracy: 0.001)
    }
}

@MainActor
final class SignInReplayTests: XCTestCase {
    private let dashboard = Expectation(visible: .init(css: "nav"))

    private func spec() -> DemoSpec {
        DemoSpec(title: "Demo", startURL: URL(string: "https://example.com")!, allowedOrigins: ["https://example.com"],
                 window: WindowSize(width: 1200, height: 800),
                 // Something filmed first, so the sign-in is shown and the take starts signed out.
                 steps: [DemoStep(id: "open", action: .wait(seconds: 0), intent: "Open"),
                         DemoStep(id: "signin", action: .signIn(doneWhen: dashboard), intent: "Sign in")])
    }

    private func fixture(_ vault: FakeVault) throws -> (ReplayEngine, FakeReplayBrowser, FakeReplayRecorder) {
        let browser = FakeReplayBrowser()
        let recorder = try FakeReplayRecorder()
        return (ReplayEngine(browser: browser, recorder: recorder, capture: FakeReplayCapture(), vault: vault), browser, recorder)
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<1000 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("Replay did not reach the expected state")
        throw ReplayError.recordingInterrupted
    }

    func testSignsInWithTheSavedSignInBothTimesWhileNotFilming() async throws {
        let vault = FakeVault()
        vault.saved["auth.example.com"] = Credential(username: "u", password: "p")
        let (engine, browser, recorder) = try fixture(vault)
        defer { recorder.removeFiles() }
        // Signed out, then signed in, on each run.
        browser.checkResults = [false, true, false, true]

        try engine.start(spec: spec(), profileDirectory: recorder.folder.rootURL)
        await engine.waitUntilFinished()

        XCTAssertEqual(engine.state, .finished)
        XCTAssertEqual(browser.signedInWith.map(\.1), ["auth.example.com", "auth.example.com"])
        XCTAssertEqual(browser.sessionsCleared, 2)
        XCTAssertEqual(recorder.pauses, 1)
        XCTAssertEqual(recorder.resumes, 1)
    }

    func testAsksForASignInOnceAndSavesItOnlyAfterItWorks() async throws {
        let vault = FakeVault()
        let (engine, browser, recorder) = try fixture(vault)
        defer { recorder.removeFiles() }
        browser.checkResults = [false, true, false, true]

        try engine.start(spec: spec(), profileDirectory: recorder.folder.rootURL)
        try await waitFor { if case .needsCredential = engine.state { true } else { false } }
        XCTAssertEqual(engine.state, .needsCredential(SignInRequest(phase: .rehearsal, stepID: "signin", host: "auth.example.com")))
        XCTAssertTrue(vault.saved.isEmpty)

        engine.provide(Credential(username: "u", password: "p"))
        await engine.waitUntilFinished()

        XCTAssertEqual(engine.state, .finished)
        XCTAssertEqual(vault.saved["auth.example.com"], Credential(username: "u", password: "p"))
        XCTAssertEqual(browser.signedInWith.count, 2, "the take reuses it without asking")
    }

    func testASavedSignInThatFailsIsForgottenAndNotTriedAgain() async throws {
        let vault = FakeVault()
        vault.saved["auth.example.com"] = Credential(username: "u", password: "stale")
        let (engine, browser, recorder) = try fixture(vault)
        defer { recorder.removeFiles() }
        browser.checkResults = [false, false]

        try engine.start(spec: spec(), profileDirectory: recorder.folder.rootURL)
        await engine.waitUntilFinished()

        XCTAssertNil(vault.saved["auth.example.com"])
        XCTAssertEqual(browser.signedInWith.count, 1, "never retried, which could lock the account")
        XCTAssertEqual(engine.lastError, "Rehearsal: " + ReplayError.signInFailed(forgotten: true).localizedDescription)
    }

    func testAPasswordTheSiteTookIsKeptWhenItThenAsksForMore() async throws {
        let vault = FakeVault()
        vault.saved["auth.example.com"] = Credential(username: "u", password: "right")
        let (engine, browser, recorder) = try fixture(vault)
        defer { recorder.removeFiles() }
        // Never signed in, and the form is gone: a page asking for a one-time code.
        browser.checkResults = [false, false]
        browser.formGoesAfterSigningIn = true

        try engine.start(spec: spec(), profileDirectory: recorder.folder.rootURL)
        await engine.waitUntilFinished()

        XCTAssertNotNil(vault.saved["auth.example.com"], "the password was not wrong")
        XCTAssertEqual(engine.lastError, "Rehearsal: " + ReplayError.signInNeedsPerson.localizedDescription)
        XCTAssertTrue(engine.lastError?.contains("browser_hand_over") == true)
    }

    func testAScenesLeadingSignInKeepsTheSessionAndHappensBeforeFilming() async throws {
        let vault = FakeVault()
        vault.saved["auth.example.com"] = Credential(username: "u", password: "p")
        let (engine, browser, recorder) = try fixture(vault)
        defer { recorder.removeFiles() }
        var scene = spec()
        scene.steps.removeFirst()
        scene.steps.append(DemoStep(id: "look", action: .wait(seconds: 0), intent: "Look"))
        browser.checkResults = [false, true]

        try engine.start(spec: scene, profileDirectory: recorder.folder.rootURL)
        await engine.waitUntilFinished()

        XCTAssertEqual(engine.state, .finished)
        XCTAssertEqual(browser.sessionsCleared, 0)
        XCTAssertEqual(recorder.pauses, 0, "signed in before filming began")
        XCTAssertEqual(browser.signedInWith.count, 1)
        XCTAssertEqual(browser.actions.filter { $0.0 == .goto(scene.startURL) }.count, 4,
                       "rehearsal and take each open the start page and return to it after checking the sign-in")
    }

    func testAnAlreadySignedInPageIsLeftAlone() async throws {
        let vault = FakeVault()
        let (engine, browser, recorder) = try fixture(vault)
        defer { recorder.removeFiles() }

        try engine.start(spec: spec(), profileDirectory: recorder.folder.rootURL)
        await engine.waitUntilFinished()

        XCTAssertEqual(engine.state, .finished)
        XCTAssertTrue(browser.signedInWith.isEmpty)
        XCTAssertEqual(recorder.pauses, 0)
    }
}
