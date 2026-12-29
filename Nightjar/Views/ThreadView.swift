import SwiftUI

struct ThreadView: View {
    let store: MailStore
    let isWide: Bool
    @Environment(\.hidesMailActions) private var hidesMailActions
    /// On a wide screen, whether this fills it, and what changes that.
    var isExpanded = false
    var toggleExpanded: () -> Void = {}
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
    // The navigation stack keeps the old page on screen during a pop or a move to the
    // next email. Its display belongs to this page's ID, even after the store moves on.
    @State private var lastPage: (thread: MailThread, reading: Reading)?

    var body: some View {
        let current = lastPage == nil || lastPage?.thread.id == store.openThread?.id
        let thread = current ? store.openThread : lastPage?.thread
        let reading = current ? store.reading : lastPage?.reading
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // The same size and weight as the sender below. The star lines up with the first line, however many there are.
                HStack(alignment: .firstTextBaseline) {
                    Text(thread?.subject ?? "").fontWeight(.semibold).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
                    if let thread {
                        Button { store.toggleStar(thread) } label: {
                            Image(systemName: thread.isStarred ? "star.fill" : "star").foregroundStyle(thread.isStarred ? AnyShapeStyle(Color.nightjarOrange) : AnyShapeStyle(Color.nightjarGrey))
                                // Any larger and it wouldn't fit, and its edge would be cut off.
                                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                                .frame(width: 44, height: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityLabel(thread.isStarred ? "Remove star" : "Add star").padding(.vertical, -11).modifier(slide.undone)
                    }
                }
                .modifier(ClearOfWindowButtons())
                // The star's tap area reaches over the row of labels, which would otherwise take those taps.
                .zIndex(1)
                if let thread, case let labels = store.labelNames(on: thread), thread.isImportant || !labels.isEmpty {
                    // Scrolls sideways if there are more labels than fit, rather than squashing them all.
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            if thread.isImportant {
                                HStack(spacing: 4) {
                                    Image(systemName: "exclamationmark").fontWeight(.black).foregroundStyle(Color.nightjarOrange).accessibilityHidden(true)
                                    Text("Important").foregroundStyle(Color.nightjarGrey)
                                }
                            }
                            ForEach(labels, id: \.self) { LabelTag(name: $0) }
                        }
                    }
                    .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .font(.footnote)
                    .padding(.top, -12)
                }
                if thread != nil { Divider().modifier(slide.stretched) }
                // If a newer reply fails to load, keep the tip above the message that's still on screen.
                if reading?.messages != nil || reading?.errorText == nil,
                   store.settings.doneTips.contains(.select), let from = thread?.from, MailContact.isAddress(from.address) {
                    TipRow(tip: .sender, settings: store.settings, slide: slide)
                }
                if let thread, let reading, let messages = reading.messages {
                    let hidden = hiddenCount(messages, reading)
                    if hidden > 0 {
                        Button("\(hidden) earlier emails", systemImage: "ellipsis.bubble") { withAnimation(.snappy) { showsAll = true } }
                            .buttonStyle(.bordered).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    ForEach(messages.dropFirst(hidden)) { message in
                        messageView(message, in: thread, reading: reading)
                        if message.id != messages.last?.id { Divider().modifier(slide.stretched) }
                    }
                    if reading.isOutdated {
                        HStack {
                            Text(reading.errorText == nil ? "Loading a newer email…" : "A newer email here didn't load.").foregroundStyle(Color.nightjarGrey)
                            Spacer()
                            Group { if reading.errorText != nil { Button("Try again") { store.loadMessages() } } else { ProgressView() } }.modifier(slide.undone)
                        }
                        .frame(minHeight: 44)
                    }
                } else if let errorText = reading?.errorText {
                    ContentUnavailableView { Label("Couldn't open this email", systemImage: "wifi.exclamationmark") } description: { Text(errorText) } actions: { Button("Try again") { store.loadMessages() } }
                } else if let thread, let reading {
                    if thread.count == 1 {
                        messageView(nil, in: thread, reading: reading)
                    } else {
                        // The list's snippet belongs to the newest email, not necessarily the first one
                        // that will be shown or even the last person who wrote to you.
                        ProgressView("Loading conversation…").frame(maxWidth: .infinity, minHeight: 80)
                    }
                }
            }
            // Slides with the edge beside the list. Its far edge stays where it is, so longer lines don't show past it.
            .modifier(slide).clipShape(Shortened(by: 0, reach: 4000))
            .padding(.top, 26).padding(.bottom, 20)
            .padding(.leading, 22)
            .padding(.trailing, dockEdge == nil && !hasSideDock ? 22 : 11)
            .padding(.leading, inset)
        }
        .background(Color.nightjarBase)
        .overlay(alignment: .bottom) { if !isWide || isExpanded { ToastView(store: store).padding(.bottom, 12) } }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(hasSideDock ? .hidden : .automatic, for: .navigationBar)
        .toolbar { if !hasSideDock { bar } }
        .onChange(of: store.openThread, initial: true) {
            if !isWide, current, let thread, let reading { lastPage = (thread, reading) }
        }
        .allowsHitTesting(current && !hidesMailActions)
        .accessibilityHidden(!current || hidesMailActions)
    }

    private func messageView(_ message: MailMessage?, in thread: MailThread, reading: Reading) -> some View {
        let width = heldWidth.map { $0 - 22 - (dockEdge == nil && !hasSideDock ? 22 : 11) }
        let loadsUnasked = message.map { store.loadsImagesUnasked(in: $0) } ?? false
        return MessageView(store: store, thread: thread, message: message, reading: reading, stay: slide.undone, held: Held(width: width), loadsUnasked: loadsUnasked)
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .title) { Text(verbatim: "").accessibilityHidden(true) }
        let actions: ToolbarItemPlacement = isWide && dockEdge == nil ? .topBarTrailing : .bottomBar
        if isWide {
            // Let iOS move this button below the Duo's status widgets as they grow.
            ToolbarItem(placement: dockEdge == nil ? .topBarLeading : .topBarTrailing) {
                ExpandEmail(isExpanded: isExpanded, toggle: toggleExpanded).modifier(DockHidden(isHidden: hidesMailActions))
            }
            .sharedBackgroundVisibility(hidesMailActions ? .hidden : .automatic)
        }
        ActionItems.forOpenEmail(in: store, placement: actions, isHidden: hidesMailActions)
        if isWide || dockEdge != nil { ComposeItem(store: store, placement: actions, isHidden: hidesMailActions) }
    }

    /// In a long conversation, the older emails you've read are tucked away so it opens on the newest.
    private func hiddenCount(_ messages: [MailMessage], _ reading: Reading) -> Int {
        let older = messages.dropLast().prefix { !reading.expanded.contains($0.id) }.count
        return showsAll || older < 3 ? 0 : older
    }
}

private struct MessageView: View {
    let store: MailStore
    let thread: MailThread
    /// While waiting for a single email, the list already knows the sender, date and first words.
    let message: MailMessage?
    let reading: Reading
    /// Holds what is at the far edge where it is while the rest slides.
    let stay: Moved
    /// Keeps the words wrapped as they will be, where the page is laid out in every frame.
    let held: Held
    let loadsUnasked: Bool
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var scheme
    @State private var showsEveryone = false
    @State private var showsHTMLFiles = false

    /// On two lines when it is long or the text is large, to leave room for who sent it.
    private var date: String {
        let sent = message?.date ?? thread.date
        let date = sent.inFull(), isLong = textSize.isAccessibilitySize || !Calendar.current.isDate(sent, equalTo: .now, toGranularity: .year)
        // The time always comes last. The date itself can have a comma too.
        guard isLong, let comma = date.range(of: ", ", options: .backwards) else { return date }
        return date.replacingCharacters(in: comma, with: ",\n")
    }

    private var isExpanded: Bool { message.map { reading.expanded.contains($0.id) } ?? true }
    private var sender: String { message?.from.name ?? thread.sender }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                senderCircle
                if let message {
                    Button { store.toggleExpanded(message) } label: { summary }
                        .buttonStyle(.plain)
                        .accessibilityHint(isExpanded ? "Collapses this message" : "Expands this message")
                } else { summary }
            }
            if isExpanded {
                details
                Divider().modifier(stay.undone.stretched)
                VStack(alignment: .leading, spacing: 14) {
                    if let message {
                        content(message)
                        if !message.attachments.isEmpty, message.html == nil || message.unfinished != nil || showsHTMLFiles {
                            AttachmentList(store: store, message: message, slide: stay.undone)
                        }
                    } else {
                        preview(thread.snippet)
                    }
                }
                .padding(.top, 18)
            }
        }
    }

    private func preview(_ snippet: String) -> some View {
        Text(snippet).foregroundStyle(Color.nightjarGrey).lineSpacing(4).modifier(held)
    }

    @ViewBuilder private func content(_ message: MailMessage) -> some View {
        let snippet = thread.count == 1 ? thread.snippet : message.snippet
        if message.unfinished != nil {
            // Gmail delivers a long body separately. Keep the opening words in place for that wait too.
            if !snippet.isEmpty { preview(snippet) }
            if let error = reading.failedBodies[message.id] {
                HStack {
                    Text("This email couldn't be loaded. \(error)").foregroundStyle(Color.nightjarGrey)
                    Spacer()
                    Button("Try again", action: store.retryBodies).modifier(stay)
                }
            } else { ProgressView().frame(maxWidth: .infinity, minHeight: 80) }
        } else if let html = message.html {
            HTMLMessage(messageID: message.id, html: html, loadsImages: loadsImages(in: message),
                        isDarkened: canDarken(html) && !reading.keepsColours.contains(message.id), reading: reading, snippet: snippet,
                        revealFiles: message.attachments.isEmpty ? nil : { showsHTMLFiles = true }).modifier(held)
        } else {
            Text(message.linkedText ?? AttributedString(message.text ?? "")).textSelection(.enabled).lineSpacing(4).tint(.nightjarUnread).modifier(held)
        }
    }

    /// Always keep a line for recipients and message controls. A second row appearing above the first
    /// words when the email arrives (or disappearing when images load) would move the email.
    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let message {
                    Button { withAnimation(.snappy) { showsEveryone.toggle() } } label: {
                        HStack(spacing: 5) {
                            Text(message.sentTo(store.address) ?? "No recipients listed").lineLimit(1)
                            Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).rotationEffect(.degrees(showsEveryone ? 180 : 0)).accessibilityHidden(true)
                        }
                        .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(showsEveryone ? "Hides the addresses" : "Shows every address")
                } else {
                    Text(" ").hidden().overlay(alignment: .leading) { ProgressView().controlSize(.small) }
                }
                Spacer(minLength: 0)
                if let message, message.unfinished == nil, let html = message.html {
                    controls(message, html: html).modifier(stay)
                }
            }
            .frame(minHeight: 44)
            if showsEveryone, let message {
                ForEach([("From", [message.from]), ("To", message.to), ("Cc", message.cc)].filter { !$0.1.isEmpty }, id: \.0) { title, people in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(title).fontWeight(.semibold).frame(minWidth: 24, alignment: .leading)
                        Text(people.map { $0.name == $0.address ? $0.address : "\($0.name) <\($0.address)>" }.joined(separator: "\n")).textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                }
                if message.hasUnreadableRecipients { Text("\(AppIdentity.name) couldn't read some of the addresses. Open this email in Gmail to see everyone.").fixedSize(horizontal: false, vertical: true) }
            }
        }
        .font(.footnote).foregroundStyle(Color.nightjarGrey)
    }

    private func loadsImages(in message: MailMessage) -> Bool {
        loadsUnasked || reading.imagesAllowed.contains(message.id)
    }

    private func canDarken(_ html: HTMLBody) -> Bool {
        scheme == .dark && store.settings.darkensEmails && !html.followsDarkMode
    }

    private func controls(_ message: MailMessage, html: HTMLBody) -> some View {
        HStack(spacing: 6) {
            if html.hasRemoteImages && !loadsImages(in: message) {
                Button { store.loadImages(in: message) } label: {
                    Text("Load images").fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                .layoutPriority(1)
                .accessibilityHint("Images can tell the sender you opened this email. The next ones from them load by themselves.")
                .accessibilityShowsLargeContentViewer { Text("Load images") }
            }
            if canDarken(html) {
                let isDarkened = !reading.keepsColours.contains(message.id)
                let title = isDarkened ? "Original colours" : "Dark colours", symbol = isDarkened ? "sun.max" : "moon"
                Button { reading.keepsColours.formSymmetricDifference([message.id]) } label: {
                    Image(systemName: symbol)
                        .frame(width: 44, height: 44).contentShape(.rect)
                }
                .accessibilityLabel(title)
                .accessibilityShowsLargeContentViewer { Image(systemName: symbol); Text(title) }
            }
        }
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// Opens the sender's profile. The rest of the line opens and closes the email.
    @ViewBuilder private var senderCircle: some View {
        let circle = Avatar(name: sender, size: 42).frame(width: 44, height: 44).contentShape(.rect)
        if let message, MailContact.isAddress(message.from.address) {
            Button { store.showSender(message.from) } label: { circle }
                .buttonStyle(.plain).accessibilityLabel("Profile of \(sender)")
        } else { circle }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(sender).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength: 0)
                Text(date).font(.footnote).foregroundStyle(Color.nightjarGrey).multilineTextAlignment(.trailing).lineLimit(2).layoutPriority(1).modifier(stay)
            }
            Text(isExpanded ? message?.from.address ?? thread.from?.address ?? " " : message?.snippet ?? "")
                .font(.subheadline).foregroundStyle(Color.nightjarGrey).lineLimit(1, reservesSpace: true)
                .truncationMode(isExpanded ? .middle : .tail)
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
}
