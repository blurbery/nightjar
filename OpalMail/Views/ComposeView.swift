import AuthenticationServices
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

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
    private let showsBcc: Bool
    @State private var showsWholeQuote = false
    @State private var picksPhotos = false
    @State private var picksFiles = false
    @State private var picked: [PhotosPickerItem] = []
    /// Images still being fetched or made ready.
    @State private var preparing = 0
    private enum Field { case to, cc, subject, body }
    private struct MailFailure { let title: String, text: String, needsSignIn: Bool }

    init(store: MailStore, session: Session, draft: Draft) {
        self.store = store
        self.session = session
        _draft = State(initialValue: draft)
        showsBcc = !draft.bcc.isEmpty
        _showsCc = State(initialValue: !draft.cc.isEmpty)
        _original = State(initialValue: Self.content(draft))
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
                    if !draft.files.isEmpty || preparing > 0 { images }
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
                        .buttonStyle(.glassProminent).tint(.opalButton).disabled(!draft.isValid || isSending || preparing > 0)
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Add images", systemImage: "photo.badge.plus") {
                        Button("Photo library", systemImage: "photo.on.rectangle") { picksPhotos = true }
                        Button("Files", systemImage: "folder") { picksFiles = true }
                    }
                    .disabled(isSending)
                }
            }
        }
        .prompt(closing, isPresented: $asksToDiscard)
        .prompt(Prompt(title: failure?.title ?? "", text: failure?.text, choices: failure?.needsSignIn == true
            ? [.init(title: "Not now", role: .cancel), .init(title: "Sign in") { Task { await session.signIn(using: browser) } }] : [.init(title: "OK")]),
                isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } })
        // The keyboard would cover the middle of the page.
        .onChange(of: asksToDiscard || failure != nil) { if asksToDiscard || failure != nil { focus = nil } }
        // Apple's own picker runs outside the app, so it sees only what is chosen and needs no permission.
        .photosPicker(isPresented: $picksPhotos, selection: $picked, maxSelectionCount: 20, matching: .images)
        .onChange(of: picked) {
            guard !picked.isEmpty else { return }
            let first = draft.files.count + preparing + 1
            add(picked.enumerated().map { index, item in ("Photo \(first + index)", { try? await item.loadTransferable(type: Data.self) }) })
            picked = []
        }
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            add((try? result.get())?.map { url in (url.lastPathComponent, {
                let isOpen = url.startAccessingSecurityScopedResource()
                defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
                return try? Data(contentsOf: url)
            }) } ?? [])
        }
        .interactiveDismissDisabled(hasChanges || isSending)
        .presentationBackground(Color.opalSheet)
        .onAppear { focus = draft.isReply && !draft.to.isEmpty ? .body : .to }
    }

    /// Adds images in the order they were chosen, once each is ready.
    private func add(_ items: [(name: String, load: @Sendable () async -> Data?)]) {
        guard !items.isEmpty else { return }
        preparing += items.count
        Task {
            var failed = 0, tooBig = false
            for item in items {
                let file = await Self.prepare(item.name, item.load)
                preparing -= 1
                guard let file else { failed += 1; continue }
                if draft.files.reduce(file.data.count, { $0 + $1.data.count }) > DraftFile.limit { tooBig = true } else { draft.files.append(file) }
            }
            if tooBig { failure = MailFailure(title: "Too much for one email", text: "Gmail takes emails up to 25 MB, so some images weren't added.", needsSignIn: false) }
            else if failed > 0 { failure = MailFailure(title: failed == 1 ? "Couldn't add an image" : "Couldn't add \(failed) images", text: "Check that you're online if they're kept in iCloud, then try again.", needsSignIn: false) }
        }
    }

    @concurrent private static func prepare(_ name: String, _ load: @Sendable () async -> Data?) async -> DraftFile? {
        guard let data = await load() else { return nil }
        return DraftFile.image(data, name: name)
    }

    private var images: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(draft.files) { file in
                    Group {
                        if let image = file.preview.flatMap(UIImage.init) { Image(uiImage: image).resizable().scaledToFill() }
                        else { Label(file.name, systemImage: "doc").labelStyle(.titleAndIcon).font(.caption).lineLimit(3).padding(8).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.opalRaised) }
                    }
                        .frame(width: 92, height: 92).clipShape(.rect(cornerRadius: 14))
                        .overlay(alignment: .topTrailing) {
                            Button { withAnimation(.snappy) { draft.files.removeAll { $0.id == file.id } } } label: {
                                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.white).frame(width: 24, height: 24).background(.black.opacity(0.6), in: .circle).frame(width: 44, height: 44, alignment: .topTrailing).padding(5).contentShape(.rect)
                            }
                            .buttonStyle(.plain).accessibilityLabel("Remove \(file.name)")
                        }
                        .accessibilityElement(children: .contain).accessibilityLabel(file.name)
                }
                if preparing > 0 { ProgressView().frame(width: 92, height: 92).background(Color.opalCard, in: .rect(cornerRadius: 14)).accessibilityLabel("Adding images") }
            }
            .padding(.horizontal, 14)
        }
        .scrollIndicators(.hidden)
        .padding(.bottom, 14)
    }

    private var hasChanges: Bool { preparing > 0 || Self.content(draft) != original }
    private static func content(_ draft: Draft) -> String {
        ([draft.to, draft.cc, draft.bcc, draft.subject, draft.body] + draft.files.map(\.id.uuidString)).joined(separator: "\u{0}")
    }

    private var closing: Prompt {
        let isSaved = draft.savedID != nil
        var choices = [Prompt.Choice(title: isSaved ? "Discard changes" : "Discard", role: .destructive) { dismiss() }, .init(title: "Keep writing", role: .cancel)]
        // Not until every image is ready, or the draft would be saved without some.
        if preparing == 0 { choices.insert(.init(title: isSaved ? "Save changes" : "Save draft") { save() }, at: 0) }
        return Prompt(title: isSaved ? "Save your changes?" : "Save this as a draft?", choices: choices)
    }

    private func save() {
        guard !isSending else { return }
        isSending = true
        Task {
            defer { isSending = false }
            do {
                try await store.save(draft)
                dismiss()
            } catch {
                let error = error as? MailError
                failure = MailFailure(title: "Not saved", text: error == .maybeSent ? "The connection dropped while saving. Look in Drafts before trying again, so there aren't two." : error?.localizedDescription ?? "Something went wrong. Your email is still here.",
                                      needsSignIn: error?.needsSignIn == true)
            }
        }
    }

    private var title: String { draft.savedID != nil ? "Draft" : draft.isReply ? "Reply" : "New email" }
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
            if showsBcc {
                AddressField(title: "Bcc", text: $draft.bcc) { focus = .subject }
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
