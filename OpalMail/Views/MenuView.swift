import SwiftUI

/// The menu: the account, every view, labels and Settings. A floating panel, shaped by where it is.
struct MenuView: View {
    enum Place {
        /// Over the whole screen of a closed Duo, or down one side of an iPhone.
        case cover
        /// Beside the list, from top to bottom.
        case beside
        /// Over the list on a tall screen, and only as tall as it needs to be.
        case floating
    }
    let store: MailStore
    let place: Place
    let close: () -> Void

    var body: some View {
        if place == .beside { scrolling } else {
            HStack(spacing: 0) {
                AccountRail(store: store) { done(); store.isShowingSettings = true }
                scrolling
            }
        }
    }

    private var scrolling: some View {
        VStack(spacing: 0) {
            ScrollView { content }.scrollBounceBehavior(.basedOnSize).contentMargins(.bottom, 12, for: .scrollContent)
                // Rows fade out above Settings, so none looks cut in half.
                .mask { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 20) } }
            // Beside the list there is no room for the rail, so this stands in for it.
            if place == .beside { settings }
        }
    }

    /// Choosing something closes the menu, unless it has a place of its own beside the list.
    private func done() { if place != .beside { close() } }
    private var settings: some View { SettingsRow { done(); store.isShowingSettings = true }.padding(.horizontal, 12).padding(.bottom, 12) }

    private var content: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Opal Mail").font(place == .beside ? .title2.bold() : .largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button(place == .beside ? "Hide menu" : "Close menu", systemImage: place == .beside ? "sidebar.left" : "xmark", action: close)
                    .labelStyle(.iconOnly).font(.body).foregroundStyle(Color.opalMenuQuiet).buttonStyle(.plain).frame(width: 44, height: 44).contentShape(.rect)
            }
            .padding(.leading, 8)
            HStack(spacing: 10) {
                if place == .beside { ProfilePhoto(photo: store.photo, address: store.address).scaleEffect(30 / 38).frame(width: 30, height: 30) }
                Text(store.address).font(.subheadline).foregroundStyle(Color.opalMenuQuiet).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 8).padding(.top, place == .beside ? 6 : -4)
            // A gap sets each group apart, as in Apple's own Settings.
            ForEach(Mailbox.groups, id: \.self) { group in VStack(spacing: 2) { rows(group) }.padding(.top, MenuRow.gap) }
            HStack {
                Text("Labels").font(.headline).accessibilityAddTraits(.isHeader).padding(.leading, 8)
                Spacer()
                NewLabelButton(store: store)
            }
            .padding(.top, MenuRow.gap - 8)
            rows(store.labels.map { .label(id: $0.id) })
        }
        .padding(.horizontal, 12)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }

    private func rows(_ boxes: [Mailbox]) -> some View {
        ForEach(boxes, id: \.self) { box in
            MenuRow(title: store.title(of: box), symbol: box.symbol, count: store.counts[box].flatMap { $0.value > 0 ? $0.text : nil }, isCurrent: store.mailbox == box) {
                if place != .beside || box != store.mailbox { store.show(box) }
                done()
            }
            .modifier(LabelMenu(store: store, box: box))
        }
    }
}

/// Down the left of the menu: whose mail this is, and Settings.
private struct AccountRail: View {
    let store: MailStore
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            ProfilePhoto(photo: store.photo, address: store.address)
                .padding(3).overlay { Circle().strokeBorder(Color.opalButton, lineWidth: 2) }
            Spacer(minLength: 0)
            Button("Settings", systemImage: "gearshape", action: openSettings)
                .labelStyle(.iconOnly).font(.system(size: 21)).foregroundStyle(Color.opalMenuInk).buttonStyle(.plain).frame(width: 44, height: 44).contentShape(.rect)
        }
        .padding(.top, 18).padding(.bottom, 16)
        .frame(width: 62)
        .background(Color.opalVeil(light: 0.03, dark: 0.035))
        .overlay(alignment: .trailing) { Rectangle().fill(Color.opalVeil(light: 0.08, dark: 0.08)).frame(width: 0.5) }
    }
}

/// Stays at the bottom while the list above it scrolls, so it is in reach of a thumb and never lost below the labels.
private struct SettingsRow: View {
    let action: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            Rectangle().fill(Color.opalVeil(light: 0.08, dark: 0.08)).frame(height: 0.5)
            Button(action: action) {
                HStack(spacing: 12) {
                    IconTile(symbol: "gearshape")
                    Text("Settings")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).frame(minHeight: 48).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

/// A symbol in a small rounded square.
struct IconTile: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol).font(.system(size: symbol == "circle.fill" ? 8 : 15)).foregroundStyle(Color.opalMenuInk)
            .frame(width: 30, height: 30)
            .background(Color.opalVeil(light: 0.04, dark: 0.06), in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.opalVeil(light: 0.1, dark: 0.12), lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

private struct MenuRow: View {
    /// Between groups.
    static let gap: CGFloat = 18
    let title: String, symbol: String, count: String?, isCurrent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconTile(symbol: symbol)
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if let count { Text(count).font(.subheadline).monospacedDigit().foregroundStyle(isCurrent ? Color.opalMenuInk : .opalMenuQuiet).accessibilityLabel("\(count) unread") }
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
            .background(isCurrent ? Color.opalVeil(light: 0.07, dark: 0.11) : .clear, in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
