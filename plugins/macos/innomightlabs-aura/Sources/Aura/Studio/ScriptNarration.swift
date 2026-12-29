import Foundation

/// Keeps a scene's script saying what its video says. Speech rewritten in the editor, by the person
/// or the agent, has to be in the script, or recording the scene again would bring the old words
/// back. Pure.
extension SceneScript {
    enum Slot: Hashable, Sendable {
        case intro
        case step(Int)
        case outro
    }

    private var slots: [Slot] { [.intro] + steps.indices.map(Slot.step) + [.outro] }

    subscript(slot: Slot) -> String? {
        get {
            switch slot {
            case .intro: intro
            case .step(let index): steps.indices.contains(index) ? steps[index].say : nil
            case .outro: outro
            }
        }
        set {
            switch slot {
            case .intro: intro = newValue
            case .step(let index): if steps.indices.contains(index) { steps[index].say = newValue }
            case .outro: outro = newValue
            }
        }
    }

    /// Which part of the script each spoken line came from, matched by its words, in order.
    func slots(of lines: [NarrationLine]) -> [UUID: Slot] {
        var remaining = slots[...]
        var found: [UUID: Slot] = [:]
        for line in lines.sorted(by: { $0.at < $1.at }) {
            let words = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let index = remaining.firstIndex(where: {
                self[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) == words
            }) else { continue }
            found[line.id] = remaining[index]
            remaining = remaining[(index + 1)...]
        }
        return found
    }

    /// The script with each known line's current words; a removed line is no longer said. Lines
    /// added afterwards belong to no step, and stay only in the video.
    func updating(_ slots: [UUID: Slot], from lines: [NarrationLine]) -> SceneScript {
        var script = self
        let words = Dictionary(lines.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        for (id, slot) in slots { script[slot] = words[id] }
        return script
    }
}
