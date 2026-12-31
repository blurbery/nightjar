import SwiftUI

/// Mail actions for the selection or open email, with Reply last in the reader.
/// In Bin and Spam the first button puts mail back instead.
struct ActionItems: ToolbarContent {
    let store: MailStore
    /// Exactly what the person can see is selected or open.
    let targets: [MailThread]
    /// The view they are being looked at in.
    let box: Mailbox
    let placement: ToolbarItemPlacement
    /// Whether these were selected in the list, rather than being the open email.
    var isSelection = false
    /// While a phone's menu is out. See `DockButton`.
    var isHidden = false
    /// Set for an open email that went to more than one person.
    var replyAll: (() -> Void)?
    /// Nil while the open email is still loading.
    var forward: (() -> Void)?, reply: (() -> Void)?

    var body: some ToolbarContent {
        // Dimmed while nothing is ticked yet, so the buttons they replace have something to turn into.
        if isSelection || !targets.isEmpty {
            DockButton("put away", placement: placement, isHidden: isHidden) { putAway.disabled(targets.isEmpty) }
            if box != .bin { DockButton("delete", placement: placement, isHidden: isHidden) { delete.disabled(targets.isEmpty) } }
            DockButton("read", placement: placement, isHidden: isHidden) { read.disabled(targets.isEmpty) }
            DockButton("more", placement: placement, isHidden: isHidden) { more.disabled(targets.isEmpty) }
            if !isSelection { DockButton("reply", placement: placement, isHidden: isHidden) { replyButton } }
        }
    }

    /// The same ones for a dock of our own.
    @ViewBuilder var buttons: some View {
        putAway
        if box != .bin { delete }
        read
        more
        if !isSelection { replyButton }
    }

    @ViewBuilder private var putAway: some View {
        switch box {
        case .bin: Button("Restore", systemImage: "tray.and.arrow.up") { act { store.restore(targets, from: .bin) } }
        case .spam: Button("Not spam", systemImage: "tray.and.arrow.up") { act { store.restore(targets, from: .spam) } }
        default: Button("Archive", systemImage: "archivebox") { act { store.archive(targets) } }
        }
    }

    private var delete: some View { Button("Delete", systemImage: "trash") { act { store.bin(targets) } } }

    @ViewBuilder private var read: some View {
        // Select all also covers matching unread mail beyond the loaded rows.
        if isSelection, let title = store.markReadTitle { Button(title, systemImage: "envelope.open") { act { store.markSelectedRead() } } } else { readButton }
    }

    private var more: some View {
        Menu("More", systemImage: "ellipsis") {
            if let replyAll { Button("Reply all", systemImage: "arrowshape.turn.up.left.2") { act(nil, replyAll) } }
            if !isSelection { Button("Forward", systemImage: "arrowshape.turn.up.right") { if let forward { act(nil, forward) } }.disabled(forward == nil) }
            if targets.count == 1, let from = targets[0].from { Button("View sender", systemImage: "person.crop.circle") { act(nil) { store.showSender(from) } } }
            let sorting = store.sorting(targets, in: box)
            Menu("Move to", systemImage: "folder") {
                if sorting.contains(.category) {
                    ForEach(Mailbox.movable, id: \.self) { box in Button(box.title, systemImage: box.symbol) { act { store.move(targets, to: box) } } }
                    Divider()
                }
                ForEach(store.labels) { label in Button(label.name) { move(to: label) } }
                Button("New label…", systemImage: "plus") { act(nil) { store.naming = LabelNaming { label in withAnimation(.snappy) { store.move(targets, to: label, from: box) } } } }
            }
            Menu("Label as", systemImage: "tag") {
                ForEach(store.labels) { label in
                    Toggle(label.name, isOn: Binding { store.allHave(label, targets) } set: { _ in act { store.toggleLabel(label, on: targets) } })
                }
                Button("New label…", systemImage: "plus") { act(nil) { store.naming = LabelNaming { label in withAnimation(.snappy) { store.addLabel(label, to: targets) } } } }
            }
            if sorting.contains(.importance) {
                let important = targets.contains(where: \.isImportant)
                Button(important ? "Mark not important" : "Mark important", systemImage: "chevron.right.2") { act(isSelection ? .snappy : nil) { store.setImportant(!important, targets) } }
            }
            if sorting.contains(.spam) { Button("Report spam", systemImage: "exclamationmark.triangle", role: .destructive) { act { store.reportSpam(targets) } } }
        }
    }

    /// There from the start and dimmed until the email loads. Added later, it would make the group jump.
    private var replyButton: some View {
        Button("Reply", systemImage: "arrowshape.turn.up.left") { if let reply { act(nil, reply) } }.disabled(reply == nil)
    }

    /// Whether these are still for what is open or selected. The dock keeps an email's buttons until iOS has turned them into
    /// the next page's, and by then it may have been closed, or another opened.
    private var isCurrent: Bool {
        isSelection ? store.isSelecting : !store.isSelecting && store.openScope == box && store.openThread != nil && store.openThread?.id == targets.first?.id
    }

    /// Everything a button does goes through here, so it is checked when it is tapped, not when it was drawn.
    func act(_ animation: Animation? = .snappy, _ action: () -> Void) { if isCurrent { withAnimation(animation, action) } }

    private func move(to label: UserLabel) { act { store.move(targets, to: label, from: box) } }

    private var readButton: some View {
        // For a selection there is nothing left to mark as read, apart from a reply that came after "Select all".
        let unread = !isSelection && targets.contains(where: \.isUnread)
        return Button(unread ? "Mark as read" : "Mark as unread", systemImage: unread ? "envelope.open" : "envelope.badge") { act(isSelection ? .snappy : nil) { store.setRead(unread, targets) } }
    }
}

/// What a page shows of an email that has been closed, while it slides away.
struct LeavingEmail {
    let thread: MailThread
    let reading: Reading
    let box: Mailbox
}

extension ActionItems {
    /// For the open email, or for the one a page is leaving.
    static func forOpenEmail(in store: MailStore, leaving: LeavingEmail? = nil, placement: ToolbarItemPlacement, isHidden: Bool = false) -> ActionItems {
        let newest = leaving.map { store.replyTarget(in: $0.thread, $0.reading) } ?? store.replyTarget
        return ActionItems(store: store, targets: (leaving?.thread ?? store.openThread).map { [$0] } ?? [], box: leaving?.box ?? store.openScope, placement: placement, isHidden: isHidden,
                           replyAll: newest.flatMap { last in store.canReplyAll(to: last) ? { store.reply(to: last, all: true) } : nil },
                           forward: newest.flatMap { last in last.unfinished == nil ? { store.forward(last) } : nil },
                           reply: newest.map { last in { store.reply(to: last, all: false) } })
    }
    /// For the emails selected in the list.
    static func forSelection(in store: MailStore, placement: ToolbarItemPlacement, isHidden: Bool = false) -> ActionItems {
        ActionItems(store: store, targets: store.selectedThreads, box: store.scope, placement: placement, isSelection: true, isHidden: isHidden)
    }
}

/// Keep the same control in the dock when the list slides out of view.
struct ExpandEmail: View {
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(isExpanded ? "Show list" : "Expand email",
               systemImage: isExpanded ? "arrow.up.right.and.arrow.down.left" : "arrow.down.left.and.arrow.up.right",
               action: toggle)
            .contentTransition(.symbolEffect(.replace))
    }
}

/// An iPad's own copy of the bar iOS puts down the side of an open Duo, with the same buttons in the same order. iOS has no
/// such bar for an iPad.
struct SideDock: View {
    static let width: CGFloat = 72
    let store: MailStore
    /// From the top of the page to the first button.
    let top: CGFloat
    let isExpanded: Bool
    let toggleExpanded: () -> Void

    var body: some View {
        // Scrolls in a window too short for all of it.
        ViewThatFits(in: .vertical) {
            stack
            ScrollView { stack }.scrollIndicators(.hidden)
        }
        .frame(width: Self.width)
        // They stay one size, as in a bar. Hold one to see it large.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .contain).accessibilityLabel("Toolbar")
    }

    private var stack: some View {
        VStack(spacing: 14) {
            if !store.isSelecting && store.openThread != nil {
                ExpandEmail(isExpanded: isExpanded, toggle: toggleExpanded)
                    .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
            }
            Spacer(minLength: 0)
            if store.isSelecting {
                group(.forSelection(in: store, placement: .automatic))
            } else if store.openThread != nil {
                group(.forOpenEmail(in: store, placement: .automatic))
            }
            Button("Write an email", systemImage: "square.and.pencil") { store.compose() }
                .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
        }
        .labelStyle(DockLabel())
        .padding(.top, top).padding(.bottom, 12)
    }

    @ViewBuilder private func group(_ items: ActionItems) -> some View {
        if !items.targets.isEmpty {
            VStack(spacing: 2) { items.buttons }.buttonStyle(.plain).padding(.vertical, 2).glassEffect(.regular.interactive(), in: .capsule)
        }
    }

    private struct DockLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.icon.font(.title3).frame(width: 48, height: 48).contentShape(.rect).accessibilityElement(children: .ignore).accessibilityLabel { _ in configuration.title }
                .accessibilityShowsLargeContentViewer { configuration.icon; configuration.title }
        }
    }
}

/// The write button, in the corner under your thumb.
struct ComposeItem: ToolbarContent {
    let store: MailStore
    let placement: ToolbarItemPlacement
    var isHidden = false

    var body: some ToolbarContent {
        ToolbarSpacer(.fixed, placement: placement)
        DockButton("compose", placement: placement, isHidden: isHidden) { Button("Write an email", systemImage: "square.and.pencil") { store.compose() } }
    }
}

/// A bar button that is blank while a phone's menu is out. The blank one keeps its place, because taking it away would change
/// the room iOS reserves for the bar, and the email behind the menu would move up or down. Only the blank one is told apart by
/// its `id`. That makes iOS fade the real one back in. An `id` on that too would make it blink between two pages that both have it.
struct DockButton<Content: View>: ToolbarContent {
    let id: String
    let placement: ToolbarItemPlacement
    let isHidden: Bool
    let content: Content

    init(_ id: String, placement: ToolbarItemPlacement, isHidden: Bool, @ViewBuilder content: () -> Content) {
        (self.id, self.placement, self.isHidden, self.content) = (id, placement, isHidden, content())
    }

    var body: some ToolbarContent {
        if isHidden {
            // A bar ignores the opacity of its buttons, and puts anything that isn't a button behind a "…".
            ToolbarItem(id: "blank " + id, placement: placement) { Button {} label: { Image(uiImage: .blankIcon) }.disabled(true).accessibilityHidden(true) }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: placement) { content }
        }
    }
}

private extension UIImage {
    static let blankIcon = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { _ in }.withRenderingMode(.alwaysOriginal)
}
