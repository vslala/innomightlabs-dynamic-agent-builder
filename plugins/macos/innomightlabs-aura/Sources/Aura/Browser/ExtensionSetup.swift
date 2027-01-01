import AppKit

/// Aura's extension in a browser that will not load it when started, as Google Chrome since version
/// 137: the person adds it once, to Aura's profile there, and the browser keeps it.
enum AuraExtension {
    /// From the public key in the extension's manifest, as the browser host also has it.
    static let id = "ddlnjlbonoolfegmcoikdmgkdoejmmam"

    /// A copy outside the app, which a person can drag into a browser and which stays where it is
    /// when Aura is updated.
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aura/Extension", isDirectory: true)
    }

    /// Brings that copy up to date with the one in the app.
    static func publish(from source: URL, to folder: URL = AuraExtension.folder) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            let data = try Data(contentsOf: file), copy = folder.appendingPathComponent(file.lastPathComponent)
            if (try? Data(contentsOf: copy)) != data { try data.write(to: copy, options: .atomic) }
        }
    }

    /// Whether the person has added it to the profile, and the browser has it switched on.
    static func isAdded(to profile: URL) -> Bool {
        // How Chromium records one loaded by hand from a folder.
        let loadedByHand = 4
        return ["Default/Secure Preferences", "Default/Preferences"].contains { name in
            guard let data = try? Data(contentsOf: profile.appendingPathComponent(name)),
                  let preferences = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let extensions = preferences["extensions"] as? [String: Any],
                  let entry = (extensions["settings"] as? [String: Any])?[id] as? [String: Any],
                  entry["location"] as? Int == loadedByHand else { return false }
            return (entry["disable_reasons"] as? [Any])?.isEmpty != false && (entry["disable_reasons"] as? Int ?? 0) == 0
        }
    }
}

/// A window of the browser with Aura's profile and nothing driving it, open while the person adds
/// the extension.
@MainActor
final class ExtensionSetupWindow {
    private let browser: WebBrowser
    private var process: Process?
    private static var open: [ObjectIdentifier: ExtensionSetupWindow] = [:]

    init(browser: WebBrowser) {
        self.browser = browser
    }

    func open() throws {
        try FileManager.default.createDirectory(
            at: browser.profile, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let steps = browser.profile.appendingPathComponent("add-extension.html")
        try Self.steps(for: browser).write(to: steps, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = browser.executable
        process.arguments = [
            "--user-data-dir=\(browser.profile.path)", "--no-first-run", "--no-default-browser-check",
            steps.absoluteString,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        self.process = process
        Self.open[ObjectIdentifier(self)] = self
        Task {
            // It has to be running as an app before it can be brought forward.
            try? await Task.sleep(for: .seconds(1))
            NSRunningApplication(processIdentifier: process.processIdentifier)?.activate()
        }
    }

    /// Quits it as the person would, which keeps what they added.
    func close() async {
        guard let process else { return }
        if process.isRunning { NSRunningApplication(processIdentifier: process.processIdentifier)?.terminate() }
        for _ in 0..<100 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        self.process = nil
        Self.open[ObjectIdentifier(self)] = nil
    }

    /// When Aura quits, so none is left holding the profile.
    static func closeAll() async {
        for window in Array(open.values) { await window.close() }
    }

    /// A browser will not open its extensions page on being started, so the window says how.
    private static func steps(for browser: WebBrowser) -> String {
        """
        <!doctype html><meta charset="utf-8"><title>Add Aura's extension</title>
        <body style="font:18px -apple-system;margin:0 auto;max-width:38em;padding:3em 1.5em;line-height:1.6">
        <h1>Add Aura's extension to this browser</h1>
        <p>This window uses Aura's own profile, apart from your everyday browsing. Do this <b>here</b>:</p>
        <ol>
        <li>Type <b><code>chrome://extensions</code></b> in the address bar and press Return.</li>
        <li>Turn on <b>Developer mode</b>, at the top right.</li>
        <li>In Aura, press <b>Show Extension Folder</b>, and drag that folder onto the page.</li>
        <li>When <b>Aura</b> is listed, press <b>Done</b> in Aura.</li>
        </ol>
        """
    }
}
