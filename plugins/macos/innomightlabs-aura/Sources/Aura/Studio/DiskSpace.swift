import Foundation

/// A video is large, and running out of room half way through loses the work of writing it. So
/// room is checked before starting.
enum DiskSpace {
    /// Roughly what a second of 4K costs: the take and its rendered copy.
    static let bytesPerFilmedSecond: Int64 = 8_000_000
    static let bytesPerExportedSecond: Int64 = 5_000_000
    private static let margin: Int64 = 500_000_000

    struct Full: LocalizedError {
        var needed: Int64
        var free: Int64

        var errorDescription: String? {
            let format = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            return "Not enough room on this Mac: about \(format(needed)) is needed and \(format(free)) is free. "
                + "Ask them to free some space, then try again."
        }
    }

    static func require(seconds: TimeInterval, at rate: Int64, on volume: URL, free: Int64? = nil) throws {
        let needed = Int64(max(0, seconds)) * rate + margin
        let available = free ?? (try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        if let available, available < needed { throw Full(needed: needed, free: available) }
    }
}
