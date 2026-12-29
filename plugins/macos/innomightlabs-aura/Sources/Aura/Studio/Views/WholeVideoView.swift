import AVFoundation
import AVKit
import SwiftUI

/// Every scene end to end: the preview, and a timeline of the scenes and what is said in them.
struct WholeVideoView: View {
    @ObservedObject var session: ProjectSession

    private struct Preview {
        struct Part: Identifiable {
            let id: String
            let title: String
            let start: TimeInterval
            let duration: TimeInterval
            let speech: [VideoStitcher.Cue]
        }

        let player: AVPlayer
        let parts: [Part]
        var duration: TimeInterval { parts.reduce(0) { $0 + $1.duration } }
    }

    @State private var preview: Preview?
    @State private var status: String?
    @State private var playhead: TimeInterval = 0

    /// Changes when the video would: a scene added, moved, re-recorded or rendered again.
    private var revision: [String] {
        session.scenes.map { "\($0.id) \($0.take?.file ?? "") \($0.take?.renderedAt?.timeIntervalSince1970 ?? 0)" }
    }

    var body: some View {
        Group {
            if let preview {
                HSplitView {
                    PlayerView(player: preview.player)
                        .padding(AuraTheme.Space.sm)
                        .frame(minWidth: 380, idealWidth: 760, maxWidth: .infinity, maxHeight: .infinity)
                    timeline(preview)
                        .frame(minWidth: 560, idealWidth: 1500, maxWidth: .infinity, maxHeight: .infinity)
                        .background(AuraTheme.surface)
                }
            } else if let status {
                Text(status)
                    .font(.system(size: 12))
                    .foregroundStyle(AuraTheme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: revision) { await load() }
        .onDisappear { preview?.player.pause() }
    }

    private func load() async {
        preview?.player.pause()
        do {
            let before = revision
            try await session.video.renderOutdated { status = $0 }
            session.refreshScenes()
            // Rendering changed the video, which starts this over with the new files.
            guard revision == before else { return }
            let files = session.video.files()
            guard !files.isEmpty else {
                preview = nil
                status = "No scene has been recorded yet."
                return
            }
            let joined = try await VideoStitcher.join(files.map(\.1))
            var start = 0.0
            let parts = zip(files, joined.durations).map { file, duration in
                let (scene, video) = file
                let subtitles = try? String(contentsOf: video.deletingPathExtension().appendingPathExtension("srt"), encoding: .utf8)
                defer { start += duration.seconds }
                return Preview.Part(
                    id: scene.id, title: "\(scene.order). \(scene.name)", start: start, duration: duration.seconds,
                    speech: VideoStitcher.cues(subtitles ?? "")
                )
            }
            let item = AVPlayerItem(asset: joined.composition)
            item.videoComposition = joined.scaling
            preview = Preview(player: AVPlayer(playerItem: item), parts: parts)
            status = nil
        } catch is CancellationError {
            return
        } catch {
            preview = nil
            status = error.localizedDescription
        }
    }

    private func timeline(_ preview: Preview) -> some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.sm) {
            Text("\(TimeFormatting.timecode(playhead)) / \(TimeFormatting.timecode(preview.duration))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(AuraTheme.textSecondary)
            GeometryReader { geometry in
                let scale = geometry.size.width / max(preview.duration, 0.001)
                ZStack(alignment: .topLeading) {
                    ForEach(preview.parts) { part in
                        Button { seek(preview, to: part.start) } label: {
                            block(part.title, width: part.duration * scale, height: 56, fill: AuraTheme.accentFill())
                        }
                        .buttonStyle(.plain)
                        .simultaneousGesture(TapGesture(count: 2).onEnded { session.selectedScene = part.id })
                        .help("Click to play from here; double-click to edit this scene")
                        .offset(x: part.start * scale)

                        ForEach(Array(part.speech.enumerated()), id: \.offset) { _, cue in
                            Button { seek(preview, to: part.start + cue.start) } label: {
                                block(cue.text, width: (cue.end - cue.start) * scale, height: 56,
                                      fill: AuraTheme.surfaceElevated)
                            }
                            .buttonStyle(.plain)
                            .help(cue.text)
                            .offset(x: (part.start + cue.start) * scale, y: 64)
                        }
                    }
                    Rectangle()
                        .fill(AuraTheme.accent)
                        .frame(width: 1.5)
                        .offset(x: playhead * scale)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 122)
            Text("Double-click a scene to edit its picture, zooms and speech.")
                .font(.system(size: 11))
                .foregroundStyle(AuraTheme.textTertiary)
            Spacer(minLength: 0)
        }
        .padding(AuraTheme.Space.md)
        .task(id: ObjectIdentifier(preview.player)) {
            while !Task.isCancelled {
                playhead = preview.player.currentTime().seconds
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func block(_ text: String, width: CGFloat, height: CGFloat, fill: some ShapeStyle) -> some View {
        Text(text)
            .font(.system(size: 11))
            .lineLimit(3)
            .padding(5)
            .frame(width: max(2, width - 2), height: height, alignment: .topLeading)
            .background(fill, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
            .clipped()
            .contentShape(Rectangle())
    }

    private func seek(_ preview: Preview, to seconds: TimeInterval) {
        preview.player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        playhead = seconds
    }
}

/// AVKit's own view. SwiftUI's `VideoPlayer` aborts at run time building its class metadata
/// unless the AVKit framework is linked just so.
private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        view.player = player
    }
}
