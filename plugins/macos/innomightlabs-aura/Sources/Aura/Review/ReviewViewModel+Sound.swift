import Foundation

extension ReviewViewModel {
    /// Puts a sound from the library on the video.
    @discardableResult
    func addEffect(_ sound: String, at time: TimeInterval, gain: Double = 1) -> Bool {
        do {
            return try setEffect(SoundEffect(at: time, name: sound, gain: gain))
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Adds the person's own file to their library and puts it on the video.
    func addEffect(file: URL, at time: TimeInterval) {
        do {
            try setEffect(SoundEffect(at: time, name: try sounds.add(file).name))
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Adds or changes a sound effect. A change keeps what it does not say (a negative time or
    /// level, an empty name); a new or renamed one gets its own copy of the sound first, so the
    /// document never names a file that is not there.
    @discardableResult
    func setEffect(_ draft: SoundEffect) throws -> Bool {
        let existing = store?.document.effects.first { $0.id == draft.id }
        var effect = existing ?? draft
        if draft.at >= 0 { effect.at = draft.at }
        if draft.gain >= 0 { effect.gain = draft.gain }
        if effect.at < 0 { effect.at = playheadSourceTime }
        if effect.gain < 0 { effect.gain = 1 }
        let renamed = !draft.name.isEmpty && draft.name != existing?.name
        if existing == nil || renamed || !FileManager.default.fileExists(atPath: effectClipURL(effect).path) {
            if !draft.name.isEmpty { effect.name = draft.name }
            effect = try sounds.make(effect, in: folder.effectsURL)
        }
        return apply(.setEffect(effect))
    }

    func effectClipURL(_ effect: SoundEffect) -> URL {
        folder.effectsURL.appendingPathComponent(effect.file)
    }

    func availableEffectClips(for document: SessionEdit) -> [UUID: URL] {
        var clips: [UUID: URL] = [:]
        for effect in document.effects where !effect.isDraft {
            let url = effectClipURL(effect)
            if FileManager.default.fileExists(atPath: url.path) { clips[effect.id] = url }
        }
        return clips
    }

    /// Where the person's recorded voice is heard, in session time, from their transcript. Lines
    /// spoken for the video are known from the document.
    var recordedSpeech: [TimeSpan] {
        guard let transcript, transcript.engine != NarrationTranscript.engine else { return [] }
        let offset = transcriptOffset
        return transcript.allWords.map { TimeSpan(start: $0.start + offset, end: $0.end + offset) }
    }

    /// Ducking that follows recorded speech can only be worked out once it is transcribed.
    var ducksSomething: Bool {
        guard let document = store?.document else { return false }
        return (!document.effects.isEmpty && document.settings(for: .effects).ducks)
            || document.settings(for: .systemAudio).ducks
    }

    /// The lanes there is something to mix on.
    var mixableLanes: [(lane: AudioLane, title: String)] {
        guard let document = store?.document else { return [] }
        var lanes: [(AudioLane, String)] = []
        if !document.narration.isEmpty || probes.contains(where: { $0.kind == .microphone }) { lanes.append((.microphone, "Voice")) }
        if probes.contains(where: { $0.kind == .systemAudio }) { lanes.append((.systemAudio, "System Audio")) }
        if !document.effects.isEmpty { lanes.append((.effects, "Effects")) }
        return lanes
    }

    /// Turns a preset down over the selection.
    func changeVolume(_ lane: AudioLane, kind: VolumeRange.Kind, gain: Double = 0.3) {
        guard let selection else {
            lastNotice = "Drag across the timeline to choose the stretch first."
            return
        }
        apply(.setVolumeRange(VolumeRange(
            lane: lane, span: TimeSpan(start: selection.start.seconds, end: selection.end.seconds), kind: kind, gain: gain)))
    }
}
