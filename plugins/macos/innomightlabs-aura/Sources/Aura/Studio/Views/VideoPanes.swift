import AppKit
import SwiftUI

/// The video as it stands, or the agent's browser while the person has it.
struct PreviewPane: View {
    @ObservedObject var session: ProjectSession
    let openSettings: (SettingsPage) -> Void

    var body: some View {
        Group {
            if case .takeOver(let handOver) = session.toolbox.request, let screen = handOver.screen {
                BrowserScreenView(screen: screen, handOver: handOver)
            } else if let review = session.review {
                WhenReady(review: review) { Preview(review: review, openSettings: openSettings) }
                    .id(ObjectIdentifier(review))
            } else {
                VideoPlaceholder(session: session)
            }
        }
        .background(AuraTheme.background)
    }

    private struct Preview: View {
        @ObservedObject var review: ReviewViewModel
        let openSettings: (SettingsPage) -> Void

        var body: some View {
            VStack(spacing: 0) {
                Group {
                    if review.hasVideo {
                        PreviewStageView(viewModel: review)
                    } else {
                        AudioStageView(viewModel: review)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: AuraTheme.Radius.lg))
                PreviewScrubBar(viewModel: review).padding(.horizontal, AuraTheme.Space.xs)
                PreviewControlsView(viewModel: review) { NSApp.keyWindow?.toggleFullScreen(nil) }
            }
            .padding(AuraTheme.Space.sm)
            .reviewFeedback(review) { openSettings(.voice) }
            .overlay {
                if review.isCommandPaletteOpen {
                    CommandPaletteView(viewModel: review, onOpenSettings: { openSettings(.agent) })
                }
            }
            .onDisappear { review.pause() }
        }
    }
}

/// The editor's timeline on the whole video, with its scenes above it.
struct TimelinePane: View {
    @ObservedObject var session: ProjectSession

    var body: some View {
        VStack(spacing: 0) {
            if let review = session.review {
                SceneStrip(session: session, review: review)
                WhenReady(review: review) {
                    ScrollView(.vertical) {
                        TimelineView(viewModel: review).frame(minHeight: 230)
                    }
                }
                .id(ObjectIdentifier(review))
            } else {
                Text("The timeline appears once there is a scene.")
                    .font(.system(size: 12))
                    .foregroundStyle(AuraTheme.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AuraTheme.surface)
    }
}

/// Shows `content` once a recording has been read.
struct WhenReady<Content: View>: View {
    @ObservedObject var review: ReviewViewModel
    @ViewBuilder let content: () -> Content

    var body: some View {
        switch review.state {
        case .loading:
            ProgressView("Opening…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            Text(message).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            content()
        }
    }
}

private struct VideoPlaceholder: View {
    @ObservedObject var session: ProjectSession

    var body: some View {
        Text(message)
            .font(.system(size: 13))
            .foregroundStyle(AuraTheme.textTertiary)
            .multilineTextAlignment(.center)
            .padding(AuraTheme.Space.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var message: String {
        if let problem = session.timelineProblem { return problem }
        if session.importing || session.scenes.contains(where: { $0.take != nil }) { return "Putting the video together…" }
        return "Press Record, or say in Chat what the agent should show."
    }
}

/// Each scene by name; one click goes to it.
private struct SceneStrip: View {
    @ObservedObject var session: ProjectSession
    @ObservedObject var review: ReviewViewModel

    var body: some View {
        let current = session.timeline.places.first { $0.span.contains(review.playheadSourceTime) }?.scene
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(session.scenes.filter { $0.take != nil }) { scene in
                    Button { session.jump(to: scene) } label: {
                        Text("\(scene.order). \(scene.name)")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(current == scene.id ? AuraTheme.accentFill() : AuraTheme.surfaceElevated, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, AuraTheme.Space.md)
            .padding(.vertical, 6)
        }
    }
}
