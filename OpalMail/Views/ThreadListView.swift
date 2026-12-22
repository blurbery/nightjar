import AuthenticationServices
import SwiftUI

struct ThreadListView: View {
    let store: MailStore
    let session: Session
    let isWide: Bool
    let openMenu: () -> Void
    @Environment(\.toolbarVerticalEdge) private var dockEdge
    /// Beside a dock the system already leaves a gap, so the page takes less of its own there to stay centred.
    private var hasDock: Bool { !isWide && dockEdge != nil }
    private var margin: CGFloat { hasDock ? 22 : 16 }
    private var dockGap: CGFloat { hasDock ? 11 : 0 }

    var body: some View {
        List {
            ForEach(store.threads) { thread in
                ThreadRow(thread: thread, isChecked: store.selection.contains(thread.id), isOpen: isWide && !store.isSelecting && store.openThread?.id == thread.id,
                          onStar: { store.toggleStar(thread) }, onCheck: { store.toggleSelection(thread) })
                    .contentShape(.rect)
                    .onTapGesture { if store.isSelecting { store.toggleSelection(thread) } else { store.open(thread) } }
                    .onLongPressGesture(minimumDuration: 0.4) { store.toggleSelection(thread) }
                    .swipeActions(edge: .trailing) {
                        Button("Bin", systemImage: "trash", role: .destructive) { store.bin([thread]) }
                        Button("Archive", systemImage: "archivebox") { store.archive([thread]) }.tint(.accentColor)
                    }
                    .swipeActions(edge: .leading) {
                        Button(thread.isUnread ? "Read" : "Unread", systemImage: thread.isUnread ? "envelope.open" : "envelope.badge") { store.setRead(thread.isUnread, [thread]) }.tint(.blue)
                    }
                    .listRowInsets(.init(top: 9, leading: margin, bottom: 9, trailing: margin - dockGap))
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 49 }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            }
            // A row of its own, so loading carries on even when every email above it has been archived.
            if store.hasMore && !store.loadMoreFailed {
                ProgressView().id(store.threads.count).frame(maxWidth: .infinity, minHeight: 44).listRowSeparator(.hidden).listRowBackground(Color.clear)
                    .task(id: "\(store.threads.count) \(store.isLoading)") { await store.loadMore() }
            }
            if store.loadMoreFailed {
                Button("Couldn't load more. Try again", systemImage: "arrow.clockwise") { Task { await store.loadMore() } }.frame(maxWidth: .infinity, minHeight: 44).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .refreshable { await store.refresh() }
        .overlay { ListStatus(store: store, session: session) }
        .safeAreaBar(edge: .top, spacing: 0) { ListHeader(store: store, session: session, margins: .init(top: 10, leading: margin, bottom: 8, trailing: margin - dockGap), isWide: isWide, showsTitle: store.isSelecting || store.activeSearch != nil || (!isWide && dockEdge != nil && !store.isSearching)) }
        .overlay(alignment: .bottom) { ToastView(store: store).padding(.bottom, 12) }
        .navigationTitle(store.mailbox.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .title) { Text(verbatim: "").accessibilityHidden(true) }
            if (isWide || dockEdge == nil) && !store.isSelecting && store.activeSearch == nil && (isWide || !store.isSearching) {
                ToolbarItem(placement: .topBarLeading) { Text(store.mailbox.title).font(.title.bold()).fixedSize().accessibilityAddTraits(.isHeader) }
                    .sharedBackgroundVisibility(.hidden)
            }
            if store.isSelecting && !isWide {
                ToolbarItem(placement: .topBarTrailing) { Button("Stop selecting", systemImage: "xmark") { store.endSelecting() } }
            }
            if !isWide {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) { Button("Profile and menu", systemImage: "person.crop.circle", action: openMenu) }
                if store.isSelecting {
                    if dockEdge != nil { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
                    ActionItems(store: store, targets: store.selectedThreads, placement: dockEdge == nil ? .bottomBar : .topBarTrailing)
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
                HStack {
                    Button(store.allSelected ? "Deselect all" : "Select all", systemImage: "checklist") { store.toggleSelectAll() }.fontWeight(.semibold)
                    Spacer()
                    if isWide { Button("Stop selecting", systemImage: "xmark") { store.endSelecting() }.labelStyle(.iconOnly).frame(width: 44, height: 44) }
                }
                .frame(minHeight: 40)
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
                Button("Sign in again to carry on", systemImage: "person.crop.circle.badge.exclamationmark") { Task { await session.signIn(using: browser) } }
                    .fontWeight(.semibold).foregroundStyle(Color.opalOrange).frame(minHeight: 44)
            } else if store.waitingChanges > 0 {
                Label("\(store.waitingChanges) \(store.waitingChanges == 1 ? "change" : "changes") waiting for Gmail", systemImage: "arrow.triangle.2.circlepath").font(.subheadline).foregroundStyle(.secondary)
            }
            if !store.isSelecting && store.activeSearch == nil {
                HStack {
                    Text(unreadText).foregroundStyle(.secondary)
                    Spacer()
                    if let unread = store.unread, unread.value > 0 {
                        Button { store.markAllRead() } label: {
                            if store.isMarkingAllRead { ProgressView() } else { Label("Mark all read", systemImage: "envelope.open").labelIconToTitleSpacing(5) }
                        }
                        .fontWeight(.semibold)
                        .disabled(store.isMarkingAllRead)
                    }
                }
                .font(.subheadline)
                .frame(minHeight: 44)
                if !isWide { CategoryBar(store: store) }
            }
        }
        .buttonStyle(.borderless)
        .padding(margins)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var title: String {
        if store.isSelecting { return "\(store.selection.count) selected" }
        return store.activeSearch.map { "“\($0)”" } ?? store.mailbox.title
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
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search all mail", text: $text).submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never).focused($isFocused).onSubmit(submit)
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 44)
        .background(.fill.tertiary, in: .capsule)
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
                        .background(isCurrent ? AnyShapeStyle(.primary) : AnyShapeStyle(.fill.tertiary), in: .capsule)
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
        if store.threads.isEmpty && !store.hasMore {
            if store.isLoading { ProgressView() }
            else if let error = store.errorText {
                ContentUnavailableView { Label("Couldn't load your email", systemImage: "wifi.exclamationmark") } description: { Text(error) } actions: {
                    if store.needsSignIn { Button("Sign in again") { Task { await session.signIn(using: browser) } }.buttonStyle(.glassProminent).tint(.opalButton) }
                    else { Button("Try again") { Task { await store.refresh() } } }
                }
            }
            else if let search = store.activeSearch { ContentUnavailableView.search(text: search) }
            else { ContentUnavailableView("Nothing here", systemImage: "checkmark.circle", description: Text("You're all caught up in \(store.mailbox.title).")) }
        }
    }
}

struct ToastView: View {
    @Bindable var store: MailStore

    var body: some View {
        if let toast = store.toast {
            HStack(spacing: 6) {
                Text(toast.text).font(.subheadline)
                if let undo = toast.undo { Button("Undo") { undo(); store.toast = nil }.fontWeight(.bold).tint(.opalOrange).frame(minWidth: 52, minHeight: 44) }
            }
            .padding(.leading, 18)
            .padding(.trailing, toast.undo == nil ? 18 : 8)
            .frame(minHeight: 46)
            .glassEffect()
            .padding(.horizontal, 12)
            .task(id: toast.id) {
                AccessibilityNotification.Announcement(toast.text).post()
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled, store.toast?.id == toast.id { store.toast = nil }
            }
        }
    }
}

private struct ThreadRow: View {
    let thread: MailThread
    let isChecked: Bool
    let isOpen: Bool
    let onStar: () -> Void
    let onCheck: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Avatar(name: thread.sender, isChecked: isChecked).padding(3).contentShape(.rect).onTapGesture(perform: onCheck).padding(.init(top: -1, leading: -3, bottom: -3, trailing: -3))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    if thread.isImportant { Image(systemName: "arrowtriangle.right.fill").font(.system(size: 8)).foregroundStyle(Color.opalOrange) }
                    Text(thread.sender).lineLimit(1)
                }
                Text(thread.subject).font(.subheadline).lineLimit(1)
                Text(thread.snippet).font(.subheadline).fontWeight(.regular).foregroundStyle(.secondary).lineLimit(1)
            }
            .fontWeight(thread.isUnread ? .bold : .regular)
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 0) {
                Text(when).font(.footnote).fontWeight(thread.isUnread ? .bold : .regular).foregroundStyle(thread.isUnread ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                Button(thread.isStarred ? "Remove star" : "Add star", systemImage: thread.isStarred ? "star.fill" : "star", action: onStar)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(thread.isStarred ? AnyShapeStyle(Color.opalOrange) : AnyShapeStyle(.secondary))
                    .frame(width: 44, height: 44, alignment: .trailing).contentShape(.rect).padding(.vertical, -4)
            }
        }
        .listRowBackground(isChecked || isOpen ? Color.accentColor.opacity(0.14) : Color.clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(thread.isUnread ? "Unread, " : "")\(thread.isImportant ? "Important, " : "")\(thread.isStarred ? "Starred, " : "")\(thread.sender), \(thread.subject), \(thread.snippet), \(when)")
        .accessibilityAddTraits(isChecked || isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: isChecked ? "Deselect" : "Select", onCheck)
        .accessibilityAction(named: thread.isStarred ? "Remove star" : "Add star", onStar)
    }

    private var when: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(thread.date) { return thread.date.formatted(date: .omitted, time: .shortened) }
        if thread.date > .now.addingTimeInterval(-6 * 86_400) { return thread.date.formatted(.dateTime.weekday(.abbreviated)) }
        if calendar.isDate(thread.date, equalTo: .now, toGranularity: .year) { return thread.date.formatted(.dateTime.day().month(.abbreviated)) }
        return thread.date.formatted(date: .numeric, time: .omitted)
    }
}
