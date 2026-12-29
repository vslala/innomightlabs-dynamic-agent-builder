import SwiftUI

/// The sound effects, where they play. Clicking one sets its level or removes it; dragging it
/// moves it.
struct EffectLaneView: View {
    @ObservedObject var viewModel: ReviewViewModel
    let window: StampSpan<Source>
    let width: CGFloat
    let height: CGFloat

    @State private var editing: UUID?
    /// Where an effect being dragged is, before the move is made.
    @State private var dragging: (id: UUID, at: TimeInterval)?

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: AuraTheme.Radius.sm).fill(AuraTheme.surfaceElevated)
            ForEach(viewModel.store?.document.effects.filter {
                $0.end > window.start.seconds && $0.at < window.end.seconds || $0.id == dragging?.id
            } ?? []) { effect in
                block(effect)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
    }

    private func block(_ effect: SoundEffect) -> some View {
        let scale = width / max(window.duration, 0.001)
        let at = dragging?.id == effect.id ? dragging!.at : effect.at
        return Text(effect.name)
            .font(.system(size: 10))
            .lineLimit(1)
            .padding(.horizontal, 5)
            // Wide enough to take hold of, however short the sound.
            .frame(width: max(28, effect.duration * scale - 1), height: height - 10, alignment: .leading)
            .background(AuraTheme.accentFill(0.3 + 0.5 * effect.gain), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .help("\(effect.name) — drag to move, click for its level")
            .onTapGesture { editing = effect.id }
            .highPriorityGesture(move(effect, scale: scale))
            .popover(isPresented: Binding(
                get: { editing == effect.id }, set: { if !$0 { editing = nil } }
            )) { editor(effect) }
            .offset(x: (at - window.start.seconds) * scale, y: 5)
    }

    private func move(_ effect: SoundEffect, scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard scale > 0 else { return }
                let wanted = effect.at + Double(value.translation.width / scale)
                dragging = (effect.id, min(max(0, wanted), viewModel.recordingDuration))
            }
            .onEnded { _ in
                defer { dragging = nil }
                guard let dragging else { return }
                var moved = effect
                moved.at = dragging.at
                viewModel.apply(.setEffect(moved))
            }
    }

    private func editor(_ effect: SoundEffect) -> some View {
        EffectEditor(effect: effect) { gain in
            var changed = effect
            changed.gain = gain
            viewModel.apply(.setEffect(changed))
        } remove: {
            viewModel.apply(.removeEffects(ids: [effect.id]))
            editing = nil
        }
    }
}

private struct EffectEditor: View {
    let effect: SoundEffect
    let setGain: (Double) -> Void
    let remove: () -> Void

    @State private var gain: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            Text(effect.name).font(.system(size: 13, weight: .semibold))
            HStack {
                Image(systemName: "speaker.wave.1")
                // Applied when let go, so a drag of the slider is one undo step.
                Slider(value: $gain, in: 0...1) { editing in
                    if !editing { setGain(gain) }
                }
                .frame(width: 180)
                Text("\(Int((gain * 100).rounded()))%").font(.system(size: 11, design: .monospaced))
            }
            Button("Remove", role: .destructive, action: remove)
        }
        .padding(AuraTheme.Space.md)
        .onAppear { gain = effect.gain }
    }
}

/// The volume changes over stretches of a lane. Clicking one removes it.
struct VolumeRangesView: View {
    @ObservedObject var viewModel: ReviewViewModel
    let lane: AudioLane
    let window: StampSpan<Source>
    let width: CGFloat

    var body: some View {
        let scale = width / max(window.duration, 0.001)
        ZStack(alignment: .topLeading) {
            ForEach(viewModel.store?.document.volumeRanges.filter { $0.lane == lane } ?? []) { range in
                Button { viewModel.apply(.removeVolumeRanges(ids: [range.id])) } label: {
                    Text(label(range))
                        .font(.system(size: 9, weight: .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .frame(width: max(14, range.span.duration * scale), height: 13, alignment: .leading)
                        .background(ReviewPalette.selection.opacity(0.45), in: RoundedRectangle(cornerRadius: 3))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(label(range)) — click to remove")
                .offset(x: (range.span.start - window.start.seconds) * scale)
            }
        }
        .frame(width: width, height: 13, alignment: .topLeading)
        .clipped()
    }

    private func label(_ range: VolumeRange) -> String {
        switch range.kind {
        case .level: range.gain == 0 ? "Muted" : "\(Int((range.gain * 100).rounded()))%"
        case .fadeIn: "Fade in"
        case .fadeOut: "Fade out"
        }
    }
}

/// The mix presets, for the current selection.
struct VolumePresetMenu: View {
    @ObservedObject var viewModel: ReviewViewModel
    let lane: AudioLane

    var body: some View {
        Button("Lower Selection to 30%") { viewModel.changeVolume(lane, kind: .level, gain: 0.3) }
        Button("Mute Selection") { viewModel.changeVolume(lane, kind: .level, gain: 0) }
        Button("Fade In Over Selection") { viewModel.changeVolume(lane, kind: .fadeIn) }
        Button("Fade Out Over Selection") { viewModel.changeVolume(lane, kind: .fadeOut) }
    }
}
