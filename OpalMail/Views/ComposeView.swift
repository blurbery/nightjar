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
    private enum Field { case to, body }
    private struct MailFailure { let title: String, text: String, needsSignIn: Bool }

    init(store: MailStore, session: Session, draft: Draft) {
        self.store = store
        self.session = session
        _draft = State(initialValue: draft)
        _original = State(initialValue: draft.to + draft.cc + draft.subject + draft.body)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(draft.isReply ? "Reply" : "New email").font(.title.bold()).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
                    if let warning = draft.warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Color.opalOrange).padding(.bottom, 8)
                    }
                    addressField("To", text: $draft.to).focused($focus, equals: .to)
                    addressField("Cc", text: $draft.cc)
                    field("Subject", text: $draft.subject)
                    TextField("Write your email", text: $draft.body, axis: .vertical).lineLimit((draft.isReply ? 3 : 8)...).focused($focus, equals: .body).padding(.vertical, 14)
                    if !draft.quoted.isEmpty { Text(draft.quoted).foregroundStyle(.secondary) }
                }
                .padding(20)
            }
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
            .alert("Discard this email?", isPresented: $asksToDiscard) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Keep writing", role: .cancel) {}
            }
            .alert(failure?.title ?? "", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
                if failure?.needsSignIn == true {
                    Button("Sign in") { Task { await session.signIn(using: browser) } }
                    Button("Not now", role: .cancel) {}
                } else { Button("OK", role: .cancel) {} }
            } message: { Text(failure?.text ?? "") }
        }
        .interactiveDismissDisabled(hasChanges || isSending)
        .onAppear { focus = draft.isReply && !draft.to.isEmpty ? .body : .to }
    }

    private var hasChanges: Bool { draft.to + draft.cc + draft.subject + draft.body != original }

    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(title).foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("", text: text).accessibilityLabel(title)
            }
            .frame(minHeight: 46)
            Divider()
        }
    }

    private func addressField(_ title: String, text: Binding<String>) -> some View {
        field(title, text: text).textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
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
