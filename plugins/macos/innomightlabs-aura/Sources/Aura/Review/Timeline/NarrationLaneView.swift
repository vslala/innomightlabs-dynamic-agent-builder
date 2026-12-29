import SwiftUI

/// The spoken lines, over the voice waveform. Clicking one rewrites it, spoken again in the same
/// voice; dragging it moves it.
struct NarrationLaneView: View {
    @ObservedObject var viewModel: ReviewViewModel
    let window: StampSpan<Source>
    let width: CGFloat

    /// A strip along the top, so the waveform below still takes clicks and selections.
    private static let height: CGFloat = 20

    @State private var editing: NarrationLine?
    @State private var draft = ""
    /// Where a line being dragged is, before the move is made.
    @State private var dragging: (id: UUID, at: TimeInterval)?

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Only those in view: the rest would be drawn over the ones at the edges.
            ForEach(viewModel.store?.document.narration.filter {
                $0.end > window.start.seconds && $0.at < window.end.seconds || $0.id == dragging?.id
            } ?? []) { line in
                block(line)
            }
        }
        .frame(width: width, height: Self.height, alignment: .topLeading)
        .clipped()
    }

    private func block(_ line: NarrationLine) -> some View {
        let at = dragging?.id == line.id ? dragging!.at : line.at
        // Not `fraction(of:)`, which holds a line that began before the window at its left edge.
        let scale = width / max(window.duration, 0.001)
        let start = (at - window.start.seconds) * scale
        let length = line.duration * scale
        return Text(line.text)
            .font(.system(size: 10))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(width: max(4, length - 1), height: Self.height, alignment: .leading)
            .background(AuraTheme.accentFill(), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .help(line.text + " — drag to move, click to rewrite")
            .onTapGesture {
                draft = line.text
                editing = line
            }
            .highPriorityGesture(move(line))
            .popover(isPresented: Binding(
                get: { editing?.id == line.id }, set: { if !$0 { editing = nil } }
            )) { editor(line) }
            .offset(x: start)
    }

    private func move(_ line: NarrationLine) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard width > 0, let document = viewModel.store?.document else { return }
                let wanted = line.at + Double(value.translation.width / width) * window.duration
                dragging = (line.id, NarrationLayout.start(
                    dragging: line, to: wanted, among: document.narration,
                    recordingDuration: document.recordingDuration))
            }
            .onEnded { _ in
                defer { dragging = nil }
                guard let dragging, dragging.at != line.at else { return }
                var moved = line
                moved.at = dragging.at
                viewModel.apply(.setNarration(moved))
            }
    }

    private func editor(_ line: NarrationLine) -> some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            Text("Narration").font(.system(size: 13, weight: .semibold))
            TextEditor(text: $draft)
                .font(.system(size: 13))
                .frame(width: 360, height: 90)
            Text("A longer line pauses the picture until it finishes.")
                .font(.system(size: 11))
                .foregroundStyle(AuraTheme.textTertiary)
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
