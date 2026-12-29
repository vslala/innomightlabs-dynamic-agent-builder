import AgentKit
import Foundation

/// How one vendor's agent differs from plain ACP. `ACPBackend` speaks the protocol; a provider
/// only says where the vendor departs from it. To add an agent, conform a type and list it in
/// `ACPProviders.all`.
public protocol ACPProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    /// Where the CLI is usually installed. An app opened from Finder has no shell `PATH`.
    var executableCandidates: [String] { get }
    /// The auth method the agent must offer. It also tells this CLI apart from another of the same name.
    var authMethodID: String { get }
    var signInHint: String { get }
    var arguments: [String] { get }
    /// Variables, beyond the basics, that the CLI may inherit from Aura's environment.
    var environmentKeys: [String] { get }

    /// What the CLI's own installation is made of, which a confined agent must still read.
    var installationPaths: [String] { get }

    /// Writes settings that limit the agent into `folder`, replacing whatever is there.
    /// - Returns: the variables that make the CLI use that folder instead of the person's own.
    func confine(in folder: URL) throws -> [String: String]
    /// Writes whatever the agent reads from its working directory.
    func prepare(workspace: URL, instructions: String) throws
    /// Sent ahead of the first prompt of a new session.
    func preface(for instructions: String) -> String?
    func isSignInRequired(_ error: RPCError) -> Bool
    /// Which server tool a tool call is, which the protocol has no field for. Given both updates
    /// and permission requests, since either may be the first to say.
    func serverTool(of call: JSONValue) -> ToolReference?
    /// A vendor extension the agent may call. Nil answers "method not found".
    func handle(_ method: String, _ params: JSONValue) async -> JSONValue?
}

/// Plain ACP behaviour.
extension ACPProvider {
    public var environmentKeys: [String] { [] }
    public var installationPaths: [String] { [] }
    public func confine(in folder: URL) throws -> [String: String] { [:] }
    public func prepare(workspace: URL, instructions: String) throws {}
    public func preface(for instructions: String) -> String? { instructions }
    public func isSignInRequired(_ error: RPCError) -> Bool { error.code == -32000 }
    public func handle(_ method: String, _ params: JSONValue) async -> JSONValue? { nil }
    public func serverTool(of call: JSONValue) -> ToolReference? { nil }
}

public enum ACPProviders {
    public static let all: [any ACPProvider] = [CursorProvider()]

    public static func provider(id: String) -> (any ACPProvider)? {
        all.first { $0.id == id }
    }
}
