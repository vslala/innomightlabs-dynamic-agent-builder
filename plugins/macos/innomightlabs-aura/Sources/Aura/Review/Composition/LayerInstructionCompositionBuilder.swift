import AVFoundation
import CoreMedia
import Foundation

/// Builds a composition using `AVMutableVideoCompositionLayerInstruction` rather than a
/// custom compositor.
///
/// Repeated `setTransform(_:at:)` / `setOpacity(_:at:)` calls give step keyframes, and the
/// resulting `AVVideoComposition` is accepted verbatim by both `AVPlayerItem` and
/// `AVAssetExportSession` — so the preview and the export are the same composition rather
/// than two implementations that have to be kept in agreement.
/// (`AVVideoCompositionCoreAnimationTool` would be the other way to overlay, but it raises
/// an exception when set on an `AVPlayerItem`: it is offline-render only.)
///
/// All use of the Swift-deprecated `AVMutable…` composition classes is confined to this file,
/// so there is one place to migrate when the macOS 26 `Configuration` API becomes reachable.
@MainActor
struct LayerInstructionCompositionBuilder: CompositionBuilding {
    func build(_ timeline: ResolvedTimeline, maxRenderDimension: CGFloat?) async throws -> BuiltComposition {
        let composition = AVMutableComposition()

        var base: InsertedVideoLayer?
        if let layer = timeline.base {
            base = await insertVideo(layer, into: composition, timeline: timeline)
        }
        var overlay: InsertedVideoLayer?
        if let layer = timeline.overlay {
            overlay = await insertVideo(layer, into: composition, timeline: timeline)
        }
        var audio: [InsertedAudioLane] = []
        for lane in timeline.audio {
            if let inserted = await insertAudio(lane, into: composition, timeline: timeline) {
                audio.append(inserted)
            }
        }

        let speechTrackID = await insertSpeech(timeline, into: composition)
        let narrationTrackID = await insertNarration(timeline, into: composition)
        let effectTracks = await insertEffects(timeline, into: composition)

        guard base != nil || overlay != nil || !audio.isEmpty else {
            throw CompositionError.noUsableMedia
        }

        // Where clips are joined, rounding can leave one a tick longer than the timeline, which the
        // video instructions would not cover.
        let end = timeline.timeMap.cmDuration
        if composition.duration > end {
            composition.removeTimeRange(CMTimeRange(start: end, end: composition.duration))
        }

        let renderSize = PiPGeometry.renderSize(timeline.renderSize, maxDimension: maxRenderDimension)
        // The built-in compositor cannot draw a shape, border, or shadow, so anything beyond a
        // plain rectangle routes to the Core Image compositor. The cheap path is kept for the
        // common case because it is markedly faster.
        let videoComposition = timeline.canUseLayerInstructions
            ? makeVideoComposition(
                timeline: timeline,
                renderSize: renderSize,
                layers: [overlay, base].compactMap { $0 } // front-to-back: the PiP goes on top
            )
            : makeStyledVideoComposition(
                timeline: timeline,
                renderSize: renderSize,
                base: base,
                overlay: overlay
            )
        // Speech made for the video is the voice too, so it follows the voice's level and mute.
        let audioMix = makeAudioMix(
            audio.map { ($0.trackID, $0.lane.keyframes, $0.lane.ramps) }
                + [speechTrackID, narrationTrackID].compactMap { $0 }.map {
                    ($0, timeline.speechKeyframes, timeline.sound.voiceRamps)
                }
                + effectTracks)

        // A snapshot, so nothing that happens to the mutable composition afterwards can
        // affect an export already in flight.
        let snapshot = composition.copy() as? AVComposition ?? composition

        #if DEBUG
        // Only the built-in path can be validated: `isValid(for:…)` inspects layer
        // instructions, which a custom compositor's instructions deliberately don't have.
        if timeline.canUseLayerInstructions {
            await Self.assertValid(videoComposition, snapshot: snapshot, duration: composition.duration)
        }
        #endif

        return BuiltComposition(
            asset: snapshot,
            videoComposition: videoComposition,
            audioMix: audioMix,
            duration: composition.duration,
            renderSize: renderSize
        )
    }

    // MARK: - Tracks

    private struct InsertedVideoLayer {
        let layer: ResolvedVideoLayer
        let trackID: CMPersistentTrackID
        /// The ranges the composition track actually holds samples for. A list rather than
        /// a single span because the pieces can be disjoint — an interior insert can fail,
        /// and clips need not be in ascending source order — and a union would paper over
        /// the holes, which is exactly what this bookkeeping exists to prevent.
        let covered: [CMTimeRange]
        /// Which file each covered range came from: clips on one track can differ in size.
        let sources: [(range: CMTimeRange, probe: SourceTrackProbe)]

        func probe(at time: CMTime) -> SourceTrackProbe? {
            sources.first { $0.range.containsTime(time) }?.probe ?? layer.probe
        }

        func covers(_ timeRange: CMTimeRange) -> Bool {
            covered.contains { $0.intersection(timeRange).duration > .zero }
        }
    }

    private struct InsertedAudioLane {
        let lane: ResolvedAudioLane
        let trackID: CMPersistentTrackID
    }

    private func insertVideo(
        _ layer: ResolvedVideoLayer,
        into composition: AVMutableComposition,
        timeline: ResolvedTimeline
    ) async -> InsertedVideoLayer? {
        guard let track = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { return nil }

        // Geometry has exactly one owner — the layer instruction's transform. `insertTimeRange`
        // does not carry `preferredTransform` onto the composition track, so relying on it
        // here would be a second, silent source of truth.
        track.preferredTransform = .identity

        guard let sources = await insertClips(
            of: layer.segments,
            into: track,
            timeline: timeline
        ) else {
            // Never leave an unpopulated track behind: it still gets a track ID and a zero
            // naturalSize, and a layer instruction naming it invalidates the composition.
            composition.removeTrack(track)
            return nil
        }

        return InsertedVideoLayer(layer: layer, trackID: track.trackID, covered: sources.map(\.range), sources: sources)
    }

    private func insertAudio(
        _ lane: ResolvedAudioLane,
        into composition: AVMutableComposition,
        timeline: ResolvedTimeline
    ) async -> InsertedAudioLane? {
        guard let track = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { return nil }

        guard await insertClips(
            of: lane.segments,
            into: track,
            timeline: timeline
        ) != nil else {
            composition.removeTrack(track)
            return nil
        }

        return InsertedAudioLane(lane: lane, trackID: track.trackID)
    }

    /// Lays every recorded on-window's edit decision list down on the same composition track.
    ///
    /// A kind with two on-windows is still **one** composition track carrying two inserted
    /// ranges — exactly what `covered`'s existing multi-range shape (see `InsertedVideoLayer`)
    /// was already built to hold, since it already had to tolerate a video track ending early.
    private func insertClips(
        of segments: [PlacedSegment],
        into track: AVMutableCompositionTrack,
        timeline: ResolvedTimeline
    ) async -> [(range: CMTimeRange, probe: SourceTrackProbe)]? {
        var covered: [(range: CMTimeRange, probe: SourceTrackProbe)] = []
        for segment in segments {
            guard let segmentCovered = await insertClips(
                of: segment.probe,
                offset: segment.timeOffset,
                into: track,
                timeline: timeline
            ) else { continue }
            covered.append(contentsOf: segmentCovered.map { ($0, segment.probe) })
        }
        return covered.isEmpty ? nil : covered
    }

    /// Lays one recorded file's edit decision list down on one composition track.
    ///
    /// Source ranges are intersected with what the file actually contains first: recorded
    /// files share a time origin but not a duration, so a clip can legitimately extend past
    /// the end of one of them. The leading empty edit each file carries from
    /// `startSession(atSourceTime:)` is what keeps their origins aligned, so source time is
    /// used directly rather than being re-aligned here.
    private func insertClips(
        of probe: SourceTrackProbe,
        offset: CMTime,
        into track: AVMutableCompositionTrack,
        timeline: ResolvedTimeline
    ) async -> [CMTimeRange]? {
        let asset = AVURLAsset(
            url: probe.url,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        guard
            let source = try? await asset.loadTracks(withMediaType: probe.kind.mediaType).first
        else { return nil }

        let available = CMTimeRange(start: .zero, duration: probe.duration)
        var covered: [CMTimeRange] = []

        for segment in timeline.timeMap.segments {
            if segment.isHold {
                // Audio simply goes quiet through a hold; only the picture has to be kept up.
                if probe.kind.isVideo,
                   let held = Self.insertHeldFrame(
                       for: segment, of: source, offset: offset, available: available,
                       into: track, frameDuration: timeline.frameDuration
                   ) {
                    covered.append(held)
                }
                continue
            }

            // `offset` says this file's content plays that much later than its own timeline
            // implies, so the file range for a session range is the range shifted back by it.
            // Clipping against what the file actually holds then naturally leaves silence (or
            // no frames) at the head, which is the truth: the track wasn't running yet.
            let shifted = CMTimeRange(
                start: segment.source.start - offset,
                end: segment.source.end - offset
            )
            let usable = shifted.intersection(available)
            guard usable.duration > .zero else { continue }

            let at = segment.composition.start + (usable.start - shifted.start)
            do {
                try track.insertTimeRange(usable, of: source, at: at)
                covered.append(CMTimeRange(start: at, duration: usable.duration))
            } catch {
                continue
            }
        }

        return covered.isEmpty ? nil : covered
    }

    /// Fills a hold with the frame on screen at the instant it holds, stretched to the hold's
    /// length — the standard freeze-frame for an `AVMutableComposition`.
    ///
    /// Returns what the track now covers, or nil when this file had no picture at that instant
    /// (a camera that was not recording there), in which case the hold is just empty for it.
    private static func insertHeldFrame(
        for segment: TimeMap.Segment,
        of source: AVAssetTrack,
        offset: CMTime,
        available: CMTimeRange,
        into track: AVMutableCompositionTrack,
        frameDuration: CMTime
    ) -> CMTimeRange? {
        let instant = segment.source.start - offset
        let frame = CMTimeRange(start: instant - frameDuration, end: instant).intersection(available)
        guard frame.duration > .zero else { return nil }

        do {
            try track.insertTimeRange(frame, of: source, at: segment.composition.start)
            track.scaleTimeRange(
                CMTimeRange(start: segment.composition.start, duration: frame.duration),
                toDuration: segment.composition.duration
            )
            return segment.composition
        } catch {
            return nil
        }
    }

    // MARK: - Speech

    /// Lays each replacement's clip on one extra audio track, where the original voice has been
    /// silenced (see `TimelineResolver.silencing`).
    ///
    /// The clip's time zero is the start of the span it replaces, so a stretch of it maps to the
    /// composition exactly as a stretch of the recording does — which is why a cut inside the
    /// span simply trims the clip. The part beyond the span's length plays through the hold.
    private func insertSpeech(
        _ timeline: ResolvedTimeline,
        into composition: AVMutableComposition
    ) async -> CMPersistentTrackID? {
        guard !timeline.speech.isEmpty,
              let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return nil }

        var inserted = false
        for speech in timeline.speech {
            let asset = AVURLAsset(url: speech.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                  let length = try? await asset.load(.duration), length.isNumeric
            else { continue }

            let available = CMTimeRange(start: .zero, duration: Timeline.normalized(length))
            let span = speech.span.cmRange

            for segment in timeline.timeMap.segments {
                let wanted: CMTimeRange
                let at: CMTime
                if segment.isHold {
                    guard segment.source.start == span.end else { continue }
                    wanted = CMTimeRange(start: span.duration, duration: segment.composition.duration)
                    at = segment.composition.start
                } else {
                    let overlap = segment.source.intersection(span)
                    guard overlap.duration > .zero else { continue }
                    wanted = CMTimeRange(start: overlap.start - span.start, duration: overlap.duration)
                    at = segment.composition.start + (overlap.start - segment.source.start)
                }

                // The encoder can leave a clip a few samples short of its stored length.
                let usable = wanted.intersection(available)
                guard usable.duration > .zero else { continue }
                do {
                    try track.insertTimeRange(usable, of: source, at: at + (usable.start - wanted.start))
                    inserted = true
                } catch {
                    continue
                }
            }
        }

        guard inserted else {
            composition.removeTrack(track)
            return nil
        }
        return track.trackID
    }

    // MARK: - Sound effects

    /// Lays the sound effects down, as many tracks as overlap at once, each with its level curve.
    /// A cut takes its stretch of an effect with it, as it does the picture.
    private func insertEffects(_ timeline: ResolvedTimeline, into composition: AVMutableComposition) async -> [Levels] {
        var tracks: [(track: AVMutableCompositionTrack, end: CMTime, gains: [VolumeEnvelope.Change])] = []
        for effect in timeline.sound.effects.sorted(by: { $0.at < $1.at }) {
            let asset = AVURLAsset(url: effect.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                  let length = try? await asset.load(.duration), length.isNumeric else { continue }
            let available = CMTimeRange(start: .zero, duration: Timeline.normalized(length))
            let span = CMTimeRange(start: Timeline.time(seconds: effect.at), duration: effect.duration)
            let pieces: [(clip: CMTimeRange, at: CMTime)] = timeline.timeMap.segments.filter { !$0.isHold }.compactMap { segment in
                let overlap = segment.source.intersection(span)
                let wanted = CMTimeRange(start: overlap.start - span.start, duration: overlap.duration).intersection(available)
                guard overlap.duration > .zero, wanted.duration > .zero else { return nil }
                return (wanted, segment.composition.start + (overlap.start - segment.source.start))
            }
            guard let first = pieces.first, let last = pieces.last else { continue }

            var index = tracks.firstIndex { $0.end <= first.at }
            if index == nil, let track = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                tracks.append((track, .zero, []))
                index = tracks.count - 1
            }
            guard let index else { continue }
            for piece in pieces {
                try? tracks[index].track.insertTimeRange(piece.clip, of: source, at: piece.at)
            }
            let end = last.at + last.clip.duration
            tracks[index].end = end
            tracks[index].gains.append(VolumeEnvelope.Change(
                span: TimeSpan(start: Timeline.seconds(first.at), end: Timeline.seconds(end)), gain: effect.gain, ease: 0))
        }
        let keyframes = timeline.sound.effectKeyframes.map { (Timeline.seconds($0.at), $0.gain) }
        return tracks.map { entry in
            (entry.track.trackID, timeline.sound.effectKeyframes, VolumeEnvelope.ramps(
                keyframes: keyframes, changes: timeline.sound.effectChanges + entry.gains,
                duration: timeline.timeMap.duration))
        }
    }

    // MARK: - Narration

    /// Lays each narration clip on one extra audio track at its session time.
    ///
    /// A cut inside a clip's span trims it, because each stretch of the timeline takes the matching
    /// stretch of the clip — the same rule `insertSpeech` follows. What does not fit before the next
    /// line plays through the hold the timeline made for it.
    private func insertNarration(
        _ timeline: ResolvedTimeline,
        into composition: AVMutableComposition
    ) async -> CMPersistentTrackID? {
        guard !timeline.narration.isEmpty,
              let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return nil }

        var inserted = false
        for line in timeline.narration {
            let asset = AVURLAsset(url: line.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                  let length = try? await asset.load(.duration), length.isNumeric
            else { continue }

            let available = CMTimeRange(start: .zero, duration: Timeline.normalized(length))
            let span = CMTimeRange(
                start: Timeline.time(seconds: line.at), end: Timeline.time(seconds: line.slotEnd))

            for segment in timeline.timeMap.segments {
                let wanted: CMTimeRange
                let at: CMTime
                if segment.isHold {
                    guard segment.source.start == span.end, line.duration > span.duration else { continue }
                    wanted = CMTimeRange(
                        start: span.duration, duration: min(segment.composition.duration, line.duration - span.duration))
                    at = segment.composition.start
                } else {
                    let overlap = segment.source.intersection(span)
                    guard overlap.duration > .zero else { continue }
                    wanted = CMTimeRange(start: overlap.start - span.start, duration: overlap.duration)
                    at = segment.composition.start + (overlap.start - segment.source.start)
                }

                let usable = wanted.intersection(available)
                guard usable.duration > .zero else { continue }
                do {
                    try track.insertTimeRange(usable, of: source, at: at + (usable.start - wanted.start))
                    inserted = true
                } catch {
                    continue
                }
            }
        }

        guard inserted else {
            composition.removeTrack(track)
            return nil
        }
        return track.trackID
    }

    // MARK: - Video composition

    private func makeVideoComposition(
        timeline: ResolvedTimeline,
        renderSize: CGSize,
        layers: [InsertedVideoLayer]
    ) -> AVVideoComposition? {
        guard !layers.isEmpty, timeline.duration > .zero else { return nil }

        let videoComposition = AVMutableVideoComposition()
        // Both must be non-zero: assigning a composition with a zero renderSize or
        // frameDuration to an AVPlayerItem raises an uncatchable ObjC exception.
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = timeline.frameDuration
        // Left at the default invalid track ID on purpose. Deriving frame timing from the
        // screen track looks right for a variable-rate source and is wrong: a static screen
        // produces one sample with a very long duration, so the compositor would emit a
        // single composed frame across that span and freeze the camera overlay with it.
        videoComposition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid

        if let tags = Self.colorTags(for: timeline) {
            videoComposition.colorPrimaries = tags.primaries
            videoComposition.colorTransferFunction = tags.transfer
            videoComposition.colorYCbCrMatrix = tags.matrix
        }

        videoComposition.instructions = Self.boundaries(timeline: timeline, layers: layers)
            .adjacentPairs()
            .compactMap { start, end in
                let timeRange = CMTimeRange(start: start, end: end)
                guard timeRange.duration > .zero else { return nil }
                return Self.instruction(
                    timeRange: timeRange,
                    layers: layers,
                    timeline: timeline,
                    renderSize: renderSize
                )
            }

        return videoComposition.copy() as? AVVideoComposition ?? videoComposition
    }

    /// The Core Image path. Same instruction tiling, but each instruction carries the overlay
    /// rect and style for the compositor to draw rather than a transform for AVFoundation to
    /// apply.
    private func makeStyledVideoComposition(
        timeline: ResolvedTimeline,
        renderSize: CGSize,
        base: InsertedVideoLayer?,
        overlay: InsertedVideoLayer?
    ) -> AVVideoComposition? {
        guard let base, timeline.duration > .zero else { return nil }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = timeline.frameDuration
        videoComposition.customVideoCompositorClass = CoreImagePiPCompositor.self

        let layers = [overlay, base].compactMap { $0 }
        videoComposition.instructions = Self.boundaries(timeline: timeline, layers: layers)
            .adjacentPairs()
            .compactMap { start, end -> AVVideoCompositionInstructionProtocol? in
                let timeRange = CMTimeRange(start: start, end: end)
                guard timeRange.duration > .zero else { return nil }

                let hasOverlay = overlay?.covers(timeRange) ?? false
                let state = overlay.map { Self.state(of: $0.layer, at: start) }

                return PiPCompositionInstruction(
                    timeRange: timeRange,
                    baseTrackID: base.trackID,
                    overlayTrackID: hasOverlay ? overlay?.trackID : nil,
                    overlayRect: (state?.rect ?? .defaultCameraOverlay).scaled(to: renderSize),
                    // The compositor applies `PiPMask.drawnRect` itself, so the raw rect is
                    // passed through and squared there — one place decides the geometry.
                    overlayOpacity: (state?.visible ?? false) ? 1 : 0,
                    renderSize: renderSize,
                    style: timeline.style,
                    screenCrop: timeline.screenCrop,
                    effects: timeline.effects
                )
            }

        return videoComposition.copy() as? AVVideoComposition ?? videoComposition
    }

    /// Instructions have to tile `[0, duration]` with no gaps or overlaps.
    ///
    /// Boundaries are the union of every keyframe time and the start/end of what each video
    /// track actually covers. Cutting at track boundaries means the stretch after a source
    /// file ended early renders as clean background instead of holding a stale final frame;
    /// cutting at every keyframe time means each instruction has a single constant overlay
    /// state, so transforms are set once per instruction and ramps — whose overlapping is an
    /// exception — never come into it.
    private static func boundaries(
        timeline: ResolvedTimeline,
        layers: [InsertedVideoLayer]
    ) -> [CMTime] {
        var times: Set<CMTime> = [.zero, timeline.duration]

        for layer in layers {
            for range in layer.covered {
                times.insert(range.start)
                times.insert(range.end)
            }
            for keyframe in layer.layer.keyframes {
                times.insert(keyframe.at)
            }
        }

        return times
            .filter { $0.isNumeric && $0 >= .zero && $0 <= timeline.duration }
            .sorted()
    }

    private static func instruction(
        timeRange: CMTimeRange,
        layers: [InsertedVideoLayer],
        timeline: ResolvedTimeline,
        renderSize: CGSize
    ) -> AVMutableVideoCompositionInstruction {
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = timeRange
        instruction.backgroundColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)

        instruction.layerInstructions = layers.compactMap { inserted -> AVVideoCompositionLayerInstruction? in
            // Only include a layer that has content here, so an early-ending track — or a
            // hole between two inserted pieces — does not leave an instruction pointing at
            // nothing, which would hold a stale final frame.
            guard inserted.covers(timeRange) else { return nil }

            let state = Self.state(of: inserted.layer, at: timeRange.start)
            let layerInstruction = AVMutableVideoCompositionLayerInstruction()
            layerInstruction.trackID = inserted.trackID

            let destination = state.rect.scaled(to: renderSize)
            let source = inserted.probe(at: timeRange.start)
            let transform = PiPGeometry.transform(
                displaySize: source?.displaySize ?? renderSize,
                preferredTransform: source?.preferredTransform ?? .identity,
                destination: destination
            )

            // Always both, always at the instruction's own start. Before the first time a
            // transform is set it is held at the identity and opacity at 1.0 — which would
            // render the camera at native size in the top-left, covering the screen.
            layerInstruction.setTransform(transform, at: timeRange.start)
            layerInstruction.setOpacity(state.visible ? 1 : 0, at: timeRange.start)
            return layerInstruction
        }

        return instruction
    }

    /// The step-keyframe lookup: the last keyframe at or before `time`, falling back to the
    /// first so there is always an answer.
    private static func state(of layer: ResolvedVideoLayer, at time: CMTime) -> ResolvedOverlayKeyframe {
        layer.keyframes.last { $0.at <= time }
            ?? layer.keyframes.first
            ?? ResolvedOverlayKeyframe(
                at: .zero,
                rect: NormalizedRect(x: 0, y: 0, width: 1, height: 1),
                visible: true
            )
    }

    /// Taken from the base layer — it is the layer carrying text, so it is the one whose
    /// colour must not shift.
    private static func colorTags(for timeline: ResolvedTimeline) -> (primaries: String, transfer: String, matrix: String)? {
        guard
            let probe = timeline.base?.probe,
            let primaries = probe.colorPrimaries,
            let transfer = probe.colorTransferFunction,
            let matrix = probe.colorYCbCrMatrix
        else { return nil }
        return (primaries, transfer, matrix)
    }

    // MARK: - Audio

    private typealias Levels = (CMPersistentTrackID, [ResolvedGainKeyframe], [VolumeEnvelope.Ramp])

    private func makeAudioMix(_ tracks: [Levels]) -> AVAudioMix? {
        guard !tracks.isEmpty else { return nil }

        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map { trackID, keyframes, ramps in
            let parameters = AVMutableAudioMixInputParameters()
            parameters.trackID = trackID
            if ramps.isEmpty {
                for keyframe in keyframes {
                    parameters.setVolume(Float(keyframe.gain), at: keyframe.at)
                }
            } else {
                for ramp in ramps {
                    parameters.setVolumeRamp(
                        fromStartVolume: Float(ramp.from), toEndVolume: Float(ramp.to),
                        timeRange: CMTimeRange(start: Timeline.time(seconds: ramp.start), end: Timeline.time(seconds: ramp.end)))
                }
            }
            return parameters
        }

        return mix.copy() as? AVAudioMix ?? mix
    }

    #if DEBUG
    /// Catches an invalid composition here, where it is an assertion, rather than downstream
    /// where AVFoundation would raise an uncatchable ObjC exception and kill the process.
    private static func assertValid(
        _ videoComposition: AVVideoComposition?,
        snapshot: AVAsset,
        duration: CMTime
    ) async {
        guard let videoComposition, duration > .zero else { return }
        guard
            let tracks = try? await snapshot.loadTracks(withMediaType: .video),
            !tracks.isEmpty
        else { return }

        let valid = videoComposition.isValid(
            for: tracks,
            assetDuration: duration,
            timeRange: CMTimeRange(start: .zero, duration: duration),
            validationDelegate: nil
        )
        assert(valid, "Video composition failed validation — it would raise an ObjC exception downstream")
    }
    #endif
}

private extension Array {
    /// `[a, b, c]` -> `[(a, b), (b, c)]`
    func adjacentPairs() -> [(Element, Element)] {
        guard count > 1 else { return [] }
        return (0..<(count - 1)).map { (self[$0], self[$0 + 1]) }
    }
}
