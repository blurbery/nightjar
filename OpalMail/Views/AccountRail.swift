import AuthenticationServices
import SwiftUI

/// Down the left of the menu: every account, and Settings.
struct AccountRail: View {
    static let width: CGFloat = 58
    let store: MailStore
    let session: Session
    /// Shows or hides the folders beside it. Nil where the menu as a whole opens and closes.
    var toggleFolders: (() -> Void)?
    var showsFolders = true
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(session.accounts, id: \.self) { AccountButton(session: session, address: $0, isCurrent: store.address.isSameAccount(as: $0)) }
                    AddAccountButton(session: session)
                }
            }
            .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
            if let toggleFolders {
                Button(showsFolders ? "Hide folders" : "Show folders", systemImage: "sidebar.left", action: toggleFolders)
                    .labelStyle(.iconOnly).font(.system(size: 20)).foregroundStyle(Color.opalMenuInk).buttonStyle(.plain).frame(width: 44, height: 44).contentShape(.rect)
            }
            Button("Settings", systemImage: "gearshape", action: openSettings)
                .labelStyle(.iconOnly).font(.system(size: 21)).foregroundStyle(Color.opalMenuInk).buttonStyle(.plain).frame(width: 44, height: 44).contentShape(.rect)
        }
        .padding(.top, 18).padding(.bottom, 16)
        .frame(width: Self.width)
        .background(Color.opalVeil(light: 0.03, dark: 0.035))
        .overlay(alignment: .trailing) { Rectangle().fill(Color.opalVeil(light: 0.08, dark: 0.08)).frame(width: 0.5) }
    }
}

/// An account's photo, with a ring if its mail is open. More taps while one is being opened do nothing.
private struct AccountButton: View {
    let session: Session
    let address: String
    let isCurrent: Bool

    var body: some View {
        let isOpening = session.opening == address
        Button { Task { await session.open(address) } } label: {
            ProfilePhoto(photo: session.photo(of: address), address: address)
                .opacity(isOpening ? 0.4 : 1)
                .overlay { if isOpening { ProgressView() } }
                .padding(3).overlay { if isCurrent { Circle().strokeBorder(Color.opalButton, lineWidth: 2) } }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isCurrent ? "Current account, \(address)" : "Switch to \(address)")
        .accessibilityValue(isOpening ? "Opening" : "")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

private struct AddAccountButton: View {
    let session: Session
    @Environment(\.webAuthenticationSession) private var browser

    var body: some View {
        Button {
            if session.isSample { session.explainsAdding = true } else { Task { await session.signIn(using: browser) } }
        } label: {
            Group { if session.isSigningIn || session.isSigningOut { ProgressView() } else { Image(systemName: "plus").font(.system(size: 17, weight: .medium)).foregroundStyle(Color.opalMenuInk) } }
                .frame(width: 38, height: 38)
                .background(Color.opalVeil(light: 0.04, dark: 0.06), in: .circle)
                .overlay { Circle().strokeBorder(Color.opalVeil(light: 0.1, dark: 0.12), lineWidth: 1) }
                .frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add account")
        .accessibilityValue(session.isSigningIn ? "Signing in" : session.isSigningOut ? "Signing out" : "")
    }
}

/// What can come up when changing or adding accounts.
struct AccountPrompts: ViewModifier {
    @Bindable var session: Session

    func body(content: Content) -> some View {
        content
            .prompt(Prompt(title: "Switch account?", text: session.leaving.flatMap { MailStore.lossWarning($0.changes) }, choices: [
                .init(title: "Switch", role: .destructive) { [leaving = session.leaving] in
                    if let leaving { Task { await session.open(leaving.address, losing: leaving.changes) } }
                },
                .init(title: "Cancel", role: .cancel),
            ]), isPresented: Binding { session.leaving != nil } set: { if !$0 { session.leaving = nil } })
            .prompt(Prompt(title: "This is sample mail", text: "Adding an account needs a real sign-in with Google. To do that, open Settings and tap “Leave sample mail”.", choices: [.init(title: "OK")]), isPresented: $session.explainsAdding)
    }
}
