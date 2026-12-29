import AVFoundation
import SwiftUI

/// Settings ▸ Voice: how to say words the voice gets wrong.
struct PronunciationSettings: View {
    @StateObject private var model = PronunciationModel()

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            Text("Pronunciation").font(.system(size: 14, weight: .semibold))
            Text("""
            Spell a word the way it sounds, such as “ay pee eye” for API. Captions keep the written word. \
            Other words in capitals are spelled out letter by letter. Record a scene again to hear a change in it.
            """)
            .font(.system(size: 12))
            .foregroundStyle(AuraTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

            ForEach(model.pronunciations.custom) { entry in
                row(entry) { model.set(entry.written, spoken: "") }
            }
            HStack {
                TextField("Written", text: $model.written).frame(width: 150)
                TextField("Say it as", text: $model.spoken)
                Button("Hear") { model.hear(model.spoken) }.disabled(model.spoken.isEmpty || model.isSpeaking)
                Button("Add") { model.add() }.disabled(model.written.isEmpty || model.spoken.isEmpty)
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit { model.add() }

            DisclosureGroup("Built in (\(Pronunciations.builtIn.count))") {
                VStack(spacing: 4) {
                    ForEach(Pronunciations.builtIn) { entry in row(entry, remove: nil) }
                }
                .padding(.top, AuraTheme.Space.xs)
            }
            .font(.system(size: 12))

            if model.isSpeaking { ProgressView().controlSize(.small) }
            if let problem = model.problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(.orange)
            }
        }
        .padding(AuraTheme.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
    }

    private func row(_ entry: Pronunciation, remove: (() -> Void)?) -> some View {
        HStack {
            Text(entry.written).frame(width: 150, alignment: .leading)
            Text(entry.spoken).foregroundStyle(AuraTheme.textSecondary)
            Spacer()
            Button { model.hear(entry.spoken) } label: { Image(systemName: "play.fill") }
                .disabled(model.isSpeaking)
                .accessibilityLabel("Hear \(entry.written)")
            // Changing a built-in one starts from its spelling.
            Button { model.written = entry.written; model.spoken = entry.spoken } label: { Image(systemName: "pencil") }
                .accessibilityLabel("Change \(entry.written)")
            if let remove {
                Button(action: remove) { Image(systemName: "trash") }.accessibilityLabel("Remove \(entry.written)")
            }
        }
        .font(.system(size: 12))
        .buttonStyle(.borderless)
    }
}

@MainActor
private final class PronunciationModel: ObservableObject {
    @Published var written = ""
    @Published var spoken = ""
    @Published private(set) var pronunciations: Pronunciations
    @Published private(set) var isSpeaking = false
    @Published private(set) var problem: String?

    private let store = PronunciationStore()
    private var player: AVAudioPlayer?

    init() {
        pronunciations = store.load()
    }

    func add() {
        guard !written.isEmpty, !spoken.isEmpty else { return }
        set(written, spoken: spoken)
        written = ""
        spoken = ""
    }

    func set(_ written: String, spoken: String) {
        do {
            try store.set(written, spoken: spoken)
            pronunciations = store.load()
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Says a spelling in a short sentence, in the voice that narrates videos.
    func hear(_ spelling: String) {
        isSpeaking = true
        problem = nil
        Task {
            defer { isSpeaking = false }
            do {
                let voice = try NarrationVoice.resolve()
                let samples = try await voice.synthesizer.synthesize(sentence: "Here is \(spelling).", voice: voice.sample)
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("aura-pronunciation.m4a")
                try? FileManager.default.removeItem(at: file)
                try SpeechAudioFile.writeAAC(samples, to: file)
                player = try AVAudioPlayer(contentsOf: file)
                player?.play()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
