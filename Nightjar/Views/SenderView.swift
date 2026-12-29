import AuthenticationServices
import SwiftUI

/// Who an email is from: their address, and the last few emails from it.
struct SenderView: View {
    let store: MailStore
    let session: Session
    let profile: SenderProfile
    @State private var hasCopied = false
    @State private var path: [DestinationPage.Purpose] = []
    @State private var questions = RuleQuestions()
    @Environment(\.webAuthenticationSession) private var browser
    @Environment(\.toolbarVerticalEdge) private var dockEdge

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Group {
                    Section { header }.listRowBackground(Color.clear).listRowInsets(.init())
                    Section { Button("New email", systemImage: "square.and.pencil") { store.composeToSender() } }
                    if !store.isOwn(profile) {
                        images
                        moving
                    }
                    Section { recent } header: { Text("Recent emails").foregroundStyle(Color.nightjarGrey) }
                }
                .listRowBackground(Color.nightjarCard)
            }
            .scrollContentBackground(.hidden)
            .background(Color.nightjarSheet)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { store.sender = nil } } }
            .navigationDestination(for: DestinationPage.Purpose.self) { purpose in DestinationPage(store: store, questions: questions, contact: profile.contact, purpose: purpose) { path = [] } }
        }
        .overlay(alignment: .bottom) { ToastView(store: store).padding(.bottom, 12) }
        .modifier(LabelNamingCard(store: store))
        .modifier(RulePrompts(store: store, session: session, questions: questions))
        .presentationBackground(Color.nightjarSheet)
    }

    /// The address is as easy to see as the name, because anyone can write any name.
    private var header: some View {
        VStack(spacing: 10) {
            Avatar(name: profile.contact.name, size: 72)
            Text(profile.contact.name).font(.title2.bold()).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            Button {
                UIPasteboard.general.string = profile.contact.address
                hasCopied = true
                AccessibilityNotification.Announcement("Copied").post()
            } label: {
                HStack(spacing: 8) {
                    Text(profile.contact.address).multilineTextAlignment(.center)
                    Image(systemName: hasCopied ? "checkmark" : "doc.on.doc").font(.subheadline).foregroundStyle(.tint)
                }
                .fontWeight(.medium)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Copies the address")
        }
        .frame(maxWidth: .infinity)
    }

    private var images: some View {
        Section {
            Toggle("Always load images", isOn: Binding { store.settings.trustsImages(from: profile.contact.address) } set: { store.settings.trustImages(from: profile.contact.address, $0) })
        } footer: { Text("Turns on by itself when you load images in one of their emails. Never in Spam or Bin.").foregroundStyle(Color.nightjarGrey) }
    }

    /// A rule for what is still to come, and a move for what is already here, kept clearly apart.
    @ViewBuilder private var moving: some View {
        let rules = store.rules(for: profile.contact.address)
        Section {
            if store.canSetRules {
                LabeledContent("New emails go to") {
                    if store.rules != nil { Text(rules.isEmpty ? "No rule" : rules.map(store.place).formatted()) } else if store.rulesError != nil { Text("Couldn't check") } else { ProgressView() }
                }
            }
            if rules.count > 1 {
                ForEach(rules) { rule in Button("Change “\(store.place(of: rule))”", systemImage: "arrow.turn.down.right") { path = [.rule(rule)] } }
            } else {
                Button("Always move to…", systemImage: "arrow.turn.down.right") {
                    questions.whenAllowed(store) {
                        Task {
                            let rules = await store.knownRules(for: profile.contact.address)
                            // With several, each has a button of its own here.
                            if rules.count < 2, store.rules != nil { path = [.rule(rules.first)] }
                        }
                    }
                }
                if let rule = rules.first { Button("Remove rule", systemImage: "minus.circle") { questions.removing = (rule, profile.contact) }.foregroundStyle(Color.nightjarRed) }
            }
        } footer: { Text(rules.count > 1 ? "Gmail has \(rules.count) rules for this sender. Each is changed or removed by itself." : "A rule for new emails, kept by Gmail.").foregroundStyle(Color.nightjarGrey) }
        .disabled(store.isChangingRules || session.isSigningIn)
        Section { Button("Move all emails…", systemImage: "folder") { path = [.move] } } footer: { Text("Moves the emails you have now, once.").foregroundStyle(Color.nightjarGrey) }
    }

    @ViewBuilder private var recent: some View {
        if let error = profile.errorText {
            VStack(alignment: .leading, spacing: 4) {
                Text(error).foregroundStyle(Color.nightjarGrey)
                if store.needsSignIn { Button("Sign in again") { Task { await session.signIn(using: browser, as: store.address) } }.frame(minHeight: 44).disabled(session.isSigningIn) }
                else { Button("Try again") { store.loadSender() }.frame(minHeight: 44) }
            }
        } else if let emails = profile.emails {
            if emails.isEmpty { Text("No emails from this address outside Spam and Bin.").foregroundStyle(Color.nightjarGrey) }
            ForEach(emails) { email in
                Button { store.open(email) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if email.isUnread { Circle().fill(.blue).frame(width: 9, height: 9).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 } }
                            Text(email.subject).fontWeight(email.isUnread ? .bold : .regular).lineLimit(2)
                        }
                        Text(email.date.inFull()).font(.footnote).foregroundStyle(Color.nightjarGrey)
                    }
                    .foregroundStyle(Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
                .accessibilityLabel("\(email.isUnread ? "Unread, " : "")\(email.subject), \(email.date.inFull())")
            }
        } else { ProgressView().frame(maxWidth: .infinity, minHeight: 44).accessibilityLabel("Loading recent emails") }
    }
}
