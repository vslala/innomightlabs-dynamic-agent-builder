import CoreGraphics
import Foundation

/// Where the page sits in the recorded picture, in top-left-origin pixels. Persisted alongside the
/// take; pointer events remain CSS pixels and are mapped only at the rendering edge.
struct BrowserViewportMetadata: Codable, Equatable, Sendable {
    let viewportRect: CGRect
    let viewport: BrowserViewportMetrics
    let frameSize: CGSize
    let pixelsPerCSSPixel: Double

    func windowPoint(forCSSPoint point: CGPoint) -> CGPoint {
        CGPoint(x: viewportRect.minX + point.x * pixelsPerCSSPixel,
                y: viewportRect.minY + point.y * pixelsPerCSSPixel)
    }

    func windowRect(forCSSRect rect: BrowserRect) -> CGRect {
        CGRect(x: viewportRect.minX + rect.x * pixelsPerCSSPixel,
               y: viewportRect.minY + rect.y * pixelsPerCSSPixel,
               width: rect.width * pixelsPerCSSPixel, height: rect.height * pixelsPerCSSPixel)
    }
}
