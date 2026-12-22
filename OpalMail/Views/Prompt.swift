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
    let title: String
    var text: String?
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

    var body: some View {
        ZStack {
            if isPresented {
                Color.black.opacity(0.3).accessibilityHidden(true).transition(.opacity)
                // Taller than the screen only at the largest text sizes.
                ViewThatFits(in: .vertical) {
                    card
                    ScrollView { card }
                }
                .padding(24)
                .transition(.scale(0.94).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { if let escape = prompt.escape { choose(escape) } }
                .onAppear { isRead = true }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .animation(.snappy(duration: 0.22), value: isPresented)
    }

    private var card: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text(prompt.title).font(.headline).accessibilityAddTraits(.isHeader).accessibilityFocused($isRead)
                if let text = prompt.text, !text.isEmpty { Text(text).font(.subheadline).foregroundStyle(Color.opalGrey) }
            }
            .multilineTextAlignment(.center)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }
                VStack(spacing: 8) { buttons }
            }
        }
        .padding(18)
        .frame(maxWidth: 320)
        .background(Color.opalSheet, in: .rect(cornerRadius: 30))
        .compositingGroup()
        .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
    }

    private var buttons: some View {
        ForEach(prompt.choices, id: \.title) { choice in
            let isMain = choice.role == nil
            Button { choose(choice) } label: {
                Text(choice.title).fontWeight(.semibold).lineLimit(1).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(isMain ? AnyShapeStyle(.white) : choice.role == .destructive ? AnyShapeStyle(Color.opalRed) : AnyShapeStyle(.primary))
                    .background(isMain ? Color.opalButton : .opalRaised, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(choice.title == prompt.escape?.title ? .cancelAction : nil)
        }
    }

    private func choose(_ choice: Prompt.Choice) {
        isPresented = false
        choice.action()
    }
}
