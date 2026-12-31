import SwiftUI

/// Whatever is waiting on the person, in the conversation.
struct PersonRequestCard: View {
    let request: PersonRequest

    var body: some View {
        switch request {
        case .signIn(let form, let answer):
            SignInCard(form: form, answer: answer).id(form.host)
        case .takeOver(let handOver):
            CardFrame {
                Text(handOver.reason).fixedSize(horizontal: false, vertical: true)
                Text(handOver.screen == nil ? "Finish it in the browser window, then hand it back."
                     : "Finish it on the page in the middle of Aura, then hand it back.")
                    .foregroundStyle(AuraTheme.textSecondary)
                Button("Hand Back to Aura", action: handOver.resume).buttonStyle(.borderedProminent)
            }
        case .approve(let action, let site, let answer):
            CardFrame {
                Text("Allow Aura to click “\(action)” on \(site)?").font(.system(size: 14, weight: .semibold))
                Text("""
                This may send, delete, pay or publish something and be hard to undo. When a scene is \
                recorded it happens twice: once rehearsing and once filming.
                """)
                .font(.system(size: 11))
                .foregroundStyle(AuraTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Allow Once") { answer(true) }
                    Button("Don't Allow") { answer(false) }.buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

/// Asks for what the sign-in form on screen asks for. The host is read from the browser and shown
/// large, because a page that redirected somewhere unexpected is the thing to notice. What is typed
/// goes to the Keychain and the page, never to the agent.
struct SignInCard: View {
    let form: SignInForm
    let answer: (SignInAnswer) -> Void

    @State private var values: [String: String] = [:]

    var body: some View {
        CardFrame {
            Text("Sign in to \(form.host)").font(.system(size: 16, weight: .bold)).textSelection(.enabled)
            Text("Check this is the site you expect. Saved in your Keychain if it works, and never shown to the agent.")
                .font(.system(size: 11)).foregroundStyle(AuraTheme.textSecondary)
            ForEach(form.asked) { field in
                if field.isSecret {
                    SecureField(field.label, text: binding(field))
                        .textContentType(field.kind == .password ? .password : .oneTimeCode)
                        .onSubmit(send)
                } else {
                    TextField(field.label, text: binding(field))
                        .textContentType(field.kind == .username ? .username : nil)
                        .onSubmit(send)
                }
            }
            HStack {
                Button("Sign In", action: send)
                    .buttonStyle(.borderedProminent)
                    .disabled(form.credential(from: values) == nil)
                Button("I'll Sign In Myself") { answer(.byHand) }
                Spacer()
                Button("Cancel") { answer(.cancelled) }
            }
        }
    }

    private func binding(_ field: SignInField) -> Binding<String> {
        Binding(get: { values[field.id] ?? "" }, set: { values[field.id] = $0 })
    }

    private func send() {
        guard let credential = form.credential(from: values) else { return }
        values = [:]
        answer(.filled(credential))
    }
}
