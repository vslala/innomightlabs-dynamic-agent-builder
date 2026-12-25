import Foundation

/// The words Voice Studio asks the person to read, and speaks back to them.
enum VoiceScript {
    /// Read first, because the model learns mostly from the opening seconds: it should hear the
    /// voice narrating, not reciting a consent line.
    static let passage = """
    Let me show you how this works. First, open the dashboard and choose a new project. Give it \
    a name, pick a style, and press create. In a few seconds, your page is ready to share.
    """

    static let consent = "This is my own voice, and I agree to Aura copying it on this Mac."

    /// Spoken in each style, so the styles can be compared on the same words.
    static let styleSample = "Here is how I sound when I walk you through a product. Let's take a look."

    /// Whether the consent sentence is in what was heard.
    ///
    /// Speech recognition mishears words, "Aura" in particular, so most of the sentence in order
    /// is enough. It must include "agree", and be in one place rather than pieced together from
    /// common words across the whole reading.
    static func containsConsent(_ transcript: String) -> Bool {
        let expected = words(consent)
        let heard = words(transcript)
        let window = expected.count + 4
        let needed = Int((Double(expected.count) * 0.7).rounded(.up))

        return heard.indices.contains { start in
            let slice = Array(heard[start..<min(start + window, heard.count)])
            return slice.contains("agree") && matchedInOrder(expected, slice) >= needed
        }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter }
            .map(String.init)
    }

    /// Length of the longest common subsequence.
    private static func matchedInOrder(_ first: [String], _ second: [String]) -> Int {
        var previous = [Int](repeating: 0, count: second.count + 1)
        for word in first {
            var current = previous
            for index in second.indices {
                current[index + 1] = word == second[index] ? previous[index] + 1 : max(previous[index + 1], current[index])
            }
            previous = current
        }
        return previous[second.count]
    }
}
