import SwiftUI

/// The files that came with an email. Tapping one fetches it, then opens it.
struct AttachmentList: View {
    let store: MailStore
    let message: MailMessage
    /// On a wide screen, how this slides when the email changes width. The button at the far end stays where it is.
    var slide = Moved()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(message.attachments) { row($0) }
            if message.attachments.count(where: \.isAvailable) > 1 {
                Button("Save all to Files", systemImage: "folder") { store.use(message.attachments, of: message, for: .files) }
                    .font(.subheadline).buttonStyle(.bordered).frame(minHeight: 44)
            }
        }
    }

    private func row(_ file: MailAttachment) -> some View {
        let key = ReceivedFiles.Key(messageID: message.id, position: file.position), progress = store.received.progress[key]
        return HStack(spacing: 0) {
            Button { store.use([file], of: message, for: .open) } label: {
                HStack(spacing: 11) {
                    icon(file, store.received.thumbnails[key])
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name).font(.subheadline.weight(.medium)).lineLimit(2).truncationMode(.middle)
                        if let progress {
                            ProgressView(value: progress).accessibilityLabel("Downloading")
                        } else {
                            Text(file.size.formatted(.byteCount(style: .file))).font(.footnote).foregroundStyle(Color.nightjarGrey)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8).padding(.leading, 10)
                .frame(minHeight: 60)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Downloads and opens this file")
            if progress != nil {
                Button("Stop downloading", systemImage: "xmark.circle.fill") { store.received.cancel() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.nightjarGrey).frame(width: 48, height: 60).contentShape(.rect).modifier(slide.undone)
            } else {
                Menu { choices(file) } label: { Image(systemName: "ellipsis").foregroundStyle(Color.nightjarGrey).frame(width: 48, height: 60).contentShape(.rect) }
                    .buttonStyle(.plain).accessibilityLabel("More for \(file.name)").modifier(slide.undone)
            }
        }
        .background { RoundedRectangle(cornerRadius: 14).fill(Color.nightjarRaised).modifier(slide.stretched) }
        .contentShape(.contextMenuPreview, .rect(cornerRadius: 14))
        .contextMenu { choices(file) }
    }

    @ViewBuilder private func choices(_ file: MailAttachment) -> some View {
        Button("Open", systemImage: "eye") { store.use([file], of: message, for: .open) }
        if file.media != nil { Button("Save to Photos", systemImage: "photo.badge.arrow.down") { store.use([file], of: message, for: .photos) } }
        Button("Save to Files", systemImage: "folder") { store.use([file], of: message, for: .files) }
        Button("Share", systemImage: "square.and.arrow.up") { store.use([file], of: message, for: .share) }
    }

    private func icon(_ file: MailAttachment, _ thumbnail: Data?) -> some View {
        Group {
            if let image = thumbnail.flatMap(UIImage.init) { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: symbol(file)).font(.title3).foregroundStyle(.tint).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.nightjarSelected) }
        }
        .frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 10)).accessibilityHidden(true)
    }

    private func symbol(_ file: MailAttachment) -> String {
        switch file.media {
        case .photo: "photo"
        case .video: "film"
        case nil: file.type == "message/rfc822" ? "envelope" : file.opening == .webContent ? "globe" : file.type.hasPrefix("audio/") ? "waveform" : "doc.text"
        }
    }
}
