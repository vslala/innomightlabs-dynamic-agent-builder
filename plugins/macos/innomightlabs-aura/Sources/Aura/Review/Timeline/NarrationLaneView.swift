import SwiftUI

/// What is said, where it is said. Clicking a line rewrites it, spoken again in the same voice.
struct NarrationLaneView: View {
    @ObservedObject var viewModel: ReviewViewModel
    let window: StampSpan<Source>
    let width: CGFloat
    let height: CGFloat

    @State private var editing: NarrationLine?
    @State private var draft = ""

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(viewModel.store?.document.narration ?? []) { line in
                let start = window.fraction(of: Stamp<Source>(line.at)) * width
                let length = line.duration / max(window.duration, 0.001) * width
                Text(line.text)
                    .font(.system(size: 10))
                    .lineLimit(2)
                    .padding(.horizontal, 5)
                    .frame(width: max(4, length), height: height, alignment: .leading)
                    .background(AuraTheme.accentFill(), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                    .help(line.text)
                    .onTapGesture {
                        draft = line.text
                        editing = line
                    }
                    .popover(isPresented: Binding(
                        get: { editing?.id == line.id }, set: { if !$0 { editing = nil } }
                    )) { editor(line) }
                    .offset(x: start)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
    }

    private func editor(_ line: NarrationLine) -> some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            Text("Speech").font(.system(size: 13, weight: .semibold))
            TextEditor(text: $draft)
                .font(.system(size: 13))
                .frame(width: 360, height: 90)
            HStack {
                Button("Remove", role: .destructive) {
                    viewModel.apply(.removeNarration(ids: [line.id]))
                    editing = nil
                }
                Spacer()
                Button("Speak it") {
                    var changed = line
                    changed.text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    viewModel.speakNarration(changed)
                    editing = nil
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft == line.text)
            }
        }
        .padding(AuraTheme.Space.md)
    }
}
