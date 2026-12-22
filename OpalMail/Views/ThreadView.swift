import SwiftUI

struct ThreadView: View {
    let store: MailStore
    let threadID: String
    let isWide: Bool
    @Environment(\.toolbarVerticalEdge) private var dockEdge
    @State private var messages: [MailMessage]?
    @State private var expanded: Set<String> = []
    @State private var errorText: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    Text(store.openThread?.subject ?? "").font(.title2.bold()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
                    if let thread = store.openThread {
                        Button(thread.isStarred ? "Remove star" : "Add star", systemImage: thread.isStarred ? "star.fill" : "star") { store.toggleStar(thread) }
                            .labelStyle(.iconOnly).foregroundStyle(thread.isStarred ? AnyShapeStyle(Color.opalOrange) : AnyShapeStyle(.secondary)).frame(width: 44, height: 32)
                    }
                }
                if let messages {
                    ForEach(messages) { message in
                        MessageView(message: message, isExpanded: expanded.contains(message.id)) {
                            if expanded.remove(message.id) == nil { expanded.insert(message.id) }
                        }
                        if message.id != messages.last?.id { Divider() }
                    }
                    if let last = messages.last {
                        HStack(spacing: 8) {
                            Button("Reply", systemImage: "arrowshape.turn.up.left") { store.reply(to: last, all: false) }
                            if (last.recipients + last.copied).count(where: { $0 == "@" }) > 1 {
                                Button("Reply all", systemImage: "arrowshape.turn.up.left.2") { store.reply(to: last, all: true) }
                            }
                        }
                        .buttonStyle(.bordered)
                        .fontWeight(.semibold)
                    }
                } else if let errorText {
                    ContentUnavailableView { Label("Couldn't open this email", systemImage: "wifi.exclamationmark") } description: { Text(errorText) } actions: { Button("Try again") { Task { await load() } } }
                } else { ProgressView().frame(maxWidth: .infinity).padding(40) }
            }
            .padding(.vertical, 20)
            .padding(.leading, 22)
            .padding(.trailing, dockEdge == nil ? 22 : 11)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .title) { Text(verbatim: "").accessibilityHidden(true) }
            ActionItems(store: store, placement: isWide || dockEdge != nil ? .topBarTrailing : .bottomBar)
            if !isWide, let last = messages?.last {
                if dockEdge == nil { ToolbarSpacer(.flexible, placement: .bottomBar) }
                ToolbarItem(placement: .bottomBar) { Button("Reply", systemImage: "arrowshape.turn.up.left") { store.reply(to: last, all: false) }.buttonStyle(.glassProminent).tint(.opalButton) }
            }
        }
        .task(id: threadID) { await load() }
    }

    private func load() async {
        errorText = nil
        do {
            let loaded = try await store.messages(in: threadID)
            messages = loaded
            if let last = loaded.last { expanded = [last.id] }
        } catch is CancellationError {} catch { errorText = error.localizedDescription }
    }
}

private struct MessageView: View {
    let message: MailMessage
    let isExpanded: Bool
    let toggle: () -> Void
    @State private var loadsImages = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: toggle) {
                HStack(spacing: 11) {
                    Avatar(name: message.sender)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(message.sender).fontWeight(.semibold).lineLimit(1)
                        Text(isExpanded ? message.senderAddress : message.text ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(message.date.formatted(date: .abbreviated, time: .shortened)).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Collapses this message" : "Expands this message")
            if isExpanded {
                if let html = message.html {
                    if !loadsImages && html.localizedCaseInsensitiveContains("http") && html.localizedCaseInsensitiveContains("<img") {
                        Button("Load images", systemImage: "photo") { loadsImages = true }.font(.subheadline).buttonStyle(.bordered)
                            .accessibilityHint("Images can tell the sender you opened this email")
                    }
                    HTMLMessage(html: html, loadsImages: loadsImages)
                } else {
                    Text(linked(message.text ?? "")).textSelection(.enabled).lineSpacing(3)
                }
                ForEach(message.attachments, id: \.self) { file in
                    Label("\(file.name) (\(file.size.formatted(.byteCount(style: .file))))", systemImage: "paperclip").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        for match in detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
            if let url = match.url, let range = Range(match.range, in: result) { result[range].link = url }
        }
        return result
    }
}
