import AuthenticationServices
import SwiftUI

struct ThreadListView: View {
    let store: MailStore
    let session: Session
    let isWide: Bool
    /// Whether the open email fills the screen, with this out of sight.
    var isCovered = false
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
    private final class OnScreen { var ids: Set<String> = [] }
    @Environment(\.toolbarVerticalEdge) private var dockEdge
    @Environment(\.dynamicTypeSize) private var textSize
    private func prefetchOnScreen() {
        Task {
            // Once the rows have settled, so the right ones are known to be on screen.
            try? await Task.sleep(for: .milliseconds(300))
            store.prefetch(store.threads.filter { onScreen.ids.contains($0.id) }.map(\.id))
        }
    }

    /// Goes back to where this view was left, including after folding.
    private func restoreScroll(_ list: ScrollViewProxy) {
        let saved = store.activeSearch == nil ? store.topEmails[store.mailbox] : nil
        // Once the new rows are in place.
        awaited = saved.flatMap { id in store.threads.contains { $0.id == id } ? nil : id }
        Task { if let id = (awaited == nil ? saved : nil) ?? store.threads.first?.id { list.scrollTo(id, anchor: .top) } }
    }

    /// Beside a dock the system already leaves a gap, so the page takes less of its own there to stay centred.
    private var hasDock: Bool { !isWide && dockEdge != nil }
    private func isOpen(_ thread: MailThread) -> Bool { isWide && !store.isSelecting && store.openThread?.id == thread.id }
    private func isMarked(_ thread: MailThread) -> Bool { store.selection.contains(thread.id) || isOpen(thread) }
    private var margin: CGFloat { hasDock ? 22 : 16 }
    private var dockGap: CGFloat { hasDock ? 11 : 0 }

    /// Beside the title whether the menu is there or not, so the button, title and list move as one. The button stays while
    /// searching and selecting, when there is no title.
    private var menuRow: some View {
        let hasTitle = !store.isSelecting && store.activeSearch == nil
        return HStack(spacing: 10) {
            Button(showsMenu ? "Hide menu" : "Show menu", systemImage: "sidebar.left", action: openMenu)
                .labelStyle(.iconOnly).font(.body.weight(.medium)).buttonStyle(.plain).frame(width: 42, height: 42).contentShape(.circle).glassEffect(.regular, in: .circle)
                .keyboardShortcut("s", modifiers: [.command, .control])
                .accessibilityShowsLargeContentViewer()
            Text(hasTitle ? store.title(of: store.mailbox) : "").font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader).accessibilityHidden(!hasTitle).allowsHitTesting(false)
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
            case .archive: Button("Archive", systemImage: "archivebox") { act { withAnimation(.snappy) { store.archive([thread]) } } }.tint(.accentColor)
            case .delete: Button("Delete", systemImage: "trash", role: .destructive) { act { withAnimation(.snappy) { store.bin([thread]) } } }
            case .read: Button(thread.isUnread ? "Read" : "Unread", systemImage: thread.isUnread ? "envelope.open" : "envelope.badge") { act { store.setRead(thread.isUnread, [thread]) } }.tint(.blue)
            case .star: Button(thread.isStarred ? "Remove star" : "Add star", systemImage: thread.isStarred ? "star.slash" : "star") { act { store.toggleStar(thread) } }.tint(.opalOrange)
            case .restore: Button(store.scope == .bin ? "Restore" : "Not spam", systemImage: "tray.and.arrow.up") { withAnimation(.snappy) { store.restore([thread], from: store.scope) } }.tint(.accentColor)
            case .deleteDraft: Button("Delete", systemImage: "trash") { store.draftToDelete = thread }.tint(.red)
            case .nothing: EmptyView()
            }
        }
    }

    private func content(_ list: ScrollViewProxy) -> some View {
        List {
            ForEach(store.threads) { thread in
                ThreadRow(thread: thread, labels: store.labelNames(on: thread), isChecked: store.selection.contains(thread.id), isOpen: isOpen(thread), previewLines: store.settings.previewLines, edge: edge,
                          onStar: { store.toggleStar(thread) }, onCheck: { store.toggleSelection(thread) })
                    .contentShape(.rect)
                    .onTapGesture { if store.isSelecting { store.toggleSelection(thread) } else { store.open(thread) } }
                    .onLongPressGesture(minimumDuration: 0.4) { store.toggleSelection(thread) }
                    .swipeActions(edge: .trailing) { swipeButtons(store.settings.leftSwipe(in: store.scope), thread) }
                    .swipeActions(edge: .leading) { swipeButtons(store.settings.rightSwipe(in: store.scope), thread, isLeading: true) }
                    .onScrollVisibilityChange(threshold: 0.6) { if $0 { onScreen.ids.insert(thread.id) } else { onScreen.ids.remove(thread.id) } }
                    .onAppear { if thread.id == store.prefetchID { Task { await store.loadMore() } } }
                    .listRowInsets(.init(top: 9, leading: margin, bottom: 9, trailing: margin - dockGap))
                    .alignmentGuide(.listRowSeparatorLeading) { [inset = textSize.isAccessibilitySize ? 0 : 49.0] _ in inset }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    .listRowBackground(RowBackground(isMarked: isMarked(thread), edge: edge))
                    .listRowSeparator(isMarked(thread) ? .hidden : .automatic)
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
        .background(Color.opalBase)
        // Only when a person has scrolled. The list also moves by itself when the view changes.
        .onScrollPhaseChange { old, new in
            if new == .interacting { awaited = nil }
            guard new == .idle, old != .idle, old != .animating, store.activeSearch == nil else { return }
            store.topEmails[store.mailbox] = store.threads.first { onScreen.ids.contains($0.id) }?.id
        }
        .onScrollPhaseChange { _, new in if new == .idle { prefetchOnScreen() } }
        .onChange(of: store.threads.first?.id) { prefetchOnScreen() }
        .onChange(of: store.mailbox, initial: true) { restoreScroll(list) }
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
        .safeAreaBar(edge: .top, spacing: 0) { ListHeader(store: store, session: session, margins: .init(top: isWide ? menuButtonTop - topInset + 65 : 10, leading: margin, bottom: 8, trailing: margin - dockGap), isWide: isWide, showsTitle: store.isSelecting || store.activeSearch != nil || (!isWide && dockEdge != nil && !store.isSearching)).modifier(edge.fitted) }
        // Over the header, not in it, because on an open Duo held upright this is above the space the header is given.
        .overlay(alignment: .topLeading) { if isWide { menuRow.modifier(ClearOfWindowButtons()).padding(.top, menuButtonTop).padding(.horizontal, margin).modifier(edge.fitted).ignoresSafeArea(edges: .top).accessibilitySortPriority(1) } }
        .overlay(alignment: .bottom) { if !isCovered { ToastView(store: store).padding(.bottom, 12).modifier(edge.fitted) } }
        .navigationTitle(store.title(of: store.mailbox))
        .navigationBarTitleDisplayMode(.inline)
        // On a wide screen the menu button and title are drawn over the list's header. In the bar, iOS swaps them for a "…"
        // button while the menu slides, because for a moment they don't fit.
        .toolbarVisibility(isWide ? .hidden : .automatic, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .title) { Text(verbatim: "").accessibilityHidden(true) }
            let hasTitle = !store.isSelecting && store.activeSearch == nil && !store.isSearching
            if !isWide, dockEdge == nil, hasTitle {
                ToolbarItem(placement: .topBarLeading) {
                    Text(store.title(of: store.mailbox)).font(.title.bold()).fixedSize().accessibilityAddTraits(.isHeader)
                }
                    .sharedBackgroundVisibility(.hidden)
            }
            if store.isSelecting && !isWide {
                ToolbarItem(placement: .topBarTrailing) { Button("Stop selecting", systemImage: "xmark") { store.endSelecting() } }
            }
            if !isWide {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) { Button(action: openMenu) { Label { Text("Profile and menu") } icon: { ProfilePhoto.barIcon(store.photo) } } }
                if store.isSelecting {
                    if dockEdge != nil { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
                    ActionItems.forSelection(in: store, placement: dockEdge == nil ? .bottomBar : .topBarTrailing)
                } else {
                    ToolbarItem(placement: .bottomBar) { Button("Search", systemImage: "magnifyingglass") { store.isSearching = true } }
                    if dockEdge == nil { ToolbarSpacer(.flexible, placement: .bottomBar) }
                    ComposeItem(store: store, placement: .bottomBar)
                }
            }
        }
        .onChange(of: store.searchText) { if store.searchText.isEmpty { store.search("") } }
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
    let isWide: Bool
    let showsTitle: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if store.isSelecting {
                // The open Duo's list is narrow, so there the second button goes underneath.
                ViewThatFits(in: .horizontal) {
                    HStack { selectAllButton; Spacer(minLength: 8); markReadButton; stopButton }
                    VStack(alignment: .leading, spacing: 0) {
                        HStack { selectAllButton; Spacer(minLength: 8); stopButton }
                        markReadButton
                    }
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
            } else if isWide || store.isSearching || store.activeSearch != nil {
                HStack(spacing: 4) {
                    SearchField(text: $store.searchText, focusesAtOnce: !isWide && store.activeSearch == nil) { store.search(store.searchText) }
                    // The way back out has to show whenever results do, even after folding.
                    if store.isSearching || store.activeSearch != nil {
                        Button("Close search", systemImage: "xmark") { store.endSearch() }.labelStyle(.iconOnly).fontWeight(.semibold).frame(width: 44, height: 44)
                    }
                }
            }
            if showsTitle { Text(title).font(.title.bold()).lineLimit(1).accessibilityAddTraits(.isHeader) }
            if store.needsSignIn {
                Button("Sign in again to carry on", systemImage: "person.crop.circle.badge.exclamationmark") { Task { await session.signInAgain(using: browser) } }
                    .fontWeight(.semibold).foregroundStyle(Color.opalOrangeText).frame(minHeight: 44)
            } else if store.waitingChanges > 0 {
                Label("\(store.waitingChanges) \(store.waitingChanges == 1 ? "change" : "changes") waiting for Gmail", systemImage: "arrow.triangle.2.circlepath").font(.subheadline).foregroundStyle(Color.opalGrey)
            }
            if !store.isSelecting && store.activeSearch == nil {
                unreadLabel.font(.subheadline).frame(minHeight: 32)
                if store.mailbox == .bin || store.mailbox == .spam {
                    Text("Gmail deletes these for good after 30 days.").font(.footnote).foregroundStyle(Color.opalGrey)
                }
                if !isWide { CategoryBar(store: store) }
                if !store.threads.isEmpty, store.mailbox != .drafts { TipRow(tip: .select, settings: store.settings, keepsHeight: isWide) }
            }
        }
        .buttonStyle(.borderless)
        .padding(margins)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var selectAllButton: some View {
        Button(store.allSelected ? "Deselect all" : "Select all", systemImage: "checklist") { store.toggleSelectAll() }.labelIconToTitleSpacing(5).lineLimit(1).fixedSize().frame(minHeight: 44)
    }
    @ViewBuilder private var stopButton: some View {
        if isWide { Button("Stop selecting", systemImage: "xmark") { store.endSelecting() }.labelStyle(.iconOnly).frame(width: 44, height: 44) }
    }

    private var unreadLabel: some View { Text(unreadText).foregroundStyle(Color.opalGrey).lineLimit(1).fixedSize() }

    @ViewBuilder private var markReadButton: some View {
        if let title = store.markReadTitle {
            Button(title, systemImage: "envelope.open") { withAnimation(.snappy) { store.markSelectedRead() } }
                .labelIconToTitleSpacing(5).lineLimit(1).fixedSize().frame(minHeight: 44)
        }
    }

    private var title: String {
        if store.isSelecting { return "\(store.selection.count) selected" }
        return store.activeSearch.map { "“\($0)”" } ?? store.title(of: store.mailbox)
    }

    private var unreadText: String {
        guard let unread = store.unread else { return " " }
        return unread.value == 0 ? "All read" : "\(unread.text) unread"
    }
}

private struct SearchField: View {
    @Binding var text: String
    let focusesAtOnce: Bool
    let submit: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.opalGrey).accessibilityHidden(true)
            TextField("Search all mail", text: $text, prompt: Text("Search all mail").foregroundStyle(Color.opalGrey)).submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never).focused($isFocused).onSubmit(submit)
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 44)
        .background(Color.opalRaised, in: .capsule)
        .onAppear { if focusesAtOnce { isFocused = true } }
    }
}

private struct CategoryBar: View {
    let store: MailStore

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 7) {
                ForEach(Mailbox.main, id: \.self) { box in
                    let isCurrent = store.mailbox == box
                    Button { store.show(box) } label: {
                        HStack(spacing: 5) {
                            Text(box.title)
                            if !isCurrent, let count = store.counts[box], count.value > 0 { Text(count.text).fontWeight(.bold).foregroundStyle(.tint) }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(isCurrent ? AnyShapeStyle(.background) : AnyShapeStyle(.primary))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(isCurrent ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.opalRaised), in: .capsule)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
        .clipShape(.rect(cornerRadius: 17))
        .padding(.vertical, -5)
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
                    if store.needsSignIn { Button("Sign in again") { Task { await session.signInAgain(using: browser) } }.buttonStyle(.glassProminent).tint(.opalButton) }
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
                if let undo = toast.undo { Button("Undo") { store.dismissToast(toast.id); undo() }.accessibilityHint(toast.isObvious ? toast.text : "").fontWeight(.bold).tint(.opalOrangeText).frame(minWidth: 52, minHeight: 44) }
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
            Circle().stroke(Color.opalGrey.opacity(0.3), lineWidth: 2.5)
            Circle().trim(from: 0, to: left / lasts).stroke(Color.opalOrange, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
            Text(Int(left.rounded(.up)), format: .number).font(.caption2.weight(.bold)).monospacedDigit().dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }
}

/// Behind a row that is open or chosen. It ends where the list does.
private struct RowBackground: View {
    let isMarked: Bool
    let edge: ListEdge

    var body: some View {
        RoundedRectangle(cornerRadius: 14).fill(isMarked ? Color.opalSelected : .clear).padding(.horizontal, 6).padding(.vertical, 1).modifier(edge.fitted)
    }
}

/// Each mark has its own place: a blue dot for unread, an orange ! for important, a tag for your labels, and the star.
private struct ThreadRow: View {
    let thread: MailThread
    let labels: [String]
    let isChecked: Bool
    let isOpen: Bool
    let previewLines: Int
    /// While the list moves, the star and the date move in with its edge and the words are cut short there.
    let edge: ListEdge
    let onStar: () -> Void
    let onCheck: () -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    /// The date shares a line with the sender and the star sits lower, so the subject gets nearly the full width.
    var body: some View {
        HStack(alignment: .top, spacing: textSize.isAccessibilitySize ? 8 : 11) {
            if !textSize.isAccessibilitySize || isChecked {
                Avatar(name: thread.sender, isChecked: isChecked).padding(3).contentShape(.rect).onTapGesture(perform: onCheck).padding(.init(top: -1, leading: -3, bottom: -3, trailing: -3))
            }
            VStack(alignment: .leading, spacing: 1) {
                if textSize.isAccessibilitySize {
                    senderLine
                    dateLabel
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 14) { senderLine.frame(maxWidth: .infinity, alignment: .leading).modifier(edge.faded); dateLabel.modifier(edge.kept) }
                }
                HStack(alignment: .top, spacing: 4) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(thread.subject).font(.subheadline).lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                        if previewLines > 0 || !labels.isEmpty {
                            HStack(alignment: previewLines > 1 ? .firstTextBaseline : .center, spacing: 5) {
                                if let label = labels.first {
                                    LabelTag(name: labels.count > 1 ? "\(label) +\(labels.count - 1)" : label, isOnSelected: isChecked || isOpen)
                                        .frame(maxWidth: 110, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                                }
                                if previewLines > 0 { Text(thread.snippet).font(.subheadline).fontWeight(.regular).foregroundStyle(Color.opalGrey).lineLimit(previewLines + (textSize.isAccessibilitySize ? 1 : 0)) }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).modifier(edge.faded)
                    Button(action: onStar) {
                        Image(systemName: thread.isStarred ? "star.fill" : "star").foregroundStyle(thread.isStarred ? AnyShapeStyle(Color.opalOrange) : AnyShapeStyle(Color.opalGrey))
                            .frame(width: 44, height: 44, alignment: .trailing).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(thread.isStarred ? "Remove star" : "Add star")
                    .padding(.init(top: -4, leading: -10, bottom: -8, trailing: 0))
                    .modifier(edge.kept)
                }
            }
            .fontWeight(thread.isUnread ? .bold : .regular)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(thread.isUnread ? "Unread, " : "")\(thread.isImportant ? "Important, " : "")\(thread.isStarred ? "Starred, " : "")\(labels.isEmpty ? "" : "Labelled \(labels.formatted()), ")\(thread.sender)\(thread.count > 1 ? ", \(thread.count) emails" : ""), \(thread.subject), \(previewLines > 0 ? "\(thread.snippet), " : "")\(when)")
        .accessibilityAddTraits(isChecked || isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: isChecked ? "Deselect" : "Select", onCheck)
        .accessibilityAction(named: thread.isStarred ? "Remove star" : "Add star", onStar)
    }

    private var senderLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if thread.isUnread { Circle().fill(.blue).frame(width: 9, height: 9).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 } }
            Text(thread.sender).lineLimit(textSize.isAccessibilitySize ? 2 : 1)
            if thread.count > 1 { Text("\(thread.count)").font(.footnote).fontWeight(.regular).foregroundStyle(Color.opalGrey) }
        }
    }

    private var dateLabel: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if thread.isImportant { Image(systemName: "exclamationmark").font(.footnote.weight(.black)).foregroundStyle(Color.opalOrange) }
            Text(when).font(.footnote).lineLimit(1).fixedSize().fontWeight(thread.isUnread ? .bold : .regular).foregroundStyle(thread.isUnread ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.opalGrey))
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
