import AgentKit
import Foundation

/// Composing background music into the sound library.
struct MusicTools {
    let sounds: SoundLibrary

    var tools: [AuraTool] {
        [
            AuraTool("compose_music", "Compose original background music and add it to the library under a name. Then "
                     + "put it on the video with video_edit set_effect at t 0 (gain about 0.5); it lowers itself under speech. "
                     + "Make it as long as the video, with sections that follow the story.",
                     properties: [
                        "name": ["type": "string", "description": "Such as rooftop-theme."],
                        "bpm": ["type": "number", "description": "60 to 180."],
                        "sections": ["type": "array", "description": "In order; 240 s at most in all.", "items": [
                            "type": "object", "required": ["bars", "intensity"],
                            "properties": [
                                "bars": ["type": "integer", "description": "4/4 bars, 240/bpm seconds each."],
                                "intensity": ["type": "integer", "description": "0 quiet bed, 1 pulse, 2 beat, 3 climax."],
                            ],
                        ]],
                        "seed": ["type": "integer", "description": "Another number, other notes."],
                     ], required: ["name", "sections"]) { [sounds] arguments in
                let name = AssetLibrary.name(from: arguments["name"]?.string ?? "", otherwise: "theme")
                let sections = (arguments["sections"]?.array ?? []).compactMap { section -> Score.Section? in
                    guard let bars = section["bars"]?.number, let intensity = section["intensity"]?.number else { return nil }
                    return Score.Section(bars: Int(bars), intensity: Int(intensity))
                }
                guard !sections.isEmpty else { return .failure("sections needs bars and intensity for each.") }
                let score = Score(
                    bpm: arguments["bpm"]?.number ?? 120, sections: sections,
                    seed: UInt64(max(1, arguments["seed"]?.number ?? 1)))
                try FileManager.default.createDirectory(at: sounds.folder, withIntermediateDirectories: true)
                var url = sounds.folder.appendingPathComponent("\(name).wav")
                var number = 2
                while FileManager.default.fileExists(atPath: url.path) {
                    url = sounds.folder.appendingPathComponent("\(name)-\(number).wav")
                    number += 1
                }
                let file = url
                try await Task.detached { try score.write(to: file) }.value
                return .text("Added “\(file.deletingPathExtension().lastPathComponent)” to the sounds, "
                             + "\(Int(score.duration)) seconds.")
            },
        ]
    }
}
