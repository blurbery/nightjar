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
        .sheet(item: Bindable(store).draft) { ComposeView(store: store, draft: $0) }
        .task {
            guard !hasStarted else { return }
            hasStarted = true
            await store.start()
        }
        .onChange(of: phase) { old, new in
            if new == .active, old != .active, hasStarted { Task { await store.refresh() } }
        }
    }
}

/// Closed Duo and iPhone.
private struct CompactLayout: View {
    let store: MailStore
    let session: Session
    @State private var showsMenu = false

    var body: some View {
        NavigationStack(path: path) {
            ThreadListView(store: store, isWide: false) { withAnimation(.snappy) { showsMenu = true } }
                .navigationDestination(for: String.self) { id in ThreadView(store: store, threadID: id, isWide: false) }
        }
        .accessibilityHidden(showsMenu)
        .overlay { Drawer(isOpen: showsMenu, close: close) { MenuView(store: store, session: session, onPick: close) } }
    }

    private func close() { withAnimation(.snappy) { showsMenu = false } }

    private var path: Binding<[String]> {
        Binding { store.openThread.map { [$0.id] } ?? [] } set: { if $0.isEmpty { store.closeThread() } }
    }
}

/// Open Duo and iPad: Apple's own sidebar, then the list and message side by side.
/// Two columns, not three, because the system lays a third over the list at the Duo's width.
private struct WideLayout: View {
    let store: MailStore
    let session: Session
    @State private var columns = NavigationSplitViewVisibility.all
    @Environment(\.toolbarVerticalEdge) private var dockEdge
    private let sidebarWidth: CGFloat = 216

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing
            NavigationSplitView(columnVisibility: $columns) {
                SidebarView(store: store, session: session).navigationSplitViewColumnWidth(sidebarWidth)
            } detail: {
                HStack(spacing: 0) {
                    NavigationStack { ThreadListView(store: store, isWide: true) {} }
                        .frame(width: listWidth(in: width))
                    Divider().ignoresSafeArea()
                    NavigationStack { detail.toolbar { ComposeItem(store: store, placement: dockEdge == nil ? .topBarTrailing : .bottomBar) } }
                }
            }
            .navigationSplitViewStyle(.balanced)
        }
    }

    /// On an open Duo the list ends at the fold, in the middle of the screen.
    private func listWidth(in width: CGFloat) -> CGFloat {
        if width >= 1000 { return 340 }
        return width >= 800 ? width / 2 - (columns == .detailOnly ? 0 : sidebarWidth) : 290
    }

    @ViewBuilder private var detail: some View {
        if store.isSelecting {
            ContentUnavailableView("\(store.selection.count) selected", systemImage: "checkmark.circle", description: Text("Use the buttons to act on all of them."))
                .toolbar { ActionItems(store: store, placement: .topBarTrailing) }
        } else if let thread = store.openThread {
            ThreadView(store: store, threadID: thread.id, isWide: true).id(thread.id)
        } else {
            ContentUnavailableView("No email open", systemImage: "envelope", description: Text("Choose one from the list."))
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
                    .background(.background.secondary, in: .rect(cornerRadius: 34))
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
