import AgentKit
import Foundation

/// The one ACP client. Everything vendor-specific comes from its `ACPProvider`.
public struct ACPBackend: AgentBackend {
    private let provider: any ACPProvider
    private let environment: [String: String]
    private let confinement: Confinement?

    public var id: String { provider.id }
    public var displayName: String { provider.displayName }

    /// - Parameters:
    ///   - environment: Aura's own environment. Only the basics and the provider's keys are passed on,
    ///     so unrelated secrets never reach an agent.
    ///   - overrides: Set on the agent regardless, such as a token the person saved in Aura.
    ///   - confinement: Limits on every session. Signing in is not confined: it opens a browser.
    public init(provider: any ACPProvider,
                environment: [String: String] = ProcessInfo.processInfo.environment,
                overrides: [String: String] = [:],
                confinement: Confinement? = nil) {
        self.provider = provider
        self.confinement = confinement
        let basics = ["HOME", "USER", "LOGNAME", "PATH", "SHELL", "TMPDIR", "LANG", "LC_ALL",
                      "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY"]
        let inherited = Set(basics + provider.environmentKeys)
        self.environment = environment.filter { inherited.contains($0.key) }.merging(overrides) { $1 }
    }

    public func readiness() async -> AgentReadiness {
        // The same folder every time: a provider may remember each folder it is told to trust.
        let folder = FileManager.default.temporaryDirectory.appending(path: "aura-agent-check")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Opening a session is the only reliable sign-in check, and it spends no model usage.
            await (try await openSession(SessionRequest(workspace: folder))).close()
            return .ready
        } catch AgentError.notInstalled {
            return .notInstalled
        } catch AgentError.signInRequired(let hint) {
            return .needsSignIn(hint: hint)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Kept out of the handshake: `authenticate` starts a browser login even when already signed in.
    public func signIn() async throws {
        let connection = try await connect(in: FileManager.default.temporaryDirectory)
        do {
            _ = try await connection.peer.call(
                "authenticate", ["methodId": .string(provider.authMethodID)], timeout: .seconds(300))
        } catch {
            await connection.peer.close()
            throw friendly(error)
        }
        await connection.peer.close()
    }

    public func openSession(_ request: SessionRequest) async throws -> any AgentSession {
        if let instructions = request.instructions {
            try provider.prepare(workspace: request.workspace, instructions: instructions)
        }
        let connection = try await connect(in: request.workspace, confinedTo: confinement)
        do {
            var params: [String: JSONValue] = [
                "cwd": .string(request.workspace.path),
                "mcpServers": .array(request.mcpServers.map(\.json)),
            ]
            let resuming = connection.canLoadSession ? request.resuming : nil
            if let resuming { params["sessionId"] = .string(resuming) }
            let result = try await connection.peer.call(
                resuming == nil ? "session/new" : "session/load", .object(params), timeout: .seconds(60))
            guard let sessionID = resuming ?? result["sessionId"]?.string else { throw AgentError.disconnected }
            let preface = resuming == nil ? request.instructions.flatMap(provider.preface) : nil
            await connection.session.begin(sessionID)
            return ACPSessionHandle(resumeToken: sessionID, session: connection.session, preface: preface)
        } catch {
            await connection.peer.close()
            throw friendly(error)
        }
    }

    private struct Connection {
        let peer: JSONRPCPeer
        let session: ACPSession
        let canLoadSession: Bool
    }

    /// Starts the first candidate that answers `initialize` and offers the provider's auth method.
    private func connect(in directory: URL, confinedTo confinement: Confinement? = nil) async throws -> Connection {
        var environment = environment
        var profile: String?
        if let confinement {
            // Failing to confine fails the session, rather than running unconfined.
            environment.merge(try provider.confine(in: confinement.home)) { $1 }
            profile = confinement.profile(
                workspace: directory,
                installation: provider.installationPaths.map { URL(filePath: ($0 as NSString).expandingTildeInPath) },
                userHome: FileManager.default.homeDirectoryForCurrentUser)
        }
        for candidate in provider.executableCandidates {
            let path = (candidate as NSString).expandingTildeInPath
            var executable = URL(filePath: path)
            var arguments = provider.arguments
            if let profile {
                arguments = ["-p", profile, path] + arguments
                executable = Confinement.tool
            }
            guard FileManager.default.isExecutableFile(atPath: path),
                  let process = try? LineProcess(executable: executable, arguments: arguments,
                                                 environment: environment, directory: directory)
            else { continue }
            let peer = JSONRPCPeer(process: process)
            let session = ACPSession(peer: peer, provider: provider)
            await peer.start(handler: session)
            let result = try? await peer.call("initialize", [
                "protocolVersion": 1,
                "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
            ], timeout: .seconds(30))
            let methods = result?["authMethods"]?.array?.compactMap { $0["id"]?.string } ?? []
            if result?["protocolVersion"]?.int == 1, methods.contains(provider.authMethodID) {
                let canLoad = result?["agentCapabilities"]?["loadSession"]?.bool == true
                return Connection(peer: peer, session: session, canLoadSession: canLoad)
            }
            await peer.close()
        }
        throw AgentError.notInstalled
    }

    private func friendly(_ error: Error) -> Error {
        guard let refusal = error as? RPCError else { return error }
        return provider.isSignInRequired(refusal)
            ? AgentError.signInRequired(hint: provider.signInHint)
            : AgentError.refused(code: refusal.code, message: refusal.message)
    }
}

extension MCPServerConfig {
    var json: JSONValue {
        ["name": .string(name), "command": .string(command), "args": .array(arguments.map { .string($0) }),
         "env": .array(environment.sorted { $0.key < $1.key }.map {
             ["name": .string($0.key), "value": .string($0.value)]
         })]
    }
}
