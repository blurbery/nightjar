import AuthenticationServices
import SwiftUI

struct ComposeView: View {
    let store: MailStore
    let session: Session
    @State var draft: Draft
    @State private var isSending = false
    @State private var asksToDiscard = false
    @State private var failure: MailFailure?
    @State private var original: String
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var browser
    @Environment(\.toolbarVerticalEdge) private var dockEdge
    @State private var showsCc: Bool
    @State private var showsWholeQuote = false
    private enum Field { case to, cc, subject, body }
    private struct MailFailure { let title: String, text: String, needsSignIn: Bool }

    init(store: MailStore, session: Session, draft: Draft) {
        self.store = store
        self.session = session
        _draft = State(initialValue: draft)
        _showsCc = State(initialValue: !draft.cc.isEmpty)
        _original = State(initialValue: draft.to + draft.cc + draft.subject + draft.body)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Beside a dock there is no bar to hold the title.
                    if dockEdge != nil { Text(title).font(.title2.bold()).padding(.leading, 14).padding(.bottom, 12).accessibilityAddTraits(.isHeader) }
                    if let warning = draft.warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Color.opalOrangeText).padding(.horizontal, 14).padding(.bottom, 10)
                    }
                    card
                    TextField(bodyPrompt, text: $draft.body, prompt: prompt(bodyPrompt), axis: .vertical)
                        .lineLimit((draft.isReply ? 3 : 8)...).focused($focus, equals: .body).padding(14)
                    if !draft.quoted.isEmpty { quote }
                }
                .padding(.vertical, 16)
                .padding(.leading, 12)
                .padding(.trailing, dockEdge == nil ? 12 : 4)
            }
            .background(Color.opalSheet)
            .navigationTitle(dockEdge == nil ? title : "")
            .scrollDismissesKeyboard(.interactively)
            .disabled(isSending)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { if hasChanges { asksToDiscard = true } else { dismiss() } }.disabled(isSending) }
                ToolbarItem(placement: .topBarPinnedTrailing) {
                    Button("Send", systemImage: isSending ? "ellipsis" : "paperplane.fill") { send() }
                        .buttonStyle(.glassProminent).tint(.opalButton).disabled(!draft.isValid || isSending)
                }
            }
        }
        .prompt(Prompt(title: "Discard this email?", choices: [.init(title: "Discard", role: .destructive) { dismiss() }, .init(title: "Keep writing", role: .cancel)]), isPresented: $asksToDiscard)
        .prompt(Prompt(title: failure?.title ?? "", text: failure?.text, choices: failure?.needsSignIn == true
            ? [.init(title: "Not now", role: .cancel), .init(title: "Sign in") { Task { await session.signIn(using: browser) } }] : [.init(title: "OK")]),
                isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } })
        // The keyboard would cover the middle of the page.
        .onChange(of: asksToDiscard || failure != nil) { if asksToDiscard || failure != nil { focus = nil } }
        .interactiveDismissDisabled(hasChanges || isSending)
        .presentationBackground(Color.opalSheet)
        .onAppear { focus = draft.isReply && !draft.to.isEmpty ? .body : .to }
    }

    private var hasChanges: Bool { draft.to + draft.cc + draft.subject + draft.body != original }

    private var title: String { draft.isReply ? "Reply" : "New email" }
    private var bodyPrompt: String { draft.isReply ? "Write your reply" : "Write your email" }
    private func prompt(_ text: String) -> Text { Text(text).foregroundStyle(Color.opalGrey) }

    /// Who it is for and what it is about.
    private var card: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                AddressField(title: "To", text: $draft.to) { focus = .subject }.focused($focus, equals: .to)
                if !showsCc {
                    Button("Cc") {
                        showsCc = true
                        focus = .cc
                    }
                    .font(.subheadline.weight(.semibold)).buttonStyle(.borderless).frame(minWidth: 44, minHeight: 48).accessibilityLabel("Add Cc")
                }
            }
            Divider().padding(.leading, 14)
            if showsCc {
                AddressField(title: "Cc", text: $draft.cc) { focus = .subject }.focused($focus, equals: .cc)
                Divider().padding(.leading, 14)
            }
            TextField("Subject", text: $draft.subject, prompt: prompt("Subject")).font(.headline).focused($focus, equals: .subject)
                .submitLabel(.next).onSubmit { focus = .body }
                .padding(.horizontal, 14).frame(minHeight: 48)
        }
        .background(Color.opalCard, in: .rect(cornerRadius: 18))
    }

    /// The email being answered. What is sent quotes it in the usual way, whatever is showing here.
    private var quote: some View {
        let lines = draft.quoted.split(separator: "\n", omittingEmptySubsequences: false)
        let text = lines.dropFirst().map { $0.hasPrefix("> ") ? $0.dropFirst(2) : $0 }.joined(separator: "\n")
        return VStack(alignment: .leading, spacing: 6) {
            Text(lines.first ?? "").font(.footnote.weight(.semibold))
            Text(text).font(.subheadline).lineLimit(showsWholeQuote ? nil : 5)
            if !showsWholeQuote, text.count > 200 || lines.count > 6 {
                Button("Show all") { showsWholeQuote = true }.font(.subheadline.weight(.semibold)).buttonStyle(.borderless).frame(minHeight: 44)
            }
        }
        .foregroundStyle(Color.opalGrey)
        .padding(.vertical, 12).padding(.leading, 17).padding(.trailing, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.opalCard)
        .overlay(alignment: .leading) { Rectangle().fill(.tint).frame(width: 3) }
        .clipShape(.rect(cornerRadius: 14))
    }

    private func send() {
        // Set before anything else happens, so a second tap can't start a second send.
        guard !isSending else { return }
        isSending = true
        Task {
            defer { isSending = false }
            do {
                try await store.send(draft)
                dismiss()
            } catch {
                let error = error as? MailError
                failure = MailFailure(title: error == .maybeSent ? "Check Sent" : "Not sent", text: error?.localizedDescription ?? "Something went wrong. Your email is still here.",
                                      needsSignIn: error?.needsSignIn == true)
            }
        }
    }
}
