import Foundation

/// Clicks that do something hard to take back on a site the person may be signed into. Aura asks
/// before one. It goes by what the button says, so it is a safeguard and not a guarantee.
enum RiskyAction {
    /// What a button says first.
    private static let verbs: Set<String> = [
        "send", "delete", "remove", "erase", "discard", "pay", "buy", "purchase", "checkout", "transfer", "publish",
        "post", "unsubscribe", "deactivate", "revoke",
    ]
    private static let phrases = ["place order", "submit order", "confirm order", "confirm payment", "complete purchase", "empty trash"]

    static func isRisky(_ label: String) -> Bool {
        let words = label.lowercased().split { !$0.isLetter }.map(String.init)
        guard let first = words.first else { return false }
        let said = words.joined(separator: " ")
        return verbs.contains(first) || phrases.contains { said.contains($0) }
    }

    /// - Returns: what the button says, when clicking it should be asked about.
    static func label(of target: LocatorCandidate, named: String? = nil) -> String? {
        [named, target.name, target.text, target.testId].compactMap { $0 }.first(where: isRisky)
    }

    /// The clicks in a scene that should be asked about before it is filmed.
    static func labels(in spec: DemoSpec) -> [String] {
        guard (try? DemoSpec.origin(of: spec.startURL)) != Pages.origin else { return [] }
        return spec.steps.compactMap { step in
            guard case .click(let target) = step.action else { return nil }
            return target.candidates.lazy.compactMap { label(of: $0) }.first
        }
    }
}
