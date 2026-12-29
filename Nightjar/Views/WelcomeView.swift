import AuthenticationServices
import SwiftUI

struct WelcomeView: View {
    @Bindable var session: Session
    @Environment(\.webAuthenticationSession) private var browser

    var body: some View {
        ViewThatFits(in: .vertical) {
            // Centred on the whole screen: this page has no dock to stay clear of.
            content.frame(maxHeight: .infinity).ignoresSafeArea()
            ScrollView { content }.scrollIndicators(.never)
        }
        .background(Color.nightjarBase)
        .prompt(Prompt(title: "Couldn't sign in", text: session.errorText, choices: [.init(title: "OK")]),
                isPresented: Binding { session.errorText != nil } set: { if !$0 { session.errorText = nil } })
    }

    private var content: some View {
        VStack(spacing: 14) {
            Image(.logo).resizable().scaledToFit().frame(width: 132, height: 132).accessibilityHidden(true)
            Text(AppIdentity.name).font(.largeTitle.bold())
            Text("Your Gmail, made for the way you hold your phone.").foregroundStyle(Color.nightjarGrey).padding(.bottom, 26)
            Button { Task { await session.signIn(using: browser) } } label: {
                Group { if session.isSigningIn || session.isWaitingForSignIns { ProgressView().tint(.nightjarBase) } else { Text("Sign in with Google") } }.frame(maxWidth: 300, minHeight: 34)
            }
            .buttonStyle(.glassProminent).tint(.nightjarButton).foregroundStyle(Color.nightjarBase)
            .disabled(session.isSigningIn || session.isSigningOut || session.isWaitingForSignIns)
            Button("Try sample mail") { session.openSample() }.frame(minHeight: 44)
            Text("Email goes only between this device and Google.").font(.footnote).foregroundStyle(Color.nightjarGrey)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .padding(.vertical, 64)
        .frame(maxWidth: .infinity)
    }
}
