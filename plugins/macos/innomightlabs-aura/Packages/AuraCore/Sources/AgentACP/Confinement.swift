import Darwin
import Foundation

/// Limits on an agent's processes, enforced by macOS rather than by the agent's own settings.
///
/// An agent reads web pages and documents that others wrote, and whatever it can open it could be
/// talked into sending somewhere. Confined, it and everything it starts can open nothing under
/// `/Users` or `/Volumes` except its workspace, its own settings and installation, and what is
/// listed here.
public struct Confinement: Sendable {
    /// Where the agent keeps its settings and data, instead of the person's own.
    public var home: URL
    /// Anything else it must read, such as the app that serves it tools.
    public var readable: [URL]

    public init(home: URL, readable: [URL] = []) {
        self.home = home
        self.readable = readable
    }

    static let tool = URL(filePath: "/usr/bin/sandbox-exec")

    /// A sandbox profile. Later rules win, so the exceptions follow the refusal.
    func profile(workspace: URL, installation: [URL], userHome: URL) -> String {
        func subpaths(_ urls: [URL]) -> String {
            urls.map { "(subpath \"\(Self.escaped(Self.real($0)))\")" }.joined(separator: " ")
        }
        let denied = [URL(filePath: "/Users"), URL(filePath: "/Volumes"), userHome]
        // Signing in is kept in the Keychain, whose files are encrypted.
        let keychains = userHome.appending(path: "Library/Keychains")
        let writable = [workspace, home, keychains]
        return """
        (version 1)
        (allow default)
        (deny file-read-data \(subpaths(denied)))
        (deny file-write* \(subpaths(denied)))
        (allow file-read-data \(subpaths(writable + installation + readable)))
        (allow file-write* \(subpaths(writable)))
        """
    }

    /// The path the kernel sees: `/tmp` and the like are links.
    private static func real(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func escaped(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
