import SwiftUI
import UniformTypeIdentifiers

/// Settings ▸ Voice: get the model, add your voice, pick a style, and try it.
struct VoiceSettingsPage: View {
    @ObservedObject var model: VoiceStudioViewModel
    @ObservedObject var installer: SpeechEngineInstaller

    @State private var isChoosingFile = false
    @State private var isConfirmingDelete = false
    @State private var isConfirmingRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.md) {
            VStack(alignment: .leading, spacing: AuraTheme.Space.xs) {
                Text("Voice Studio")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(AuraTheme.textPrimary)
                detail("""
                Narrate your videos in your own voice. Your recording and everything you type \
                stay on this Mac.
                """)
            }

            if installer.isReady {
                voice
            } else {
                setup
            }

            // The Mac's voices use these too.
            PronunciationSettings()

            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Picks up samples a quit or a failure left unmade.
        .task(id: installer.isReady) {
            if installer.isReady, model.profile?.style == nil { await model.makeStyleSamples() }
        }
        .onDisappear { model.leave() }
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.audio]) { result in
            guard case .success(let file) = result else { return }
            Task {
                let scoped = file.startAccessingSecurityScopedResource()
                await model.upload(file)
                if scoped { file.stopAccessingSecurityScopedResource() }
            }
        }
    }

    // MARK: - Getting the model

    @ViewBuilder
    private var setup: some View {
        let megabytes = installer.bundle.totalBytes / 1_000_000
        card("Set up the voice model") {
            switch installer.state {
            case .off, .ready:
                detail("Voice Studio needs a model of about \(megabytes) MB, downloaded once from its publisher.")
                Button("Set Up…") { installer.beginEnabling() }
            case .awaitingLicence:
                detail("""
                The model is Chatterbox, published under the \(installer.bundle.licenceName). Use it \
                only with your own voice, or a voice you have permission to use. Never to pass off \
                words as someone else's.
                """)
                HStack(spacing: AuraTheme.Space.md) {
                    Link("Read the licence", destination: installer.bundle.licenceURL)
                    Link("Model page", destination: installer.bundle.modelCardURL)
                }
                .font(.system(size: 12))
                HStack {
                    Button("Agree and Download (\(megabytes) MB)") { installer.acceptLicence() }
                        .buttonStyle(.borderedProminent)
                    Button("Not Now") { installer.declineLicence() }
                }
            case .installing(let fraction):
                ProgressView(value: fraction)
                detail(String(format: "Downloading and checking… %.0f%%", fraction * 100))
                Button("Cancel") { installer.cancelInstall() }
            case .failed(let message):
                detail(message)
                Button("Try Again") { installer.retry() }
            }
        }
    }

    // MARK: - The voice

    @ViewBuilder
    private var voice: some View {
        if !model.candidates.isEmpty {
            chooseCandidate
        } else if model.profile == nil || model.isReplacing {
            addVoice
        } else {
            styles
            if model.profile?.style != nil {
                if model.hasLongSample { sampleLength }
                tryIt
            }
            manage
        }
    }

    private var addVoice: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.md) {
            card("Record your voice") {
                detail("Somewhere quiet, read this aloud as you would narrate a video:")
                Text("\(VoiceScript.passage)\n\n\(VoiceScript.consent)")
                    .font(.system(size: 14))
                    .foregroundStyle(AuraTheme.textPrimary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                switch model.activity {
                case .recording:
                    // Qualified: the editor has a `TimelineView` of its own.
                    SwiftUI.TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        ProgressView(value: model.microphoneLevel)
                            .tint(AuraTheme.accent)
                            .accessibilityLabel("Microphone level")
                    }
                    HStack {
                        Button("Done Reading") { Task { await model.finishRecording() } }
                            .buttonStyle(.borderedProminent)
                        Button("Cancel") { model.cancelRecording() }
                    }
                case .checkingSample:
                    progress("Checking your recording…")
                default:
                    Button("Start Recording") { Task { await model.startRecording() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.activity != .idle)
                    detail("Uses your Mac's default microphone.")
                }
            }

            card("Or upload a recording") {
                detail("""
                A voice memo, a video's audio or a whole podcast. Aura finds the parts with clear \
                speech and no music, and you pick the one that is you.
                """)
                Toggle("This is my voice, or I have the speaker's permission to copy it", isOn: $model.hasPermission)
                    .font(.system(size: 12))
                    .foregroundStyle(AuraTheme.textPrimary)
                switch model.activity {
                case .scanning(let fraction):
                    ProgressView(value: fraction)
                    HStack {
                        detail("Listening for clear speech…")
                        Spacer()
                        Button("Cancel") { model.cancelScan() }
                    }
                default:
                    Button("Choose File…") { isChoosingFile = true }
                        .disabled(!model.hasPermission || model.activity != .idle)
                }
            }

            if model.isReplacing {
                Button("Keep My Current Voice") { model.cancelReplacing() }
            }
        }
    }

    private var chooseCandidate: some View {
        card("Which part is you?") {
            detail("Play them, then use one where only you are speaking. That is what Aura learns from.")
            ForEach(model.candidates) { candidate in
                HStack(spacing: AuraTheme.Space.sm) {
                    playButton(.candidate(candidate.id), label: "Play part \(candidate.id + 1)") {
                        model.play(candidate)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(TimeFormatting.timecode(candidate.span.start)) to \(TimeFormatting.timecode(candidate.span.end))")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(AuraTheme.textPrimary)
                        if candidate.hasSeveralVoices { detail("May have more than one voice") }
                        if candidate.isNoisy { detail("Some background noise") }
                    }
                    Spacer()
                    Button("Use This") { Task { await model.choose(candidate) } }
                        .disabled(model.activity != .idle)
                }
            }
            if model.activity == .checkingSample {
                progress("Finding more of your speech…")
            } else {
                Button("None of These") { model.discardChoices() }
            }
        }
    }

    private var sampleLength: some View {
        card("Sample length") {
            detail("Aura found more of your speech in that file. Keep the longer sample only if it sounds more like you.")
            if let comparison = model.comparison {
                ForEach([false, true], id: \.self) { long in
                    HStack(spacing: AuraTheme.Space.sm) {
                        playButton(.length(long: long), label: long ? "Play the longer sample" : "Play the shorter sample") {
                            model.playLength(long: long)
                        }
                        Text(long ? "Longer sample" : "Shorter sample")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(AuraTheme.textPrimary)
                        detail("Learnt from \(Int(comparison.version(long: long).sampleDuration.rounded())) seconds of you")
                        Spacer()
                        choice(isInUse: model.profile?.usesLongSample == long) { model.useLongSample(long) }
                    }
                }
            } else if model.activity == .comparingLengths {
                progress("Speaking the same sentence with each…")
            } else {
                Button("Compare by Ear") { Task { await model.compareLengths() } }
                    .disabled(model.activity != .idle)
            }
        }
    }

    private var styles: some View {
        card(model.profile?.style == nil ? "Choose how you sound" : "Style") {
            if model.isSampleNoisy {
                detail("Your sample has some background noise, which the voice may copy. A quieter recording will sound better.")
            }
            ForEach(VoiceStyle.allCases) { style in
                HStack(spacing: AuraTheme.Space.sm) {
                    playButton(.style(style), label: "Play the \(style.title) sample") { model.play(style) }
                        .disabled(!model.hasSample(style) || model.activity != .idle)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(style.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AuraTheme.textPrimary)
                        detail(style.summary)
                    }
                    Spacer()
                    choice(isInUse: model.profile?.style == style) { model.choose(style) }
                        .disabled(!model.hasSample(style))
                }
            }
            if case .makingSamples(let done) = model.activity {
                progress("Making sample \(done + 1) of \(VoiceStyle.allCases.count)… The first takes longest.")
            } else if !VoiceStyle.allCases.allSatisfy(model.hasSample) {
                Button("Make the Samples") { Task { await model.makeStyleSamples() } }
                    .disabled(model.activity != .idle)
            }
        }
    }

    private var tryIt: some View {
        card("Try your voice") {
            TextEditor(text: $model.script)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(AuraTheme.Space.xs)
                .frame(height: 96)
                .background(AuraTheme.background, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.sm))
                .accessibilityLabel("Script to speak")

            if case .makingAudio(let done, let count) = model.activity {
                ProgressView(value: Double(done), total: Double(count))
                HStack {
                    detail("Making sentence \(done + 1) of \(count)…")
                    Spacer()
                    Button("Cancel") { model.cancelAudio() }
                }
            } else {
                Button(model.narration == nil ? "Create Audio" : "Create Again") { model.makeAudio() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canMakeAudio)
            }

            if let narration = model.narration {
                player(narration)
            }
        }
    }

    private func player(_ narration: VoiceStudioViewModel.Narration) -> some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.xs) {
            Divider()
            HStack(spacing: AuraTheme.Space.sm) {
                playButton(.narration, label: "Play the narration", size: 30) { model.playNarration() }

                Text("Your narration · \(TimeFormatting.timecode(narration.duration))")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AuraTheme.textPrimary)
                Spacer()
                Button("Save Audio…") { saveAudio() }
            }
            if model.isNarrationOutdated {
                detail("The script has changed since this was made. Create it again to hear the changes.")
            }
        }
    }

    private var manage: some View {
        HStack {
            Button("Replace Voice…") { model.beginReplacing() }
            Button("Delete Voice…", role: .destructive) { isConfirmingDelete = true }
            Spacer()
            Button("Remove Model…", role: .destructive) { isConfirmingRemoval = true }
        }
        .disabled(model.activity != .idle)
        .confirmationDialog("Delete your voice?", isPresented: $isConfirmingDelete) {
            Button("Delete", role: .destructive) { model.deleteVoice() }
        } message: {
            Text("Your voice sample and its styles are removed from this Mac. Audio you saved is kept.")
        }
        .confirmationDialog("Remove the voice model?", isPresented: $isConfirmingRemoval) {
            Button("Remove", role: .destructive) { model.removeModel() }
        } message: {
            Text("This frees about \(installer.bundle.totalBytes / 1_000_000) MB. Your voice sample is kept.")
        }
    }

    // MARK: - Pieces

    private func saveAudio() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Audio]
        panel.nameFieldStringValue = "Narration.m4a"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        model.save(to: destination)
    }

    /// Plays something, or stops it if it is what's playing.
    private func playButton(
        _ kind: VoiceStudioViewModel.Playing,
        label: String,
        size: CGFloat = 22,
        play: @escaping () -> Void
    ) -> some View {
        let isPlaying = model.playing == kind
        return Button {
            isPlaying ? model.stopPlaying() : play()
        } label: {
            Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill")
                .font(.system(size: size))
        }
        .buttonStyle(.plain)
        .foregroundStyle(AuraTheme.accent)
        .accessibilityLabel(isPlaying ? "Stop" : label)
    }

    @ViewBuilder
    private func choice(isInUse: Bool, use: @escaping () -> Void) -> some View {
        if isInUse {
            Label("In use", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.green)
        } else {
            Button("Use This", action: use)
        }
    }

    private func card(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AuraTheme.textPrimary)
            content()
        }
        .padding(AuraTheme.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: AuraTheme.Space.sm) {
            ProgressView().controlSize(.small)
            detail(text)
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(AuraTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
