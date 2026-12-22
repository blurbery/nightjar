import SwiftUI

struct ComposeView: View {
    let store: MailStore
    @State var draft: Draft
    @State private var isSending = false
    @State private var asksToDiscard = false
    @State private var errorText: String?
    @State private var original: String
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss
    private enum Field { case to, body }

    init(store: MailStore, draft: Draft) {
        self.store = store
        _draft = State(initialValue: draft)
        _original = State(initialValue: draft.to + draft.cc + draft.subject + draft.body)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(draft.isReply ? "Reply" : "New email").font(.title.bold()).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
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
                    Button("Send", systemImage: isSending ? "ellipsis" : "paperplane.fill") { Task { await send() } }
                        .buttonStyle(.glassProminent).tint(.opalButton).disabled(!draft.isValid || isSending)
                }
            }
            .alert("Discard this email?", isPresented: $asksToDiscard) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Keep writing", role: .cancel) {}
            }
            .alert("Not sent", isPresented: Binding { errorText != nil } set: { if !$0 { errorText = nil } }) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorText ?? "") }
        }
        .interactiveDismissDisabled(hasChanges || isSending)
        .onAppear { focus = draft.isReply ? .body : .to }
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

    private func send() async {
        isSending = true
        defer { isSending = false }
        do {
            try await store.send(draft)
            dismiss()
        } catch { errorText = error.localizedDescription }
    }
}
