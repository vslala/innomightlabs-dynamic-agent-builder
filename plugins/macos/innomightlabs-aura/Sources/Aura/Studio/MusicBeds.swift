import Foundation

/// A piece of music starts in one scene and runs on under the others, but is kept with the scene it
/// starts in. Filming that scene again makes a new recording, which has to be given the music.
enum MusicBeds {
    static func carry(from old: SceneTake, to session: String, recordings: URL) throws {
        let source = try SessionFolder.recorded(old.session, in: recordings)
        let target = try SessionFolder.recorded(session, in: recordings)
        guard let before = load(source.editURL), var after = load(target.editURL) else { return }
        // Anything longer than its scene was meant to run past it.
        let beds = before.effects.filter { bed in
            bed.duration > old.duration + 1 && !after.effects.contains { $0.id == bed.id }
        }
        guard !beds.isEmpty else { return }
        try FileManager.default.createDirectory(at: target.effectsURL, withIntermediateDirectories: true)
        for bed in beds {
            let copy = target.effectsURL.appendingPathComponent(bed.file)
            if !FileManager.default.fileExists(atPath: copy.path) {
                try FileManager.default.copyItem(at: source.effectsURL.appendingPathComponent(bed.file), to: copy)
            }
            after.effects.append(bed)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(after).write(to: target.editURL, options: .atomic)
    }

    private static func load(_ url: URL) -> SessionEdit? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SessionEdit.self, from: $0) }
    }
}
