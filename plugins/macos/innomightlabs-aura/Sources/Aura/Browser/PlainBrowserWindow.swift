import AppKit

/// A window for the person to use, with nothing driving it.
@MainActor
protocol PlainWindow: AnyObject {
    func open(_ url: URL) throws
    func close() async
}

/// The person's browser with Aura's profile and no automation, for a sign-in or anything else
/// only they can do. Sites treat it as any other window, because it is one. What they sign into
/// stays in the profile for Aura to use afterwards.
@MainActor
final class PlainBrowserWindow: PlainWindow {
    private let browser: WebBrowser
    private var process: Process?
    private static var open: [ObjectIdentifier: PlainBrowserWindow] = [:]

    init(browser: WebBrowser) {
        self.browser = browser
    }

    func open(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: browser.profile, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let process = Process()
        process.executableURL = browser.executable
        process.arguments = [
            "--user-data-dir=\(browser.profile.path)", "--no-first-run", "--no-default-browser-check", url.absoluteString,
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

    /// Asks the browser to quit, which saves what was signed into, and waits for it.
    func close() async {
        guard let process else { return }
        if process.isRunning { process.terminate() }
        for _ in 0..<100 where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        self.process = nil
        Self.open[ObjectIdentifier(self)] = nil
        NSApp?.activate()
    }

    /// When Aura quits, so none is left holding the profile.
    static func closeAll() async {
        for window in Array(open.values) { await window.close() }
    }
}
