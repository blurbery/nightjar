import SwiftUI

/// A question or message in the middle of the page.
///
/// Apple's own alert is centred in the space beside the closed Duo's dock, so it looks off to one side there.
struct Prompt {
    struct Choice {
        let title: String
        var role: ButtonRole?
        var action: () -> Void = {}
    }
    /// Something to type, which the main choice hands over.
    struct Field {
        let name: String
        var text = ""
        /// Returns what went wrong, to show in the card, or nil when it is done and the card can go.
        let submit: @MainActor (String) async -> String?
    }
    let title: String
    var text: String?
    var field: Field?
    /// The one with no role is the main choice.
    let choices: [Choice]
    /// What the escape gesture and key do: cancel, or accept a message that has only one answer.
    var escape: Choice? { choices.first { $0.role == .cancel } ?? (choices.count == 1 ? choices[0] : nil) }
}

extension View {
    /// Attach this outside any `NavigationStack`, so it covers the bars too.
    func prompt(_ prompt: Prompt, isPresented: Binding<Bool>) -> some View {
        accessibilityHidden(isPresented.wrappedValue)
            .overlay { PromptLayer(prompt: prompt, isPresented: isPresented) }
    }
}

private struct PromptLayer: View {
    let prompt: Prompt
    @Binding var isPresented: Bool
    @AccessibilityFocusState private var isRead: Bool
    @FocusState private var isTyping: Bool
    @State private var typed = ""
    @State private var problem: String?
    @State private var submission: Task<Void, Never>?

    var body: some View {
        ZStack {
            if isPresented {
                Color.black.opacity(0.3).ignoresSafeArea().accessibilityHidden(true).transition(.opacity)
                // Taller than the screen only at the largest text sizes.
                Group {
                    if prompt.field == nil {
                        ViewThatFits(in: .vertical) {
                            card
                            ScrollView { card }.scrollIndicators(.never)
                        }
                    } else {
                        // One layout only: changing to another as the keyboard comes up would lose the cursor.
                        ScrollView { card.frame(maxWidth: .infinity) }.scrollIndicators(.never).scrollBounceBehavior(.basedOnSize).scrollClipDisabled().defaultScrollAnchor(.center, for: .alignment)
                    }
                }
                .padding(24)
                .transition(.scale(0.94).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { if let escape = prompt.escape { choose(escape) } }
                .onAppear {
                    typed = prompt.field?.text ?? ""
                    problem = nil
                    if prompt.field == nil { isRead = true } else { isTyping = true }
                }
                .onDisappear { submission?.cancel(); submission = nil }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Clear of the keyboard when there is something to type.
        .ignoresSafeArea(prompt.field == nil ? .all : .container)
        .animation(.snappy(duration: 0.22), value: isPresented)
    }

    private var card: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text(prompt.title).font(.headline).accessibilityAddTraits(.isHeader).accessibilityFocused($isRead)
                if let text = prompt.text, !text.isEmpty { Text(text).font(.subheadline).foregroundStyle(Color.nightjarGrey) }
            }
            .multilineTextAlignment(.center)
            if let field = prompt.field {
                VStack(spacing: 8) {
                    TextField(field.name, text: $typed, prompt: Text(field.name).foregroundStyle(Color.nightjarGrey))
                        .focused($isTyping).submitLabel(.done).onSubmit(submit)
                        .padding(.horizontal, 14).frame(minHeight: 46).background(Color.nightjarRaised, in: .rect(cornerRadius: 16))
                    if let problem { Text(problem).font(.subheadline).foregroundStyle(Color.nightjarOrangeText).multilineTextAlignment(.center) }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }
                VStack(spacing: 8) { buttons }
            }
        }
        .padding(18)
        .frame(maxWidth: 320)
        .background(Color.nightjarSheet, in: .rect(cornerRadius: 30))
        .compositingGroup()
        .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
    }

    private var buttons: some View {
        ForEach(prompt.choices, id: \.title) { choice in
            let isMain = choice.role == nil
            Button { choose(choice) } label: {
                Text(choice.title).fontWeight(.semibold).lineLimit(1).opacity(isMain && submission != nil ? 0 : 1)
                    .overlay { if isMain && submission != nil { ProgressView().tint(.nightjarBase) } }
                    .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(isMain ? AnyShapeStyle(Color.nightjarBase) : choice.role == .destructive ? AnyShapeStyle(Color.nightjarRed) : AnyShapeStyle(.primary))
                    .background(isMain ? Color.nightjarButton : .nightjarRaised, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(choice.title == prompt.escape?.title ? .cancelAction : nil)
        }
    }

    /// Hands over what was typed, and keeps the card open if it can't be used.
    private func submit() {
        guard let field = prompt.field, submission == nil else { return }
        problem = nil
        submission = Task {
            let answer = await field.submit(typed)
            guard !Task.isCancelled else { return }
            submission = nil
            problem = answer
            if let answer {
                AccessibilityNotification.Announcement(answer).post()
                isTyping = true
            } else { isPresented = false }
        }
    }

    private func choose(_ choice: Prompt.Choice) {
        if choice.role == nil, prompt.field != nil { return submit() }
        submission?.cancel()
        isPresented = false
        choice.action()
    }
}
