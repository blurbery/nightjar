import SwiftUI

/// The profile menu on a closed Duo and iPhone: the account, every view, labels and sign-out.
struct MenuView: View {
    let store: MailStore
    let session: Session
    let onPick: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 9) {
                    Image(.logo).resizable().scaledToFit().frame(width: 30, height: 30).accessibilityHidden(true)
                    Text("Opal Mail").font(.headline)
                }
                .padding(.horizontal, 10)
                HStack(spacing: 10) {
                    ProfilePhoto(photo: store.photo, address: store.address)
                    Text(store.address).font(.subheadline).lineLimit(1).truncationMode(.middle)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                rows(Mailbox.main)
                heading("Folders")
                rows(Mailbox.folders)
                if !store.labels.isEmpty {
                    heading("Labels")
                    rows(store.labels.map(Mailbox.label))
                }
                Divider().padding(8)
                Button(role: .destructive) { Task { await session.signOut() } } label: {
                    Label(session.isSample ? "Leave sample mail" : "Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                        .padding(.horizontal, 11).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 18)
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Color.opalGrey).padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
    }

    private func rows(_ boxes: [Mailbox]) -> some View {
        ForEach(boxes, id: \.self) { box in
            MenuRow(title: box.title, symbol: box.symbol, count: store.counts[box].flatMap { $0.value > 0 ? $0.text : nil }, isCurrent: store.mailbox == box) {
                store.show(box)
                onPick()
            }
        }
    }
}

private struct MenuRow: View {
    let title: String, symbol: String, count: String?, isCurrent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol).foregroundStyle(isCurrent ? AnyShapeStyle(.white) : AnyShapeStyle(.tint)).frame(width: 24)
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if let count { Text(count).font(.subheadline).foregroundStyle(isCurrent ? AnyShapeStyle(.white) : AnyShapeStyle(Color.opalGrey)).accessibilityLabel("\(count) unread") }
            }
            .fontWeight(isCurrent ? .semibold : .regular)
            .foregroundStyle(isCurrent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(isCurrent ? AnyShapeStyle(.opal) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 13))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// The same menu as a native sidebar, for an open Duo and iPad.
struct SidebarView: View {
    let store: MailStore
    let session: Session

    var body: some View {
        List(selection: Binding<Mailbox?> { store.mailbox } set: { if let box = $0, box != store.mailbox { store.show(box) } }) {
            Section {
                HStack(spacing: 10) {
                    ProfilePhoto(photo: store.photo, address: store.address)
                    Text(store.address).font(.footnote).foregroundStyle(Color.opalGrey).lineLimit(1).truncationMode(.middle)
                }
                .selectionDisabled()
                rows(Mailbox.main)
            }
            Section("Folders") { rows(Mailbox.folders) }
            if !store.labels.isEmpty { Section("Labels") { rows(store.labels.map(Mailbox.label)) } }
            Section {
                Button(session.isSample ? "Leave sample mail" : "Sign out", systemImage: "rectangle.portrait.and.arrow.right") { Task { await session.signOut() } }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Color.opalSide)
        .navigationTitle("Opal Mail")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func rows(_ boxes: [Mailbox]) -> some View {
        ForEach(boxes, id: \.self) { box in Label(box.title, systemImage: box.symbol).badge(store.counts[box].flatMap { $0.value > 0 ? Text($0.text) : nil }) }
    }
}
