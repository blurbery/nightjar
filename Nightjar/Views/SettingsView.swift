import SwiftUI

struct SettingsView: View {
    let store: MailStore
    let session: Session
    @State private var asksToSignOut = false
    @State private var path: [Page] = []
    @State private var questions = RuleQuestions()
    @FocusState private var isWritingSignature: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.toolbarVerticalEdge) private var dockEdge

    private enum Page: Hashable { case labels, rules, rule(SenderRule) }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Group {
                    // Beside a dock there is no bar to hold the title.
                    if dockEdge != nil { Text("Settings").font(.title2.bold()).accessibilityAddTraits(.isHeader).listRowInsets(.init()).listRowBackground(Color.clear) }
                    AccountSettings(store: store, isSample: session.isSample, hasOthers: session.accounts.count > 1) {
                        // The keyboard would cover the question, and could still be finishing a word of the signature.
                        isWritingSignature = false
                        if session.isSample { signOut() } else { asksToSignOut = true }
                    }
                    if session.offersAlerts, let alerts = session.alerts { AlertSettings(store: store, session: session, alerts: alerts) }
                    else if let note = AlertSettings.whyNot(isSample: session.isSample, missing: Alerts.missing) {
                        SettingsSection(title: "Notifications", note: note) { LabeledContent("New email", value: "Not available") }
                    }
                    ListSettings(settings: store.settings)
                    SettingsSection {
                        pageButton("Labels") { path = [.labels] }
                        pageButton("Sender rules") { questions.whenAllowed(store) { path = [.rules] } }.disabled(session.isSigningIn)
                    }
                    ReadingSettings(settings: store.settings)
                    WritingSettings(settings: store.settings, isFocused: $isWritingSignature)
                    AboutSettings()
                }
                .listRowBackground(Color.nightjarCard)
            }
            .scrollContentBackground(.hidden)
            .background(Color.nightjarSheet)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(dockEdge == nil ? "Settings" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                // A signature can have several lines, so Return starts a new one and can't put the keyboard away.
                if isWritingSignature {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done", systemImage: "checkmark") { isWritingSignature = false }
                    }
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .labels: LabelSettings(store: store)
                case .rules: RuleSettings(store: store, questions: questions) { path.append(.rule($0)) }
                case .rule(let rule): DestinationPage(store: store, questions: questions, contact: MailContact(name: rule.address, address: rule.address), purpose: .rule(rule)) { path = [.rules] }
                }
            }
        }
        .overlay(alignment: .bottom) { ToastView(store: store).padding(.bottom, 12) }
        .modifier(LabelNamingCard(store: store))
        .modifier(RulePrompts(store: store, session: session, questions: questions))
        .prompt(signingOut, isPresented: $asksToSignOut)
        .modifier(AlertPrompt(alerts: session.alerts))
        // One from an earlier try, after Settings had been closed.
        .onAppear { session.alerts?.problem = nil }
        .presentationBackground(Color.nightjarSheet)
    }

    /// Looks like any row that leads to another page, but can ask something first.
    private func pageButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.nightjarGrey).accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
    }

    private var signingOut: Prompt {
        let hasOthers = session.accounts.count > 1
        var text = hasOthers ? "Its email stays in Gmail, and your other accounts stay signed in." : "Your email stays in Gmail."
        if store.settings.signatureToAdd != nil { text += hasOthers ? " Its signature will be removed from this device." : " Your signature will be removed from this device." }
        if let warning = store.lossWarning { text += " " + warning }
        return Prompt(title: hasOthers ? "Sign out of \(store.address)?" : "Sign out?", text: text, choices: [.init(title: "Sign out", role: .destructive) { signOut() }, .init(title: "Cancel", role: .cancel)])
    }

    /// The whole mailbox goes, and Settings with it. Another account takes its place if there is one.
    private func signOut() { Task { await session.signOut() } }
}

/// A page further into Settings, laid out like the first.
struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.toolbarVerticalEdge) private var dockEdge

    var body: some View {
        Form {
            Group {
                if dockEdge != nil { Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader).listRowInsets(.init()).listRowBackground(Color.clear) }
                content
            }
            .listRowBackground(Color.nightjarCard)
        }
        .scrollContentBackground(.hidden)
        .background(Color.nightjarSheet)
        .navigationTitle(dockEdge == nil ? title : "")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SettingsSection<Content: View>: View {
    var title: String?
    var note: String?
    @ViewBuilder let content: Content

    var body: some View {
        Section { content } header: { if let title { Text(title).foregroundStyle(Color.nightjarGrey) } } footer: { if let note { Text(note).foregroundStyle(Color.nightjarGrey) } }
    }
}

private struct AccountSettings: View {
    let store: MailStore
    let isSample: Bool
    let hasOthers: Bool
    let signOut: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        SettingsSection(title: "Account", note: hasOthers && !isSample ? "Signing out is only for the account shown here. Your others stay signed in." : nil) {
            HStack(spacing: 12) {
                ProfilePhoto(photo: store.photo, address: store.address)
                Text(store.address).truncationMode(.middle).lineLimit(2)
            }
            .frame(minHeight: 44)
            if !isSample {
                Button("Manage Google Account", systemImage: "arrow.up.right.square") { openURL(URL(string: "https://myaccount.google.com")!) }
                    .accessibilityHint("Opens in your browser")
            }
            Button(isSample ? "Leave sample mail" : "Sign out", systemImage: "rectangle.portrait.and.arrow.right", action: signOut).foregroundStyle(Color.nightjarRed)
        }
    }
}

struct AlertSettings: View {
    let store: MailStore
    let session: Session
    let alerts: Alerts

    /// Why there is no switch, so that nobody has to look for it.
    static func whyNot(isSample: Bool, missing: [String]) -> String? {
        if isSample { return "Sample mail has no notifications. Sign in with your own account to turn them on." }
        return "This copy of \(AppIdentity.name) isn't set up for notifications." + (missing.isEmpty ? "" : " It is missing \(missing.formatted(.list(type: .and))).")
    }

    var body: some View {
        SettingsSection(title: "Notifications", note: "Says who it's from and the subject. Only for Primary, never Social, Promotions or the rest.\(session.accounts.count > 1 ? " This is only for the account shown here." : "")") {
            Toggle("New email", isOn: Binding { alerts.isOn(store.address) } set: { isOn in Task { await session.setAlerts(isOn) } })
                .disabled(alerts.turningOn != nil)
        }
    }
}

/// Says why notifications couldn't be turned on.
private struct AlertPrompt: ViewModifier {
    let alerts: Alerts?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.prompt(prompt, isPresented: Binding { alerts?.problem != nil } set: { if !$0 { alerts?.problem = nil } })
    }

    private var prompt: Prompt {
        guard alerts?.problem == .notAllowed else {
            return Prompt(title: "Couldn't turn on notifications", text: "Check your connection and try again. Everything else still works.", choices: [.init(title: "OK")])
        }
        return Prompt(title: "Notifications are off", text: "Your device is set not to show notifications from \(AppIdentity.name). You can change that in its settings.", choices: [
            .init(title: "Open settings") { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) } }, .init(title: "Not now", role: .cancel),
        ])
    }
}

private struct ListSettings: View {
    @Bindable var settings: AppSettings

    var body: some View {
        SettingsSection {
            Picker("Appearance", selection: $settings.appearance) { ForEach(Appearance.allCases, id: \.self) { Text($0.title) } }
        }
        SettingsSection(title: "Email list", note: "The first button is nearest the edge, and is what swiping all the way across does. Bin, Spam and Drafts keep their own swipes.") {
            Picker("Preview", selection: $settings.previewLines) {
                Text("None").tag(0)
                Text("1 line").tag(1)
                Text("2 lines").tag(2)
            }
            swipePickers("Swipe left", $settings.swipeLeft)
            swipePickers("Swipe right", $settings.swipeRight)
        }
    }

    @ViewBuilder private func swipePickers(_ title: String, _ swipe: Binding<Swipe>) -> some View {
        Picker(title, selection: swipe.first) { ForEach(SwipeAction.choices, id: \.self) { Text($0.title) } }
        Picker("Second button", selection: swipe.second) { ForEach(SwipeAction.choices.filter { $0 != swipe.wrappedValue.first || $0 == .nothing }, id: \.self) { Text($0.title) } }
            .accessibilityLabel("\(title), second button")
    }
}

private struct ReadingSettings: View {
    @Bindable var settings: AppSettings

    var body: some View {
        SettingsSection(title: "Reading", note: "Loading images can tell senders you opened their email. Tapping Load images in an email trusts its sender from then on. In Spam and Bin, images always wait for you to ask.") {
            Picker("Load images", selection: $settings.images) { ForEach(ImageLoading.allCases, id: \.self) { Text($0.title) } }
            if !settings.trustedSenders.isEmpty {
                Button("Forget \(settings.trustedSenders.count == 1 ? "1 trusted sender" : "\(settings.trustedSenders.count) trusted senders")") { withAnimation(.snappy) { settings.forgetTrustedSenders() } }
                    .foregroundStyle(Color.nightjarRed)
            }
            Toggle("Mark as read when opened", isOn: $settings.marksReadWhenOpened)
        }
        SettingsSection(title: "Experimental", note: "In dark mode, emails designed on white are redrawn on black. Photos and strong colours stay as they are. If one looks wrong, tap Original colours above it.") {
            Toggle("Dark emails", isOn: $settings.darkensEmails)
        }
        SettingsSection(title: "After archiving or deleting", note: "Moving, restoring or reporting an email does the same.") {
            Picker("Closed or iPhone", selection: $settings.afterMovingAlone) { ForEach(AfterMoving.allCases, id: \.self) { Text($0.title) } }
            Picker("Open or iPad", selection: $settings.afterMoving) { ForEach(AfterMoving.allCases, id: \.self) { Text($0.title) } }
        }
    }
}

private struct WritingSettings: View {
    @Bindable var settings: AppSettings
    let isFocused: FocusState<Bool>.Binding

    var body: some View {
        SettingsSection(title: "Writing", note: "Added to new emails, replies and forwards, where you can still change it. It's only for this account, kept on this device and removed when you sign out.") {
            Toggle("Signature", isOn: $settings.usesSignature)
            if settings.usesSignature {
                TextField("Signature", text: $settings.signature, prompt: Text("Your signature").foregroundStyle(Color.nightjarGrey), axis: .vertical)
                    .lineLimit(2...8).focused(isFocused).frame(minHeight: 44).accessibilityLabel("Signature text")
            }
        }
    }
}

private struct AboutSettings: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

    var body: some View {
        SettingsSection(title: "Privacy") {
            Text("Your email goes only between this device and Google. \(AppIdentity.name) has no ads and no analytics. It connects anywhere else only to load images in an email, when you open a link, or for notifications. Those use a small server that wakes this device and never sees your email or your sign-in.")
                .font(.subheadline).foregroundStyle(Color.nightjarGrey).padding(.vertical, 4)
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
