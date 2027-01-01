import AppKit

/// Owns the window, the recorder and the open recordings, which outlive every view, and opens the
/// studio when the app starts.
@MainActor
final class AuraAppDelegate: NSObject, NSApplicationDelegate {
    var recorder = RecordingController()
    /// One speech hub for every recording: the loaded voice model is large, and one is enough.
    let takes = TakeLibrary(speech: SpeechEngineHub(), wordTimer: WhisperWordTimer())
    private(set) lazy var settingsWindow = SettingsWindowPresenter(speech: takes.speech)
    private(set) lazy var studio = StudioWindowPresenter(takes: takes, recorder: recorder, settings: settingsWindow)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A test run hosts the app; it must not open windows or start agents.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        recorder.onSessionCompleted = { [studio] folder in studio.recorded(folder) }
        studio.open()
        openSessionFromEnvironment()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        studio.open()
        return false
    }

    /// How long agents and browsers get to close before Aura quits anyway.
    private static let quitDeadline = Duration.seconds(6)
    private var isQuitting = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await studio.shutdown()
            await ExtensionSetupWindow.closeAll()
            finishQuitting(sender)
        }
        // Their processes end with Aura's pipes, so not waiting for one loses nothing.
        Task {
            try? await Task.sleep(for: Self.quitDeadline)
            finishQuitting(sender)
        }
        return .terminateLater
    }

    private func finishQuitting(_ sender: NSApplication) {
        guard !isQuitting else { return }
        isQuitting = true
        takes.flush()
        sender.reply(toApplicationShouldTerminate: true)
    }

    /// `AURA_OPEN_SESSION` names a recording to show at launch, for development.
    private func openSessionFromEnvironment() {
        guard let value = ProcessInfo.processInfo.environment["AURA_OPEN_SESSION"], !value.isEmpty else { return }
        let url = value.hasPrefix("/")
            ? URL(fileURLWithPath: value)
            : SessionFolder.defaultBaseDirectory.appendingPathComponent(value, isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        studio.open(recording: SessionFolder.load(rootURL: url))
    }
}
