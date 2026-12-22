import SwiftUI

/// The profile menu on a closed Duo and iPhone: the account, every view, labels and Settings.
struct MenuView: View {
    let store: MailStore
    let onPick: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            list
            SettingsRow { onPick(); store.isShowingSettings = true }.padding(.horizontal, 9).padding(.bottom, 14)
        }
    }

    private var list: some View {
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
                HStack(alignment: .bottom) {
                    heading("Labels")
                    Spacer()
                    // As tall as a finger needs, without pushing the heading away from its labels.
                    NewLabelButton(store: store).padding(.vertical, -10)
                }
                rows(store.labels.map { .label(id: $0.id) })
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
            MenuRow(title: store.title(of: box), symbol: box.symbol, count: store.counts[box].flatMap { $0.value > 0 ? $0.text : nil }, isCurrent: store.mailbox == box) {
                store.show(box)
                onPick()
            }
            .modifier(LabelMenu(store: store, box: box))
        }
    }
}

/// Stays at the bottom while the list above it scrolls, so it is in reach of a thumb and never lost below the labels.
private struct SettingsRow: View {
    let action: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            Divider()
            Button(action: action) {
                HStack(spacing: 11) {
                    Image(systemName: "gearshape").foregroundStyle(.tint).frame(width: 24)
                    Text("Settings")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).frame(minHeight: 48).contentShape(.rect)
            }
            .buttonStyle(.plain)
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
            Section { rows(store.labels.map { .label(id: $0.id) }) } header: {
                HStack {
                    Text("Labels")
                    Spacer()
                    NewLabelButton(store: store).padding(.vertical, -10)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) { SettingsRow { store.isShowingSettings = true }.padding(.horizontal, 24).background(Color.opalSide) }
        .background(Color.opalSide)
        .navigationTitle("Opal Mail")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func rows(_ boxes: [Mailbox]) -> some View {
        ForEach(boxes, id: \.self) { box in Label(store.title(of: box), systemImage: box.symbol).badge(store.counts[box].flatMap { $0.value > 0 ? Text($0.text) : nil }).modifier(LabelMenu(store: store, box: box)) }
    }
}
