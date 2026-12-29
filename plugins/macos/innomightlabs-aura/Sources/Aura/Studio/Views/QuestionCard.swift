import SwiftUI

/// The agent's questions in the conversation: choices to click, and room to answer in your own words.
struct QuestionCard: View {
    let asked: QuestionSet
    /// What has been chosen so far; kept by the session so scrolling does not lose it.
    @Binding var draft: [String: QuestionSet.Answer]
    /// The agent is still talking, so an answer cannot be sent yet.
    let isWaiting: Bool
    let send: ([String: QuestionSet.Answer]) -> Void

    private var answers: [String: QuestionSet.Answer] { asked.isClosed ? asked.answers : draft }

    var body: some View {
        VStack(alignment: .leading, spacing: AuraTheme.Space.md) {
            if let intro = asked.intro { Text(intro).fixedSize(horizontal: false, vertical: true) }
            ForEach(Array(asked.questions.enumerated()), id: \.element.id) { index, question in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(index + 1). \(question.question)")
                        .font(.system(size: 14, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if let why = question.why { secondary(why) }
                    ForEach(question.options, id: \.label) { option in
                        row(option, of: question)
                    }
                    other(question)
                }
            }
            if !asked.isClosed {
                HStack {
                    Button("Send Answers") { send(draft) }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWaiting || draft.values.allSatisfy(\.isEmpty))
                    Button("Skip, You Decide") { send([:]) }.disabled(isWaiting)
                }
            }
        }
        .padding(AuraTheme.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AuraTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: AuraTheme.Radius.lg))
        .overlay {
            RoundedRectangle(cornerRadius: AuraTheme.Radius.lg)
                .stroke(asked.isClosed ? AuraTheme.border : AuraTheme.accent.opacity(0.6), lineWidth: 1)
        }
    }

    private func row(_ option: QuestionSet.Option, of question: QuestionSet.Question) -> some View {
        let isPicked = answers[question.id]?.picked.contains(option.label) == true
        let many = question.multiple == true
        return Button {
            var answer = draft[question.id] ?? QuestionSet.Answer()
            if isPicked { answer.picked.removeAll { $0 == option.label } }
            else if many { answer.picked.append(option.label) }
            else { answer.picked = [option.label] }
            draft[question.id] = answer
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: AuraTheme.Space.sm) {
                Image(systemName: many ? (isPicked ? "checkmark.square.fill" : "square")
                                       : (isPicked ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(isPicked ? AuraTheme.accent : AuraTheme.textTertiary)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(option.label)
                        if option.recommended == true {
                            Text("Suggested")
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(AuraTheme.accentFill(), in: Capsule())
                        }
                    }
                    if let detail = option.detail { secondary(detail) }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(asked.isClosed)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    @ViewBuilder private func other(_ question: QuestionSet.Question) -> some View {
        if asked.isClosed {
            if let typed = answers[question.id]?.other, !typed.isEmpty { Text("Other: \(typed)") }
        } else {
            TextField("Other: say it your way", text: Binding(
                get: { draft[question.id]?.other ?? "" },
                set: { typed in
                    var answer = draft[question.id] ?? QuestionSet.Answer()
                    answer.other = typed
                    draft[question.id] = answer
                }
            ), axis: .vertical)
            .textFieldStyle(.roundedBorder)
            .lineLimit(1...4)
        }
    }

    private func secondary(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(AuraTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
