import AuthenticationServices
import SwiftUI

/// The questions that go with sender rules, for the sheet they are asked in.
@MainActor @Observable
final class RuleQuestions {
    /// What to carry on with once Google allows rules.
    fileprivate var next: (() -> Void)?
    fileprivate var wasDeclined = false
    var removing: (rule: SenderRule, contact: MailContact)?
    /// Moving everything someone ever sent is too much for one stray tap.
    fileprivate var moving: Moving?
    fileprivate struct Moving { let title: String, text: String, action: String, go: () -> Void }
    var problem: String?

    /// Asks for the permission only the first time it is needed.
    func whenAllowed(_ store: MailStore, _ next: @escaping () -> Void) { if store.canSetRules { next() } else { self.next = next } }
}

struct RulePrompts: ViewModifier {
    let store: MailStore
    let session: Session
    @Bindable var questions: RuleQuestions
    @Environment(\.webAuthenticationSession) private var browser

    func body(content: Content) -> some View {
        content
            .prompt(Prompt(title: "Allow sender rules?", text: "Gmail keeps these rules, so they work even when \(AppIdentity.name) is closed. Google will ask you to sign in again and let \(AppIdentity.name) change your email settings and filters. It uses that only for sender rules.", choices: [
                .init(title: "Not now", role: .cancel),
                .init(title: "Continue") { [next = questions.next] in
                    Task {
                        if await session.allowRules(using: browser) { next?() } else if session.errorText == nil { questions.wasDeclined = true }
                    }
                },
            ]), isPresented: Binding { questions.next != nil } set: { if !$0 { questions.next = nil } })
            .prompt(Prompt(title: "Sender rules are off", text: "That's fine. Everything else works as before, and you can still use “Move all emails…”.", choices: [.init(title: "OK")]), isPresented: $questions.wasDeclined)
            .prompt(Prompt(title: "Remove this rule?", text: "New emails from \(questions.removing?.contact.address ?? "them") will arrive as usual. Emails already moved stay where they are.", choices: [
                .init(title: "Remove", role: .destructive) { [chosen = questions.removing] in
                    if let chosen { Task { questions.problem = await store.remove(chosen.rule, for: chosen.contact) } }
                },
                .init(title: "Cancel", role: .cancel),
            ]), isPresented: Binding { questions.removing != nil } set: { if !$0 { questions.removing = nil } })
            .prompt(Prompt(title: questions.moving?.title ?? "", text: questions.moving?.text, choices: [
                .init(title: "Cancel", role: .cancel), .init(title: questions.moving?.action ?? "") { [go = questions.moving?.go] in go?() },
            ]), isPresented: Binding { questions.moving != nil } set: { if !$0 { questions.moving = nil } })
            .prompt(Prompt(title: "Something went wrong", text: questions.problem, choices: [.init(title: "OK")]), isPresented: Binding { questions.problem != nil } set: { if !$0 { questions.problem = nil } })
            .prompt(Prompt(title: "Couldn't sign in", text: session.errorText, choices: [.init(title: "OK")]), isPresented: Binding { session.errorText != nil } set: { if !$0 { session.errorText = nil } })
    }
}

/// Chooses where someone's emails go: from now on, or only those already here.
struct DestinationPage: View {
    enum Purpose: Hashable {
        /// With the rule it takes the place of, if there is one.
        case rule(SenderRule?)
        case move
    }
    let store: MailStore
    let questions: RuleQuestions
    let contact: MailContact
    let purpose: Purpose
    let finished: () -> Void
    @State private var movesExisting = true

    private var isRule: Bool { purpose != .move }
    private var old: SenderRule? { if case .rule(let old) = purpose { old } else { nil } }

    var body: some View {
        SettingsPage(title: isRule ? "Always move to" : "Move all emails to") {
            Section {
                Text(contact.address).fontWeight(.medium)
                if isRule { Toggle("Move existing emails too", isOn: $movesExisting) }
            } footer: { Text(explanation).foregroundStyle(Color.nightjarGrey) }
            Section { ForEach(Mailbox.movable, id: \.self, content: row) } header: { Text("Categories").foregroundStyle(Color.nightjarGrey) }
            Section {
                ForEach(store.labels) { row(.label(id: $0.id)) }
                Button("New label…", systemImage: "plus") { store.naming = LabelNaming { choose(.label(id: $0.id)) } }
            } header: { Text("Labels").foregroundStyle(Color.nightjarGrey) }
            if let old { Section { Button("Remove rule", systemImage: "minus.circle") { questions.removing = (old, contact) }.foregroundStyle(Color.nightjarRed) } }
        }
        .disabled(store.isChangingRules)
        .overlay { if store.isChangingRules { ProgressView().controlSize(.large).accessibilityLabel("Saving the rule") } }
    }

    private var explanation: String {
        let places = "Labels take email out of the inbox. Categories keep it there."
        if purpose == .move { return "Moves the emails you have now, once. \(places)" }
        return "New emails go where you choose\(movesExisting ? ", and the ones you already have move too" : ". The ones you already have stay where they are"). \(places)"
    }

    private func row(_ box: Mailbox) -> some View {
        let isCurrent = old?.box == box
        return Button { choose(box) } label: {
            HStack(spacing: 11) {
                Image(systemName: box.symbol).foregroundStyle(.tint).frame(width: 24).accessibilityHidden(true)
                Text(store.title(of: box)).foregroundStyle(Color.primary)
                Spacer()
                if isCurrent { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
            }
            .contentShape(.rect)
        }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func choose(_ box: Mailbox) {
        let place = store.title(of: box)
        if purpose == .move {
            questions.moving = .init(title: "Move all to \(place)?", text: "Every email you have from \(contact.address) will be \(box.category == nil ? "moved there" : "sorted there, if it's in the inbox").", action: "Move all") {
                store.moveAll(from: contact, to: box)
                finished()
            }
        } else if movesExisting {
            questions.moving = .init(title: "Always move to \(place)?", text: "New emails from \(contact.address) will go there, and the ones you already have will move too.", action: "Set rule") { set(box, pressed: .now) }
        } else { set(box, pressed: .now) }
    }

    private func set(_ box: Mailbox, pressed: Date) {
        Task {
            if let problem = await store.setRule(for: contact, to: box, replacing: old, movingExisting: movesExisting, pressed: pressed) { questions.problem = problem } else { finished() }
        }
    }
}

/// The Sender rules page in Settings.
struct RuleSettings: View {
    let store: MailStore
    let questions: RuleQuestions
    let open: (SenderRule) -> Void

    var body: some View {
        SettingsPage(title: "Sender rules") {
            Section {
                if let error = store.rulesError {
                    Text(error).foregroundStyle(Color.nightjarGrey)
                    Button("Try again") { questions.whenAllowed(store) { store.loadRules() } }
                } else if let rules = store.rules {
                    if rules.isEmpty { Text("No sender rules yet. In an open email, tap the sender's circle, then “Always move to…”.").foregroundStyle(Color.nightjarGrey) }
                    ForEach(rules) { rule in
                        Button { open(rule) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rule.address).foregroundStyle(Color.primary)
                                    Text(store.place(of: rule)).font(.subheadline).foregroundStyle(Color.nightjarGrey)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.nightjarGrey).accessibilityHidden(true)
                            }
                            .contentShape(.rect)
                        }
                        .accessibilityHint("Changes or removes this rule")
                    }
                } else { ProgressView().frame(maxWidth: .infinity, minHeight: 44).accessibilityLabel("Loading sender rules") }
            } footer: { Text("Only rules that send one address to one place are listed. Your other Gmail filters are never changed here.").foregroundStyle(Color.nightjarGrey) }
        }
        .onAppear { store.loadRules() }
    }
}
