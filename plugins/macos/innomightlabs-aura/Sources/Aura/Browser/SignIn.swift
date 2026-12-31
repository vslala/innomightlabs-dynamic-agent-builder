import Foundation

/// One thing a sign-in form on screen asks for. The label is the page's; what is in it is never read.
struct SignInField: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable { case username, password, code, text }

    var kind: Kind
    var label: String

    var id: String { "\(kind.rawValue) \(label)" }
    var isSecret: Bool { kind == .password || kind == .code }

    /// What almost every form asks for.
    static let username = SignInField(kind: .username, label: "Email or username")
    static let password = SignInField(kind: .password, label: "Password")
}

/// The sign-in form the browser is showing.
struct SignInForm: Codable, Equatable, Sendable {
    var host: String
    var fields: [SignInField] = [.username, .password]

    /// What to ask the person: the page's own fields, with the username and password it will come
    /// to even when a two-step form does not show them yet.
    var asked: [SignInField] {
        let username = fields.first { $0.kind == .username } ?? .username
        let password = fields.first { $0.kind == .password } ?? .password
        return fields.filter { $0.kind == .text } + [username, password] + fields.filter { $0.kind == .code }
    }

    /// A saved sign-in cannot answer this alone: a one-time code is new each time.
    var needsSomethingNew: Bool { fields.contains { $0.kind == .code } }

    /// - Parameter values: what was typed, by field id.
    /// - Returns: nil while anything asked for is empty.
    func credential(from values: [String: String]) -> Credential? {
        let asked = asked
        guard asked.allSatisfy({ values[$0.id]?.isEmpty == false }) else { return nil }
        func labelled(_ kind: SignInField.Kind) -> [String: String] {
            Dictionary(asked.filter { $0.kind == kind }.map { ($0.label, values[$0.id] ?? "") }) { first, _ in first }
        }
        guard let username = asked.first(where: { $0.kind == .username }).flatMap({ values[$0.id] }),
              let password = asked.first(where: { $0.kind == .password }).flatMap({ values[$0.id] }) else { return nil }
        return Credential(username: username, password: password, others: labelled(.text), oneTime: labelled(.code))
    }
}

/// What the person did with a request to sign in.
enum SignInAnswer: Sendable {
    case filled(Credential)
    /// They would rather sign in in the browser themselves.
    case byHand
    case cancelled
}

/// Sites that only accept a sign-in typed by the person. They turn away anything automated, so
/// Aura does not try: it opens their own browser for them instead.
enum SignInPolicy {
    static let byHandHosts: Set<String> = ["accounts.google.com"]
    /// Cookie domains a take never clears from the shared profile, since Aura could not sign back in.
    static let keptSignedIn = ["google.com", "youtube.com"]

    static func byHandOnly(_ host: String) -> Bool { byHandHosts.contains(host.lowercased()) }
}
