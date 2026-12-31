import AuthenticationServices
import SwiftUI

/// The store has already sorted the conversations. Split that array into contiguous
/// slices without copying messages or changing the order used for next/previous.
struct MailSection: Identifiable {
    enum Period: String { case today = "Today", yesterday = "Yesterday", week = "Past week", earlier = "Earlier", drafts = "Drafts" }
    let id: Period
    let rows: ArraySlice<MailThread>

    static func sections(_ threads: [MailThread], drafts: Bool, now: Date, calendar: Calendar) -> [Self] {
        guard !threads.isEmpty else { return [] }
        // Gmail orders drafts itself, so their dates need not be consecutive.
        if drafts { return [Self(id: .drafts, rows: threads[...])] }
        let day = calendar.startOfDay(for: now)
        var start = threads.startIndex, result: [Self] = []
        for (period, offset) in [(Period.today, 0), (.yesterday, -1), (.week, -6)] {
            guard let boundary = calendar.date(byAdding: .day, value: offset, to: day) else { continue }
            let end = threads[start...].firstIndex { $0.date < boundary } ?? threads.endIndex
            if start < end { result.append(Self(id: period, rows: threads[start..<end])) }
            start = end
        }
        if start < threads.endIndex { result.append(Self(id: .earlier, rows: threads[start...])) }
        return result
    }
}

struct ThreadListView: View {
    let store: MailStore
    let session: Session
    let isWide: Bool
    @Environment(\.hidesMailActions) private var hidesMailActions
    /// Measured outside the navigation stack so the dock layout survives a back swipe.
    var hasDock = false
    /// Whether the open email fills the screen, with this out of sight.
    var isCovered = false
    /// The column can be narrow between the menu and the fold. Keep the same layout when it widens.
    var isNarrow = false
    /// On a wide screen, what its edge does to its parts while it moves.
    var edge = ListEdge()
    /// On a wide screen, whether the menu is beside this.
    var showsMenu = false
    /// From the top of the screen to the menu button there, and how much of that the system already keeps free.
    var menuButtonTop: CGFloat = 27, topInset: CGFloat = 0
    let openMenu: () -> Void
    /// Which rows are on screen. Not observed, because it changes constantly while scrolling.
    @State private var onScreen = OnScreen()
    /// Where to go back to, if that email hasn't loaded yet.
    @State private var awaited: String?
    /// The view this is already in place for.
    @State private var placed: Mailbox?
    private final class OnScreen {
        var ids: Set<String> = []
        /// Whether the list is at its top, or within half a row of it.
        var isAtTop = true
        /// What was on screen when an email was last opened over the list, unless that was the top.
        var left: Left?
    }
    /// The emails on screen, from the top, and how many were above them.
    struct Left: Equatable { let ids: [String], above: Int }
    @Environment(\.calendar) private var calendar
    @State private var now = Date.now
    private func prefetchOnScreen() {
        Task {
            // Once the rows have settled, so the right ones are known to be on screen.
            try? await Task.sleep(for: .milliseconds(300))
            store.prefetch(store.threads.filter { onScreen.ids.contains($0.id) }.map(\.id))
        }
    }

    /// Nil at the top of the list. Going back to an email that was at the top would leave any newer ones out of sight above it.
    static func place(in threads: [MailThread], onScreen: Set<String>, isAtTop: Bool) -> Left? {
        guard !isAtTop, let above = threads.firstIndex(where: { onScreen.contains($0.id) }) else { return nil }
        return Left(ids: threads[above...].map(\.id).filter(onScreen.contains), above: above)
    }

    /// The email to scroll to if others came or went above the ones that were on screen.
    static func moved(from left: Left?, in threads: [MailThread]) -> String? {
        guard let left, let id = left.ids.first(where: { id in threads.contains { $0.id == id } }) else { return nil }
        return threads.firstIndex { $0.id == id } == left.above ? nil : id
    }

    /// Noted as soon as an email is opened, because new ones can arrive while it slides in.
    private func leave() {
        placed = store.mailbox
        awaited = nil
        onScreen.left = Self.place(in: store.threads, onScreen: onScreen.ids, isAtTop: onScreen.isAtTop)
    }

    /// The list is appearing: for the first time, or again as an email slides away. iOS keeps its place under an email.
    private func arrive(_ list: ScrollViewProxy) {
        guard placed == store.mailbox else {
            // After folding, this can be under an email that is still open.
            if store.openThread == nil { placed = store.mailbox }
            return restoreScroll(list)
        }
        if let id = Self.moved(from: onScreen.left, in: store.threads) { Task { list.scrollTo(id, anchor: .top) } }
    }

    /// Goes back to where this view was left, including after folding.
    private func restoreScroll(_ list: ScrollViewProxy) {
        let saved = store.activeSearch == nil ? store.topEmails[store.mailbox] : nil
        // Once the new rows are in place.
        awaited = saved.flatMap { id in store.threads.contains { $0.id == id } ? nil : id }
        Task { if let id = (awaited == nil ? saved : nil) ?? store.threads.first?.id { list.scrollTo(id, anchor: .top) } }
    }

    // During a back swipe the closed Duo briefly reserves a top bar as well as the dock.
    // Use the screen's inset outside the navigation stack until the swipe finishes.
    private var headerTop: CGFloat { isWide ? menuButtonTop - topInset + 65 : hasDock ? topInset + 10 : 10 }
    private func isOpen(_ thread: MailThread) -> Bool { isWide && !store.isSelecting && store.openThread?.id == thread.id }
    private func isMarked(_ thread: MailThread) -> Bool { store.selection.contains(thread.id) || isOpen(thread) }
    private var margin: CGFloat { hasDock ? 22 : 16 }
    private var dockGap: CGFloat { hasDock ? 11 : 0 }

    /// Beside the title whether the menu is there or not, so the button, title and list move as one. The button stays while
    /// searching and selecting, when there is no title.
    private var menuRow: some View {
        let hasTitle = !store.isSelecting && store.activeSearch == nil
        let title = showsMenu ? store.title(of: store.mailbox) : store.inboxHeading
        return HStack(spacing: 10) {
            FolderButton(showsMenu: showsMenu, action: openMenu)
            Text(hasTitle ? title : "").font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(store.title(of: store.mailbox)).accessibilityAddTraits(.isHeader).accessibilityHidden(!hasTitle).allowsHitTesting(false)
            if hasTitle && !isNarrow { SelectMessages(store: store) }
        }
        .frame(height: 42)
        // It stays one size, as in a bar. Hold the button to see it large.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    var body: some View { ScrollViewReader { list in content(list) } }

    /// The first one is what a full swipe does.
    private func swipeButtons(_ actions: [SwipeAction], _ thread: MailThread, isLeading: Bool = false) -> some View {
        // Swiping back twice is the same movement, so the second one mustn't do anything to a row.
        let act = { (action: () -> Void) in if isWide || !isLeading || !store.hasJustClosed { action() } }
        return ForEach(actions, id: \.self) { action in
            switch action {
            case .archive: Button("Archive", systemImage: "archivebox") { act { withAnimation(.snappy) { store.archive([thread]) } } }.tint(Color(white: 0.32))
            case .delete: Button("Delete", systemImage: "trash", role: .destructive) { act { withAnimation(.snappy) { store.bin([thread]) } } }
            case .read: Button(thread.isUnread ? "Read" : "Unread", systemImage: thread.isUnread ? "envelope.open" : "envelope.badge") { act { withAnimation(store.isSelecting ? .snappy : nil) { _ = store.setRead(thread.isUnread, [thread]) } } }.tint(.blue)
            case .star: Button(thread.isStarred ? "Remove star" : "Add star", systemImage: thread.isStarred ? "star.slash" : "star") { act { store.toggleStar(thread) } }.tint(.nightjarOrange)
            case .restore: Button(store.scope == .bin ? "Restore" : "Not spam", systemImage: "tray.and.arrow.up") { withAnimation(.snappy) { store.restore([thread], from: store.scope) } }.tint(Color(white: 0.32))
            case .deleteDraft: Button("Delete", systemImage: "trash") { store.draftToDelete = thread }.tint(.red)
            case .nothing: EmptyView()
            }
        }
    }

    /// Unticking the last one can end selecting, which changes the dock.
    private func toggle(_ thread: MailThread) { withAnimation(store.selection == [thread.id] ? .snappy : nil) { store.toggleSelection(thread) } }

    private func row(_ thread: MailThread, in section: MailSection) -> some View {
        ThreadRow(thread: thread, labels: store.labelNames(on: thread), isSelecting: store.isSelecting, isChecked: store.selection.contains(thread.id), isOpen: isOpen(thread), isNarrow: isNarrow, previewLines: store.settings.previewLines, edge: edge,
                  onStar: { store.toggleStar(thread) }, onCheck: { toggle(thread) })
            .contentShape(.rect)
            .onTapGesture { if store.isSelecting { toggle(thread) } else { store.open(thread) } }
            .onLongPressGesture(minimumDuration: 0.4) { withAnimation(.snappy) { store.toggleSelection(thread) } }
            .swipeActions(edge: .trailing) { swipeButtons(store.settings.leftSwipe(in: store.scope), thread) }
            .swipeActions(edge: .leading) { swipeButtons(store.settings.rightSwipe(in: store.scope), thread, isLeading: true) }
            .onScrollVisibilityChange(threshold: 0.6) { if $0 { onScreen.ids.insert(thread.id) } else { onScreen.ids.remove(thread.id) } }
            .onAppear { if thread.id == store.prefetchID { Task { await store.loadMore() } } }
            .listRowInsets(.init(top: 12, leading: margin + 6, bottom: 12, trailing: margin + 6 - dockGap))
            .listRowBackground(RowBackground(isMarked: isMarked(thread), isOpen: isOpen(thread), isFirst: section.rows.first?.id == thread.id,
                                             isLast: section.rows.last?.id == thread.id, edge: edge, dockGap: dockGap))
            .listRowSeparator(.hidden)
    }

    private func content(_ list: ScrollViewProxy) -> some View {
        List {
            ForEach(MailSection.sections(store.threads, drafts: store.scope == .drafts, now: now, calendar: calendar)) { section in
                Section {
                    ForEach(section.rows) { thread in
                        row(thread, in: section)
                    }
                } header: {
                    if section.id != .drafts {
                        Text(section.id.rawValue)
                            .font(.footnote.bold()).tracking(1).textCase(.uppercase)
                            .foregroundStyle(Color.nightjarGrey)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, margin).padding(.vertical, 8)
                            .listRowInsets(EdgeInsets())
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                .listSectionSeparator(.hidden)
            }
            if store.isFillingIn { ProgressView().frame(maxWidth: .infinity, minHeight: 44).modifier(edge.fitted).listRowSeparator(.hidden).listRowBackground(Color.clear) }
            // A row of its own, so loading carries on even when every email above it has been archived.
            if let page = store.nextPage, !store.loadMoreFailed {
                ProgressView().id(page).frame(maxWidth: .infinity, minHeight: 44).modifier(edge.fitted).listRowSeparator(.hidden).listRowBackground(Color.clear)
                    .task(id: page) { await store.loadMore() }
            }
            if store.loadMoreFailed {
                Button("Couldn't load more. Try again", systemImage: "arrow.clockwise") { Task { await store.loadMore() } }.frame(maxWidth: .infinity, minHeight: 44).modifier(edge.fitted).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        // Without this the list reaches under a closed Duo's dock, and iOS slides a row by the dock's width as well as the
        // button's, which leaves a wide gap between them. The least there can be is enough to make it stop at the dock.
        .padding(.horizontal, hasDock ? 0.5 : 0)
        .scrollContentBackground(.hidden)
        .background(Color.nightjarBase)
        // Only when a person has scrolled. The list also moves by itself when the view changes.
        .onScrollPhaseChange { old, new in
            if new == .interacting { awaited = nil }
            guard new == .idle, old != .idle, old != .animating, store.activeSearch == nil else { return }
            store.topEmails[store.mailbox] = Self.place(in: store.threads, onScreen: onScreen.ids, isAtTop: onScreen.isAtTop)?.ids.first
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < 44 } action: { onScreen.isAtTop = $1 }
        .onScrollPhaseChange { _, new in if new == .idle { prefetchOnScreen() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in now = .now }
        .onChange(of: store.threads.first?.id) { prefetchOnScreen() }
        .onChange(of: store.mailbox, initial: true) { arrive(list) }
        .onChange(of: store.openThread?.id) { old, new in if !isWide, old == nil, new != nil { leave() } }
        .onChange(of: store.activeSearch) { restoreScroll(list) }
        .onChange(of: store.threads.count) {
            guard let id = awaited, store.threads.contains(where: { $0.id == id }) else { return }
            awaited = nil
            Task { list.scrollTo(id, anchor: .top) }
        }
        .sensoryFeedback(.selection, trigger: store.isSelecting) { !$0 && $1 }
        .refreshable { await store.refresh() }
        // Everything but the rows fits the part that shows.
        .overlay { if store.openingDraft != nil { ProgressView().controlSize(.large).accessibilityLabel("Opening draft").modifier(edge.fitted) } }
        .overlay { ListStatus(store: store, session: session).modifier(edge.fitted) }
        .safeAreaBar(edge: .top, spacing: 0) { ListHeader(store: store, session: session, margins: .init(top: headerTop, leading: margin, bottom: 8, trailing: margin - dockGap), isWide: isWide, isNarrow: isNarrow, showsMenu: showsMenu, showsTitle: store.activeSearch != nil || (hasDock && !store.isSearching)).modifier(edge.fitted) }
        .ignoresSafeArea(.container, edges: hasDock ? .top : [])
        // Over the header, not in it, because on an open Duo held upright this is above the space the header is given.
        .overlay(alignment: .topLeading) { if isWide { menuRow.modifier(ClearOfWindowButtons()).padding(.top, menuButtonTop).padding(.horizontal, margin).modifier(edge.fitted).ignoresSafeArea(edges: .top).accessibilitySortPriority(1) } }
        .overlay(alignment: .bottom) { if !isCovered { ToastView(store: store).padding(.bottom, 12).modifier(edge.fitted) } }
        .allowsHitTesting(!hidesMailActions)
        .accessibilityHidden(hidesMailActions)
        .navigationTitle(store.title(of: store.mailbox))
        .navigationBarTitleDisplayMode(.inline)
        // On a wide screen the menu button and title are drawn over the list's header. In the bar, iOS swaps them for a "…"
        // button while the menu slides, because for a moment they don't fit.
        .toolbarVisibility(isWide ? .hidden : .automatic, for: .navigationBar)
        .modifier(ListBar(store: store, isWide: isWide, hasDock: hasDock, openMenu: openMenu))
        .onChange(of: store.searchText) { if store.searchText.isEmpty { store.search("") } }
    }
}

/// The list's own buttons. They are apart from the list so that only their own changes set them again. iOS drops the animation
/// of a change to the dock as soon as the buttons are set again, even to the same ones, and the list changes at any time.
private struct ListBar: ViewModifier {
    let store: MailStore
    let isWide: Bool, hasDock: Bool
    let openMenu: () -> Void
    @Environment(\.hidesMailActions) private var hidesMailActions

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .title) { Text(verbatim: "").accessibilityHidden(true) }
                let hasTitle = !store.isSelecting && store.activeSearch == nil && !store.isSearching
                if !isWide, !hasDock, hasTitle {
                    ToolbarItem(placement: .topBarLeading) {
                        // During bar measurement iOS proposes zero width. Measure both pieces
                        // together so the unread count can't squeeze the title out of the bar.
                        CompactHeading(store: store, inBar: true).fixedSize(horizontal: true, vertical: false)
                    }
                    .sharedBackgroundVisibility(.hidden)
                    if store.scope != .drafts && !store.threads.isEmpty {
                        ToolbarItem(placement: .topBarTrailing) { SelectMessages(store: store) }
                    }
                }
                if store.isSelecting && !isWide {
                    DockButton("stop selecting", placement: .topBarTrailing, isHidden: hidesMailActions) { Button("Stop selecting", systemImage: "xmark") { withAnimation(.snappy) { store.endSelecting() } } }
                }
                if !isWide {
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    DockButton("menu", placement: .topBarTrailing, isHidden: hidesMailActions) {
                        Button(action: openMenu) { Label { Text("Profile and menu") } icon: { ProfilePhoto.barIcon(store.photo) } }
                    }
                    if store.isSelecting {
                        ActionItems.forSelection(in: store, placement: .bottomBar, isHidden: hidesMailActions)
                    } else {
                        DockButton("search", placement: .bottomBar, isHidden: hidesMailActions) { Button("Search", systemImage: "magnifyingglass") { store.isSearching = true } }
                        if !hasDock { ToolbarSpacer(.flexible, placement: .bottomBar) }
                        ComposeItem(store: store, placement: .bottomBar, isHidden: hidesMailActions)
                    }
                }
            }
    }
}

private struct FolderButton: View {
    let showsMenu: Bool
    let action: () -> Void

    var body: some View {
        Button(showsMenu ? "Hide menu" : "Show menu", systemImage: "sidebar.left", action: action)
            .labelStyle(.iconOnly).font(.body.weight(.medium)).buttonStyle(.plain).frame(width: 42, height: 42).contentShape(.circle).glassEffect(.regular, in: .circle)
            .keyboardShortcut("s", modifiers: [.command, .control])
            .accessibilityShowsLargeContentViewer()
    }
}

private struct SelectMessages: View {
    let store: MailStore

    var body: some View {
        if store.scope != .drafts && !store.threads.isEmpty {
            Button("Select messages", systemImage: "checkmark.circle") { withAnimation(.snappy) { store.beginSelecting() } }
                .labelStyle(.iconOnly).font(.title3).foregroundStyle(.primary).buttonStyle(.plain)
                .frame(width: 44, height: 44).contentShape(.rect)
                .accessibilityShowsLargeContentViewer()
        }
    }
}

private extension MailStore {
    /// The active pill names the category. Folders and labels still need their own title.
    var inboxHeading: String {
        mailbox.category != nil && Mailbox.main.contains(mailbox) ? "Inbox" : title(of: mailbox)
    }
}

private struct CompactHeading: View {
    let store: MailStore
    let inBar: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(store.inboxHeading)
                .tracking(-0.65)
                .font(inBar ? .title.bold() : .largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: inBar ? 150 : nil, alignment: .leading)
                .accessibilityLabel(store.title(of: store.mailbox)).accessibilityAddTraits(.isHeader)
            if !textSize.isAccessibilitySize { UnreadLabel(store: store) }
        }
    }
}

private struct UnreadLabel: View {
    let store: MailStore

    var body: some View {
        Text(unreadText).font(.subheadline).foregroundStyle(Color.nightjarEmphasis).lineLimit(1).fixedSize()
    }

    private var unreadText: String {
        guard let unread = store.unread else { return " " }
        return unread.value == 0 ? "All read" : "\(unread.text) unread"
    }
}

/// An iPad window has its own buttons in the corner, where the menu button would be when there is no menu beside it.
struct ClearOfWindowButtons: ViewModifier {
    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad { content.containerCornerOffset(.leading) } else { content }
    }
}

private struct ListHeader: View {
    @Bindable var store: MailStore
    let session: Session
    let margins: EdgeInsets
    @Environment(\.webAuthenticationSession) private var browser
    @Environment(\.dynamicTypeSize) private var textSize
    let isWide: Bool
    let isNarrow: Bool
    let showsMenu: Bool
    let showsTitle: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if store.isSelecting {
                selectionHeader
            } else if isWide || store.isSearching || store.activeSearch != nil {
                HStack(spacing: 4) {
                    SearchField(text: $store.searchText, focusesAtOnce: !isWide && store.activeSearch == nil) { store.search(store.searchText) }
                    // The way back out has to show whenever results do, even after folding.
                    if store.isSearching || store.activeSearch != nil {
                        Button("Close search", systemImage: "xmark") { store.endSearch() }.labelStyle(.iconOnly).fontWeight(.semibold).frame(width: 44, height: 44)
                    }
                }
            }
            if showsTitle && !store.isSelecting {
                if store.activeSearch != nil {
                    Text(title).font(.title.bold()).lineLimit(1).accessibilityAddTraits(.isHeader)
                } else {
                    HStack {
                        CompactHeading(store: store, inBar: false)
                        Spacer(minLength: 0)
                        SelectMessages(store: store)
                    }
                }
            }
            if store.needsSignIn {
                Button("Sign in again to carry on", systemImage: "person.crop.circle.badge.exclamationmark") { Task { await session.signInAgain(using: browser) } }
                    .fontWeight(.semibold).foregroundStyle(Color.nightjarOrangeText).frame(minHeight: 44)
            } else if store.waitingChanges > 0 {
                Label("\(store.waitingChanges) \(store.waitingChanges == 1 ? "change" : "changes") waiting for Gmail", systemImage: "arrow.triangle.2.circlepath").font(.subheadline).foregroundStyle(Color.nightjarGrey)
            }
            if !store.isSelecting && store.activeSearch == nil {
                if isWide {
                    // The menu already contains the categories. Keep the same space for
                    // the unread count while it slides so the emails below stay level.
                    HStack(spacing: 6) {
                        if !showsMenu && Mailbox.main.contains(store.mailbox) {
                            CategoryBar(store: store, includesActiveCount: true)
                        } else {
                            UnreadLabel(store: store)
                            Spacer(minLength: 0)
                        }
                        if isNarrow { SelectMessages(store: store) }
                    }
                    .frame(minHeight: 44)
                } else if store.isSearching || textSize.isAccessibilitySize { UnreadLabel(store: store).frame(minHeight: 32) }
                if store.mailbox == .bin || store.mailbox == .spam {
                    Text("Gmail deletes these for good after 30 days.").font(.footnote).foregroundStyle(Color.nightjarGrey)
                }
                if !isWide { CategoryBar(store: store) }
                if !store.threads.isEmpty, store.mailbox != .drafts { TipRow(tip: .select, settings: store.settings, keepsHeight: isWide) }
            }
        }
        .buttonStyle(.borderless)
        .padding(margins)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Match the height of the heading and pills they replace. The checkmark stays
    /// under the same finger on the closed Duo and beside the scope on a narrow list.
    private var selectionHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(store.selection.count) selected").font(.title.bold()).lineLimit(1).minimumScaleFactor(0.65)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if isWide {
                    Button("Stop selecting", systemImage: "xmark") { store.endSelecting() }
                        .labelStyle(.iconOnly).frame(width: 44, height: 44)
                } else { selectAllButton }
            }
            .frame(minHeight: 44)
            HStack(spacing: 8) {
                Label(title, systemImage: store.activeSearch == nil ? store.mailbox.symbol : "magnifyingglass")
                    .lineLimit(1).foregroundStyle(Color.nightjarEmphasis)
                if isWide {
                    Spacer(minLength: 0)
                    selectAllButton
                } else if store.activeSearch == nil && !textSize.isAccessibilitySize {
                    UnreadLabel(store: store)
                }
            }
            .font(.subheadline)
            .frame(minHeight: 44)
        }
    }

    private var selectAllButton: some View {
        Button { store.toggleSelectAll() } label: {
            HStack(spacing: 0) {
                Text(store.allSelected ? "Deselect all" : "Select all")
                    .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                Image(systemName: store.allSelected ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.title3).frame(width: 44, height: 44).accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
        .accessibilityShowsLargeContentViewer()
    }

    private var title: String {
        return store.activeSearch.map { "“\($0)”" } ?? store.title(of: store.mailbox)
    }
}

private struct SearchField: View {
    @Binding var text: String
    let focusesAtOnce: Bool
    let submit: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.nightjarGrey).accessibilityHidden(true)
            TextField("Search all mail", text: $text, prompt: Text("Search all mail").foregroundStyle(Color.nightjarGrey)).submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never).focused($isFocused).onSubmit(submit)
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 44)
        .background(Color.nightjarRaised, in: .capsule)
        .onAppear { if focusesAtOnce { isFocused = true } }
    }
}

private struct CategoryBar: View {
    let store: MailStore
    var includesActiveCount = false

    var body: some View {
        ScrollViewReader { pills in
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    ForEach(Mailbox.main, id: \.self) { box in
                        category(box).id(box)
                    }
                }
                .padding(.trailing, 16)
            }
            .scrollIndicators(.hidden)
            .mask {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 16)
                }
            }
            .onChange(of: store.mailbox, initial: true) {
                if Mailbox.main.contains(store.mailbox) { pills.scrollTo(store.mailbox, anchor: .center) }
            }
        }
    }

    private func category(_ box: Mailbox) -> some View {
        let current = store.mailbox == box
        let count = store.counts[box]
        return Button { store.show(box) } label: {
            ZStack {
                // Keep the same width when a category's count moves into the title.
                HStack(spacing: 5) { Text(box.title); Text(count?.text ?? "8").font(.footnote.weight(.semibold)) }.hidden()
                HStack(spacing: 5) {
                    Text(box.title)
                    if !current || includesActiveCount, let count, count.value > 0 {
                        Text(count.text).font(.footnote.weight(.semibold)).foregroundStyle(current ? Color.nightjarBase : .nightjarGrey)
                    }
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(current ? Color.nightjarBase : .primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(current ? Color.nightjarButton : .nightjarRaised, in: .capsule)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

private struct ListStatus: View {
    let store: MailStore
    let session: Session
    @Environment(\.webAuthenticationSession) private var browser

    var body: some View {
        if store.threads.isEmpty && store.nextPage == nil {
            if store.isLoading { ProgressView() }
            else if let error = store.errorText {
                ContentUnavailableView { Label("Couldn't load your email", systemImage: "wifi.exclamationmark") } description: { Text(error) } actions: {
                    if store.needsSignIn { Button("Sign in again") { Task { await session.signInAgain(using: browser) } }.buttonStyle(.glassProminent).tint(.nightjarButton).foregroundStyle(Color.nightjarBase) }
                    else { Button("Try again") { Task { await store.refresh() } } }
                }
            }
            else if let search = store.activeSearch { ContentUnavailableView.search(text: search) }
            else { EmptyScreen(title: "Nothing here", text: store.mailbox == .starred ? "Tap the star on an email to keep it here." : "You're all caught up in \(store.title(of: store.mailbox)).") }
        }
    }
}

struct ToastView: View {
    let store: MailStore
    /// Longer when it has to be heard first, and then found.
    private static var announced: Toast.ID?
    /// Something to read, such as what went wrong, stays longer than a glance needs.
    private func lasts(_ toast: Toast) -> TimeInterval { UIAccessibility.isVoiceOverRunning ? 25 : toast.isObvious || toast.text.count < 40 ? 5 : 10 }

    var body: some View {
        if let toast = store.toast {
            HStack(spacing: 6) {
                if !toast.isObvious { Text(toast.text).font(.subheadline) }
                if toast.undo != nil { Countdown(toast: toast, lasts: lasts(toast)).padding(.leading, toast.isObvious ? 0 : 4) }
                if let undo = toast.undo { Button("Undo") { store.dismissToast(toast.id); undo() }.accessibilityHint(toast.isObvious ? toast.text : "").fontWeight(.bold).tint(.nightjarOrangeText).frame(minWidth: 52, minHeight: 44) }
            }
            .padding(.leading, toast.isObvious ? 12 : 18)
            .padding(.trailing, toast.undo == nil ? 18 : 8)
            .frame(minHeight: 46)
            .glassEffect()
            .padding(.horizontal, 12)
            .task(id: toast.id) {
                // Once, though it moves to the email when that fills the screen, and to the other layout on folding.
                if Self.announced != toast.id { Self.announced = toast.id; AccessibilityNotification.Announcement(toast.text).post() }
                try? await Task.sleep(for: .seconds(toast.timeLeft(of: lasts(toast))))
                if !Task.isCancelled { store.dismissToast(toast.id) }
            }
        }
    }
}

/// How long there is left to undo: the seconds, in a ring that empties. Both come from the clock, so they always agree.
private struct Countdown: View {
    let toast: Toast
    let lasts: TimeInterval
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        Group {
            // Without motion, it goes down a step each second.
            if reducesMotion { TimelineView(.periodic(from: toast.began, by: 1)) { dial($0.date) } }
            else { TimelineView(.animation(minimumInterval: 1 / 30)) { dial($0.date) } }
        }
        .frame(width: 26, height: 26)
        // VoiceOver says what happened, and Undo is right beside this.
        .accessibilityHidden(true)
    }

    private func dial(_ now: Date) -> some View {
        let left = toast.timeLeft(of: lasts, at: now)
        return ZStack {
            Circle().stroke(Color.nightjarGrey.opacity(0.3), lineWidth: 2.5)
            Circle().trim(from: 0, to: left / lasts).stroke(Color.nightjarOrange, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
            Text(Int(left.rounded(.up)), format: .number).font(.caption2.weight(.bold)).monospacedDigit().dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }
}

/// A continuous surface for each date group. A line marks the open message in the split view.
private struct RowBackground: View {
    let isMarked: Bool
    let isOpen: Bool
    let isFirst: Bool
    let isLast: Bool
    let edge: ListEdge
    let dockGap: CGFloat

    var body: some View {
        UnevenRoundedRectangle(topLeadingRadius: isFirst ? 20 : 0, bottomLeadingRadius: isLast ? 20 : 0,
                               bottomTrailingRadius: isLast ? 20 : 0, topTrailingRadius: isFirst ? 20 : 0)
            .fill(isMarked ? Color.inboxSelection : .inboxSurface)
            .overlay(alignment: .leading) {
                if isOpen {
                    Capsule().fill(Color.nightjarButton).frame(width: 3, height: 32)
                }
            }
            .overlay(alignment: .bottom) {
                if !isLast { Divider().padding(.horizontal, 14) }
            }
            .padding(.leading, 6 + dockGap / 2).padding(.trailing, 6 - dockGap / 2)
            .modifier(edge.fitted)
    }
}

/// Each mark has its own place: a blue dot for unread, an orange ! for important, a tag for your labels, and the star.
private struct ThreadRow: View {
    let thread: MailThread
    let labels: [String]
    let isSelecting: Bool
    let isChecked: Bool
    let isOpen: Bool
    let isNarrow: Bool
    let previewLines: Int
    /// While the list moves, the star and the date move in with its edge and the words are cut short there.
    let edge: ListEdge
    let onStar: () -> Void
    let onCheck: () -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Group {
            if isNarrow && !textSize.isAccessibilitySize {
                // In a narrow column the date would leave only a few letters of
                // the name. Give the sender two lines and the subject the entire width.
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        if isSelecting { checkmark }
                        VStack(alignment: .leading, spacing: 1) {
                            senderLine.font(.subheadline)
                            dateLabel
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).modifier(edge.faded)
                        star.padding(.leading, -14).modifier(edge.kept)
                    }
                    preview
                }
            } else {
                HStack(alignment: .top, spacing: textSize.isAccessibilitySize ? 8 : 13) {
                    if isSelecting { checkmark }
                    VStack(alignment: .leading, spacing: 2) {
                        if textSize.isAccessibilitySize {
                            senderLine
                            dateLabel
                        } else {
                            HStack(alignment: .firstTextBaseline, spacing: 14) {
                                senderLine.frame(maxWidth: .infinity, alignment: .leading).modifier(edge.faded)
                                dateLabel.modifier(edge.kept)
                            }
                        }
                        HStack(alignment: .top, spacing: 4) {
                            preview
                            star.padding(.init(top: -4, leading: -10, bottom: -8, trailing: 0)).modifier(edge.kept)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(thread.isUnread ? "Unread, " : "")\(thread.isImportant ? "Important, " : "")\(thread.isStarred ? "Starred, " : "")\(labels.isEmpty ? "" : "Labelled \(labels.formatted()), ")\(thread.sender)\(thread.count > 1 ? ", \(thread.count) emails" : ""), \(thread.subject), \(previewLines > 0 ? "\(thread.snippet), " : "")\(when)")
        .accessibilityAddTraits(isChecked || isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: isChecked ? "Deselect" : "Select", onCheck)
        .accessibilityAction(named: thread.isStarred ? "Remove star" : "Add star", onStar)
    }

    /// The whole row toggles selection. This indicator has no separate tap action.
    private var checkmark: some View {
        Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
            .font(.title2).foregroundStyle(isChecked ? Color.nightjarButton : .nightjarGrey)
            .frame(width: 24, height: 24).accessibilityHidden(true)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(thread.subject).font(.subheadline.weight(thread.isUnread ? .semibold : .regular))
                .foregroundStyle(thread.isUnread ? Color.primary : .nightjarEmphasis)
                .lineLimit(textSize.isAccessibilitySize ? 3 : 1)
            if previewLines > 0 || !labels.isEmpty {
                HStack(alignment: previewLines > 1 ? .firstTextBaseline : .center, spacing: 5) {
                    if let label = labels.first {
                        LabelTag(name: labels.count > 1 ? "\(label) +\(labels.count - 1)" : label, isOnSelected: isChecked || isOpen)
                            .frame(maxWidth: 110, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                    }
                    if previewLines > 0 {
                        Text(thread.snippet).font(.subheadline).fontWeight(.regular).foregroundStyle(Color.nightjarGrey)
                            .lineLimit(previewLines + (textSize.isAccessibilitySize ? 1 : 0), reservesSpace: edge.changesWidth)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).modifier(edge.faded)
    }

    private var star: some View {
        Button(action: onStar) {
            Image(systemName: thread.isStarred ? "star.fill" : "star").foregroundStyle(thread.isStarred ? AnyShapeStyle(Color.nightjarOrange) : AnyShapeStyle(Color.nightjarGrey))
                .frame(width: 44, height: 44, alignment: .trailing).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(thread.isStarred ? "Remove star" : "Add star")
    }

    private var unreadDot: some View { Circle().fill(Color.nightjarUnread).frame(width: 8, height: 8) }

    private var senderLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            // The dot sits in the gutter. Reading a message leaves the sender in place.
            if thread.isUnread {
                unreadDot.alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                    .padding(.leading, isSelecting ? 0 : -13)
            }
            Text(thread.sender).fontWeight(thread.isUnread ? .bold : .medium).lineLimit(textSize.isAccessibilitySize ? 2 : 1)
            if thread.count > 1 { Text("\(thread.count)").font(.footnote).fontWeight(.regular).foregroundStyle(Color.nightjarGrey) }
        }
    }

    private var dateLabel: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if thread.isImportant { Image(systemName: "exclamationmark").font(.footnote.weight(.black)).foregroundStyle(Color.nightjarOrange) }
            Text(when).font(.footnote).monospacedDigit().lineLimit(1).fixedSize().fontWeight(thread.isUnread ? .semibold : .regular)
                .foregroundStyle(thread.isUnread ? Color.nightjarEmphasis : .nightjarGrey)
        }
    }

    private var when: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(thread.date) { return thread.date.formatted(date: .omitted, time: .shortened) }
        if thread.date > .now.addingTimeInterval(-6 * 86_400) { return thread.date.formatted(.dateTime.weekday(.abbreviated)) }
        if calendar.isDate(thread.date, equalTo: .now, toGranularity: .year) { return thread.date.formatted(.dateTime.day().month(.abbreviated)) }
        return thread.date.formatted(date: .numeric, time: .omitted)
    }
}
