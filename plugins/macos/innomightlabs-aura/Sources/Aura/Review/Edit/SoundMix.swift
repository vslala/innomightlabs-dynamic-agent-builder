import CoreMedia
import Foundation

/// A sound placed on the video: from the library or the person's own file, copied into the
/// recording so it travels with it.
struct SoundEffect: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    /// Session time it starts.
    var at: TimeInterval
    /// What it is in the library.
    var name: String
    /// Its copy in the recording's effects folder. Empty until Aura has made it.
    var file: String
    var duration: TimeInterval
    var gain: Double

    init(id: UUID = UUID(), at: TimeInterval, name: String, file: String = "", duration: TimeInterval = 0, gain: Double = 1) {
        self.id = id
        self.at = at
        self.name = name
        self.file = file
        self.duration = duration
        self.gain = gain
    }

    var isDraft: Bool { file.isEmpty }
    var end: TimeInterval { at + duration }

    private enum CodingKeys: String, CodingKey { case id, at, name, file, duration, gain }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        at = try container.decode(TimeInterval.self, forKey: .at)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        file = try container.decodeIfPresent(String.self, forKey: .file) ?? ""
        duration = try container.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        gain = try container.decodeIfPresent(Double.self, forKey: .gain) ?? 1
    }
}

/// A change to one lane's level over a stretch of the recording: the mix presets.
struct VolumeRange: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        /// Held at `gain` between the two times, easing in and out. Zero mutes.
        case level
        case fadeIn = "fade_in"
        case fadeOut = "fade_out"
    }

    var id: UUID
    var lane: AudioLane
    var span: TimeSpan
    var kind: Kind
    var gain: Double

    init(id: UUID = UUID(), lane: AudioLane, span: TimeSpan, kind: Kind = .level, gain: Double = 0.3) {
        self.id = id
        self.lane = lane
        self.span = span
        self.kind = kind
        self.gain = gain
    }
}

/// How loud a track is at every moment, from its level keyframes, its ranges and the voice it
/// makes way for. Pure, on the composition's clock.
enum VolumeEnvelope {
    /// One stretch of the curve: from one level to another.
    struct Ramp: Equatable, Sendable {
        let start: TimeInterval
        let end: TimeInterval
        let from: Double
        let to: Double
    }

    struct Change: Equatable, Sendable {
        var span: TimeSpan
        var kind: VolumeRange.Kind = .level
        var gain: Double
        /// How long it takes to reach the level and to come back.
        var ease: TimeInterval = 0.25
    }

    /// What a lane drops to while someone is speaking, and how quickly.
    static let duckedGain = 0.25
    static let duckEase = 0.3
    /// A step is drawn as a ramp this short.
    private static let step = 0.001

    static func ducking(_ spoken: [TimeSpan]) -> [Change] {
        merged(spoken, closerThan: 2 * duckEase).map { Change(span: $0, gain: duckedGain, ease: duckEase) }
    }

    /// - Parameter keyframes: step levels in time order, the first in force from the start.
    /// - Returns: ramps covering `0..<duration`.
    static func ramps(
        keyframes: [(at: TimeInterval, gain: Double)], changes: [Change], duration: TimeInterval
    ) -> [Ramp] {
        guard duration > 0 else { return [] }
        func level(_ time: TimeInterval) -> Double {
            let base = keyframes.last { $0.at <= time }?.gain ?? keyframes.first?.gain ?? 1
            return changes.reduce(base) { $0 * factor($1, at: time) }
        }

        var times: Set<TimeInterval> = [0, duration]
        for keyframe in keyframes where keyframe.at > 0 { times.formUnion([keyframe.at - step, keyframe.at]) }
        for change in changes {
            let (start, end) = (change.span.start, change.span.end)
            switch change.kind {
            case .level: times.formUnion([start - max(change.ease, step), start, end, end + max(change.ease, step)])
            case .fadeIn: times.formUnion([start - step, start, end])
            case .fadeOut: times.formUnion([start, end, end + step])
            }
        }
        let ordered = times.filter { $0 >= 0 && $0 <= duration }.sorted()
        return zip(ordered, ordered.dropFirst()).compactMap { start, end in
            end - start > step / 2 ? Ramp(start: start, end: end, from: level(start), to: level(end)) : nil
        }
    }

    private static func factor(_ change: Change, at time: TimeInterval) -> Double {
        let (start, end) = (change.span.start, change.span.end)
        let ease = max(change.ease, step)
        switch change.kind {
        case .level:
            if time <= start - ease || time >= end + ease { return 1 }
            if time < start { return 1 + (change.gain - 1) * (time - (start - ease)) / ease }
            if time <= end { return change.gain }
            return change.gain + (1 - change.gain) * (time - end) / ease
        case .fadeIn:
            if time < start { return time > start - step ? 0 : 1 }
            return time >= end ? 1 : (time - start) / max(end - start, step)
        case .fadeOut:
            if time <= start || time > end { return 1 }
            return 1 - (time - start) / max(end - start, step)
        }
    }

    static func merged(_ spans: [TimeSpan], closerThan gap: TimeInterval = 0) -> [TimeSpan] {
        spans.filter { !$0.isEmpty }.sorted { $0.start < $1.start }.reduce(into: []) { result, span in
            if let last = result.last, span.start - last.end <= gap {
                result[result.count - 1] = TimeSpan(start: last.start, end: max(last.end, span.end))
            } else {
                result.append(span)
            }
        }
    }
}
