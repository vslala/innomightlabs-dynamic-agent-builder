import Foundation

/// The arithmetic of joining scenes into one timeline and splitting edits back into them. Pure.
///
/// The whole video is a recording like any other, so it is edited like any other; but what is kept
/// is each scene's own edit. Joining places every scene's edit at its offset; splitting hands each
/// scene back what falls inside it.
enum WholeTimeline {
    /// One scene's place on the joined timeline, with what is in it.
    struct Scene: Equatable, Sendable {
        var offset: TimeInterval
        var edit: SessionEdit
        var transcript: Transcript?
        var hasScreen = true
        var hasCamera = false

        var duration: TimeInterval { edit.recordingDuration }
        var end: TimeInterval { offset + duration }
    }

    /// Captions that only ever come from narration can be rebuilt from it; the others cannot.
    static let engine = "aura-joined"

    // MARK: - Joining

    static func join(_ scenes: [Scene]) -> (edit: SessionEdit, transcript: Transcript) {
        let total = scenes.map(\.end).max() ?? 0
        var whole = SessionEdit.initial(duration: total, cameraOverlay: [])
        for scene in scenes {
            let at = scene.offset, edit = scene.edit
            whole.cuts += edit.cuts.map { shifted($0, by: at, words: wordBase(of: scene, in: scenes)) }
            whole.splitPoints += edit.splitPoints.map { $0 + at }
            whole.markers += edit.markers.map { EditMarker(id: $0.id, at: $0.at + at, label: $0.label) }
            whole.zooms += edit.zooms.map { var zoom = $0; zoom.span = zoom.span.moved(by: at); return zoom }
            whole.narration += edit.narration.map { var line = $0; line.at += at; return line }
            whole.speechReplacements += edit.speechReplacements.map { var new = $0; new.span = new.span.moved(by: at); return new }
            whole.effects += edit.effects.map { var effect = $0; effect.at += at; return effect }
            whole.volumeRanges += edit.volumeRanges.map { var range = $0; range.span = range.span.moved(by: at); return range }
            whole.cameraOverlay += overlay(of: scene)
        }
        // A cut or zoom that was split between two scenes is one again.
        whole.cuts = rejoined(whole.cuts, \.span)
        whole.zooms = rejoined(whole.zooms, \.span)
        whole.volumeRanges = rejoined(whole.volumeRanges, \.span)
        whole.audioLanes = AudioLane.allCases.map { lane in
            let settings = scenes.map { $0.edit.settings(for: lane) }
            var joined = AudioLaneSettings(lane: lane)
            joined.muted = !settings.isEmpty && settings.allSatisfy(\.muted)
            joined.studioSound = settings.contains(where: \.studioSound)
            // Lowering for speech where any scene with that sound asks for it.
            joined.ducks = lane == .effects ? settings.allSatisfy(\.ducks) : settings.contains(where: \.ducks)
            joined.offset = settings.first?.offset ?? 0
            joined.gain = zip(scenes, settings).flatMap { scene, own -> [GainKeyframe] in
                let start = GainKeyframe(t: scene.offset, gain: own.muted && !joined.muted ? 0 : scene.edit.gain(for: lane, at: 0))
                let later = own.muted ? [] : own.gain.filter { $0.t > 0 }.map { GainKeyframe(t: $0.t + scene.offset, gain: $0.gain) }
                return [start] + later
            }
            return joined
        }
        whole.cameraStyle = scenes.first(where: \.hasCamera)?.edit.cameraStyle ?? .plain
        whole.cursorStyle = scenes.first?.edit.cursorStyle ?? .standard
        let crops = scenes.filter(\.hasScreen).map { $0.edit.screenCrop.flatMap { $0 == SessionEdit.fullFrame ? nil : $0 } }
        whole.screenCrop = Set(crops).count == 1 ? crops[0] : nil
        // Each scene was polished when it was made; polishing the whole would double it.
        whole.hasSeededBrowserViewport = true
        whole.hasSeededDemoEffects = true

        let transcript = join(transcripts: scenes)
        whole.transcriptIdentity = transcript.identity
        return (whole, transcript)
    }

    private static func rejoined<Item: Identifiable>(_ items: [Item], _ span: WritableKeyPath<Item, TimeSpan>) -> [Item] {
        items.reduce(into: []) { result, item in
            guard let index = result.firstIndex(where: { $0.id == item.id }) else { return result.append(item) }
            result[index][keyPath: span].end = item[keyPath: span].end
        }
    }

    /// A scene without picture of the screen fills the frame with its camera.
    private static func overlay(of scene: Scene) -> [OverlayKeyframe] {
        guard scene.hasCamera else {
            return [OverlayKeyframe(t: scene.offset, rect: .defaultCameraOverlay, visible: false)]
        }
        guard scene.hasScreen else {
            return [OverlayKeyframe(t: scene.offset, rect: NormalizedRect(x: 0, y: 0, width: 1, height: 1), visible: true)]
        }
        let first = scene.edit.overlay(at: 0) ?? OverlayKeyframe(t: 0, rect: .defaultCameraOverlay, visible: true)
        return [OverlayKeyframe(t: scene.offset, rect: first.rect, visible: first.visible)]
            + scene.edit.cameraOverlay.filter { $0.t > 0 }.map {
                OverlayKeyframe(t: $0.t + scene.offset, rect: $0.rect, visible: $0.visible)
            }
    }

    /// Empty when nothing was said, so the editor does not go transcribing one clip's microphone.
    private static func join(transcripts scenes: [Scene]) -> Transcript {
        var segments: [Transcript.Segment] = []
        for scene in scenes {
            guard let transcript = scene.transcript else { continue }
            let words = wordBase(of: scene, in: scenes)
            // A transcript keeps its microphone file's time; the joined one keeps the timeline's.
            let shift = scene.offset + scene.edit.micTimeOffset
            segments += transcript.segments.map { segment in
                Transcript.Segment(
                    id: segments.count + segment.id, start: segment.start + shift, end: segment.end + shift, text: segment.text,
                    words: segment.words.map {
                        Transcript.Word(id: $0.id + words, start: $0.start + shift, end: $0.end + shift, text: $0.text)
                    })
            }
        }
        for index in segments.indices { segments[index].id = index }
        let engines = Set(scenes.compactMap(\.transcript?.engine))
        return Transcript(
            source: "microphone", engine: engines == [NarrationTranscript.engine] ? NarrationTranscript.engine : engine,
            segments: segments)
    }

    /// What is added to a scene's word ids on the joined timeline.
    private static func wordBase(of scene: Scene, in scenes: [Scene]) -> Int {
        scenes.prefix { $0.offset < scene.offset }
            .reduce(0) { $0 + (($1.transcript?.allWords.map(\.id).max()).map { $0 + 1 } ?? 0) }
    }

    private static func shifted(_ cut: Cut, by offset: TimeInterval, words: Int) -> Cut {
        var origin = cut.origin
        if case .word(let id, let text) = origin { origin = .word(id: id + words, text: text) }
        return Cut(id: cut.id, span: cut.span.moved(by: offset), origin: origin)
    }

    // MARK: - Splitting

    /// What the joined edit says about one scene, on the scene's own clock.
    static func part(_ index: Int, of whole: SessionEdit, scenes: [Scene]) -> SessionEdit {
        let scene = scenes[index]
        let isLast = index == scenes.count - 1
        let start = scene.offset, end = isLast ? .greatestFiniteMagnitude : scene.end
        func holds(_ time: TimeInterval) -> Bool { time >= start - 0.000_5 && time < end - 0.000_5 }
        /// The part of a span inside the scene, on its clock.
        func clipped(_ span: TimeSpan) -> TimeSpan? {
            let from = max(span.start, start), to = min(span.end, scene.end)
            return to - from > 0.001 ? TimeSpan(start: rounded(from - start), end: rounded(to - start)) : nil
        }

        var part = scene.edit
        let words = wordBase(of: scene, in: scenes)
        part.cuts = whole.cuts.compactMap { cut in
            clipped(cut.span).map { span in
                var origin = cut.origin
                if case .word(let id, let text) = origin { origin = .word(id: id - words, text: text) }
                return Cut(id: cut.id, span: span, origin: origin)
            }
        }
        part.splitPoints = whole.splitPoints.filter(holds).map { rounded($0 - start) }
        part.markers = whole.markers.filter { holds($0.at) }.map {
            EditMarker(id: $0.id, at: rounded($0.at - start), label: $0.label)
        }
        part.zooms = whole.zooms.compactMap { zoom in
            clipped(zoom.span).map { var new = zoom; new.span = $0; return new }
        }
        part.narration = whole.narration.filter { holds($0.at) }.map { var line = $0; line.at = rounded(line.at - start); return line }
        part.speechReplacements = whole.speechReplacements.compactMap { replacement in
            guard holds(replacement.span.start), let span = clipped(replacement.span) else { return nil }
            var new = replacement
            new.span = span
            return new
        }
        part.effects = whole.effects.filter { holds($0.at) }.map { var effect = $0; effect.at = rounded(effect.at - start); return effect }
        part.volumeRanges = whole.volumeRanges.compactMap { range in
            clipped(range.span).map { var new = range; new.span = $0; return new }
        }
        part.cameraOverlay = whole.cameraOverlay.filter { holds($0.t) }.map {
            OverlayKeyframe(t: rounded($0.t - start), rect: $0.rect, visible: $0.visible)
        }
        part.audioLanes = whole.audioLanes.map { lane in
            var own = lane
            own.gain = lane.gain.filter { holds($0.t) }.map { GainKeyframe(t: rounded($0.t - start), gain: $0.gain) }
            return own
        }
        part.cameraStyle = whole.cameraStyle
        part.cursorStyle = whole.cursorStyle
        part.screenCrop = whole.screenCrop
        return part
    }

    /// The scene's edit with what changed on the joined timeline, and nothing else: joining loses
    /// details a scene keeps, so only the fields that moved between `before` and `after` are taken.
    static func apply(_ after: SessionEdit, since before: SessionEdit, to scene: SessionEdit) -> SessionEdit {
        var result = scene
        func take<Value: Equatable>(_ field: WritableKeyPath<SessionEdit, Value>) {
            if after[keyPath: field] != before[keyPath: field] { result[keyPath: field] = after[keyPath: field] }
        }
        take(\.cuts)
        take(\.splitPoints)
        take(\.markers)
        take(\.zooms)
        take(\.narration)
        take(\.effects)
        take(\.volumeRanges)
        take(\.speechReplacements)
        take(\.cameraOverlay)
        take(\.audioLanes)
        take(\.cameraStyle)
        take(\.cursorStyle)
        take(\.screenCrop)
        return result
    }

    /// Adding and taking away an offset leaves dust in the last digits.
    private static func rounded(_ time: TimeInterval) -> TimeInterval {
        max(0, (time * 1_000_000).rounded() / 1_000_000)
    }
}

extension TimeSpan {
    func moved(by offset: TimeInterval) -> TimeSpan {
        TimeSpan(start: start + offset, end: end + offset)
    }
}
