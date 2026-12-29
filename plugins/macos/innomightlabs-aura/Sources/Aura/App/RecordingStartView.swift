import SwiftUI

/// Choosing what to record, and starting: the same in the menu bar and in the studio.
struct RecordingStartView: View {
    let start: (RecordingRequest) -> Void

    @StateObject private var setup = RecordingSetupViewModel()
    @StateObject private var screenPicker = ShareablePickerViewModel()
    @StateObject private var cameraPicker = CameraPickerViewModel()
    @StateObject private var microphonePicker = MicrophonePickerViewModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RecordingProfileView(
                setup: setup,
                screenPicker: screenPicker,
                cameraPicker: cameraPicker,
                microphonePicker: microphonePicker
            )

            if let reason = validationReason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button("Start Recording") { start(request) }
                .disabled(!request.isValid)
        }
        .task {
            // The screen picker is refreshed here regardless of whether the Screen row is
            // visible: a System Audio-only profile still needs `screenPicker.displays` for the
            // fallback filter target in `request`.
            await screenPicker.refresh()
            cameraPicker.refresh()
            microphonePicker.refresh()
        }
    }

    /// System audio still needs an `SCContentFilter`, so when Screen is off but System Audio
    /// is on, the primary display stands in for it — the stream attaches no `.screen` output,
    /// so nothing about *what* is recorded changes.
    private var request: RecordingRequest {
        RecordingRequest(
            profile: setup.profile,
            screenTarget: screenPicker.selectedTarget ?? screenPicker.displays.first.map(CaptureTarget.display),
            cameraDeviceID: cameraPicker.selectedDeviceID,
            microphoneDeviceID: microphonePicker.selectedDeviceID
        )
    }

    private var validationReason: String? {
        guard !request.isValid else { return nil }
        guard setup.profile.isRecordable else { return "Pick at least one thing to record." }
        return "Choose a display or window."
    }
}
