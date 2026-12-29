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
    /// While a phone's menu is out. See `DockHidden`.
    var isHidden = false
    /// Set for an open email that went to more than one person.
    var replyAll: (() -> Void)?
    /// Nil while the open email is still loading.
    var forward: (() -> Void)?

    var body: some ToolbarContent {
        if !targets.isEmpty { ToolbarItemGroup(placement: placement) { buttons.modifier(DockHidden(isHidden: isHidden)) }.sharedBackgroundVisibility(isHidden ? .hidden : .automatic) }
    }

    @ViewBuilder var buttons: some View {
        switch box {
        case .bin: Button("Restore", systemImage: "tray.and.arrow.up") { withAnimation(.snappy) { store.restore(targets, from: .bin) } }
        case .spam: Button("Not spam", systemImage: "tray.and.arrow.up") { withAnimation(.snappy) { store.restore(targets, from: .spam) } }
        default: Button("Archive", systemImage: "archivebox") { withAnimation(.snappy) { store.archive(targets) } }
        }
        if box != .bin { Button("Delete", systemImage: "trash") { withAnimation(.snappy) { store.bin(targets) } } }
        // Select all also covers matching unread mail beyond the loaded rows.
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
        if !isSelection, let last = store.replyTarget {
            Button("Reply", systemImage: "arrowshape.turn.up.left") { store.reply(to: last, all: false) }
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
    static func forOpenEmail(in store: MailStore, placement: ToolbarItemPlacement, isHidden: Bool = false) -> ActionItems {
        let newest = store.replyTarget
        return ActionItems(store: store, targets: store.openThread.map { [$0] } ?? [], box: store.openScope, placement: placement, isHidden: isHidden,
                           replyAll: newest.flatMap { last in store.canReplyAll(to: last) ? { store.reply(to: last, all: true) } : nil },
                           forward: newest.flatMap { last in last.unfinished == nil ? { store.forward(last) } : nil })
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
        ToolbarItem(placement: placement) {
            Button("Write an email", systemImage: "square.and.pencil") { store.compose() }.modifier(DockHidden(isHidden: isHidden))
        }
        .sharedBackgroundVisibility(isHidden ? .hidden : .automatic)
    }
}

/// Blanks a phone's bar buttons while its menu is out, but keeps their places. Taking the items away changes the room iOS
/// reserves for the bar, and the email behind the menu moves up or down. A bar ignores the opacity of its buttons, and puts
/// anything that isn't a button behind a "…", so each one becomes a button with an empty picture.
struct DockHidden: ViewModifier {
    let isHidden: Bool
    private static let blank = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { _ in }.withRenderingMode(.alwaysOriginal)

    func body(content: Content) -> some View {
        if isHidden { Button {} label: { Image(uiImage: Self.blank) }.disabled(true).accessibilityHidden(true) } else { content }
    }
}
