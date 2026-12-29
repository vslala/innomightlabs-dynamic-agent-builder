import Foundation
import CoreGraphics

/// ReplayEngine owns rehearsal, recording state and handover; this boundary only drives Chrome.
protocol BrowserDriving: Sendable {
    func launch(_ configuration: BrowserLaunch) async throws -> BrowserSession
    func perform(_ action: DemoAction, pacing: ActionPacing) async throws -> ActionOutcome
    func check(_ expectation: Expectation, timeout: TimeInterval) async throws -> Bool
    func setUserControl(_ enabled: Bool) async throws
    /// Starts sign-in from an allowlisted URL only while the user owns control; redirects may reach an IdP.
    func navigateForHandover(to url: URL) async throws
    func viewportMetrics() async throws -> BrowserViewportMetrics
    func showCalibrationPage() async throws -> BrowserCalibration
    /// Waits for a login form and returns the host it is on, which must be https.
    func signInHost() async throws -> String
    /// Fills and submits that form, refusing if the page has moved off `host`.
    func signIn(_ credential: Credential, host: String) async throws
    /// Forgets cookies and site storage, so a take starts signed out and shows signing in.
    func clearSession() async throws
    /// A value-free semantic inventory. Unavailable during user control.
    func snapshot() async throws -> String
    func close() async
    var events: AsyncStream<BrowserEvent> { get }
}

struct BrowserLaunch: Codable, Equatable, Sendable {
    var profileDirectory: URL
    var startURL: URL
    var window: WindowSize
    var allowedOrigins: [String]
    /// While an agent explores, any secure site may be visited. A take keeps to `allowedOrigins`.
    var openWeb = false
}

struct BrowserSession: Codable, Equatable, Sendable {
    let chromeProcessID: Int32
}

struct ActionPacing: Codable, Equatable, Sendable {
    var moveSeconds: TimeInterval = 0.6
    var steps: Int = 24
    var typeDelayMs: Int = 45
    static let rehearsal = ActionPacing(moveSeconds: 0, steps: 1, typeDelayMs: 0)
}

struct BrowserViewportMetrics: Codable, Equatable, Sendable {
    var width: Double
    var height: Double
    var devicePixelRatio: Double
}

struct BrowserCalibrationMarker: Codable, Equatable, Sendable {
    var rect: BrowserRect
    /// RGB bytes, in top-left, top-right, bottom-left, bottom-right order.
    var color: [UInt8]
}

struct BrowserCalibration: Codable, Equatable, Sendable {
    var viewport: BrowserViewportMetrics
    var background: [UInt8]
    var markers: [BrowserCalibrationMarker]
}

struct ActionOutcome: Codable, Equatable, Sendable {
    var rect: BrowserRect? = nil
    var matched: String? = nil
    var viewport: BrowserViewportMetrics
}

enum BrowserEvent: Equatable, Sendable {
    case mouseMoved(to: CGPoint)
    case mouseDown(at: CGPoint)
    case mouseUp(at: CGPoint)
    /// `clean` is whether the address had no query or fragment, which is when a path alone can be
    /// expected on replay.
    case navigated(URL, clean: Bool)
    case navigationRefused(URL)
    case viewportResized(CGSize)
    case closed(reason: String)
}

enum BrowserHostError: Error, LocalizedError, Equatable {
    case unavailable, notRunning, busy, timedOut, terminated, invalidResponse
    case refused(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "The browser engine could not start. Remove it and set it up again."
        case .notRunning: "The browser host is not running."
        case .busy: "The browser host is busy."
        case .timedOut: "The browser command timed out; the browser was closed."
        case .terminated: "The browser host stopped."
        case .invalidResponse: "The browser host returned an invalid response."
        case .refused(let code): "The browser refused the command (\(code))."
        }
    }
}

/// The browser an agent explores with: it can also be looked at.
protocol BrowserExploring: BrowserDriving {
    func inspect() async throws -> PageInspection
    func screenshot() async throws -> Data
}

/// What is on a page, for the agent. Field values are never in it.
struct PageInspection: Codable, Equatable, Sendable {
    struct Element: Codable, Equatable, Sendable {
        /// Copied by the agent into a click or a storyboard step.
        var target: LocatorCandidate
        var role: String
        var name: String
        /// Set when below or above the fold: the scroll position that shows it.
        var y: Double? = nil
        var disabled: Bool? = nil
        var password: Bool? = nil
    }

    var url: String
    var title: String
    var headings: [String]
    var text: String
    var elements: [Element]
    var signInForm: Bool
    var scrollY: Double
    var maxScrollY: Double
}
