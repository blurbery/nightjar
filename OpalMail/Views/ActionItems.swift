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

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: placement) {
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
    }

    private func move(to label: UserLabel) { withAnimation(.snappy) { store.move(targets, to: label, from: box) } }

    private var readButton: some View {
        let unread = targets.contains(where: \.isUnread)
        return Button(unread ? "Mark as read" : "Mark as unread", systemImage: unread ? "envelope.open" : "envelope.badge") { store.setRead(unread, targets) }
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
