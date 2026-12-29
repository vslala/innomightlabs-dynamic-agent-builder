import CoreMedia
import Foundation

/// The files of a project's whole video: a recording folder like the recorder's own, whose segments
/// are its scenes' files. They are hard links, so it takes no room and the scenes stay theirs.
enum WholeRecording {
    /// One scene as it goes in.
    struct Part {
        var title: String
        var offset: TimeInterval
        var folder: SessionFolder
        var probes: [SourceTrackProbe]
        var edit: SessionEdit
    }

    /// Writes the folder afresh, replacing what was there.
    static func write(_ parts: [Part], edit: SessionEdit, transcript: Transcript, to folder: SessionFolder) throws {
        let files = FileManager.default
        try? files.removeItem(at: folder.rootURL)
        try files.createDirectory(at: folder.rootURL, withIntermediateDirectories: true)

        var events: [RecordingEvent] = []
        var segments: [TrackKind: Int] = [:]
        for part in parts {
            events.append(RecordingEvent(ts: part.offset, type: .userMarker, mediaTs: part.offset, label: part.title))
            // What the person flagged while recording stays flagged.
            events += EventTimeline.load(eventsURL: part.folder.eventsURL).entries
                .filter { $0.event.type == .userMarker }
                .map { RecordingEvent(ts: part.offset + $0.mediaTs, type: .userMarker,
                                      mediaTs: part.offset + $0.mediaTs, label: $0.event.label) }
            for probe in part.probes {
                let segment = segments[probe.kind, default: 0]
                segments[probe.kind] = segment + 1
                let copy = folder.url(for: probe.kind, segment: segment)
                try files.linkItem(at: probe.url, to: copy)
                // The editor takes the file's own leading gap off what is logged, so it is added back.
                let start = part.offset + Timeline.seconds(probe.alignmentCorrection + probe.leadingEmptyEdit)
                events.append(RecordingEvent(
                    ts: start, type: .trackStart, mediaTs: start, label: probe.kind.rawValue, path: copy.lastPathComponent))
            }
        }

        let encoder = JSONEncoder()
        let log = try events.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n")
        try Data((log + "\n").utf8).write(to: folder.eventsURL)
        if let manifest = parts.first?.folder.manifestURL, files.fileExists(atPath: manifest.path) {
            try files.copyItem(at: manifest, to: folder.manifestURL)
        }
        try encoder.encode(edit).write(to: folder.editURL, options: .atomic)
        transcript.write(to: folder.transcriptURL)

        let pointer = CursorPath.joined(parts.map { part in
            (ReviewViewModel.loadCursorPath(from: part.folder),
             TimeSpan(start: part.offset, end: part.offset + part.edit.recordingDuration))
        })
        if let pointer { try encoder.encode(pointer).write(to: folder.cursorURL) }

        for part in parts {
            try shareClips(of: part.edit, from: part.folder, to: folder)
        }
    }

    /// Makes the spoken clips an edit plays available in another recording.
    static func shareClips(of edit: SessionEdit, from source: SessionFolder, to target: SessionFolder) throws {
        let clips = edit.narration.map { (source.narrationClipURL(for: $0.id), target.narrationClipURL(for: $0.id)) }
            + edit.speechReplacements.map { (source.speechClipURL(for: $0.id), target.speechClipURL(for: $0.id)) }
            + edit.effects.map {
                (source.effectsURL.appendingPathComponent($0.file), target.effectsURL.appendingPathComponent($0.file))
            }
        let files = FileManager.default
        for (from, to) in clips where files.fileExists(atPath: from.path) && !files.fileExists(atPath: to.path) {
            try files.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.linkItem(at: from, to: to)
        }
    }
}
