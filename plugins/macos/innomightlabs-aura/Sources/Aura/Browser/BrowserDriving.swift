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

/// The files by which Aura's extension in the person's browser reaches the browser host.
struct BrowserExtension: Encodable, Equatable, Sendable {
    /// Where its window goes, from the top left of the main screen.
    struct Place: Encodable, Equatable, Sendable {
        var left: Int
        var top: Int
    }

    var directory: String
    var script: String
    var bridgeDir: String
    /// Folders the browser reads native messaging manifests from, besides its profile.
    var hostDirs: [String]
    var window: Place? = nil

    static func bundled(in bundle: Bundle = .main) throws -> BrowserExtension {
        guard let source = bundle.url(forResource: "extension", withExtension: nil),
              let script = bundle.url(forResource: "aura-native-host", withExtension: "mjs") else {
            throw BrowserHostError.unavailable
        }
        try AuraExtension.publish(from: source)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return BrowserExtension(
            directory: AuraExtension.folder.path, script: script.path,
            bridgeDir: support.appendingPathComponent("Aura/Bridge").path,
            // Brave reads Google Chrome's folder rather than one of its own.
            hostDirs: [support.appendingPathComponent("Google/Chrome/NativeMessagingHosts").path])
    }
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
        case .refused("extensionNotLoaded"):
            "Aura's extension did not load in the browser. Add it in Settings, under Browser, or quit any window of "
                + "Aura's browser profile and try again."
        case .refused("browserExited"):
            "The browser closed as it started, which happens when Aura's profile is already open. Close it and try again."
        case .refused("screenTooSmall"):
            "This screen is too small to film the page whole. Use a larger display, or a lower resolution setting for it."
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
    /// Where the page is asking for a one-time code, or nil when it is not.
    func codeForm() async throws -> CodeForm?
    /// Types the code there, refusing if the page has moved off `host`.
    func enterCode(_ code: String, host: String) async throws
}

extension BrowserExploring {
    func codeForm() async throws -> CodeForm? { nil }
    func enterCode(_ code: String, host: String) async throws {}
}

/// A page asking for a code sent by text or email, or made by an authenticator.
struct CodeForm: Equatable, Sendable {
    var host: String
    var label: String
}

/// What the person did with a request for a code.
enum CodeAnswer: Sendable {
    case entered(String)
    /// They would rather type it on the page themselves.
    case byHand
    case cancelled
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
