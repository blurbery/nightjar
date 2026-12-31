import AuthenticationServices
import SwiftUI

/// One column with a dock or bars, or a list and reader with an optional menu.
struct MailboxView: View {
    let store: MailStore
    let session: Session
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var phase
    @State private var hasStarted = false

    var body: some View {
        Group {
            if width == .regular && UIDevice.current.userInterfaceIdiom == .pad {
                WideLayout(store: store, session: session)
            } else {
                PhoneMailbox(store: store, session: session, isWide: width == .regular)
            }
        }
        // No scroll bars anywhere. Each sheet needs telling too, because it doesn't take this from the page under it.
        .scrollIndicators(.never)
        .sheet(item: Bindable(store).draft) { ComposeView(store: store, session: session, draft: $0).scrollIndicators(.never) }
        .sheet(isPresented: Bindable(store).isShowingSettings) { SettingsView(store: store, session: session).scrollIndicators(.never) }
        .sheet(item: Bindable(store).sender, onDismiss: store.leftSender) { SenderView(store: store, session: session, profile: $0).scrollIndicators(.never) }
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
            .prompt(Prompt(title: "Sign in again", text: "Google needs you to sign in again before \(AppIdentity.name) can load or change your email.", choices: [
                .init(title: "Not now", role: .cancel),
                .init(title: "Sign in") { Task { await session.signInAgain(using: browser) } },
            ]), isPresented: $isShown)
            .prompt(Prompt(title: "Couldn't sign in", text: session.errorText, choices: [.init(title: "OK")]),
                    isPresented: Binding { session.errorText != nil && store.draft == nil && store.sender == nil && !store.isShowingSettings } set: { if !$0 { session.errorText = nil } })
    }
}

extension EnvironmentValues {
    /// iOS keeps a dock's buttons at the edge of the screen when their page moves, so they are blanked while the menu is out.
    @Entry var hidesMailActions = false
}

/// Reveal a stationary menu under the phone's entire page. Measure the fold here,
/// outside that page, so the reader never reflows as the list passes the hinge.
struct PhoneMailbox: View {
    let store: MailStore
    let session: Session
    let isWide: Bool
    @State var showsMenu = false
    @State private var isClosing = false
    /// Which slide shut this is, so that one cut short by folding can't finish a later one early.
    @State private var closing = 0
    @State var drag: CGFloat = 0
    @Environment(\.toolbarVerticalEdge) private var dockEdge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func revealWidth(in width: CGFloat) -> CGFloat { min(320, max(0, width - 64)) }

    private var compactClose: (() -> Void)? {
        guard !isWide else { return nil }
        return { close() }
    }

    var body: some View {
        GeometryReader { screen in
            let width = Self.revealWidth(in: screen.size.width + screen.safeAreaInsets.trailing)
            let shift = showsMenu && !isClosing ? max(0, width - drag) : 0
            ZStack(alignment: .leading) {
                MenuView(store: store, session: session, place: .cover, close: compactClose, done: close)
                    .frame(width: width).frame(maxHeight: .infinity)
                    .opacity(showsMenu ? 1 : 0)
                    .accessibilityElement(children: .contain)
                    .allowsHitTesting(showsMenu && !isClosing).accessibilityHidden(!showsMenu)
                    .disabled(!showsMenu)
                    // Not a modal: VoiceOver would then skip "Hide menu" on the page beside it. The page itself is hidden below.
                    .accessibilityAction(.escape, close)
                    .accessibilityAction(named: "Hide menu", close)
                pages(fold: WideLayout.fold(in: screen))
                    .environment(\.hidesMailActions, showsMenu && dockEdge != nil)
                    .background(Color.nightjarBase.ignoresSafeArea())
                    .allowsHitTesting(!showsMenu).accessibilityHidden(showsMenu)
                    // Move the list, native bars and reader as one layer, and only as it is drawn. If iOS lays the page
                    // out away from the edge, it swaps the dock for bars at the top and bottom, and the emails jump.
                    .geometryGroup()
                    .modifier(PageSlide(x: shift).ignoredByLayout())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                // Include the dock in the hit area, not just the tint. A tap beside
                // the dock must dismiss the menu without reaching the translated list.
                Color.black.opacity(width > 0 ? 0.42 * shift / width : 0)
                    .contentShape(.rect)
                    .onTapGesture(perform: close)
                    .allowsHitTesting(showsMenu)
                    .accessibilityRepresentation {
                        if showsMenu { Button("Hide menu", action: close) }
                    }
                    .offset(x: shift)
                    .ignoresSafeArea()
            }
            .background(Color.nightjarMenu.ignoresSafeArea())
            .gesture(MenuSwipe(isEnabled: showsMenu && !isClosing) { moved in
                if !reduceMotion { drag = min(width, max(0, -moved.width)) }
            } ended: { moved, velocity in
                finishSwipe(moved, velocity: velocity, width: width)
            })
        }
        .onChange(of: isWide) { showsMenu = false; isClosing = false; drag = 0; closing += 1 }
        .onChange(of: store.openThread?.id) { if showsMenu { close() } }
    }

    @ViewBuilder private func pages(fold: CGFloat?) -> some View {
        if isWide { WideLayout(store: store, session: session, revealMenu: toggle, phoneFold: fold) }
        else { CompactLayout(store: store, session: session, openMenu: toggle) }
    }

    /// `velocity` is nil when iOS ended the swipe, not the finger.
    private func finishSwipe(_ moved: CGSize, velocity: CGSize?, width: CGFloat) {
        guard showsMenu, !isClosing else { return }
        if let velocity, Self.closes(moved, heading: MenuSwipe.end(of: moved, at: velocity)) {
            // A nearly finished swipe needs only a short coast to the edge.
            let duration = Self.settleTime(distance: width - drag, velocity: -velocity.width)
            dismiss(using: reduceMotion ? nil : .easeOut(duration: duration))
        } else if drag != 0 { withAnimation(motion) { drag = 0 } }
    }

    /// Whether letting go here closes the menu. Once the page follows a finger, drifting up or down doesn't matter.
    static func closes(_ moved: CGSize, heading end: CGSize) -> Bool { moved.width < -55 || end.width < -130 }

    static func settleTime(distance: CGFloat, velocity: CGFloat) -> TimeInterval {
        // Ease-out starts at about 1.7 times the average speed.
        min(0.32, max(0.10, 1.7 * distance / max(850, velocity)))
    }

    private var motion: Animation? { reduceMotion ? nil : .timingCurve(0.34, 0.04, 0.32, 1, duration: 0.4) }
    private func toggle() {
        if showsMenu { close() }
        else {
            if dockEdge != nil, !reduceMotion { DockFade.leave() }
            withAnimation(motion) { showsMenu = true }
        }
    }

    private func close() { dismiss(using: motion) }

    private func dismiss(using animation: Animation?) {
        guard showsMenu, !isClosing else { return }
        closing += 1
        let current = closing
        // Only the offset and dimming should change on the way back. Restoring
        // the native toolbar during the slide interrupts it with a layout pass.
        withAnimation(animation, completionCriteria: .removed) {
            isClosing = true
        } completion: {
            guard isClosing, closing == current else { return }
            // So that the dock's buttons fade back in.
            withAnimation(animation == nil ? nil : .snappy) {
                showsMenu = false
                drag = 0
                isClosing = false
            }
        }
    }
}

/// A swipe to the left that puts the menu away. It is iOS's own kind of gesture, as scrolling is, because that cancels the
/// tap on whatever it started on. With one of SwiftUI's drags, lifting the finger over a row chose that row as well.
struct MenuSwipe: UIGestureRecognizerRepresentable {
    static let name = "Hide menu"
    let isEnabled: Bool
    let moved: (CGSize) -> Void
    /// With how far it went, and how fast it was going unless iOS cut it short.
    let ended: (CGSize, CGSize?) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Anything else is left to scroll the menu.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let speed = pan.velocity(in: pan.view)
            return MenuSwipe.starts(CGSize(width: speed.x, height: speed.y))
        }
    }

    /// Either way: a swipe to the right does nothing, but it isn't a tap.
    static func starts(_ heading: CGSize) -> Bool { abs(heading.width) > abs(heading.height) }

    /// Where a finger let go at this speed was heading, as SwiftUI works it out.
    static func end(of moved: CGSize, at velocity: CGSize) -> CGSize {
        CGSize(width: moved.width + velocity.width / 4, height: moved.height + velocity.height / 4)
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.name = Self.name
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = isEnabled
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        if pan.isEnabled != isEnabled { pan.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let place = pan.translation(in: pan.view), speed = pan.velocity(in: pan.view)
        let distance = CGSize(width: place.x, height: place.y)
        switch pan.state {
        case .began, .changed: moved(distance)
        case .ended: ended(distance, CGSize(width: speed.x, height: speed.y))
        case .cancelled, .failed: ended(distance, nil)
        default: break
        }
    }
}

/// Where the page is drawn beside the menu.
private struct PageSlide: GeometryEffect {
    var x: CGFloat
    var animatableData: CGFloat { get { x } set { x = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform { ProjectionTransform(CGAffineTransform(translationX: x, y: 0)) }
}

/// Closed Duo and iPhone.
private struct CompactLayout: View {
    let store: MailStore
    let session: Session
    let openMenu: () -> Void
    @Environment(\.toolbarVerticalEdge) private var dockEdge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasAppeared = false
    @State private var opening = false

    var body: some View {
        GeometryReader { screen in
            stack(topInset: screen.safeAreaInsets.top, listWidth: dockEdge == nil ? nil : screen.size.width)
        }
    }

    private func stack(topInset: CGFloat, listWidth: CGFloat?) -> some View {
        NavigationStack(path: path) {
            // Inside the stack the toolbar can briefly move to the top during an interactive pop.
            ThreadListView(store: store, session: session, isWide: false, hasDock: dockEdge != nil, topInset: topInset, openMenu: openMenu)
                // The outer layout already excludes the dock. As the page moves
                // past it iOS can subtract its width a second time inside the stack.
                .frame(width: listWidth)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                // The native push already moves both pages. Fade the list during the push
                // and restore it offscreen so even a cancelled back swipe has a full list.
                .opacity(opening ? 0.2 : 1)
                .onChange(of: store.openThread != nil) { _, isOpen in
                    if isOpen, !store.isSelecting, !reduceMotion { withAnimation(.easeOut(duration: 0.3)) { opening = true } }
                    else { opening = false }
                }
                .onDisappear { opening = false }
                .navigationDestination(for: String.self) { id in
                    ThreadView(store: store, isWide: false)
                        .id(id)
                        .modifier(ReaderEntrance(arrived: !hasAppeared || reduceMotion))
                }
        }
        // Folding while choosing emails: the choice is what matters now, not the email that was open beside it.
        .onAppear {
            hasAppeared = true
            store.isBesideList = false
            if store.isSelecting { store.closeThread() }
        }
        .onChange(of: store.isSelecting) { if store.isSelecting { store.closeThread() } }
    }

    private var path: Binding<[String]> {
        Binding { store.isSelecting ? [] : store.openThread.map { [$0.id] } ?? [] } set: { if $0.isEmpty { store.closeThread() } }
    }

    /// Leave the page visible when folding into an existing conversation.
    private struct ReaderEntrance: ViewModifier {
        @State var arrived: Bool

        func body(content: Content) -> some View {
            content
                .opacity(arrived ? 1 : 0)
                .onAppear { withAnimation(.timingCurve(0.22, 0.9, 0.28, 1, duration: 0.42)) { arrived = true } }
        }
    }
}

/// The list and message side by side. Phones reveal the menu beneath both pages.
/// On iPad, the menu can stay alongside the list or float over a narrow window.
struct WideLayout: View {
    let store: MailStore
    let session: Session
    var revealMenu: (() -> Void)?
    /// Measured outside the sliding surface. The fold stays put while the page travels.
    var phoneFold: CGFloat?
    @Environment(\.hidesMailActions) private var hidesMailActions
    @State var showsMenu = false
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
            let fold = revealMenu == nil ? Self.fold(in: screen) : phoneFold, line = 1 / displayScale
            let places = { (menu: Bool, expanded: Bool) in
                var places = Self.places(in: room, menu: hasRoom && menu ? width + MenuPanel.gap * 2 : 0, fold: fold, isExpanded: expanded, line: line)
                places.menuX = !expanded && (hasRoom ? menu : showsMenuOver) ? 0 : -width - 60
                return places
            }
            // Where everything rests, and how it is laid out, which is different while it moves.
            let now = places(showsMenu, isExpanded), laid = mover.laid ?? Laid(now)
            // Use the same row arrangement at both widths. Otherwise the dates move
            // beside the senders as the menu slides away and every row shrinks at once.
            let withoutMenu = places(false, false).listWidth
            let withMenu = revealMenu == nil ? places(true, false).listWidth : withoutMenu
            let narrow = min(withMenu, withoutMenu) < 300
            let edge = ListEdge(mover: mover, changesWidth: withMenu != withoutMenu)
            // With a bar along the top, the email's page is moved by laying it out, so that the bar keeps beside the list.
            let carries = !isPad && dockEdge == nil
            let heldWidth = carries && mover.isMoving ? room - laid.emailX : nil
            let slide = carries ? Moved() : Moved(mover: mover, idle: now.emailX, rest: laid.emailX)
            let toggleMenu = {
                if let revealMenu { revealMenu(); return }
                if hasRoom { move(from: now, to: places(!shows, false)) { showsMenu = !shows } }
                else { move(from: now, to: Places(menuX: shows ? -width - 60 : 0, listX: now.listX, listWidth: now.listWidth, emailX: now.emailX)) { showsMenuOver = !shows } }
            }
            let toggleExpanded = {
                // The button can be in the dock a moment longer than the email. This would then wait for the next one.
                guard store.openThread != nil, !store.isSelecting else { return }
                move(from: now, to: places(showsMenu, !isExpanded && canExpand)) { expands = !isExpanded }
            }
            let hideMenuOver = { if !hasRoom, shows { toggleMenu() } }
            ZStack(alignment: .topLeading) {
                NavigationStack {
                    ThreadListView(store: store, session: session, isWide: true, isCovered: isExpanded, isNarrow: narrow, edge: edge, showsMenu: hasRoom && shows, menuButtonTop: top, topInset: screen.safeAreaInsets.top, openMenu: toggleMenu)
                        .frame(width: revealMenu == nil ? nil : laid.listWidth)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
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
                        detail(isExpanded, hasSideDock: isPad, inset: carries ? 0 : laid.emailX - laid.pageX, slide: slide, heldWidth: heldWidth)
                        .navigationBarTitleDisplayMode(.inline)
                        .modifier(WideBar(store: store, isShown: !isPad, isExpanded: isExpanded, toggleExpanded: toggleExpanded))
                        .toolbarVisibility(isPad ? .hidden : .automatic, for: .navigationBar)
                    }
                    if isPad {
                        // Laid over its place, so that a short window or a keyboard can't make the whole row taller.
                        Color.clear.frame(width: SideDock.width).overlay { SideDock(store: store, top: max(top - screen.safeAreaInsets.top, 0), isExpanded: isExpanded, toggleExpanded: toggleExpanded) }.ignoresSafeArea(.keyboard)
                    }
                }
                .modifier(PageEdge(mover: carries ? mover : nil, rest: carries ? now.emailX : laid.pageX))
                .accessibilityHidden(!hasRoom && shows)
                if revealMenu == nil {
                    if !hasRoom { MenuShade(mover: mover, idle: now.menuX, hidden: -width - 60).onTapGesture(perform: hideMenuOver).allowsHitTesting(shows).zIndex(1) }
                    // Always there, so it only has to slide. Making it each time is what would make it stutter.
                    MenuView(store: store, session: session, place: .wide(isTight: hasRoom), close: hasRoom ? nil : hideMenuOver, done: hideMenuOver)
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
                        .zIndex(2)
                }
            }
            // Turned, so it has a place of its own again.
            .onChange(of: hasRoom) { showsMenuOver = false }
            // Back to the list once there is no email to fill the screen, so the next one opens beside it.
            .onChange(of: isExpanded) { if !isExpanded { expands = false } }
        }
        .background(Color.nightjarBase)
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
    fileprivate static func fold(in screen: GeometryProxy) -> CGFloat? {
        screen.reservedRegions(kind: .division, options: .includeInactive).first.map(\.frame).flatMap { $0.height > $0.width ? $0.midX : nil }
    }

    @ViewBuilder private func detail(_ isExpanded: Bool, hasSideDock: Bool, inset: CGFloat, slide: Moved, heldWidth: CGFloat?) -> some View {
        if store.isSelecting {
            ContentUnavailableView("\(store.selection.count) selected", systemImage: "checkmark.circle",
                                   description: Text(store.selection.isEmpty ? "Tap emails in the list to select them." : "Use the buttons to act on all of them."))
                .padding(.leading, inset).modifier(slide)
                .background(Color.nightjarBase)
        } else if let thread = store.openThread {
            ThreadView(store: store, isWide: true, isExpanded: isExpanded, hasSideDock: hasSideDock, inset: inset, slide: slide, heldWidth: heldWidth).id(thread.id)
        } else {
            EmptyScreen(title: "No email open", text: "Choose one from the list.").padding(.leading, inset).modifier(slide).background(Color.nightjarBase)
        }
    }
}

/// The bar of an open Duo or a wide iPhone. There is one for whatever the page beside the list shows, so iOS can turn one set
/// of buttons into the next. It keeps `page` to itself so that only the buttons are animated, not what is under them.
private struct WideBar: ViewModifier {
    let store: MailStore
    let isShown: Bool
    let isExpanded: Bool
    let toggleExpanded: () -> Void
    @Environment(\.hidesMailActions) private var hidesMailActions
    @Environment(\.toolbarVerticalEdge) private var dockEdge
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    private enum Page { case none, email, selection }
    private var current: Page { store.isSelecting ? .selection : store.openThread == nil ? .none : .email }
    /// Follows `current` in an animation, a step behind it. Without one, or in the same step as a change that isn't animated,
    /// iOS swaps the buttons in a single frame.
    @State private var page: Page?
    /// Set once the other buttons are in. iOS swaps those in a single frame if the top and the bottom of the dock fill together,
    /// or if one change comes before the last has ended.
    @State private var showsExpand = false
    /// Its buttons stay until `page` has changed as well.
    @State private var lastEmail: LeavingEmail?

    func body(content: Content) -> some View {
        if isShown {
            content
                .toolbar { items(for: page ?? current) }
                .onChange(of: store.openThread, initial: true) { if let thread = store.openThread, let reading = store.reading { lastEmail = LeavingEmail(thread: thread, reading: reading, box: store.openScope) } }
                .task(id: current) { await follow() }
        } else { content }
    }

    private func follow() async {
        let isInstant = page == nil || reducesMotion, canExpand = current == .email
        // Until what closed the email has been drawn.
        if !isInstant { try? await Task.sleep(for: .milliseconds(40)) }
        guard !Task.isCancelled else { return }
        let isClosing = current == .none && page == .email && dockEdge != nil
        if isClosing, !isInstant { DockFade.leave(keeping: ["Write an email"]) }
        withAnimation(isInstant || isClosing ? nil : .snappy) {
            page = current
            if isInstant || dockEdge == nil || !canExpand { showsExpand = canExpand }
        }
        guard showsExpand != canExpand else { return }
        try? await Task.sleep(for: .seconds(0.3))
        if !Task.isCancelled { withAnimation(.snappy) { showsExpand = canExpand } }
    }

    @ToolbarContentBuilder private func items(for page: Page) -> some ToolbarContent {
        let placement: ToolbarItemPlacement = dockEdge == nil ? .topBarTrailing : .bottomBar
        ToolbarItem(placement: .title) { Text(verbatim: "").accessibilityHidden(true) }
        if showsExpand || self.page == nil && page == .email {
            // Let iOS move this button below the Duo's status widgets as they grow.
            DockButton("expand", placement: dockEdge == nil ? .topBarLeading : .topBarTrailing, isHidden: hidesMailActions) {
                ExpandEmail(isExpanded: isExpanded, toggle: toggleExpanded)
            }
        }
        if page == .selection { ActionItems.forSelection(in: store, placement: placement, isHidden: hidesMailActions) }
        if page == .email { ActionItems.forOpenEmail(in: store, leaving: current == .email ? nil : lastEmail, placement: placement, isHidden: hidesMailActions) }
        ComposeItem(store: store, placement: placement, isHidden: hidesMailActions)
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

/// The floating iPad menu follows the corners of its window.
/// Made from a material and a fill, because Apple's own glass is never as dark as the page at night.
private struct MenuPanel: ViewModifier {
    /// Between it and the screen, the same on every side.
    static let gap: CGFloat = 7
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let round = Edge.Corner.Style.concentric(minimum: 30)
        let shape = ConcentricRectangle(topLeadingCorner: round, topTrailingCorner: round, bottomLeadingCorner: round, bottomTrailingCorner: round), isDark = scheme == .dark
        content
            .clipShape(shape)
            .background {
                ZStack {
                    if isDark { shape.fill(.ultraThinMaterial) } else { shape.fill(.regularMaterial) }
                    // Enough to read over anything, and still let a little of it through.
                    shape.fill(Color.nightjarMenu.opacity(isDark ? 0.9 : 0.72))
                    if isDark {
                        // Something for the glass to catch where there is nothing behind it.
                        shape.fill(LinearGradient(colors: [.white.opacity(0.03), .clear], startPoint: .topLeading, endPoint: .center))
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
