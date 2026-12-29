import SwiftUI

extension View {
    /// What the editor needs to tell or ask the person: errors, progress and voice setup.
    func reviewFeedback(_ viewModel: ReviewViewModel, openVoiceSettings: @escaping () -> Void) -> some View {
        modifier(ReviewFeedback(viewModel: viewModel, openVoiceSettings: openVoiceSettings))
    }
}

private struct ReviewFeedback: ViewModifier {
    @ObservedObject var viewModel: ReviewViewModel
    let openVoiceSettings: () -> Void

    func body(content: Content) -> some View {
        content
            // Raised when a replacement is attempted before the feature is on.
            .onChange(of: viewModel.speechSetupRequested) { _, requested in
                guard requested else { return }
                viewModel.speechSetupRequested = false
                openVoiceSettings()
            }
            .sheet(item: $viewModel.pendingSpeech) { pending in
                SpeechConfirmationView(
                    pending: pending,
                    onProceed: { remember in
                        switch pending {
                        case .cameraWarning: viewModel.confirmCameraWarning(rememberChoice: remember)
                        case .longHold: viewModel.acceptLongHold()
                        }
                    },
                    onCancel: { viewModel.declinePendingSpeech() }
                )
            }
            .overlay(alignment: .top) { banners }
    }

    // MARK: - Banners

    private var banners: some View {
        VStack(spacing: AuraTheme.Space.sm) {
            if let message = viewModel.lastError {
                banner(message, tint: ReviewPalette.cut) { viewModel.lastError = nil }
            }
            // Distinct from the error banner on purpose: a notice reports something expected,
            // and colouring it red would make a benign event look like a failure.
            if let notice = viewModel.lastNotice {
                banner(notice, tint: AuraTheme.accent) { viewModel.lastNotice = nil }
            }
            if let fraction = viewModel.speakingFraction {
                speakingBanner(fraction)
            }
        }
        .padding(.top, AuraTheme.Space.sm)
        .padding(.horizontal, AuraTheme.Space.lg)
    }

    /// Shown while new speech is being made, which takes long enough to need a cancel button.
    private func speakingBanner(_ fraction: Double) -> some View {
        HStack(spacing: AuraTheme.Space.sm) {
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .frame(width: 120)
            Text("Speaking in your voice…")
                .font(.system(size: 12))
                .foregroundStyle(AuraTheme.textPrimary)
            Spacer(minLength: AuraTheme.Space.md)
            Button("Cancel") { viewModel.cancelSpeaking() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AuraTheme.textSecondary)
        }
        .padding(.horizontal, AuraTheme.Space.md)
        .padding(.vertical, AuraTheme.Space.sm + 2)
        .background {
            RoundedRectangle(cornerRadius: AuraTheme.Radius.md)
                .fill(AuraTheme.surfaceElevated)
                .overlay {
                    RoundedRectangle(cornerRadius: AuraTheme.Radius.md)
                        .stroke(AuraTheme.accent.opacity(0.35), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
        }
        .frame(maxWidth: 560)
    }

    private func banner(
        _ message: String,
        tint: Color,
        dismiss: @escaping () -> Void
    ) -> some View {
        HStack(spacing: AuraTheme.Space.sm) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(AuraTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: AuraTheme.Space.md)
            Button("Dismiss", action: dismiss)
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AuraTheme.textSecondary)
        }
        .padding(.horizontal, AuraTheme.Space.md)
        .padding(.vertical, AuraTheme.Space.sm + 2)
        .background {
            RoundedRectangle(cornerRadius: AuraTheme.Radius.md)
                .fill(AuraTheme.surfaceElevated)
                .overlay {
                    RoundedRectangle(cornerRadius: AuraTheme.Radius.md)
                        .stroke(tint.opacity(0.35), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
        }
        .frame(maxWidth: 560)
    }
}
