import AppKit
import Combine
import ImageIO

/// What the agent's browser shows right now, read from the picture it keeps writing, whether it is
/// exploring or filming.
@MainActor
final class LiveBrowser: ObservableObject {
    struct Page: Codable, Equatable, Sendable {
        var title: String
        var url: URL
    }

    @Published private(set) var picture: NSImage?
    /// What the tab is called and where it is.
    @Published private(set) var page: Page?
    /// Called when there starts or stops being a browser to show.
    var onOpenChange: (Bool) -> Void = { _ in }
    private let file: URL
    private var following: Task<Void, Never>?

    init(file: URL) {
        self.file = file
    }

    func follow() {
        guard following == nil else { return }
        following = Task { [weak self, file] in
            var seen: Date?
            while !Task.isCancelled {
                let changed = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
                if changed != seen {
                    seen = changed
                    // A filmed frame is 4K, too much to decode on the thread that draws the window.
                    let read = changed == nil ? nil : await Task.detached { Self.read(file) }.value
                    if changed == nil || read != nil {
                        let wasOpen = self?.picture != nil
                        self?.picture = read.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
                        if wasOpen != (read != nil) { self?.onOpenChange(read != nil) }
                    }
                }
                let described = (try? Data(contentsOf: Self.description(of: file)))
                    .flatMap { try? JSONDecoder().decode(Page.self, from: $0) }
                if self?.page != described { self?.page = described }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    private nonisolated static func description(of picture: URL) -> URL { picture.appendingPathExtension("json") }

    /// Removes what the browser wrote, once it is closed.
    nonisolated static func forget(_ picture: URL) {
        for file in [picture, description(of: picture)] { try? FileManager.default.removeItem(at: file) }
    }

    func stop() {
        following?.cancel()
        following = nil
    }

    private nonisolated static func read(_ file: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: file),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}
