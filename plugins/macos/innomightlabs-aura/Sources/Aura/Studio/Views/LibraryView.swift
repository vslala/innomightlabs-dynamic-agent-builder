import AppKit
import SwiftUI

/// Everything saved from every video, to look through and cast in this one.
struct LibraryView: View {
    @ObservedObject var session: ProjectSession
    @State private var kind: AssetKind?
    @State private var query = ""
    @State private var assets: [LibraryAsset] = []
    @State private var removing: LibraryAsset?

    private var shown: [LibraryAsset] {
        let words = query.lowercased().split(separator: " ")
        return assets.filter { asset in
            (kind == nil || asset.kind == kind)
                && words.allSatisfy { "\(asset.name) \(asset.description) \(asset.project ?? "")".lowercased().contains($0) }
        }
    }

    var body: some View {
        VStack(spacing: AuraTheme.Space.sm) {
            HStack(spacing: AuraTheme.Space.sm) {
                Picker("Kind", selection: $kind) {
                    Text("All").tag(AssetKind?.none)
                    ForEach(AssetKind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(AssetKind?.some($0)) }
                }
                .labelsHidden()
                .fixedSize()
                TextField("Search", text: $query).textFieldStyle(.roundedBorder)
            }
            .padding([.horizontal, .top], AuraTheme.Space.sm)
            PanelScroll(isEmpty: shown.isEmpty, emptyMessage: "Characters, sets and moves made for your videos are kept here.") {
                ForEach(shown, id: \.identity) { row($0) }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: session.libraryRevision) { reload() }
        .confirmationDialog(
            "Delete \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
        ) {
            Button("Delete all its versions", role: .destructive) {
                if let removing { try? session.assets.delete(removing.kind, name: removing.name) }
                reload()
            }
        } message: {
            Text("Videos already filmed are not changed.")
        }
    }

    private func reload() { assets = session.assets.latest() }

    private func row(_ asset: LibraryAsset) -> some View {
        HStack(alignment: .top, spacing: AuraTheme.Space.sm) {
            picture(asset)
            VStack(alignment: .leading, spacing: 3) {
                Text(asset.name).font(.system(size: 13, weight: .semibold))
                Text("\(asset.kind.rawValue.capitalized) · version \(asset.version)\(asset.project.map { " · \($0)" } ?? "")")
                    .font(.system(size: 10))
                    .foregroundStyle(AuraTheme.textTertiary)
                    .lineLimit(1)
                Text(asset.description)
                    .font(.system(size: 11))
                    .foregroundStyle(AuraTheme.textSecondary)
                    .lineLimit(3)
                Button("Use in this video") {
                    session.mention("the \(asset.kind.rawValue) \(asset.name) from the library")
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(AuraTheme.Space.sm)
        .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
        .contextMenu {
            if let thumbnail = asset.thumbnail {
                Button("Open picture") { NSWorkspace.shared.open(thumbnail) }
                RevealButton(file: thumbnail)
            }
            if asset.thumbnail != nil || asset.project != nil {
                Button("Delete…", role: .destructive) { removing = asset }
            }
        }
    }

    @ViewBuilder private func picture(_ asset: LibraryAsset) -> some View {
        if let image = asset.thumbnail.flatMap({ NSImage(contentsOf: $0) }) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 96, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: AuraTheme.Radius.md))
        } else {
            Image(systemName: asset.kind.symbol)
                .font(.system(size: 22))
                .foregroundStyle(AuraTheme.textTertiary)
                .frame(width: 96, height: 72)
        }
    }
}

private extension LibraryAsset {
    var identity: String { "\(kind.rawValue)/\(reference)" }
}

private extension AssetKind {
    var symbol: String {
        switch self {
        case .character: "person.fill"
        case .motion: "figure.run"
        case .set: "photo"
        case .prop: "cube"
        case .sprite: "sparkles"
        case .combo: "rectangle.stack"
        }
    }
}
