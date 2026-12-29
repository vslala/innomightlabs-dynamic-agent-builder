import XCTest
@testable import Aura

/// Runs the real audio engine, playing silence.
@MainActor
final class SpeechPlayerTests: XCTestCase {
    /// Regression: after one piece had finished, the next was never heard.
    func testPlaysAgainAfterFinishing() async throws {
        // A sleeping Mac runs no audio cycles, and starting a player then raises an exception
        // Swift cannot catch.
        try XCTSkipIf(CGDisplayIsAsleep(CGMainDisplayID()) != 0, "The Mac is asleep.")
        // A sleeping Mac runs no audio cycles, and starting a player then raises an exception
        // Swift cannot catch.
        try XCTSkipIf(CGDisplayIsAsleep(CGMainDisplayID()) != 0, "The Mac is asleep.")
        let player = SpeechPlayer()
        let length = 0.5
        let silence = [Float](repeating: 0, count: Int(SpeechAudio.sampleRate * length))

        for turn in 1...3 {
            let finished = expectation(description: "turn \(turn)")
            player.onFinished = { finished.fulfill() }
            let start = Date()
            do {
                try player.play(silence)
            } catch where turn == 1 {
                throw XCTSkip("No audio output on this machine: \(error.localizedDescription)")
            }

            await fulfillment(of: [finished], timeout: 4)
            XCTAssertGreaterThan(Date().timeIntervalSince(start), length * 0.8, "it played through, not skipped")
        }
    }
}
