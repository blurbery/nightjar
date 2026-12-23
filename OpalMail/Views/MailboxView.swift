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
    @State private var showsMenu = true
    @State private var showsMenuOver = false
    /// Whether the open email was asked to fill the screen.
    @State private var expands = false
    /// Slides the menu, the list and the email.
    @State private var mover = Mover()
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.toolbarVerticalEdge) private var dockEdge
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        GeometryReader { screen in
            // The largest text needs more room than there is beside a list.
            let isPad = UIDevice.current.userInterfaceIdiom == .pad, room = screen.size.width - (isPad ? SideDock.width : 0)
            let hasRoom = Self.hasRoomForMenu(in: room) && !textSize.isAccessibilitySize, width: CGFloat = hasRoom ? 230 : 300
            // Only an open email can fill the screen. The list and menu wait off its left side, as they were.
            let canExpand = store.openThread != nil && !store.isSelecting, isExpanded = expands && canExpand
            let shows = !isExpanded && (hasRoom ? showsMenu : showsMenuOver)
            let top = Self.menuButtonTop(inset: screen.safeAreaInsets.top, isPad: isPad, isShort: height == .compact)
            let fold = Self.fold(in: screen), line = 1 / displayScale
            let places = { (menu: Bool, expanded: Bool) in
                var places = Self.places(in: room, menu: hasRoom && menu ? width + MenuPanel.gap * 2 : 0, fold: fold, isExpanded: expanded, line: line)
                places.menuX = !expanded && (hasRoom ? menu : showsMenuOver) ? 0 : -width - 60
                return places
            }
            // Where everything rests, and how it is laid out, which is different while it moves.
            let now = places(showsMenu, isExpanded), laid = mover.laid ?? Laid(now)
            // With a bar along the top, the email's page is moved by laying it out, so that the bar keeps beside the list.
            let carries = !isPad && dockEdge == nil
            let heldWidth = carries && mover.isMoving ? room - laid.emailX : nil
            let slide = carries ? Moved() : Moved(mover: mover, idle: now.emailX, rest: laid.emailX)
            let toggleMenu = {
                if hasRoom { move(from: now, to: places(!shows, false)) { showsMenu = !shows } }
                else { move(from: now, to: Places(menuX: shows ? -width - 60 : 0, listX: now.listX, listWidth: now.listWidth, emailX: now.emailX)) { showsMenuOver = !shows } }
            }
            let hideMenuOver = { if !hasRoom, shows { toggleMenu() } }
            ZStack(alignment: .topLeading) {
                NavigationStack { ThreadListView(store: store, session: session, isWide: true, isCovered: isExpanded, edge: ListEdge(mover: mover), showsMenu: hasRoom && shows, menuButtonTop: top, topInset: screen.safeAreaInsets.top, openMenu: toggleMenu) }
                    .frame(width: laid.listWidth)
                    // Its edge passes over the rows. They are cut to fit once, when it stops.
                    .modifier(ListEdge.Cut(mover: mover))
                    .padding(.leading, laid.listX)
                    .modifier(Moved(mover: mover, part: \.listX, idle: now.listX, rest: laid.listX))
                    .disabled(isExpanded && !mover.isMoving).accessibilityHidden(isExpanded || !hasRoom && shows)
                    // Beside a camera there is room at the edge where the end of the list would still show.
                    .opacity(isExpanded && !mover.isMoving && screen.safeAreaInsets.leading > 0 ? 0 : 1)
                    .zIndex(1)
                Rectangle().fill(Color(.separator)).frame(width: line).ignoresSafeArea().modifier(Moved(mover: mover, part: \.listEnd, idle: now.listEnd)).opacity(isExpanded ? 0 : 1).zIndex(1).accessibilityHidden(true)
                HStack(spacing: 0) {
                    NavigationStack {
                        detail(isExpanded, buttonTop: isPad || dockEdge != nil ? top : nil, topInset: screen.safeAreaInsets.top, hasSideDock: isPad, inset: carries ? 0 : laid.emailX - laid.pageX, slide: slide, heldWidth: heldWidth) {
                            move(from: now, to: places(showsMenu, !isExpanded && canExpand)) { expands = !isExpanded }
                        }
                        .toolbar { if !isPad { ComposeItem(store: store, placement: dockEdge == nil ? .topBarTrailing : .bottomBar) } }
                        .toolbarVisibility(isPad ? .hidden : .automatic, for: .navigationBar)
                    }
                    if isPad {
                        // Laid over its place, so that a short window or a keyboard can't make the whole row taller.
                        Color.clear.frame(width: SideDock.width).overlay { SideDock(store: store, top: max(top - screen.safeAreaInsets.top, 0)) }.ignoresSafeArea(.keyboard)
                    }
                }
                .modifier(PageEdge(mover: carries ? mover : nil, rest: carries ? now.emailX : laid.pageX))
                .accessibilityHidden(!hasRoom && shows)
                Group {
                    if !hasRoom { MenuShade(mover: mover, idle: now.menuX, hidden: -width - 60).onTapGesture(perform: hideMenuOver).allowsHitTesting(shows) }
                    // Always there, so it only has to slide. Making it each time is what would make it stutter.
                    MenuView(store: store, session: session, place: .wide(isTight: hasRoom)) { if shows { toggleMenu() } } done: { hideMenuOver() }
                        .padding(.top, topRoom(screen.safeAreaInsets.top))
                        .modifier(MenuPanel())
                        // On a tall screen it is no longer than it would be on a wide one.
                        .frame(width: width).frame(maxHeight: hasRoom ? .infinity : min(660, screen.size.height * 0.75), alignment: .top)
                        .padding(MenuPanel.gap)
                        .ignoresSafeArea(edges: [.vertical, .leading])
                        .modifier(Moved(mover: mover, part: \.menuX, idle: now.menuX))
                        .allowsHitTesting(shows).accessibilityHidden(!shows)
                        // Out of a keyboard's reach too, once it has gone. Any sooner would show it fading as it leaves.
                        .disabled(!shows && !mover.isMoving)
                        .accessibilityAddTraits(!hasRoom && shows ? .isModal : [])
                        .accessibilityAction(.escape) { hideMenuOver() }
                        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { if $0.translation.width < -60, abs($0.translation.height) < 60, shows { toggleMenu() } })
                }
                .zIndex(2)
            }
            // Turned, so it has a place of its own again.
            .onChange(of: hasRoom) { showsMenuOver = false }
            // Back to the list once there is no email to fill the screen, so the next one opens beside it.
            .onChange(of: isExpanded) { if !isExpanded { expands = false } }
        }
        .background(Color.opalBase)
        .onAppear { store.isBesideList = true }
        .onDisappear { mover.stop() }
    }

    /// Sets everything sliding to where `change` puts it. With Reduce Motion it is there at once.
    private func move(from now: Places, to: Places, _ change: () -> Void) {
        mover.move(from: now, to: to, scale: displayScale, isInstant: reducesMotion)
        change()
    }

    /// Where the list and the email are with a menu this wide beside them, or with the email filling the screen. `line` is
    /// the width of the line between them.
    static func places(in width: CGFloat, menu: CGFloat, fold: CGFloat?, isExpanded: Bool, line: CGFloat) -> Places {
        let list = listWidth(in: width, menu: menu, fold: fold)
        return Places(menuX: 0, listX: isExpanded ? -list : menu, listWidth: list, emailX: isExpanded ? line : menu + list + line)
    }

    /// An iPad shows the time at the top. An open Duo leaves far more room there than the menu needs.
    private func topRoom(_ inset: CGFloat) -> CGFloat { min(max(inset - MenuPanel.gap - 8, 0), 20) }

    /// Puts the menu button level with the buttons beside it. Upright, an open Duo's time is on the right, so the list can use
    /// the space at the top. On an iPad the time is above the list. A large iPhone on its side is short, with its bar at the top.
    static func menuButtonTop(inset: CGFloat, isPad: Bool, isShort: Bool) -> CGFloat { isPad || isShort ? inset + 4 : 27 }

    /// Whether the menu fits beside a list and an email, without squeezing the email.
    static func hasRoomForMenu(in width: CGFloat) -> Bool { width >= 820 }

    /// Beside the menu, the list ends at the Duo's fold. Without the menu it stops a little sooner, so the email gets more of
    /// the room. Where there is no fold, it takes a comfortable share of the space.
    static func listWidth(in width: CGFloat, menu: CGFloat, fold: CGFloat?) -> CGFloat {
        let room = width - menu
        if let fold, fold - menu >= 225, fold <= width - 240 { return menu > 0 ? fold - menu : fold * 0.88 }
        return min(340, max(260, room * 0.42))
    }

    /// Where an upright fold crosses the page.
    private static func fold(in screen: GeometryProxy) -> CGFloat? {
        screen.reservedRegions(kind: .division, options: .includeInactive).first.map(\.frame).flatMap { $0.height > $0.width ? $0.midX : nil }
    }

    @ViewBuilder private func detail(_ isExpanded: Bool, buttonTop: CGFloat?, topInset: CGFloat, hasSideDock: Bool, inset: CGFloat, slide: Moved, heldWidth: CGFloat?, toggleExpanded: @escaping () -> Void) -> some View {
        if store.isSelecting {
            ContentUnavailableView("\(store.selection.count) selected", systemImage: "checkmark.circle", description: Text("Use the buttons to act on all of them."))
                .padding(.leading, inset).modifier(slide)
                .background(Color.opalBase)
                .toolbar { if !hasSideDock { ActionItems.forSelection(in: store, placement: .topBarTrailing) } }
        } else if let thread = store.openThread {
            ThreadView(store: store, isWide: true, isExpanded: isExpanded, toggleExpanded: toggleExpanded, expandButtonTop: buttonTop, topInset: topInset, hasSideDock: hasSideDock, inset: inset, slide: slide, heldWidth: heldWidth).id(thread.id)
        } else {
            EmptyScreen(title: "No email open", text: "Choose one from the list.").padding(.leading, inset).modifier(slide).background(Color.opalBase)
        }
    }
}

/// Dims the page behind a menu that comes over it, by as much as the menu is in.
private struct MenuShade: View {
    let mover: Mover
    let idle: CGFloat, hidden: CGFloat

    var body: some View {
        Color.black.opacity(0.4 * (1 - (mover.shown?.menuX ?? idle) / hidden)).ignoresSafeArea().accessibilityHidden(true)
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
                    shape.fill(Color.opalMenu.opacity(isDark ? 0.9 : 0.72))
                    if isDark {
                        // Something for the glass to catch where there is nothing behind it.
                        shape.fill(LinearGradient(colors: [.white.opacity(0.03), .clear], startPoint: .topLeading, endPoint: .center))
                        shape.fill(RadialGradient(colors: [.opalButton.opacity(0.24), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 300))
                        shape.fill(RadialGradient(colors: [.opalOrange.opacity(0.05), .clear], center: .topTrailing, startRadius: 0, endRadius: 200))
                    }
                }
                .shadow(color: .black.opacity(isDark ? 0.5 : 0.12), radius: isDark ? 24 : 20, y: isDark ? 10 : 8)
            }
            .overlay {
                // Cut out of a gradient, not drawn with one. A line drawn with a gradient is painted again in every frame that the
                // menu moves, which was most of the work of sliding it.
                LinearGradient(colors: isDark ? [.white.opacity(0.22), .white.opacity(0.07), .white.opacity(0.12)] : [.black.opacity(0.07), .black.opacity(0.1)], startPoint: .top, endPoint: .bottom)
                    .mask { shape.stroke(lineWidth: 1) }
                    .allowsHitTesting(false)
            }
    }
}
