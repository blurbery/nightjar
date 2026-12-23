import SwiftUI

/// The menu: a rail with the account and Settings, and every view and label beside it.
struct MenuView: View {
    /// Over the page of a closed Duo or an iPhone, or on a wider screen. `isTight` is beside a list on an open Duo, where
    /// every point counts.
    enum Place: Equatable { case cover, wide(isTight: Bool) }
    let store: MailStore
    let session: Session
    let place: Place
    let close: () -> Void
    /// After something was chosen.
    let done: () -> Void

    private var isTight: Bool { place == .wide(isTight: true) }

    var body: some View {
        HStack(spacing: 0) {
            AccountRail(store: store, session: session) { done(); store.isShowingSettings = true }
            ScrollView { content }.scrollBounceBehavior(.basedOnSize).contentMargins(.bottom, 12, for: .scrollContent)
                // Rows fade out at the bottom, so none looks cut in half.
                .mask { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 20) } }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Opal Mail").font(place == .cover ? .largeTitle.bold() : .title2.bold()).lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                // Beside the list, the button next to the list's title does this.
                if !isTight {
                    Button("Close menu", systemImage: "xmark", action: close)
                        .labelStyle(.iconOnly).font(.body).foregroundStyle(Color.opalMenuQuiet).buttonStyle(.plain).frame(width: 44, height: 44).contentShape(.rect)
                }
            }
            .padding(.leading, isTight ? 6 : 8).frame(minHeight: 44)
            Text(store.address).font(place == .cover ? .subheadline : .footnote).foregroundStyle(Color.opalMenuQuiet).lineLimit(1).truncationMode(.middle).padding(.horizontal, 8).padding(.top, -6)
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
        .padding(.horizontal, isTight ? 6 : 12)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }

    private func rows(_ boxes: [Mailbox]) -> some View {
        ForEach(boxes, id: \.self) { box in
            MenuRow(title: store.title(of: box), symbol: box.symbol, count: store.counts[box].flatMap { $0.value > 0 ? $0.text : nil }, isCurrent: store.mailbox == box, isTight: isTight) {
                store.show(box)
                done()
            }
            .modifier(LabelMenu(store: store, box: box))
        }
    }
}

/// A symbol in a small rounded square.
struct IconTile: View {
    let symbol: String
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol).font(.system(size: symbol == "circle.fill" ? 8 : size / 2)).foregroundStyle(Color.opalMenuInk)
            .frame(width: size, height: size)
            .background(Color.opalVeil(light: 0.04, dark: 0.06), in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.opalVeil(light: 0.1, dark: 0.12), lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

private struct MenuRow: View {
    /// Between groups.
    static let gap: CGFloat = 18
    let title: String, symbol: String, count: String?, isCurrent: Bool, isTight: Bool
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: isTight ? 8 : 12) {
                IconTile(symbol: symbol, size: isTight ? 26 : 30)
                Text(title).font(isTight ? .callout : .body).lineLimit(textSize.isAccessibilitySize ? 2 : 1).minimumScaleFactor(isTight ? 0.8 : 1)
                Spacer(minLength: 2)
                if let count { Text(count).font(isTight ? .caption : .subheadline).monospacedDigit().fixedSize().foregroundStyle(isCurrent ? Color.opalMenuInk : .opalMenuQuiet).accessibilityLabel("\(count) unread") }
            }
            .padding(.horizontal, isTight ? 6 : 8)
            .frame(minHeight: 44)
            .background(isCurrent ? Color.opalVeil(light: 0.07, dark: 0.11) : .clear, in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
