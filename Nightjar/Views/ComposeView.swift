import AuthenticationServices
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ComposeView: View {
    let store: MailStore
    let session: Session
    @State var draft: Draft
    @State private var isSending = false
    /// Only going to Drafts, which can be tried again.
    @State private var isSaving = false
    @State private var asksToDiscard = false
    @State private var failure: Prompt?
    @State private var original: Draft
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.webAuthenticationSession) private var browser
    @Environment(\.toolbarVerticalEdge) private var dockEdge
    @State private var showsCc: Bool
    private let showsBcc: Bool
    @State private var showsWholeQuote = false
    @State private var picksPhotos = false
    @State private var picksFiles = false
    @State private var takesPhoto = false
    @State private var scans = false
    @State private var picked: [PhotosPickerItem] = []
    /// Files still being fetched or made ready.
    @State private var preparing = 0
    /// Files that failed while the app was off screen. The message about them is lost too if iOS closes it now.
    @State private var failedUnseen = 0
    /// The files of an email being forwarded.
    @State private var incoming: IncomingFiles
    @State private var editor = BodyEditor()
    private enum Field { case to, cc, bcc, subject }

    init(store: MailStore, session: Session, draft: Draft) {
        self.store = store
        self.session = session
        _draft = State(initialValue: draft)
        showsBcc = !draft.bcc.isEmpty
        _showsCc = State(initialValue: !draft.cc.isEmpty)
        _original = State(initialValue: draft)
        _incoming = State(initialValue: IncomingFiles(draft.incoming))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Beside a dock there is no bar to hold the title.
                    if dockEdge != nil { Text(title).font(.title2.bold()).padding(.leading, 14).padding(.bottom, 12).accessibilityAddTraits(.isHeader) }
                    if let warning = draft.warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(Color.nightjarOrangeText).padding(.horizontal, 14).padding(.bottom, 10)
                    }
                    if let lost = draft.lostFiles {
                        Label(lost == 1 ? "A file wasn't ready when \(AppIdentity.name) closed. Attach it again." : "\(lost) files weren't ready when \(AppIdentity.name) closed. Attach them again.", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline).foregroundStyle(Color.nightjarOrangeText).padding(.horizontal, 14).padding(.bottom, 10)
                    }
                    card
                    BodyField(editor: editor, start: draft.rich ?? RichText(draft.body), prompt: bodyPrompt, startsAtTop: draft.isSigned) { text in
                        draft.body = text.plain
                        draft.rich = text.isPlain ? nil : text
                    }
                    .frame(minHeight: draft.isReply || draft.isForward ? 80 : 190, alignment: .top).padding(14)
                    if !draft.files.isEmpty || preparing > 0 || !arriving.isEmpty { images }
                    if !draft.quoted.isEmpty { quote }
                }
                .padding(.vertical, 16)
                .padding(.leading, 12)
                .padding(.trailing, dockEdge == nil ? 12 : 4)
            }
            .safeAreaInset(edge: .bottom, alignment: .trailing) { if !editor.isFormatting { tools.transition(.opacity) } }
            .animation(.snappy(duration: 0.2), value: editor.isFormatting)
            .background(Color.nightjarSheet)
            .navigationTitle(dockEdge == nil ? title : "")
            .scrollDismissesKeyboard(.interactively)
            .disabled(isSending)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { if hasChanges { asksToDiscard = true } else { dismiss() } }.disabled(isSending) }
                ToolbarItem(placement: .topBarPinnedTrailing) {
                    Button("Send", systemImage: isSending ? "ellipsis" : "paperplane.fill") { send() }
                        .buttonStyle(.glassProminent).tint(.nightjarButton).foregroundStyle(Color.nightjarBase)
                        .disabled(!draft.isValid || isSending || preparing > 0 || incoming.isLoading)
                }
            }
        }
        // One at a time. A problem comes first, because it may change the answer to the other.
        .prompt(closing, isPresented: Binding { asksToDiscard && failure == nil } set: { asksToDiscard = $0 })
        .prompt(failure ?? Prompt(title: "", choices: []), isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } })
        // The keyboard would cover the middle of the page.
        .onChange(of: asksToDiscard || failure != nil) { if asksToDiscard || failure != nil { focus = nil; editor.endEditing() } }
        // Apple's own picker runs outside the app, so it sees only what is chosen and needs no permission.
        .photosPicker(isPresented: $picksPhotos, selection: $picked, maxSelectionCount: 20, matching: .images)
        .onChange(of: picked) {
            guard !picked.isEmpty else { return }
            let first = draft.files.count + preparing + 1
            add(picked.enumerated().map { index, item in {
                guard let data = try? await item.loadTransferable(type: Data.self), let file = DraftFile.image(data, name: "Photo \(first + index)") else { throw DraftFile.Problem.unreadable }
                return file
            } })
            picked = []
        }
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            add(((try? result.get()) ?? []).map { url in { try DraftFile.file(at: url) } })
        }
        .fullScreenCover(isPresented: $takesPhoto) {
            PhotoCamera { shot in
                takesPhoto = false
                let number = draft.files.count + preparing + 1
                switch shot {
                case .photo(let image): add([{
                    guard let data = image.jpegData(compressionQuality: 0.95), let file = DraftFile.image(data, name: "Photo \(number)") else { throw DraftFile.Problem.unreadable }
                    return file
                }])
                case .video(let url): add([{
                    defer { try? FileManager.default.removeItem(at: url) }
                    var file = try DraftFile.file(at: url)
                    file.name = "Video \(number).\(url.pathExtension.lowercased())"
                    return file
                }])
                case nil: break
                }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $scans) {
            DocumentScanner { pages in
                scans = false
                if pages?.count != 0 { add([{
                    guard let pages else { throw DraftFile.Problem.unreadable }
                    return try await DraftFile.scan(pages, name: "Scan")
                }]) }
            }
            .ignoresSafeArea()
        }
        .interactiveDismissDisabled(hasChanges || isSending)
        .presentationBackground(Color.nightjarSheet)
        .onAppear(perform: fetchFiles)
        .onAppear(perform: store.loadAddresses)
        // The first sign that iOS may close the app.
        .onChange(of: phase) { if phase == .active { failedUnseen = 0 } else { keep() } }
        .onDisappear { incoming.stop() }
        .onAppear { if draft.savedID != nil || draft.isReply && !draft.to.isEmpty { Task { editor.focus() } } else { focus = draft.to.isEmpty ? .to : .subject } }
    }

    private func keep() {
        var copy = draft
        copy.incoming = incoming.remaining
        if preparing + failedUnseen > 0 { copy.lostFiles = (draft.lostFiles ?? 0) + preparing + failedUnseen }
        // If the app is closed in the middle of sending, no one can say whether it went.
        if isSending, !isSaving { copy.mayHaveSent = true }
        let kept = hasChanges || isSending || failedUnseen > 0 ? copy : nil
        let saving = store.keepUnfinished(kept)
        ExtraTime.finish {
            await saving?.value
            // Each file is kept too as soon as it is ready, if there is time.
            while preparing > 0, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        }
    }

    /// Adds files in the order they were chosen, once each is ready.
    private func add(_ items: [@Sendable () async throws -> DraftFile]) {
        guard !items.isEmpty else { return }
        preparing += items.count
        Task {
            var failed = 0, tooBig = false
            for item in items {
                let had = draft.files.count
                do {
                    let file = try await Self.prepare(item)
                    if draft.size + file.data.count > DraftFile.limit { tooBig = true } else {
                        draft.files.append(file)
                        if let lost = draft.lostFiles { draft.lostFiles = lost > 1 ? lost - 1 : nil }
                    }
                } catch DraftFile.Problem.tooBig { tooBig = true } catch { failed += 1 }
                preparing -= 1
                if !store.isInFront {
                    if draft.files.count == had { failedUnseen += 1 }
                    keep()
                }
            }
            if tooBig { fail("Too much for one email", "Gmail takes emails up to 25 MB, so not everything was added.") }
            else if failed > 0 { fail(failed == 1 ? "Couldn't add a file" : "Couldn't add \(failed) files", "If they're kept in iCloud, check that you're online, then try again.") }
        }
    }

    /// Tiles for forwarded files that aren't here yet. Pictures inside the design show up only if they fail.
    private var arriving: [IncomingFiles.Item] { incoming.items.filter { !$0.isPicture || $0.problem != nil } }

    /// Fetches the files of the email being forwarded, in the background.
    private func fetchFiles() {
        incoming.start(store.fetch, room: { DraftFile.limit - draft.size }, add: { file, isPicture in
            // They came with the email, so on their own they are nothing to ask about when closing.
            let isUntouched = !hasChanges
            if isPicture { draft.original?.pictures.append(file) } else { draft.files.append(file) }
            if isUntouched { original = draft }
        }, finished: explainMissing)
    }

    private func tryAgain() {
        incoming.forgetProblems()
        fetchFiles()
    }

    private var missing: String {
        let failed = incoming.failed
        return failed.count > 1 ? "\(failed.count) files" : failed.first.map { $0.isPicture ? "a picture" : "“\($0.file.name)”" } ?? ""
    }

    private func explainMissing() {
        guard let problem = incoming.failed.first?.problem else { return }
        if case .failed(let error) = problem, error.needsSignIn { return fail("Couldn't add \(missing)", error.localizedDescription + " Then tap the file to try again.", needsSignIn: true) }
        let isTooBig = incoming.failed.allSatisfy { $0.problem == .tooBig }
        failure = Prompt(title: isTooBig ? "Too much for one email" : "Couldn't add \(missing)", text: isTooBig ? "Gmail takes emails up to 25 MB, so there's no room for \(missing)." : problem.text, choices:
            [.init(title: "Leave out", role: .destructive) { incoming.removeFailed() }, .init(title: "Not now", role: .cancel)] + (isTooBig ? [] : [.init(title: "Try again") { tryAgain() }]))
    }

    /// Asks before going on without files that couldn't be fetched. Returns false if there is something to ask.
    private func isComplete(_ action: String, _ carryOn: @escaping () -> Void) -> Bool {
        if let lost = draft.lostFiles {
            failure = Prompt(title: "\(action) without \(lost == 1 ? "a file" : "\(lost) files")?", text: "\(lost == 1 ? "It wasn't" : "They weren't") ready when \(AppIdentity.name) closed. To include \(lost == 1 ? "it" : "them"), attach \(lost == 1 ? "it" : "them") again.", choices: [
                .init(title: "\(action) without", role: .destructive) { draft.lostFiles = nil; carryOn() }, .init(title: "Not now", role: .cancel),
            ])
            return false
        }
        guard !incoming.failed.isEmpty else { return true }
        failure = Prompt(title: "\(action) without \(missing)?", text: incoming.failed.first?.problem?.text, choices: [
            .init(title: "\(action) without", role: .destructive) { incoming.removeFailed(); carryOn() }, .init(title: "Not now", role: .cancel), .init(title: "Try again") { tryAgain() },
        ])
        return false
    }

    /// Away from the screen's own work, because large photos take a moment.
    @concurrent private static func prepare(_ make: @Sendable () async throws -> DraftFile) async throws -> DraftFile { try await make() }

    private func withCamera(_ isAvailable: Bool, _ action: () -> Void) {
        if !isAvailable { fail("No camera", "This needs a camera, and this device doesn't have one \(AppIdentity.name) can use.") }
        else if PhotoCamera.isRefused { fail("Camera is off", "To use it here, allow the camera for \(AppIdentity.name) in the Settings app.") }
        else { action() }
    }

    /// Apple's scanner types into whichever field has the cursor, so the email gets it first.
    private func scanText() {
        editor.focus()
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            UIApplication.shared.sendAction(#selector(UIResponder.captureTextFromCamera(_:)), to: nil, from: nil, for: nil)
        }
    }

    /// Just above the keyboard, or at the bottom of the page without one.
    private var tools: some View {
        HStack(spacing: 0) {
            Button { editor.showFormat() } label: { Image(systemName: "textformat").font(.title3).frame(width: 54, height: 46).contentShape(.rect) }
                .buttonStyle(.plain)
                .accessibilityLabel("Format")
            Menu {
                Button("Take photo or video", systemImage: "camera") { withCamera(PhotoCamera.isAvailable) { takesPhoto = true } }
                Button("Photo library", systemImage: "photo.on.rectangle") { picksPhotos = true }
                Button("Scan document", systemImage: "document.viewfinder") { withCamera(DocumentScanner.isAvailable) { scans = true } }
                Button("Scan text", systemImage: "text.viewfinder") { withCamera(PhotoCamera.isAvailable, scanText) }
                Button("Attach file", systemImage: "document") { picksFiles = true }
            } label: { Image(systemName: "paperclip").font(.title3).frame(width: 54, height: 46).contentShape(.rect) }
                .menuOrder(.fixed)
                .accessibilityLabel("Attach")
        }
        .foregroundStyle(.primary)
        .glassEffect(.regular.interactive(), in: .capsule)
        .disabled(isSending)
        .padding(.trailing, dockEdge == nil ? 16 : 8)
        .padding(.bottom, 8)
    }

    private var images: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(draft.files) { file in
                    Group {
                        if let image = file.preview.flatMap(UIImage.init) { Image(uiImage: image).resizable().scaledToFill() }
                        else { Label(file.name, systemImage: "doc").labelStyle(.titleAndIcon).font(.caption).lineLimit(3).padding(8).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.nightjarRaised) }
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
                ForEach(arriving) { arrivingTile($0) }
                if preparing > 0 { ProgressView().frame(width: 92, height: 92).background(Color.nightjarCard, in: .rect(cornerRadius: 14)).accessibilityLabel("Adding files") }
            }
            .padding(.horizontal, 14)
        }
        .scrollIndicators(.hidden)
        .padding(.bottom, 14)
    }

    /// A forwarded file on its way, or one that didn't arrive.
    private func arrivingTile(_ item: IncomingFiles.Item) -> some View {
        Button { if item.problem != nil { tryAgain() } } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.isPicture ? "Picture" : item.file.name).font(.caption).lineLimit(2).padding(.trailing, 18)
                Spacer(minLength: 0)
                if item.problem == nil { ProgressView(value: item.progress).accessibilityLabel("Downloading") }
                else { Label("Try again", systemImage: "exclamationmark.triangle.fill").labelStyle(.titleAndIcon).font(.caption2.weight(.semibold)).foregroundStyle(Color.nightjarOrangeText) }
            }
            .padding(9).frame(width: 92, height: 92, alignment: .leading).background(Color.nightjarRaised, in: .rect(cornerRadius: 14)).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            Button { withAnimation(.snappy) { incoming.remove(item.id) } } label: {
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.white).frame(width: 24, height: 24).background(.black.opacity(0.6), in: .circle).frame(width: 44, height: 44, alignment: .topTrailing).padding(5).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel("Remove \(item.isPicture ? "picture" : item.file.name)")
        }
        .accessibilityElement(children: .contain)
    }

    private var hasChanges: Bool { preparing > 0 || draft.hasChanges(since: original) }

    private var closing: Prompt {
        let isSaved = draft.savedID != nil
        var choices = [Prompt.Choice(title: isSaved ? "Discard changes" : "Discard", role: .destructive) { dismiss() }, .init(title: "Keep writing", role: .cancel)]
        // Not until every image is ready, or the draft would be saved without some.
        let isWaiting = preparing > 0 || incoming.isLoading
        if !isWaiting { choices.insert(.init(title: isSaved ? "Save changes" : "Save draft") { save() }, at: 0) }
        return Prompt(title: isWaiting ? "Leave this email?" : isSaved ? "Save your changes?" : "Save this as a draft?", text: isWaiting ? "It can be saved once its files have finished loading." : nil, choices: choices)
    }

    private func save(leavingOut isAgreed: Bool = false) {
        guard !isSending, fits(), isComplete("Save", { save(leavingOut: isAgreed) }) else { return }
        let unfinished = draft.unfinishedRecipients
        if !unfinished.isEmpty, !isAgreed {
            failure = Prompt(title: "Check who it's for", text: "Gmail can't keep “\(unfinished.joined(separator: ", "))” in a draft, because it isn't a full email address.", choices: [
                .init(title: "Save without it") { save(leavingOut: true) }, .init(title: "Keep writing", role: .cancel),
            ])
            return
        }
        (isSending, isSaving) = (true, true)
        Task {
            defer { (isSending, isSaving) = (false, false) }
            do {
                try await store.save(isAgreed ? draft.withoutUnfinished : draft)
                dismiss()
            } catch {
                let error = error as? MailError
                if error == .draftChanged { return changedElsewhere("Save as a new draft") { save(leavingOut: isAgreed) } }
                fail("Not saved", error == .maybeSent ? "The connection dropped while saving. Look in Drafts before trying again, so there aren't two." : error?.localizedDescription, needsSignIn: error?.needsSignIn == true)
            }
        }
    }

    /// Gmail would only refuse it after all of it had been uploaded.
    private func fits() -> Bool {
        guard draft.size > DraftFile.wholeLimit else { return true }
        fail("Too much for one email", "Gmail takes emails up to 25 MB. \(draft.files.isEmpty ? "Shorten it" : "Take off a file") and try again.")
        return false
    }

    private func fail(_ title: String, _ text: String?, needsSignIn: Bool = false) {
        failure = Prompt(title: title, text: text ?? "Something went wrong. Your email is still here.", choices: needsSignIn
            ? [.init(title: "Not now", role: .cancel), .init(title: "Sign in") { signIn() }] : [.init(title: "OK")])
    }

    /// Only to the same account, because changing to another would lose this email.
    private func signIn() {
        Task {
            await session.signIn(using: browser, as: store.address)
            guard let problem = session.errorText else { return }
            session.errorText = nil
            fail("Couldn't sign in", problem)
        }
    }

    /// Leaves the other version alone, and carries on with this one by itself.
    private func changedElsewhere(_ title: String, _ carryOn: @escaping () -> Void) {
        failure = Prompt(title: "This draft has changed", text: "It was changed, sent or deleted somewhere else since you opened it. What you wrote here is safe.", choices: [
            .init(title: title) {
                draft.savedID = nil
                draft.savedMessageID = nil
                carryOn()
            }, .init(title: "Keep writing", role: .cancel),
        ])
    }

    private var title: String { draft.savedID != nil ? "Draft" : draft.isReply ? "Reply" : draft.isForward ? "Forward" : "New email" }
    private var bodyPrompt: String { draft.isReply ? "Write your reply" : draft.isForward ? "Add a message" : "Write your email" }
    private func prompt(_ text: String) -> Text { Text(text).foregroundStyle(Color.nightjarGrey) }

    /// Who it is for and what it is about.
    private var card: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                AddressField(title: "To", text: $draft.to, known: store.addressBook) { focus = .subject }.focused($focus, equals: .to)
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
                AddressField(title: "Cc", text: $draft.cc, known: store.addressBook) { focus = .subject }.focused($focus, equals: .cc)
                Divider().padding(.leading, 14)
            }
            if showsBcc {
                AddressField(title: "Bcc", text: $draft.bcc, known: store.addressBook) { focus = .subject }.focused($focus, equals: .bcc)
                Divider().padding(.leading, 14)
            }
            TextField("Subject", text: $draft.subject, prompt: prompt("Subject")).font(.headline).focused($focus, equals: .subject)
                .submitLabel(.next).onSubmit { editor.focus() }
                .padding(.horizontal, 14).frame(minHeight: 48)
        }
        .background(Color.nightjarCard, in: .rect(cornerRadius: 18))
    }

    /// The email being answered or forwarded. What is sent quotes it in the usual way, whatever is showing here.
    private var quote: some View {
        let lines = draft.quoted.split(separator: "\n", omittingEmptySubsequences: false)
        // A forwarded email starts with who it was from, and its own words may quote someone.
        let isForward = draft.isForward, limit = isForward ? 9 : 5
        let text = lines.dropFirst().map { !isForward && $0.hasPrefix("> ") ? $0.dropFirst(2) : $0 }.joined(separator: "\n")
        return VStack(alignment: .leading, spacing: 6) {
            Text(isForward ? "Forwarded email" : lines.first ?? "").font(.footnote.weight(.semibold))
            Text(text).font(.subheadline).lineLimit(showsWholeQuote ? nil : limit)
            if !showsWholeQuote, text.count > 200 || lines.count > limit + 1 {
                Button("Show all") { showsWholeQuote = true }.font(.subheadline.weight(.semibold)).buttonStyle(.borderless).frame(minHeight: 44)
            }
            if draft.original != nil {
                let isLoading = incoming.items.contains { $0.isPicture && $0.problem == nil }
                Label(isLoading ? "Getting its pictures…" : "Sent with its original design", systemImage: isLoading ? "arrow.down.circle" : "checkmark.circle").font(.footnote)
            }
        }
        .foregroundStyle(Color.nightjarGrey)
        .padding(.vertical, 12).padding(.leading, 17).padding(.trailing, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.nightjarCard)
        .overlay(alignment: .leading) { Rectangle().fill(.tint).frame(width: 3) }
        .clipShape(.rect(cornerRadius: 14))
    }

    private func send() {
        // Set before anything else happens, so a second tap can't start a second send.
        guard !isSending, fits(), isComplete("Send", send) else { return }
        if draft.mayHaveSent {
            failure = Prompt(title: "Send it again?", text: "The last try may have gone through. Look in Sent first, in Gmail or on another device, so it doesn't go twice.", choices: [
                .init(title: "Not now", role: .cancel), .init(title: "Send again") { draft.mayHaveSent = false; send() },
            ])
            return
        }
        isSending = true
        Task {
            defer { isSending = false }
            do {
                try await store.send(draft)
                dismiss()
            } catch {
                let error = error as? MailError
                if error == .draftChanged { return changedElsewhere("Send this one") { send() } }
                draft.mayHaveSent = error == .maybeSent
                fail(error == .maybeSent ? "Check Sent" : "Not sent", error?.localizedDescription, needsSignIn: error?.needsSignIn == true)
            }
        }
    }
}
