import AppKit
import Combine

/// The agent's browser while the person has it inside Aura: its latest picture, where it is, and
/// what they do to it. Nothing here is kept, neither the pictures nor the keys.
@MainActor
final class BrowserScreen: ObservableObject {
    @Published private(set) var picture: NSImage?
    @Published private(set) var address: URL?
    private let inputs: AsyncStream<BrowserInput>.Continuation

    init(frames: AsyncStream<BrowserFrame>, deliver: @escaping @Sendable (BrowserInput) async -> Void) {
        let (stream, continuation) = AsyncStream<BrowserInput>.makeStream()
        inputs = continuation
        // One at a time, so a key never overtakes the one before it.
        Task.detached { for await input in stream { await deliver(input) } }
        Task { [weak self] in
            for await frame in frames {
                self?.picture = NSImage(data: frame.jpeg)
                self?.address = frame.address
            }
        }
    }

    var host: String { address?.host() ?? "" }
    /// The page is one a driven browser is turned away from.
    var needsOwnWindow: Bool { SignInPolicy.byHandOnly(host) }

    func send(_ input: BrowserInput) { inputs.yield(input) }
    func close() { inputs.finish() }

    deinit { inputs.finish() }
}
