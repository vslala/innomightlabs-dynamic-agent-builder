import Foundation
import CoreGraphics

/// ReplayEngine owns rehearsal and recording state; this boundary only drives Chrome.
protocol BrowserDriving: Sendable {
    func launch(_ configuration: BrowserLaunch) async throws -> BrowserSession
    func perform(_ action: DemoAction, pacing: ActionPacing) async throws -> ActionOutcome
    func check(_ expectation: Expectation, timeout: TimeInterval) async throws -> Bool
    /// Writes every new picture of the page into `directory`, as numbered JPEG files.
    func startFrames(into directory: URL) async throws
    /// Lets a written page's animations run, once filming has started.
    func play() async throws
    /// Hides what a written page's scene will draw, keeping `shown` on screen. Fails on an unknown name.
    func stage(shown: [String], drawn: [String]) async throws
    /// Waits for a login form and returns the host it is on, which must be https.
    func signInHost() async throws -> String
    /// The same form with what it asks for.
    func signInForm() async throws -> SignInForm
    /// Fills and submits that form, refusing if the page has moved off `host`.
    func signIn(_ credential: Credential, host: String) async throws
    /// Forgets cookies and site storage, so a take starts signed out and shows signing in.
    func clearSession() async throws
    func close() async
    var events: AsyncStream<BrowserEvent> { get }
}

extension BrowserDriving {
    /// For a browser that cannot read a form: the username and password nearly all ask for.
    func signInForm() async throws -> SignInForm { SignInForm(host: try await signInHost()) }
}

struct BrowserLaunch: Codable, Equatable, Sendable {
    var profileDirectory: URL
    var startURL: URL
    var window: WindowSize
    var allowedOrigins: [String]
    /// While an agent explores, any secure site may be visited. A take keeps to `allowedOrigins`.
    var openWeb = false
    /// Set for a take: the browser runs hidden and draws this many pixels per point. Unset, its
    /// window is on screen for the person to watch.
    var scale: Double? = nil
    /// The folder of pages the agent wrote, served to this browser only.
    var pagesDirectory: URL? = nil
    /// Where a small picture of what the browser shows is kept up to date.
    var preview: URL? = nil
    /// A take that records the page's sound: the hidden browser plays it rather than staying mute.
    var sound = false
}

struct BrowserSession: Codable, Equatable, Sendable {
    let chromeProcessID: Int32
    /// Where the person's browser was last, when its own tabs came back.
    var restored: URL? = nil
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

struct ActionOutcome: Codable, Equatable, Sendable {
    var rect: BrowserRect? = nil
    var matched: String? = nil
}

enum BrowserEvent: Equatable, Sendable {
    case mouseMoved(to: CGPoint)
    case mouseDown(at: CGPoint)
    case mouseUp(at: CGPoint)
    /// `clean` is whether the address had no query or fragment, which is when a path alone can be
    /// expected on replay.
    case navigated(URL, clean: Bool)
    case navigationRefused(URL)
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
protocol BrowserExploring: BrowserDriving, BrowserSteering {
    /// The parts of the written page that is open, and what is wrong with how they are laid out.
    func drawing() async throws -> PageDrawing
    func inspect() async throws -> PageInspection
    /// The page's whole address, for reopening it. An inspection leaves the query out, which the
    /// agent never sees and without which many addresses are broken.
    func address() async throws -> URL
    func screenshot() async throws -> Data
}

struct PageDrawing: Codable, Equatable, Sendable {
    var ids: [String]
    var problems: [String]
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
