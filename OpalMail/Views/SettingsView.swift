import SwiftUI

struct SettingsView: View {
    let store: MailStore
    let session: Session
    @State private var asksToSignOut = false
    @FocusState private var isWritingSignature: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.toolbarVerticalEdge) private var dockEdge

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    // Beside a dock there is no bar to hold the title.
                    if dockEdge != nil { Text("Settings").font(.title2.bold()).accessibilityAddTraits(.isHeader).listRowInsets(.init()).listRowBackground(Color.clear) }
                    AccountSettings(store: store, isSample: session.isSample) {
                        // The keyboard would cover the question, and could still be finishing a word of the signature.
                        isWritingSignature = false
                        if session.isSample { signOut() } else { asksToSignOut = true }
                    }
                    ListSettings(settings: store.settings)
                    ReadingSettings(settings: store.settings)
                    WritingSettings(settings: store.settings, isFocused: $isWritingSignature)
                    AboutSettings()
                }
                .listRowBackground(Color.opalCard)
            }
            .scrollContentBackground(.hidden)
            .background(Color.opalSheet)
            // Beside a dock the system already leaves a gap.
            .contentMargins(.trailing, dockEdge == nil ? nil : 8, for: .scrollContent)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(dockEdge == nil ? "Settings" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .prompt(signingOut, isPresented: $asksToSignOut)
        .presentationBackground(Color.opalSheet)
    }

    private var signingOut: Prompt {
        var text = "Your email stays in Gmail."
        if store.settings.signatureToAdd != nil { text += " Your signature will be removed from this device." }
        if store.waitingChanges > 0 { text += " \(store.waitingChanges == 1 ? "1 change hasn't" : "\(store.waitingChanges) changes haven't") reached Gmail yet and will be lost." }
        return Prompt(title: "Sign out?", text: text, choices: [.init(title: "Sign out", role: .destructive) { signOut() }, .init(title: "Cancel", role: .cancel)])
    }

    /// The whole mailbox goes, and Settings with it.
    private func signOut() { Task { await session.signOut() } }
}

private struct SettingsSection<Content: View>: View {
    var title: String?
    var note: String?
    @ViewBuilder let content: Content

    var body: some View {
        Section { content } header: { if let title { Text(title).foregroundStyle(Color.opalGrey) } } footer: { if let note { Text(note).foregroundStyle(Color.opalGrey) } }
    }
}

private struct AccountSettings: View {
    let store: MailStore
    let isSample: Bool
    let signOut: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        SettingsSection(title: "Account") {
            HStack(spacing: 12) {
                ProfilePhoto(photo: store.photo, address: store.address)
                Text(store.address).truncationMode(.middle).lineLimit(2)
            }
            .frame(minHeight: 44)
            if !isSample {
                Button("Manage Google Account", systemImage: "arrow.up.right.square") { openURL(URL(string: "https://myaccount.google.com")!) }
                    .accessibilityHint("Opens in your browser")
            }
            Button(isSample ? "Leave sample mail" : "Sign out", systemImage: "rectangle.portrait.and.arrow.right", action: signOut).foregroundStyle(Color.opalRed)
        }
    }
}

private struct ListSettings: View {
    @Bindable var settings: AppSettings

    var body: some View {
        SettingsSection {
            Picker("Appearance", selection: $settings.appearance) { ForEach(Appearance.allCases, id: \.self) { Text($0.title) } }
        }
        SettingsSection(title: "Email list", note: "Swiping all the way across does what you choose here. Archive has Delete beside it. Bin, Spam and Drafts keep their own swipes.") {
            Picker("Preview", selection: $settings.previewLines) {
                Text("None").tag(0)
                Text("1 line").tag(1)
                Text("2 lines").tag(2)
            }
            swipePicker("Swipe left", $settings.swipeLeft)
            swipePicker("Swipe right", $settings.swipeRight)
        }
    }

    private func swipePicker(_ title: String, _ choice: Binding<SwipeAction>) -> some View {
        Picker(title, selection: choice) { ForEach(SwipeAction.choices, id: \.self) { Text($0.title) } }
    }
}

private struct ReadingSettings: View {
    @Bindable var settings: AppSettings

    var body: some View {
        SettingsSection(title: "Reading", note: "Loading images can tell senders you opened their email. In Spam and Bin, images always wait for you to ask.") {
            Picker("Load images", selection: $settings.images) { ForEach(ImageLoading.allCases, id: \.self) { Text($0.title) } }
            Toggle("Mark as read when opened", isOn: $settings.marksReadWhenOpened)
        }
        SettingsSection(note: "For when the list and the email are side by side, as on an open iPhone Duo or iPad. Moving, restoring or reporting an email does the same. Otherwise you always go back to the list.") {
            Picker("After archiving or deleting", selection: $settings.afterMoving) { ForEach(AfterMoving.allCases, id: \.self) { Text($0.title) } }
        }
    }
}

private struct WritingSettings: View {
    @Bindable var settings: AppSettings
    let isFocused: FocusState<Bool>.Binding

    var body: some View {
        SettingsSection(title: "Writing", note: "Added to new emails, replies and forwards, where you can still change it. It's kept on this device and removed when you sign out.") {
            Toggle("Signature", isOn: $settings.usesSignature)
            if settings.usesSignature {
                TextField("Signature", text: $settings.signature, prompt: Text("Your signature").foregroundStyle(Color.opalGrey), axis: .vertical)
                    .lineLimit(2...8).focused(isFocused).frame(minHeight: 44).accessibilityLabel("Signature text")
            }
        }
    }
}

private struct AboutSettings: View {
    private let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

    var body: some View {
        SettingsSection(title: "Privacy") {
            Text("Your email goes only between this device and Google. \(name) has no server of its own, no ads and no analytics. It connects anywhere else only to load images in an email, or when you open a link.")
                .font(.subheadline).foregroundStyle(Color.opalGrey).padding(.vertical, 4)
        }
        SettingsSection(title: "About") { LabeledContent("Version", value: "\(version) (\(build))") }
    }
}

/// Makes the whole window light or dark, so sheets, the write page, web views and Apple's own screens all follow.
/// SwiftUI's `preferredColorScheme` reaches only what it is attached to.
struct WindowAppearance: UIViewRepresentable {
    let appearance: Appearance

    func makeUIView(context: Context) -> StyleView {
        let view = StyleView()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: StyleView, context: Context) {
        view.style = switch appearance { case .device: .unspecified; case .light: .light; case .dark: .dark }
    }

    final class StyleView: UIView {
        var style = UIUserInterfaceStyle.unspecified { didSet { apply() } }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }
        private func apply() { window?.overrideUserInterfaceStyle = style }
    }
}
