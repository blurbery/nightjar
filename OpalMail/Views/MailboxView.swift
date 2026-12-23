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
        .onChange(of: phase, initial: true) {
            store.isInFront = phase == .active
            AlertEvents.shared.inFront = phase == .active && !session.isSample ? store : nil
        }
        .onChange(of: store.openThread?.id, initial: true) { if let id = store.openThread?.id { session.alerts?.opened(id) } }
        .onChange(of: store.tabs) { if let tabs = store.tabs, !session.isSample { Task { await session.alerts?.use(tabs: tabs, for: store.address) } } }
        .onChange(of: phase) {
            guard phase == .background else { return }
            ExtraTime.finish(store.finishSending)
            if let alerts = session.alerts { ExtraTime.finish(alerts.clearAfterLeaving) }
        }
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
struct WideLayout: View {
    let store: MailStore
    let session: Session
    /// One movement for the menu and the page beside it. It starts as gently as it stops, and never bounces.
    private static let glide = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.42)
    @State private var showsMenu = true
    @State private var showsMenuOver = false
    /// Whether the menu has stopped moving.
    @State private var isSettled = true
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.toolbarVerticalEdge) private var dockEdge

    var body: some View {
        GeometryReader { screen in
            // The largest text needs more room than there is beside a list.
            let hasRoom = screen.size.width >= 820 && !textSize.isAccessibilitySize, shows = hasRoom ? showsMenu : showsMenuOver, width: CGFloat = hasRoom ? 230 : 300
            ZStack(alignment: .topLeading) {
                GeometryReader { proxy in
                    HStack(spacing: 0) {
                        NavigationStack { ThreadListView(store: store, session: session, isWide: true, showsMenu: hasRoom && shows, menuButtonTop: Self.menuButtonTop(inset: screen.safeAreaInsets.top, isPad: UIDevice.current.userInterfaceIdiom == .pad, isShort: height == .compact), topInset: screen.safeAreaInsets.top) { show(!shows, hasRoom) } }.frame(width: listWidth(proxy))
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
                    // Out of a keyboard's reach too, once it has gone. Any sooner would show it fading as it leaves.
                    .disabled(!shows && isSettled)
                    .accessibilityAddTraits(!hasRoom && shows ? .isModal : [])
                    .accessibilityAction(.escape) { if !hasRoom { show(false, hasRoom) } }
                    .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { if $0.translation.width < -60, abs($0.translation.height) < 60 { show(false, hasRoom) } })
            }
            .task(id: shows) {
                isSettled = false
                try? await Task.sleep(for: .seconds(0.5))
                if !Task.isCancelled { isSettled = true }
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

    /// Puts the menu button level with the buttons beside it. Upright, an open Duo's time is on the right, so the list can use
    /// the space at the top. On an iPad the time is above the list. A large iPhone on its side is short, with its bar at the top.
    static func menuButtonTop(inset: CGFloat, isPad: Bool, isShort: Bool) -> CGFloat { isPad || isShort ? inset + 4 : 27 }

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
            // It can be on either side.
            let hasDock = dockEdge != nil, dockLeads = dockEdge == .leading, edge = dockLeads ? screen.safeAreaInsets.leading : 0
            let page = screen.size.width + (dockLeads ? screen.safeAreaInsets.trailing : screen.safeAreaInsets.leading)
            ZStack(alignment: .topLeading) {
                if isOpen {
                    // Tapping anywhere else closes it, the dock included, but only the page is dimmed.
                    Color.black.opacity(0.001).onTapGesture(perform: close).accessibilityHidden(true)
                    // Beside a dock it is the page's own colour, so no line shows where it ends.
                    (hasDock ? Color.opalBase.opacity(0.55) : .black.opacity(0.4)).frame(maxWidth: hasDock ? page : .infinity).padding(.leading, edge).allowsHitTesting(false).transition(.opacity)
                    MenuView(store: store, session: session, place: .cover, close: close, done: close)
                        .padding(.top, hasDock ? 0 : max(screen.safeAreaInsets.top - MenuPanel.gap - 8, 0))
                        .modifier(MenuPanel(isBesideHinge: hasDock))
                        .frame(maxWidth: hasDock ? page - MenuPanel.gap : 340, maxHeight: .infinity, alignment: .top)
                        .padding(MenuPanel.gap).padding(.leading, edge)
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

/// Dark glass at night, pale glass by day. Its corners follow the screen's, so beside a closed Duo's hinge, where the
/// screen's are nearly square, they are too.
///
/// Made from a material and a fill, because Apple's own glass is never as dark as the page at night.
private struct MenuPanel: ViewModifier {
    /// Between it and the screen, the same on every side.
    static let gap: CGFloat = 7
    var isBesideHinge = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let hinge: Edge.Corner.Style = isBesideHinge ? .fixed(8) : .concentric(minimum: 30), round = Edge.Corner.Style.concentric(minimum: 30)
        let shape = ConcentricRectangle(topLeadingCorner: hinge, topTrailingCorner: round, bottomLeadingCorner: hinge, bottomTrailingCorner: round), isDark = scheme == .dark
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
