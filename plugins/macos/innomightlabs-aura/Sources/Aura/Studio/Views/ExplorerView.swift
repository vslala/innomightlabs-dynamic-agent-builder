import AppKit
import SwiftUI

/// Projects, and the open one's folders as they are on disk: scenes, their scripts and videos.
struct ExplorerView: View {
    @ObservedObject var model: StudioModel
    let session: ProjectSession?
    let openSettings: () -> Void

    @State private var deleting: StudioProject?

    var body: some View {
        VStack(spacing: 0) {
            Button { model.createProject() } label: {
                Label("New Project", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut("n")
            .padding(AuraTheme.Space.sm)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.projects) { project in
                        ExplorerRow(
                            name: project.title, symbol: "film.stack",
                            isSelected: project.id == model.selectedID
                        ) { model.selectedID = project.id }
                        .contextMenu { Button("Delete Project…", role: .destructive) { deleting = project } }

                        if project.id == session?.project.id, let session {
                            ProjectFiles(session: session).padding(.leading, AuraTheme.Space.md)
                        }
                    }
                }
                .padding(.horizontal, AuraTheme.Space.sm)
            }

            Button(action: openSettings) {
                Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(AuraTheme.Space.md)
        }
        .background(AuraTheme.surface)
        .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        )) {
            Button("Delete Project", role: .destructive) { delete(recordingsToo: false) }
            Button("Delete Project and Recordings", role: .destructive) { delete(recordingsToo: true) }
        } message: {
            Text("The conversation, its videos and browser sign-ins are removed. The recordings it was made from "
                 + "stay in Movies/Aura unless you delete them too.")
        }
    }

    private func delete(recordingsToo: Bool) {
        if let deleting { model.delete(deleting.id, recordingsToo: recordingsToo) }
        deleting = nil
    }
}

private struct ProjectFiles: View {
    @ObservedObject var session: ProjectSession

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if session.scenes.isEmpty {
                Text("No scenes yet")
                    .font(.system(size: 12))
                    .foregroundStyle(AuraTheme.textTertiary)
                    .padding(.vertical, 4)
            } else {
                ExplorerFolder(name: "scenes") {
                    ForEach(session.scenes) { scene in
                        SceneFolder(session: session, scene: scene)
                    }
                }
            }
            files(session.store.attachments(session.project.id), in: "attachments")
            pages
            exports
        }
    }

    @ViewBuilder private func files(_ files: [URL], in folder: String) -> some View {
        if !files.isEmpty {
            ExplorerFolder(name: folder) {
                ForEach(files, id: \.self) { file in
                    ExplorerFile(file: file)
                }
            }
        }
    }

    @ViewBuilder private var pages: some View {
        let files = session.store.pages(session.project.id)
        if !files.isEmpty {
            ExplorerFolder(name: "pages") {
                ForEach(files, id: \.self) { file in
                    ExplorerFile(file: file)
                }
            }
        }
    }

    @ViewBuilder private var exports: some View {
        let files = session.store.exportedVideos(session.project.id)
        if !files.isEmpty {
            ExplorerFolder(name: "videos") {
                ForEach(files, id: \.self) { file in
                    ExplorerFile(file: file)
                }
            }
        }
    }
}

private struct SceneFolder: View {
    @ObservedObject var session: ProjectSession
    let scene: VideoScene

    var body: some View {
        ExplorerFolder(name: scene.folderName, isSelected: session.selectedScene == scene.id, select: {
            session.jump(to: scene)
        }) {
            ExplorerFolder(name: "scripts") {
                ExplorerRow(name: "script.md", symbol: "doc.text", isSelected: false) {
                    session.selectedScene = scene.id
                    session.tab = .scripts
                }
                .contextMenu { RevealButton(file: session.store.scriptURL(of: scene, in: session.project.id)) }
            }
            ExplorerFolder(name: "videos") {
                ForEach(Array(scene.takes.enumerated()), id: \.offset) { _, take in
                    if let file = session.store.video(of: take, scene: scene, in: session.project.id) {
                        ExplorerFile(file: file)
                    }
                }
            }
        }
    }
}

private struct ExplorerFolder<Content: View>: View {
    let name: String
    var isSelected = false
    var select: (() -> Void)?
    @ViewBuilder let content: Content

    @State private var isOpen = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                Button { isOpen.toggle() } label: {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 14, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AuraTheme.textTertiary)
                .accessibilityLabel(isOpen ? "Close \(name)" : "Open \(name)")
                ExplorerRow(name: name, symbol: "folder", isSelected: isSelected) {
                    if let select { select() } else { isOpen.toggle() }
                }
            }
            if isOpen {
                VStack(alignment: .leading, spacing: 2) { content }.padding(.leading, AuraTheme.Space.lg)
            }
        }
    }
}

/// A file on disk; a click opens it.
private struct ExplorerFile: View {
    let file: URL

    var body: some View {
        ExplorerRow(name: file.lastPathComponent, symbol: file.pathExtension == "mp4" ? "film" : "doc.richtext",
                    isSelected: false) {
            NSWorkspace.shared.open(file)
        }
        .contextMenu { RevealButton(file: file) }
    }
}

struct RevealButton: View {
    let file: URL

    var body: some View {
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }
}

private struct ExplorerRow: View {
    let name: String
    let symbol: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11)).frame(width: 15)
                Text(name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(isSelected ? AuraTheme.accentFill() : .clear, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
