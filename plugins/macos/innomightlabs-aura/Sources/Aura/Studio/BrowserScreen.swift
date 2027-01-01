import AppKit
import Combine

/// The agent's browser while the person has it inside Aura: its latest picture, where it is, and
/// what they do to it. Nothing here is kept, neither the pictures nor the keys.
@MainActor
final class BrowserScreen: ObservableObject {
    @Published private(set) var picture: NSImage?
    @Published private(set) var address: URL?
    /// Waiting to be put to the person.
    @Published private(set) var ask: BrowserAsk?
    private let inputs: AsyncStream<BrowserInput>.Continuation

    init(events: AsyncStream<SteeringEvent>, deliver: @escaping @Sendable (BrowserInput) async -> Void) {
        let (stream, continuation) = AsyncStream<BrowserInput>.makeStream()
        inputs = continuation
        // One at a time, so a key never overtakes the one before it.
        Task.detached { for await input in stream { await deliver(input) } }
        Task { [weak self] in
            for await event in events {
                switch event {
                case .frame(let frame):
                    self?.picture = NSImage(data: frame.jpeg)
                    self?.address = frame.address
                case .ask(let ask):
                    self?.ask = ask
                }
            }
        }
    }

    var host: String { address?.host() ?? "" }

    func send(_ input: BrowserInput) { inputs.yield(input) }
    /// The question was put to them; an answer, if they gave one, goes as input.
    func asked() { ask = nil }
    func close() { inputs.finish() }

    deinit { inputs.finish() }
}
