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
        .overlay { MenuDrawer(store: store, session: session, isOpen: showsMenu, close: close) }
    }

    private func close() { withAnimation(.snappy) { showsMenu = false } }

    private var path: Binding<[String]> {
        Binding { store.isSelecting ? [] : store.openThread.map { [$0.id] } ?? [] } set: { if $0.isEmpty { store.closeThread() } }
    }
}

/// Open Duo and iPad: the menu, then the list and message side by side. The menu slides in and out in one piece. If there is
/// room it moves the list along. If there isn't, such as on a Duo held upright, it comes over the list.
private struct WideLayout: View {
    let store: MailStore
    let session: Session
    /// One movement for the menu and the page beside it, with no bounce.
    private static let glide = Animation.smooth(duration: 0.38)
    @State private var showsMenu = true
    @State private var showsMenuOver = false
    /// How far down the list's title is.
    @State private var titleLevel: CGFloat = 48
    @Environment(\.toolbarVerticalEdge) private var dockEdge

    var body: some View {
        GeometryReader { screen in
            let hasRoom = screen.size.width >= 820, shows = hasRoom ? showsMenu : showsMenuOver, width: CGFloat = hasRoom ? 230 : 300
            ZStack(alignment: .topLeading) {
                GeometryReader { proxy in
                    HStack(spacing: 0) {
                        NavigationStack { ThreadListView(store: store, session: session, isWide: true, leavesRoomForMenuButton: !hasRoom || !shows, titleMoved: { titleLevel = $0 }) {} }.frame(width: listWidth(proxy))
                        Divider().ignoresSafeArea()
                        NavigationStack { detail.toolbar { ComposeItem(store: store, placement: dockEdge == nil ? .topBarTrailing : .bottomBar) } }
                    }
                }
                .padding(.leading, hasRoom && shows ? width + MenuPanel.gap * 2 : 0)
                .accessibilityHidden(!hasRoom && shows)
                if !hasRoom, shows { Color.black.opacity(0.4).ignoresSafeArea().onTapGesture { show(false, hasRoom) }.transition(.opacity).accessibilityHidden(true) }
                // Always there, so it only has to slide. Making it each time is what would make it stutter.
                MenuView(store: store, session: session, place: .wide(isTight: hasRoom)) { show(false, hasRoom) } done: { if !hasRoom { show(false, hasRoom) } }
                    .padding(.top, topRoom(screen.safeAreaInsets.top))
                    .modifier(MenuPanel())
                    // On a tall screen it is no longer than it would be on a wide one.
                    .frame(width: width).frame(maxHeight: hasRoom ? .infinity : min(660, screen.size.height * 0.75), alignment: .top)
                    .padding(MenuPanel.gap)
                    .ignoresSafeArea(edges: [.vertical, .leading])
                    .offset(x: shows ? 0 : -width - 60)
                    .allowsHitTesting(shows).accessibilityHidden(!shows)
                    .accessibilityAction(.escape) { if !hasRoom { show(false, hasRoom) } }
                    .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { if $0.translation.width < -60, abs($0.translation.height) < 60 { show(false, hasRoom) } })
                // One button for both, always level with the title. It rides on the menu's corner as that slides away, and
                // stops beside the title.
                // While searching or selecting there is no title.
                if shows || !store.isSelecting && store.activeSearch == nil {
                    Button(shows ? "Hide menu" : "Show menu", systemImage: "sidebar.left") { show(!shows, hasRoom) }
                        .labelStyle(.iconOnly).font(.body.weight(.medium)).foregroundStyle(Color.opalMenuInk).buttonStyle(.plain)
                        .frame(width: 42, height: 42).contentShape(.circle).glassEffect(.regular.interactive(), in: .circle)
                        .position(x: shows ? MenuPanel.gap + width - 32 : 37, y: titleLevel)
                        .ignoresSafeArea()
                }
            }
            // Turned, so it has a place of its own again.
            .onChange(of: hasRoom) { showsMenuOver = false }
        }
        .background(Color.opalBase)
        .onAppear { store.isBesideList = true }
    }

    private func show(_ shows: Bool, _ hasRoom: Bool) { withAnimation(Self.glide) { if hasRoom { showsMenu = shows } else { showsMenuOver = shows } } }
    /// An iPad shows the time at the top. An open Duo leaves far more room there than the menu needs.
    private func topRoom(_ inset: CGFloat) -> CGFloat { min(max(inset - MenuPanel.gap - 8, 0), 20) }

    /// The list ends at the Duo's fold. Without one, it takes a comfortable share of the space beside the sidebar.
    private func listWidth(_ proxy: GeometryProxy) -> CGFloat {
        if let fold = proxy.reservedRegions(kind: .division, options: .includeInactive).first?.frame, fold.height > fold.width, fold.midX >= 225, fold.midX <= proxy.size.width - 240 {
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

/// The menu, sliding over the page of a closed Duo or an iPhone.
private struct MenuDrawer: View {
    let store: MailStore
    let session: Session
    let isOpen: Bool
    let close: () -> Void
    @Environment(\.toolbarVerticalEdge) private var dockEdge

    var body: some View {
        GeometryReader { screen in
            // A closed Duo's dock stays bright, so the time and buttons are in view, and the menu fills the page beside it.
            let hasDock = dockEdge != nil, page = screen.safeAreaInsets.leading + screen.size.width
            ZStack(alignment: .topLeading) {
                if isOpen {
                    // Tapping anywhere else closes it, the dock included, but only the page is dimmed.
                    Color.black.opacity(0.001).onTapGesture(perform: close).accessibilityHidden(true)
                    // Beside a dock it is the page's own colour, so no line shows where it ends.
                    (hasDock ? Color.opalBase.opacity(0.55) : .black.opacity(0.4)).frame(maxWidth: hasDock ? page : .infinity).allowsHitTesting(false).transition(.opacity)
                    MenuView(store: store, session: session, place: .cover, close: close, done: close)
                        .padding(.top, hasDock ? 0 : max(screen.safeAreaInsets.top - MenuPanel.gap - 8, 0))
                        .modifier(MenuPanel())
                        .frame(maxWidth: hasDock ? page - MenuPanel.gap : 340, maxHeight: .infinity, alignment: .top)
                        .padding(MenuPanel.gap)
                        .gesture(DragGesture(minimumDistance: 30).onEnded { if $0.translation.width < -60, abs($0.translation.height) < 60 { close() } })
                        .transition(.move(edge: .leading))
                        .accessibilityAddTraits(.isModal)
                        .accessibilityAction(.escape, close)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea()
        }
    }
}

/// Dark glass at night, pale glass by day. Its corners follow the screen's, but are always round, even beside a closed Duo's
/// hinge where the screen's are nearly square.
///
/// Made from a material and a fill, because Apple's own glass is never as dark as the page at night.
private struct MenuPanel: ViewModifier {
    /// Between it and the screen, the same on every side.
    static let gap: CGFloat = 7
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: 30), isUniform: false), isDark = scheme == .dark
        content
            .clipShape(shape)
            .background {
                ZStack {
                    if isDark { shape.fill(.ultraThinMaterial) } else { shape.fill(.regularMaterial) }
                    // Enough to read over anything, and still let a little of it through.
                    shape.fill(Color.opalMenu.opacity(isDark ? 0.8 : 0.72))
                    if isDark {
                        // Something for the glass to catch where there is nothing behind it.
                        shape.fill(LinearGradient(colors: [.white.opacity(0.06), .clear], startPoint: .topLeading, endPoint: .center))
                        shape.fill(RadialGradient(colors: [.opalButton.opacity(0.1), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 260))
                        shape.fill(RadialGradient(colors: [.opalOrange.opacity(0.05), .clear], center: .topTrailing, startRadius: 0, endRadius: 200))
                    }
                }
                .shadow(color: .black.opacity(isDark ? 0.5 : 0.12), radius: isDark ? 24 : 20, y: isDark ? 10 : 8)
            }
            .overlay {
                shape.stroke(LinearGradient(colors: isDark ? [.white.opacity(0.22), .white.opacity(0.07), .white.opacity(0.12)] : [.black.opacity(0.07), .black.opacity(0.1)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}
