import SwiftUI

/// Archive, delete, read or unread, and the three dots, for whatever is selected or open.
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
    /// Set for an open email that went to more than one person.
    var replyAll: (() -> Void)?
    /// Nil while the open email is still loading.
    var forward: (() -> Void)?

    var body: some ToolbarContent { ToolbarItemGroup(placement: placement) { buttons } }

    @ViewBuilder var buttons: some View {
        switch box {
        case .bin: Button("Restore", systemImage: "tray.and.arrow.up") { withAnimation(.snappy) { store.restore(targets, from: .bin) } }
        case .spam: Button("Not spam", systemImage: "tray.and.arrow.up") { withAnimation(.snappy) { store.restore(targets, from: .spam) } }
        default: Button("Archive", systemImage: "archivebox") { withAnimation(.snappy) { store.archive(targets) } }
        }
        if box != .bin { Button("Delete", systemImage: "trash") { withAnimation(.snappy) { store.bin(targets) } } }
        // The same as the button above the list, in name and in what it does.
        if isSelection, let title = store.markReadTitle { Button(title, systemImage: "envelope.open") { withAnimation(.snappy) { store.markSelectedRead() } } } else { readButton }
        Menu("More", systemImage: "ellipsis") {
            if let replyAll { Button("Reply all", systemImage: "arrowshape.turn.up.left.2", action: replyAll) }
            if !isSelection { Button("Forward", systemImage: "arrowshape.turn.up.right") { forward?() }.disabled(forward == nil) }
            if targets.count == 1, let from = targets[0].from { Button("View sender", systemImage: "person.crop.circle") { store.showSender(from) } }
            let sorting = store.sorting(targets, in: box)
            Menu("Move to", systemImage: "folder") {
                if sorting.contains(.category) {
                    ForEach(Mailbox.movable, id: \.self) { box in Button(box.title, systemImage: box.symbol) { withAnimation(.snappy) { store.move(targets, to: box) } } }
                    Divider()
                }
                ForEach(store.labels) { label in Button(label.name) { move(to: label) } }
                Button("New label…", systemImage: "plus") { store.naming = LabelNaming { move(to: $0) } }
            }
            Menu("Label as", systemImage: "tag") {
                ForEach(store.labels) { label in
                    Toggle(label.name, isOn: Binding { store.allHave(label, targets) } set: { _ in withAnimation(.snappy) { store.toggleLabel(label, on: targets) } })
                }
                Button("New label…", systemImage: "plus") { store.naming = LabelNaming { store.addLabel($0, to: targets) } }
            }
            if sorting.contains(.importance) {
                let important = targets.contains(where: \.isImportant)
                Button(important ? "Mark not important" : "Mark important", systemImage: "chevron.right.2") { store.setImportant(!important, targets) }
            }
            if sorting.contains(.spam) { Button("Report spam", systemImage: "exclamationmark.triangle", role: .destructive) { withAnimation(.snappy) { store.reportSpam(targets) } } }
        }
    }

    private func move(to label: UserLabel) { withAnimation(.snappy) { store.move(targets, to: label, from: box) } }

    private var readButton: some View {
        // For a selection there is nothing left to mark as read, apart from a reply that came after "Select all".
        let unread = !isSelection && targets.contains(where: \.isUnread)
        return Button(unread ? "Mark as read" : "Mark as unread", systemImage: unread ? "envelope.open" : "envelope.badge") { store.setRead(unread, targets) }
    }
}

extension ActionItems {
    /// For the open email.
    static func forOpenEmail(in store: MailStore, placement: ToolbarItemPlacement) -> ActionItems {
        let newest = store.replyTarget
        return ActionItems(store: store, targets: store.openThread.map { [$0] } ?? [], box: store.openScope, placement: placement,
                           replyAll: newest.flatMap { last in store.canReplyAll(to: last) ? { store.reply(to: last, all: true) } : nil },
                           forward: newest.flatMap { last in last.unfinished == nil ? { store.forward(last) } : nil })
    }
    /// For the emails selected in the list.
    static func forSelection(in store: MailStore, placement: ToolbarItemPlacement) -> ActionItems {
        ActionItems(store: store, targets: store.selectedThreads, box: store.scope, placement: placement, isSelection: true)
    }
}

/// An iPad's own copy of the bar iOS puts down the side of an open Duo, with the same buttons in the same order. iOS has no
/// such bar for an iPad.
struct SideDock: View {
    static let width: CGFloat = 72
    let store: MailStore
    /// From the top of the page to the first button.
    let top: CGFloat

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
            if store.isSelecting { group(.forSelection(in: store, placement: .automatic)) } else if store.openThread != nil {
                group(.forOpenEmail(in: store, placement: .automatic))
                if let last = store.replyTarget { main("Reply", "arrowshape.turn.up.left") { store.reply(to: last, all: false) } }
            }
            Spacer(minLength: 0)
            main("Write an email", "square.and.pencil") { store.compose() }
        }
        .labelStyle(DockLabel())
        .padding(.top, top).padding(.bottom, 12)
    }

    private func group(_ items: ActionItems) -> some View {
        VStack(spacing: 2) { items.buttons }.buttonStyle(.plain).padding(.vertical, 2).glassEffect(.regular.interactive(), in: .capsule)
    }
    private func main(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action).buttonStyle(.plain).foregroundStyle(.white).glassEffect(.regular.tint(.opalButton).interactive(), in: .circle)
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

    var body: some ToolbarContent {
        ToolbarSpacer(.fixed, placement: placement)
        ToolbarItem(placement: placement) {
            Button("Write an email", systemImage: "square.and.pencil") { store.compose() }.buttonStyle(.glassProminent).tint(.opalButton)
        }
    }
}
