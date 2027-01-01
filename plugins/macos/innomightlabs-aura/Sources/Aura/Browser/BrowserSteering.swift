import CoreGraphics
import Foundation

/// The person using the agent's browser from inside Aura.
protocol BrowserSteering: Sendable {
    /// Pictures of the page as it changes, and what it needs asked, until `stopSteering`. Nothing is
    /// written to disk.
    func startSteering() async throws -> AsyncStream<SteeringEvent>
    /// Delivered in the order sent, and dropped unless steering.
    func steer(_ input: BrowserInput) async
    func stopSteering() async throws
}

/// What reaches the person from the page they are using.
enum SteeringEvent: Sendable {
    case frame(BrowserFrame)
    case ask(BrowserAsk)
}

/// Something the browser would have opened a window of its own for, asked inside Aura instead.
enum BrowserAsk: Equatable, Sendable {
    /// A drop-down list, clicked at this fraction of the picture.
    case choose(options: [String], selected: Int, at: CGPoint)
    case files(multiple: Bool)
}

struct BrowserFrame: Sendable {
    var jpeg: Data
    /// Where the page is, without its query or fragment.
    var address: URL
}

/// One thing the person does to the page. Positions are fractions of the picture, so neither side
/// needs to know the other's size.
struct BrowserInput: Encodable, Equatable, Sendable {
    enum Kind: String, Encodable { case move, down, up, wheel, key, type, paste, back, forward, reload, choose, files }

    var kind: Kind
    var x: Double? = nil
    var y: Double? = nil
    var dx: Double? = nil
    var dy: Double? = nil
    var button: String? = nil
    var clicks: Int? = nil
    var key: String? = nil
    var text: String? = nil
    var index: Int? = nil
    var paths: [String]? = nil

    static func pointer(_ kind: Kind, at point: CGPoint, right: Bool = false, clicks: Int = 1) -> BrowserInput {
        BrowserInput(kind: kind, x: point.x, y: point.y, button: right ? "right" : "left", clicks: min(max(clicks, 1), 3))
    }

    static func wheel(at point: CGPoint, by delta: CGSize) -> BrowserInput {
        BrowserInput(kind: .wheel, x: point.x, y: point.y, dx: delta.width, dy: delta.height)
    }

    static func key(_ name: String) -> BrowserInput { BrowserInput(kind: .key, key: name) }
    static func type(_ text: String) -> BrowserInput { BrowserInput(kind: .type, text: text) }
    static func paste(_ text: String) -> BrowserInput { BrowserInput(kind: .paste, text: text) }
    static func choose(_ index: Int) -> BrowserInput { BrowserInput(kind: .choose, index: index) }
    static func files(_ files: [URL]) -> BrowserInput { BrowserInput(kind: .files, paths: files.map(\.path)) }
    static let back = BrowserInput(kind: .back)
    static let forward = BrowserInput(kind: .forward)
    static let reload = BrowserInput(kind: .reload)
}
