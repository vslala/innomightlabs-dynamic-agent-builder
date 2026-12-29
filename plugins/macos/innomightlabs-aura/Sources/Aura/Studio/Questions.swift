import AgentKit
import Foundation

/// Questions the agent asks before doing the work: what it thinks the person might mean, as choices,
/// each with room for an answer of their own.
struct QuestionSet: Codable, Equatable, Identifiable, Sendable {
    struct Option: Codable, Equatable, Sendable {
        var label: String
        var detail: String?
        var recommended: Bool?
    }

    struct Question: Codable, Equatable, Identifiable, Sendable {
        var id: String
        var question: String
        /// What the answer changes, when that is not obvious.
        var why: String?
        var options: [Option]
        var multiple: Bool?
    }

    struct Answer: Codable, Equatable, Sendable {
        var picked: [String] = []
        /// What they typed instead of, or besides, the choices.
        var other = ""

        var isEmpty: Bool { picked.isEmpty && other.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var id = UUID()
    var intro: String?
    var questions: [Question]
    var answers: [String: Answer] = [:]
    /// Answered, skipped, or overtaken by a message: no longer asking.
    var isClosed = false

    /// Reads a tool call's arguments, saying what is wrong so the agent can fix it.
    static func parse(_ arguments: JSONValue) throws -> QuestionSet {
        struct Asked: Decodable {
            var intro: String?
            var questions: [Question]
        }
        guard let data = try? JSONEncoder().encode(arguments), let asked = try? JSONDecoder().decode(Asked.self, from: data)
        else {
            throw StoryboardError.invalid("Send questions, each with id, question and options, each option with a label.")
        }
        guard (1...8).contains(asked.questions.count) else { throw StoryboardError.invalid("Ask between 1 and 8 questions.") }
        guard Set(asked.questions.map(\.id)).count == asked.questions.count else {
            throw StoryboardError.invalid("Question ids must differ.")
        }
        for question in asked.questions {
            guard (2...8).contains(question.options.count),
                  Set(question.options.map(\.label)).count == question.options.count,
                  question.options.allSatisfy({ !$0.label.isEmpty })
            else {
                throw StoryboardError.invalid("“\(question.question)” needs 2 to 8 different options. The person can "
                                              + "always type another answer, so do not add an “Other” option.")
            }
        }
        return QuestionSet(intro: asked.intro, questions: asked.questions)
    }

    /// The person's answers as the agent is told them.
    var reply: String {
        if answers.values.allSatisfy(\.isEmpty) {
            return "I'd rather not answer those. Choose what you think is best, say what you assumed, and carry on."
        }
        let lines = questions.enumerated().map { index, question in
            let answer = answers[question.id] ?? Answer()
            var parts = answer.picked
            let other = answer.other.trimmingCharacters(in: .whitespacesAndNewlines)
            if !other.isEmpty { parts.append("In my words: \(other)") }
            return "\(index + 1). \(question.question)\n   \(parts.isEmpty ? "No preference; you decide." : parts.joined(separator: "; "))"
        }
        return "My answers:\n" + lines.joined(separator: "\n")
    }
}
