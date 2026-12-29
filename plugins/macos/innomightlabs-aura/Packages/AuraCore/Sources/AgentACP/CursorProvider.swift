import AgentKit
import Foundation

/// Cursor's CLI, `agent acp`.
public struct CursorProvider: ACPProvider {
    public let id = "cursor"
    public let displayName = "Cursor"
    public let executableCandidates = ["~/.local/bin/agent", "/opt/homebrew/bin/agent", "/usr/local/bin/agent"]
    public let authMethodID = "cursor_login"
    public let signInHint = "Sign in with your Cursor account, or run `agent login` in Terminal."
    /// Without `--trust`, `session/new` fails on a folder Cursor has not seen. It applies to the
    /// process's working directory, which is always a workspace Aura owns.
    public let arguments = ["acp", "--trust"]
    /// A token in the environment is used instead of the stored login.
    public let environmentKeys = ["CURSOR_AUTH_TOKEN", "CURSOR_API_KEY", "CURSOR_API_ENDPOINT"]

    public let installationPaths = ["~/.local/bin", "~/.local/share/cursor-agent"]

    public init() {}

    /// Cursor's commands and file writes are refused outright, and nothing else is allowed without
    /// asking except the tools of Aura. Its web and file reading are its own to do; the sandbox
    /// limits what there is to read. The person's model choice is carried over, nothing else: not
    /// their permissions, which may allow everything, nor their MCP servers, rules or history.
    public func confine(in folder: URL) throws -> [String: String] {
        let config = folder.appending(path: "config"), data = folder.appending(path: "data")
        for directory in [config, data] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var settings: [String: Any] = [
            "version": 1,
            "editor": ["vimMode": false],
            "approvalMode": "allowlist",
            "permissions": ["allow": ["Mcp(aura:*)"], "deny": ["Shell(*)", "Write(**)", "WebFetch(*)"]],
            "autoAcceptWebSearch": false,
        ]
        let own = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cursor/cli-config.json")
        if let data = try? Data(contentsOf: own),
           let theirs = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["model", "selectedModel", "modelParameters", "modelSelectionHistory", "maxMode"] {
                settings[key] = theirs[key]
            }
        }
        try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
            .write(to: config.appending(path: "cli-config.json"), options: .atomic)
        return ["CURSOR_CONFIG_DIR": config.path(percentEncoded: false), "CURSOR_DATA_DIR": data.path(percentEncoded: false)]
    }

    /// Cursor does not accept a system prompt over ACP, but it reads `AGENTS.md`.
    public func prepare(workspace: URL, instructions: String) throws {
        try instructions.write(to: workspace.appending(path: "AGENTS.md"), atomically: true, encoding: .utf8)
    }

    /// Cursor names the MCP server and tool in an update's input, which it fills in itself. Its
    /// permission request can arrive first, and then only says `server-tool: tool`, in a title it
    /// writes for MCP calls, which are of kind `other`.
    public func serverTool(of call: JSONValue) -> ToolReference? {
        if let server = call["rawInput"]?["providerIdentifier"]?.string, let name = call["rawInput"]?["toolName"]?.string {
            return ToolReference(server: server, name: name)
        }
        guard call["kind"]?.string == "other", let title = call["title"]?.string,
              let match = title.wholeMatch(of: /([A-Za-z0-9_]+)-([A-Za-z0-9_]+): ([A-Za-z0-9_]+)/),
              match.2 == match.3 else { return nil }
        return ToolReference(server: String(match.1), name: String(match.2))
    }

    public func preface(for instructions: String) -> String? {
        "Follow the instructions in AGENTS.md in this folder."
    }
}
