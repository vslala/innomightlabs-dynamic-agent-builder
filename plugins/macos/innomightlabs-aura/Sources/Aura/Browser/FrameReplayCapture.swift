import Foundation

/// Films the hidden browser from its own frames, at 4K whatever the Mac's screen is.
struct FrameReplayCapture: ReplayCapturePreparing {
    /// Pixels per point: a 1440×810 page is drawn as 3840×2160.
    static let scale = 8.0 / 3

    static func pixelSize(of window: WindowSize) -> CGSize {
        CGSize(width: (Double(window.width) * scale).rounded(), height: (Double(window.height) * scale).rounded())
    }

    /// The whole picture is the page, so there is nothing to find.
    static func viewport(of window: WindowSize) -> BrowserViewportMetadata {
        let pixels = pixelSize(of: window)
        return BrowserViewportMetadata(
            viewportRect: CGRect(origin: .zero, size: pixels),
            viewport: BrowserViewportMetrics(
                width: Double(window.width), height: Double(window.height), devicePixelRatio: scale),
            frameSize: pixels, pixelsPerCSSPixel: scale)
    }

    func prepare(browser: any BrowserDriving, window: WindowSize) async throws -> ReplayCapture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-frames-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try await browser.startFrames(into: directory)
        return ReplayCapture(
            request: RecordingRequest(
                profile: RecordingProfile(tracks: [.screen]),
                browserFrames: BrowserFrames(directory: directory, pixelSize: Self.pixelSize(of: window))),
            viewport: Self.viewport(of: window))
    }
}
