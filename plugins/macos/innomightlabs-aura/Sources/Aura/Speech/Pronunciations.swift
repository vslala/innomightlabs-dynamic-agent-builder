import Foundation

/// How to say a word or phrase that the voice gets wrong.
struct Pronunciation: Codable, Equatable, Identifiable, Sendable {
    /// As it appears in scripts and captions.
    var written: String
    /// Spelled the way it sounds, which is what the voice is given.
    var spoken: String

    var id: String { written }
}

/// The voice reads spelling, not sounds: it has no phoneme input, so "API" comes out as "appy".
/// Before anything is spoken, words are respelled here. Scripts and captions keep what was written.
///
/// The person's entries win over the built-in ones; any other word in capitals is spelled out.
struct Pronunciations: Equatable, Sendable {
    /// The person's own, newest last.
    var custom: [Pronunciation] = []

    /// Words that are not simply their letters. Abbreviations that are need no entry: see `spelled`.
    static let builtIn: [Pronunciation] = [
        ("JSON", "jay son"), ("SQL", "sequel"), ("NoSQL", "no sequel"),
        ("REST", "rest"), ("YAML", "yammel"), ("CRUD", "crud"), ("SaaS", "sass"), ("OAuth", "oh auth"),
        ("OK", "okay"), ("e.g.", "for example"), ("i.e.", "that is"), ("live records", "lyve records"),
        ("live data", "lyve data"), ("Innomight", "inno might"), ("InnomightLabs", "inno might labs"),
    ].map { Pronunciation(written: $0.0, spoken: $0.1) }

    /// Words written in capitals for emphasis, which are not abbreviations.
    private static let words: Set<String> = ["AND", "ALL", "ANY", "NOT", "NEW", "NOW", "ONE", "THE", "YOU", "FREE", "NO"]

    var all: [Pronunciation] {
        let mine = Set(custom.map(\.written))
        return custom + Self.builtIn.filter { !mine.contains($0.written) }
    }

    /// `text` as the voice should be given it.
    func speakable(_ text: String) -> String {
        var entries: [String: String] = [:]
        for entry in all where entries[entry.written.lowercased()] == nil { entries[entry.written.lowercased()] = entry.spoken }
        // Longest first, so a phrase wins over a word inside it.
        let listed = all.map(\.written).sorted { $0.count > $1.count }.map { written in
            let exact = NSRegularExpression.escapedPattern(for: written)
            // Capitals mean something: "REST" is not "rest". All-lowercase entries match either way.
            return written == written.lowercased() ? "(?i:\(exact))" : exact
        }
        let pattern = "(?<![\\p{L}\\p{N}_])(?:(\(listed.joined(separator: "|")))|([A-Z]{2,5})(s)?)(?![\\p{L}\\p{N}_])"
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return text }

        var result = text
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            func group(_ index: Int) -> String? { Range(match.range(at: index), in: text).map { String(text[$0]) } }
            if let written = group(1) {
                if let spoken = entries[written.lowercased()] { result.replaceSubrange(range, with: spoken) }
            } else if let letters = group(2), !Self.words.contains(letters) {
                result.replaceSubrange(range, with: Self.spelled(letters, plural: group(3) != nil))
            }
        }
        return result
    }

    private static let letterNames: [Character: String] = [
        "A": "ay", "B": "bee", "C": "see", "D": "dee", "E": "ee", "F": "eff", "G": "jee", "H": "aitch", "I": "eye",
        "J": "jay", "K": "kay", "L": "ell", "M": "em", "N": "en", "O": "oh", "P": "pee", "Q": "cue", "R": "ar",
        "S": "ess", "T": "tee", "U": "you", "V": "vee", "W": "double you", "X": "ex", "Y": "why", "Z": "zee",
    ]

    /// "API" as "ay pee eye". Measured with the cloned voice: letter names were heard right 20 times
    /// out of 20 across five abbreviations, spaced capitals 10.
    private static func spelled(_ letters: String, plural: Bool) -> String {
        letters.map { letterNames[$0] ?? String($0) }.joined(separator: " ") + (plural ? "'s" : "")
    }
}

/// The person's pronunciations, kept beside their voice.
struct PronunciationStore: Sendable {
    var file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Aura/Voice/pronunciations.json")

    func load() -> Pronunciations {
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Pronunciation].self, from: $0) }
        return Pronunciations(custom: saved ?? [])
    }

    /// Adds or replaces one. An empty `spoken` removes the person's entry.
    func set(_ written: String, spoken: String) throws {
        let written = written.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !written.isEmpty, written.count <= 80, spoken.count <= 160 else { return }
        var entries = load().custom.filter { $0.written != written }
        if !spoken.isEmpty { entries.append(Pronunciation(written: written, spoken: spoken)) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }
}
