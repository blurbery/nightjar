import SwiftUI

/// Archive, bin, read or unread, and the three dots, for whatever is selected or open.
struct ActionItems: ToolbarContent {
    let store: MailStore
    /// Exactly what the person can see is selected or open.
    let targets: [MailThread]
    let placement: ToolbarItemPlacement

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: placement) {
            Button("Archive", systemImage: "archivebox") { withAnimation(.snappy) { store.archive(targets) } }
            Button("Bin", systemImage: "trash") { withAnimation(.snappy) { store.bin(targets) } }
            let unread = targets.contains(where: \.isUnread)
            Button(unread ? "Mark as read" : "Mark as unread", systemImage: unread ? "envelope.open" : "envelope.badge") { store.setRead(unread, targets) }
            Menu("More", systemImage: "ellipsis") {
                Menu("Move to", systemImage: "folder") {
                    ForEach(Mailbox.movable, id: \.self) { box in Button(box.title, systemImage: box.symbol) { withAnimation(.snappy) { store.move(targets, to: box) } } }
                }
                if !store.labels.isEmpty {
                    Menu("Label as", systemImage: "tag") {
                        ForEach(store.labels) { label in Button(label.name) { store.addLabel(label, to: targets) } }
                    }
                }
                let important = targets.contains(where: \.isImportant)
                Button(important ? "Mark not important" : "Mark important", systemImage: "chevron.right.2") { store.setImportant(!important, targets) }
                Button("Report spam", systemImage: "exclamationmark.triangle", role: .destructive) { withAnimation(.snappy) { store.reportSpam(targets) } }
            }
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
