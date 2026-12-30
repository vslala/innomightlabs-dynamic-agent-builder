import AppKit
import AVFoundation

/// Moments of videos side by side, so an agent can look at what it made.
enum ContactSheet {
    struct Moment {
        var video: URL
        var time: TimeInterval
        var label: String
    }

    private static let cell = CGSize(width: 480, height: 270)
    private static let columns = 3

    static func jpeg(_ moments: [Moment]) async throws -> Data {
        let columns = min(Self.columns, moments.count)
        let rows = (moments.count + columns - 1) / columns
        let size = CGSize(width: cell.width * CGFloat(columns), height: cell.height * CGFloat(rows))
        guard columns > 0, let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        for (index, moment) in moments.enumerated() {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: moment.video))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = cell
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
            let image = try await generator.image(at: CMTime(seconds: moment.time, preferredTimescale: 600)).image
            // Quartz counts rows from the bottom.
            let origin = CGPoint(
                x: cell.width * CGFloat(index % columns), y: size.height - cell.height * CGFloat(index / columns + 1))
            context.draw(image, in: CGRect(origin: origin, size: cell))
            label(moment.label, at: origin, in: context)
        }
        guard let sheet = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: sheet).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    private static func label(_ text: String, at origin: CGPoint, in context: CGContext) {
        let string = NSAttributedString(string: " \(text) ", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor.white, .backgroundColor: NSColor.black.withAlphaComponent(0.7),
        ])
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        string.draw(at: CGPoint(x: origin.x + 4, y: origin.y + 4))
        NSGraphicsContext.current = previous
    }
}
