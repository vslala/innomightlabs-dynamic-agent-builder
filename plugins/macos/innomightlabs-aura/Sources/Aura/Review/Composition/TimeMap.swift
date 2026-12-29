import CoreMedia
import Foundation

/// Maps between composition time (where the playhead is) and session/source time (where the
/// transcript, markers, and waveforms are). The two are the same only until something is cut.
///
/// Hand-rolled rather than read off `AVCompositionTrackSegment.timeMapping`, which is per
/// track — the mic's mute gaps are not the screen's — expresses source time including each
/// file's own edit-list offsets rather than the session clock, silently returns the *closest*
/// segment on a miss, and only exists on a built, non-Sendable composition.
///
/// All arithmetic is on `CMTime` at `Timeline.timescale` so boundaries compare exactly.
struct TimeMap: Equatable, Sendable {
    struct Segment: Equatable, Sendable {
        /// Half-open `[start, end)` on the composition timeline.
        let composition: CMTimeRange
        /// Half-open `[start, end)` on the session timeline. Zero-length for a hold.
        let source: CMTimeRange

        /// A stretch where one instant of the recording stays on screen while something else
        /// plays — new speech that runs longer than the words it replaced. The only segment
        /// whose two durations differ, so every consumer that assumes they match must skip it.
        var isHold: Bool { source.duration == .zero }
    }

    /// Time added after a session instant. `at` is the last instant of whatever precedes it.
    struct Hold: Equatable, Sendable {
        let at: CMTime
        let duration: CMTime
    }

    let segments: [Segment]

    var cmDuration: CMTime { segments.last?.composition.end ?? .zero }
    var duration: TimeInterval { Timeline.seconds(cmDuration) }

    init(clips: [TimelineClip], holds: [Hold] = []) {
        var built: [Segment] = []
        var cursor = CMTime.zero

        func append(_ piece: CMTimeRange) {
            guard piece.duration > .zero else { return }
            built.append(Segment(
                composition: CMTimeRange(start: cursor, duration: piece.duration),
                source: piece
            ))
            cursor = cursor + piece.duration
        }

        for clip in clips {
            let source = clip.source.cmRange
            guard source.duration > .zero else { continue }

            // A hold belongs to the clip it ends: it splits that clip after `at`. A hold whose
            // instant was cut away has nothing to hold, so it simply never matches.
            var pieceStart = source.start
            for hold in Self.merged(holds)
            where hold.at > source.start && hold.at <= source.end && hold.duration > .zero {
                append(CMTimeRange(start: pieceStart, end: hold.at))
                built.append(Segment(
                    composition: CMTimeRange(start: cursor, duration: hold.duration),
                    source: CMTimeRange(start: hold.at, duration: .zero)
                ))
                cursor = cursor + hold.duration
                pieceStart = hold.at
            }
            append(CMTimeRange(start: pieceStart, end: source.end))
        }

        segments = built
    }

    /// In order, with one hold per instant: what waits together plays together, on separate tracks.
    private static func merged(_ holds: [Hold]) -> [Hold] {
        holds.sorted { $0.at < $1.at }.reduce(into: []) { result, hold in
            if let last = result.last, last.at == hold.at {
                result[result.count - 1] = Hold(at: last.at, duration: max(last.duration, hold.duration))
            } else {
                result.append(hold)
            }
        }
    }

    /// The source time playing at a composition time, or `nil` past the end of the timeline.
    /// Boundaries are half-open, so a time exactly on a cut belongs to the later clip.
    func sourceTime(forComposition t: CMTime) -> CMTime? {
        let time = Timeline.normalized(t)
        guard let segment = segments.first(where: {
            time >= $0.composition.start && time < $0.composition.end
        }) else { return nil }

        // Throughout a hold the recording is at one instant, however long the hold has run.
        if segment.isHold { return segment.source.start }
        return segment.source.start + (time - segment.composition.start)
    }

    /// Composition time for a session time that sits exactly on a cut's leading edge.
    ///
    /// `compositionTimes(forSource:)` returns nothing there, because ranges are half-open and
    /// a cut's start is the *exclusive* end of the clip before it. Seeking "to the start of
    /// this cut" therefore needs the preceding segment's composition end, and resolving that
    /// once here keeps the third instance of that off-by-one from being written a fourth time.
    func compositionTime(atCutBoundary source: CMTime) -> CMTime? {
        let time = Timeline.normalized(source)
        if let inside = compositionTimes(forSource: time).first { return inside }
        return segments.last { $0.source.end <= time }?.composition.end
    }

    /// Where a source time appears on the composition timeline.
    ///
    /// Plural deliberately: duplicating a clip maps one source instant to several playhead
    /// positions, and a cut range maps to none at all. Typing this as an optional would hide
    /// both cases until trim and duplicate land.
    func compositionTimes(forSource t: CMTime) -> [CMTime] {
        let time = Timeline.normalized(t)
        return segments
            .filter { time >= $0.source.start && time < $0.source.end }
            .map { $0.composition.start + (time - $0.source.start) }
    }

    /// The composition ranges a source range survives into — empty if it was entirely cut,
    /// more than one if a cut split it.
    func compositionRanges(forSource span: CMTimeRange) -> [CMTimeRange] {
        let wanted = CMTimeRange(
            start: Timeline.normalized(span.start),
            end: Timeline.normalized(span.end)
        )
        guard wanted.duration > .zero else { return [] }

        return segments.compactMap { segment in
            let overlap = segment.source.intersection(wanted)
            guard overlap.duration > .zero else { return nil }
            return CMTimeRange(
                start: segment.composition.start + (overlap.start - segment.source.start),
                duration: overlap.duration
            )
        }
    }

    func sourceTime(forComposition t: TimeInterval) -> TimeInterval? {
        sourceTime(forComposition: Timeline.time(seconds: t)).map(Timeline.seconds)
    }

    func compositionTime(atCutBoundary source: TimeInterval) -> TimeInterval? {
        compositionTime(atCutBoundary: Timeline.time(seconds: source)).map(Timeline.seconds)
    }

    func compositionTimes(forSource t: TimeInterval) -> [TimeInterval] {
        compositionTimes(forSource: Timeline.time(seconds: t)).map(Timeline.seconds)
    }

    func compositionSpans(forSource span: TimeSpan) -> [TimeSpan] {
        compositionRanges(forSource: span.cmRange).map(TimeSpan.init)
    }
}
