import AuthenticationServices
import SwiftUI

struct WelcomeView: View {
    @Bindable var session: Session
    @Environment(\.webAuthenticationSession) private var browser

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Centred on the whole screen: this page has no dock to stay clear of.
        .ignoresSafeArea()
        .background(.background)
        .alert("Couldn't sign in", isPresented: Binding { session.errorText != nil } set: { if !$0 { session.errorText = nil } }) {
            Button("OK", role: .cancel) {}
        } message: { Text(session.errorText ?? "") }
    }

    private var content: some View {
        VStack(spacing: 14) {
            Image(.logo).resizable().frame(width: 108, height: 108).clipShape(.rect(cornerRadius: 25)).accessibilityHidden(true)
            Text("Opal Mail").font(.largeTitle.bold())
            Text("Your Gmail, made for the way you hold your phone.").foregroundStyle(.secondary).padding(.bottom, 26)
            Button { Task { await session.signIn(using: browser) } } label: {
                Group { if session.isSigningIn { ProgressView() } else { Text("Sign in with Google") } }.frame(maxWidth: 300, minHeight: 34)
            }
            .buttonStyle(.glassProminent).tint(.opalButton)
            .disabled(session.isSigningIn)
            Button("Try sample mail") { session.openSample() }.frame(minHeight: 44)
            Text("Email goes only between this device and Google.").font(.footnote).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .padding(.vertical, 64)
        .frame(maxWidth: .infinity)
    }
}
