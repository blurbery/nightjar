import AuthenticationServices
import SwiftUI

/// Chooses the layout: one column with a dock or bars, or three columns side by side.
struct MailboxView: View {
    let store: MailStore
    let session: Session
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var phase
    @State private var hasStarted = false

    var body: some View {
        Group {
            if width == .regular { WideLayout(store: store, session: session) } else { CompactLayout(store: store, session: session) }
        }
        .sheet(item: Bindable(store).draft) { ComposeView(store: store, session: session, draft: $0) }
        .sheet(isPresented: Bindable(store).isShowingSettings) { SettingsView(store: store, session: session) }
        .sheet(item: Bindable(store).sender, onDismiss: store.leftSender) { SenderView(store: store, session: session, profile: $0) }
        .background { FilePresenter(shown: store.received.shown) { store.received.close(saved: $0) }.frame(width: 0, height: 0).accessibilityHidden(true) }
        .prompt(store.received.prompt ?? Prompt(title: "", choices: []), isPresented: Binding { store.received.prompt != nil } set: { if !$0 { store.received.prompt = nil } })
        .modifier(SignInPrompt(store: store, session: session))
        .modifier(LabelNamingCard(store: store, isInFront: !store.isShowingSettings && store.sender == nil))
        .prompt(Prompt(title: "Delete this draft?", text: "It can't be brought back.", choices: [
            .init(title: "Delete", role: .destructive) { [draft = store.draftToDelete] in if let draft { store.deleteDraft(draft) } }, .init(title: "Keep", role: .cancel),
        ]), isPresented: Binding { store.draftToDelete != nil } set: { if !$0 { store.draftToDelete = nil } })
        .task {
            guard !hasStarted else { return }
            hasStarted = true
            WebEngine.warmUp()
            await store.start()
        }
        // Runs only while the app is in front.
        .task(id: phase) { if phase == .active { await store.watchForMail() } }
        .onChange(of: phase, initial: true) { store.isInFront = phase == .active }
        .onChange(of: phase) { if phase == .background { ExtraTime.finish(store.finishSending) } }
        .onChange(of: phase) { old, new in
            if new == .active, old != .active, hasStarted { Task { await store.refresh() } }
        }
    }
}

/// Google ends sign-ins now and then, and every 7 days while its project is in testing.
private struct SignInPrompt: ViewModifier {
    @Bindable var store: MailStore
    let session: Session
    @State private var isShown = false
    @Environment(\.webAuthenticationSession) private var browser

    func body(content: Content) -> some View {
        content
            .onChange(of: store.needsSignIn, initial: true) { isShown = store.needsSignIn && store.draft == nil }
            .prompt(Prompt(title: "Sign in again", text: "Google needs you to sign in again before Opal Mail can load or change your email.", choices: [
                .init(title: "Not now", role: .cancel),
                .init(title: "Sign in") { Task { await session.signInAgain(using: browser) } },
            ]), isPresented: $isShown)
            .prompt(Prompt(title: "Couldn't sign in", text: session.errorText, choices: [.init(title: "OK")]),
                    isPresented: Binding { session.errorText != nil && store.draft == nil && store.sender == nil && !store.isShowingSettings } set: { if !$0 { session.errorText = nil } })
    }
}

/// Closed Duo and iPhone.
private struct CompactLayout: View {
    let store: MailStore
    let session: Session
    @State private var showsMenu = false

    var body: some View {
        NavigationStack(path: path) {
            ThreadListView(store: store, session: session, isWide: false) { withAnimation(.snappy) { showsMenu = true } }
                .navigationDestination(for: String.self) { id in ThreadView(store: store, isWide: false).id(id) }
        }
        // Folding while choosing emails: the choice is what matters now, not the email that was open beside it.
        .onAppear {
            store.isBesideList = false
            if store.isSelecting { store.closeThread() }
        }
        .onChange(of: store.isSelecting) { if store.isSelecting { store.closeThread() } }
        .accessibilityHidden(showsMenu)
        .overlay { Drawer(isOpen: showsMenu, close: close) { MenuView(store: store, onPick: close) } }
    }

    private func close() { withAnimation(.snappy) { showsMenu = false } }

    private var path: Binding<[String]> {
        Binding { store.isSelecting ? [] : store.openThread.map { [$0.id] } ?? [] } set: { if $0.isEmpty { store.closeThread() } }
    }
}

/// Open Duo and iPad: Apple's own sidebar, then the list and message side by side.
/// Two columns, not three, because the system lays a third over the list at the Duo's width.
private struct WideLayout: View {
    let store: MailStore
    let session: Session
    @State private var columns = NavigationSplitViewVisibility.all
    @Environment(\.toolbarVerticalEdge) private var dockEdge

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(store: store).navigationSplitViewColumnWidth(216)
        } detail: {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    NavigationStack { ThreadListView(store: store, session: session, isWide: true) {} }.frame(width: listWidth(proxy))
                    Divider().ignoresSafeArea()
                    NavigationStack { detail.toolbar { ComposeItem(store: store, placement: dockEdge == nil ? .topBarTrailing : .bottomBar) } }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onAppear { store.isBesideList = true }
    }

    /// The list ends at the Duo's fold. Without one, it takes a comfortable share of the space beside the sidebar.
    private func listWidth(_ proxy: GeometryProxy) -> CGFloat {
        if let fold = proxy.reservedRegions(kind: .division, options: .includeInactive).first?.frame, fold.height > fold.width, fold.midX >= 240, fold.midX <= proxy.size.width - 240 {
            return fold.midX
        }
        return min(340, max(260, proxy.size.width * 0.42))
    }

    @ViewBuilder private var detail: some View {
        if store.isSelecting {
            ContentUnavailableView("\(store.selection.count) selected", systemImage: "checkmark.circle", description: Text("Use the buttons to act on all of them."))
                .background(Color.opalBase)
                .toolbar { ActionItems(store: store, targets: store.selectedThreads, box: store.scope, placement: .topBarTrailing, isSelection: true) }
        } else if let thread = store.openThread {
            ThreadView(store: store, isWide: true).id(thread.id)
        } else {
            EmptyScreen(title: "No email open", text: "Choose one from the list.").background(Color.opalBase)
        }
    }
}

/// A menu that slides over the screen from the left.
private struct Drawer<Content: View>: View {
    let isOpen: Bool
    let close: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .leading) {
            if isOpen {
                Color.black.opacity(0.4).ignoresSafeArea().onTapGesture(perform: close).transition(.opacity).accessibilityHidden(true)
                content
                    .frame(maxWidth: 318)
                    .background(Color.opalSide, in: .rect(cornerRadius: 34))
                    .clipShape(.rect(cornerRadius: 34))
                    .padding(8)
                    .transition(.move(edge: .leading))
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape, close)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .ignoresSafeArea(edges: [.horizontal, .bottom])
    }
}
