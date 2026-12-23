import SwiftUI

struct ThreadView: View {
    let store: MailStore
    let isWide: Bool
    /// On a wide screen, whether this fills it, and what changes that.
    var isExpanded = false
    var toggleExpanded: () -> Void = {}
    /// Where the buttons are down the side, from the top of the screen to the button drawn over the email, and how much of
    /// that the system keeps free. Nil if there is a bar along the top for it.
    var expandButtonTop: CGFloat?, topInset: CGFloat = 0
    /// Whether the buttons are in an iPad's own dock, not a bar.
    var hasSideDock = false
    /// On a wide screen, the room kept at the left for the list as it comes, and how this slides. It is laid out once for
    /// where it will stop, because wrapping its words again in every frame would stutter. Only its left side slides: the
    /// star, the times and the other things at the far edge stay where they are (`slide.undone`).
    var inset: CGFloat = 0, slide = Moved()
    /// While a page with a bar along its top is laid out in every frame, how wide this will be when it stops.
    var heldWidth: CGFloat?
    @Environment(\.toolbarVerticalEdge) private var dockEdge
    @State private var showsAll = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    Text(store.openThread?.subject ?? "").font(.title2.bold()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
                    if let thread = store.openThread {
                        Button(thread.isStarred ? "Remove star" : "Add star", systemImage: thread.isStarred ? "star.fill" : "star") { store.toggleStar(thread) }
                            .labelStyle(.iconOnly).foregroundStyle(thread.isStarred ? AnyShapeStyle(Color.opalOrange) : AnyShapeStyle(Color.opalGrey)).frame(width: 44, height: 44).padding(.vertical, -6).modifier(slide.undone)
                    }
                }
                if let thread = store.openThread, case let labels = store.labelNames(on: thread), thread.isImportant || !labels.isEmpty {
                    // Scrolls sideways if there are more labels than fit, rather than squashing them all.
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            if thread.isImportant {
                                HStack(spacing: 4) {
                                    Image(systemName: "exclamationmark").fontWeight(.black).foregroundStyle(Color.opalOrange).accessibilityHidden(true)
                                    Text("Important").foregroundStyle(Color.opalGrey)
                                }
                            }
                            ForEach(labels, id: \.self) { LabelTag(name: $0) }
                        }
                    }
                    .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .font(.footnote)
                    .padding(.top, -12)
                }
                if let reading = store.reading, let messages = reading.messages {
                    let hidden = hiddenCount(messages, reading)
                    if hidden > 0 {
                        Button("\(hidden) earlier emails", systemImage: "ellipsis.bubble") { withAnimation(.snappy) { showsAll = true } }
                            .buttonStyle(.bordered).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    // Not both tips on someone's first email.
                    if store.settings.doneTips.contains(.select), messages.contains(where: { MailContact.isAddress($0.from.address) }) { TipRow(tip: .sender, settings: store.settings, slide: slide) }
                    ForEach(messages.dropFirst(hidden)) { message in
                        MessageView(store: store, message: message, reading: reading, stay: slide.undone, held: Held(width: heldWidth.map { $0 - 22 - (dockEdge == nil && !hasSideDock ? 22 : 11) }), loadsUnasked: store.loadsImagesUnasked(in: message), retry: store.retryBodies, showSender: { store.showSender(message.from) }) { store.toggleExpanded(message) }
                        if message.id != messages.last?.id { Divider().modifier(slide.stretched) }
                    }
                    if reading.isOutdated {
                        HStack {
                            Text(reading.errorText == nil ? "Loading a newer email…" : "A newer email here didn't load.").foregroundStyle(Color.opalGrey)
                            Spacer()
                            Group { if reading.errorText != nil { Button("Try again") { store.loadMessages() } } else { ProgressView() } }.modifier(slide.undone)
                        }
                        .frame(minHeight: 44)
                    }
                } else if let errorText = store.reading?.errorText {
                    ContentUnavailableView { Label("Couldn't open this email", systemImage: "wifi.exclamationmark") } description: { Text(errorText) } actions: { Button("Try again") { store.loadMessages() } }
                } else if let thread = store.openThread {
                    // What the list already knows, until the rest arrives.
                    HStack(spacing: 11) {
                        Avatar(name: thread.sender)
                        Text(thread.sender).fontWeight(.semibold).lineLimit(1)
                        Spacer()
                        ProgressView().modifier(slide.undone)
                    }
                    Text(thread.snippet).foregroundStyle(Color.opalGrey).lineSpacing(3)
                }
            }
            // Slides with the edge beside the list. Its far edge stays where it is, so longer lines don't show past it.
            .modifier(slide).clipShape(Shortened(by: 0, reach: 4000))
            .padding(.top, expandButtonTop == nil ? 20 : 8).padding(.bottom, 20)
            .padding(.leading, 22)
            .padding(.trailing, dockEdge == nil && !hasSideDock ? 22 : 11)
            .padding(.leading, inset)
        }
        .safeAreaBar(edge: .top, spacing: 0) { if let expandButtonTop { Color.clear.frame(height: max(expandButtonTop - topInset, 0) + 46) } }
        .background(Color.opalBase)
        .overlay(alignment: .topLeading) {
            if let expandButtonTop {
                expandButton.labelStyle(.iconOnly).font(.body.weight(.medium)).buttonStyle(.plain).frame(width: 42, height: 42).contentShape(.circle).glassEffect(.regular.interactive(), in: .circle)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityShowsLargeContentViewer()
                    .modifier(ClearOfWindowButtons()).padding(.top, expandButtonTop).padding(.leading, 18 + inset).modifier(slide).ignoresSafeArea(edges: .top).accessibilitySortPriority(1)
            }
        }
        .overlay(alignment: .bottom) { if !isWide || isExpanded { ToastView(store: store).padding(.bottom, 12) } }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hasSideDock ? .hidden : .automatic, for: .navigationBar)
        .toolbar { if !hasSideDock { bar } }
    }

    private var expandButton: some View {
        Button(isExpanded ? "Show list" : "Expand email", systemImage: isExpanded ? "arrow.up.right.and.arrow.down.left" : "arrow.down.left.and.arrow.up.right", action: toggleExpanded).contentTransition(.symbolEffect(.replace)).animation(.snappy, value: isExpanded)
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .title) { Text(verbatim: "").accessibilityHidden(true) }
        if isWide, expandButtonTop == nil { ToolbarItem(placement: .topBarLeading) { expandButton } }
        ActionItems.forOpenEmail(in: store, placement: isWide || dockEdge != nil ? .topBarTrailing : .bottomBar)
        if let last = store.replyTarget {
            if isWide { ToolbarSpacer(.fixed, placement: .topBarTrailing) } else if dockEdge == nil { ToolbarSpacer(.flexible, placement: .bottomBar) }
            ToolbarItem(placement: isWide ? .topBarTrailing : .bottomBar) { Button("Reply", systemImage: "arrowshape.turn.up.left") { store.reply(to: last, all: false) }.buttonStyle(.glassProminent).tint(.opalButton) }
        }
    }

    /// In a long conversation, the older emails you've read are tucked away so it opens on the newest.
    private func hiddenCount(_ messages: [MailMessage], _ reading: Reading) -> Int {
        let older = messages.prefix { !reading.expanded.contains($0.id) }.count
        return showsAll || older < 3 ? 0 : older
    }
}

private struct MessageView: View {
    let store: MailStore
    let message: MailMessage
    let reading: Reading
    /// Holds what is at the far edge where it is while the rest slides.
    let stay: Moved
    /// Keeps the words wrapped as they will be, where the page is laid out in every frame.
    let held: Held
    let loadsUnasked: Bool
    let retry: () -> Void
    let showSender: () -> Void
    let toggle: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var scheme
    @State private var showsEveryone = false
    /// On two lines when it is long or the text is large, to leave room for who sent it.
    private var date: String {
        let date = message.date.inFull(), isLong = textSize.isAccessibilitySize || !Calendar.current.isDate(message.date, equalTo: .now, toGranularity: .year)
        // The time always comes last. The date itself can have a comma too.
        guard isLong, let comma = date.range(of: ", ", options: .backwards) else { return date }
        return date.replacingCharacters(in: comma, with: ",\n")
    }
    private var isExpanded: Bool { reading.expanded.contains(message.id) }
    private var loadsImages: Bool { loadsUnasked || reading.imagesAllowed.contains(message.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                senderCircle
                Button(action: toggle) { summary }
                    .buttonStyle(.plain)
                    .accessibilityHint(isExpanded ? "Collapses this message" : "Expands this message")
            }
            if isExpanded {
                recipients
                if message.unfinished != nil {
                    if let error = reading.failedBodies[message.id] {
                        HStack {
                            Text("This email couldn't be loaded. \(error)").foregroundStyle(Color.opalGrey)
                            Spacer()
                            Button("Try again", action: retry).modifier(stay)
                        }
                    } else { ProgressView().frame(maxWidth: .infinity, minHeight: 80) }
                } else if let html = message.html {
                    let canDarken = scheme == .dark && store.settings.darkensEmails && !html.followsDarkMode, isDarkened = canDarken && !reading.keepsColours.contains(message.id)
                    if canDarken || !loadsImages && html.hasRemoteImages {
                        HStack {
                            if !loadsImages && html.hasRemoteImages {
                                Button("Load images", systemImage: "photo") { store.loadImages(in: message) }
                                    .accessibilityHint("Images can tell the sender you opened this email. The next ones from them load by themselves.")
                            }
                            if canDarken {
                                Button(isDarkened ? "Original colours" : "Dark colours", systemImage: isDarkened ? "sun.max" : "moon") { reading.keepsColours.formSymmetricDifference([message.id]) }
                            }
                        }
                        .font(.subheadline).buttonStyle(.bordered)
                    }
                    HTMLMessage(messageID: message.id, html: html, loadsImages: loadsImages, isDarkened: isDarkened, reading: reading).modifier(held)
                } else {
                    Text(message.linkedText ?? AttributedString(message.text ?? "")).textSelection(.enabled).lineSpacing(3).modifier(held)
                }
                if !message.attachments.isEmpty { AttachmentList(store: store, message: message, slide: stay.undone) }
            }
        }
    }
    /// Who else has this email, so "Reply all" is never a surprise. Tap it for every address.
    @ViewBuilder private var recipients: some View {
        if let summary = message.sentTo(store.address) {
            VStack(alignment: .leading, spacing: 6) {
                Button { withAnimation(.snappy) { showsEveryone.toggle() } } label: {
                    HStack(spacing: 5) {
                        Text(summary).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).rotationEffect(.degrees(showsEveryone ? 180 : 0)).accessibilityHidden(true)
                    }
                    // Tall enough for a finger, without pushing the email down.
                    .frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).padding(.vertical, -13)
                .accessibilityHint(showsEveryone ? "Hides the addresses" : "Shows every address")
                if showsEveryone {
                    ForEach([("To", message.to), ("Cc", message.cc)].filter { !$0.1.isEmpty }, id: \.0) { title, people in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(title).fontWeight(.semibold).frame(minWidth: 24, alignment: .leading)
                            Text(people.map { $0.name == $0.address ? $0.address : "\($0.name) <\($0.address)>" }.joined(separator: "\n")).textSelection(.enabled)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if message.hasUnreadableRecipients { Text("Opal Mail couldn't read some of the addresses. Open this email in Gmail to see everyone.").fixedSize(horizontal: false, vertical: true) }
                }
            }
            .font(.footnote).foregroundStyle(Color.opalGrey)
        }
    }

    /// Opens the sender's profile. The rest of the line opens and closes the email.
    @ViewBuilder private var senderCircle: some View {
        if MailContact.isAddress(message.from.address) {
            Button(action: showSender) { Avatar(name: message.from.name).frame(width: 44, height: 44).contentShape(.rect) }
                .buttonStyle(.plain).accessibilityLabel("Profile of \(message.from.name)").padding(-3)
        } else { Avatar(name: message.from.name) }
    }

    private var summary: some View {
        HStack(spacing: 11) {
            VStack(alignment: .leading, spacing: 1) {
                Text(message.from.name).fontWeight(.semibold).lineLimit(1)
                Text(isExpanded ? message.from.address : message.snippet).font(.subheadline).foregroundStyle(Color.opalGrey).lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(date).font(.footnote).foregroundStyle(Color.opalGrey).multilineTextAlignment(.trailing).lineLimit(2).layoutPriority(1).modifier(stay)
        }
        .frame(minHeight: 38)
        .contentShape(.rect)
    }
}
