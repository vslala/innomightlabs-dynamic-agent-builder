import SwiftUI

struct MenuBarContentView: View {
    @ObservedObject var controller: RecordingController
    let settingsWindow: SettingsWindowPresenter
    let studio: StudioWindowPresenter

    /// Enumerated once when the menu opens rather than on every body pass — reading it
    /// twice per pass meant a directory scan per redraw on the main thread.
    @State private var recentSessions: [SessionFolder] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let lastError = controller.lastError {
                HStack {
                    Text(lastError.localizedDescription)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                    Button("Dismiss") { controller.lastError = nil }
                        .font(.caption)
                }
            }

            Button("Open Studio") { studio.open() }
                .buttonStyle(.borderedProminent)

            switch controller.state {
            case .idle:
                RecordingStartView { request in Task { await controller.start(request) } }

            case .starting:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Starting…")
                }

            case .recording, .paused:
                recordingContent

            case .stopping:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Saving…")
                }
            }

            Divider()

            if !recentSessions.isEmpty {
                Menu("Open Recording") {
                    ForEach(recentSessions, id: \.id) { session in
                        Button(ReviewViewModel.title(of: session)) { studio.open(recording: session) }
                    }
                }
            }

            Button("Settings…") { settingsWindow.open() }

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
        }
        .padding(12)
        .frame(width: 300)
        .task {
            recentSessions = Array(studio.model.ownRecordings.prefix(15))
        }
    }

    // MARK: - Recording

    private var recordingContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(controller.state == .recording ? "Recording" : "Paused")
                .font(.headline)
            if let profile = controller.currentProfile {
                Text(profile.enabledKinds.map(\.title).joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // Only while actively recording: a source added mid-pause would need a
            // `PauseClock` seeded already-paused, which switching while paused is deferred
            // rather than getting subtly wrong. See the Phase 7 design doc.
            if controller.state == .recording {
                Picker("Preset", selection: presetBinding) {
                    ForEach(RecordingPreset.allCases) { preset in
                        Text(preset.title).tag(Optional(preset))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .font(.caption)
            }
            HStack {
                if controller.state == .recording {
                    Button("Pause") { controller.pause() }
                } else {
                    Button("Resume") { controller.resume() }
                }
                Button("Stop") {
                    Task { await controller.stop() }
                }
            }
        }
    }

    /// `nil` when the live profile matches no preset ("Custom"). Picking a preset from there
    /// moves the recording onto it; there is no UI for moving back to an arbitrary Custom
    /// profile mid-take, matching the picker showing presets only in `RecordingProfileView`.
    private var presetBinding: Binding<RecordingPreset?> {
        Binding(
            get: { controller.currentProfile.flatMap(RecordingPreset.matching) },
            set: { preset in
                guard let preset else { return }
                Task { await controller.switchProfile(to: preset.profile) }
            }
        )
    }
}
