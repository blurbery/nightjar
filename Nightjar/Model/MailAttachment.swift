import Foundation
import UniformTypeIdentifiers

/// A file on an email you received. Nothing is fetched until you ask for it.
struct MailAttachment: Identifiable, Hashable, Codable, Sendable {
    /// As the sender wrote it, so never use it for a file on this device. `safeName` is for that.
    let name: String
    let size: Int
    var type = "application/octet-stream"
    /// Its place among the email's files. Gmail gives out a new ID every time, but an email's contents never change.
    var position = 0
    var attachmentID: String?
    /// Small files can arrive with the email itself, encoded.
    var data: String?
    /// What a picture inside the email is called there.
    var contentID: String?

    var id: Int { position }

    /// Gmail doesn't hand over every attached email or folder.
    var isAvailable: Bool { attachmentID != nil || data?.isEmpty == false || size == 0 && type != "message/rfc822" && !type.hasPrefix("multipart/") }

    // MARK: Its name on this device

    /// A name that can't leave its folder, hide what it is, or be too long to save.
    var safeName: String {
        // Marks that turn text around can make "exe.jpg" out of "gpj.exe".
        let unwanted = CharacterSet.controlCharacters.union(.newlines).union(.illegalCharacters), dividers = CharacterSet(charactersIn: "/\\:")
        let clean = String(String.UnicodeScalarView(name.unicodeScalars.filter { !unwanted.contains($0) }.map { dividers.contains($0) ? "_" : $0 }))
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        var stem = clean, end = (clean as NSString).pathExtension
        if end.isEmpty || end.utf8.count > 20 { end = "" } else { stem = (clean as NSString).deletingPathExtension }
        // Quick Look and Files go by the ending, so a name without a known one gets the one its type has.
        let known = UTType(filenameExtension: end).map { !$0.isDynamic } ?? false
        if type == "message/rfc822" ? end.lowercased() != "eml" : !known, let usual = type == "message/rfc822" ? "eml" : UTType(mimeType: type)?.preferredFilenameExtension {
            (stem, end) = (clean, usual)
        }
        // The system allows 255 bytes. This leaves room for a number when two files share a name.
        while stem.utf8.count > 200 { stem.removeLast() }
        stem = stem.trimmingCharacters(in: .whitespaces)
        if stem.isEmpty { stem = "Attachment" }
        return end.isEmpty ? stem : "\(stem).\(end)"
    }

    // MARK: What can be done with it

    enum Opening { case here, webContent, unsupported }

    private static let office = ["doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key"].compactMap { UTType(filenameExtension: $0) }
    private static let excel = ["xls", "xlsx"].compactMap { UTType(filenameExtension: $0) }
    /// Kinds that only show what is in the file itself. Office files aren't among them: they can refer to pictures on
    /// the internet, and Apple doesn't say whether Quick Look fetches those.
    private static let shown: [UTType] = [.image, .pdf, .text, .audio, .movie]
    private static let texts: [UTType] = [.plainText, .delimitedText, .json, .rtf]
    /// Kinds that count as one of those, but can fetch things from the internet or hold scripts.
    private static let refused: [UTType] = [.svg, .html, .webArchive, .m3uPlaylist, .script, .javaScript] + ["net.daringfireball.markdown"].compactMap { UTType($0) }
    private static let webNames: Set<String> = ["htm", "html", "xhtml", "xht", "shtml", "hta", "mht", "mhtml", "svg", "svgz", "webarchive", "webloc", "url", "js"]

    private var named: UTType? { Self.known(UTType(filenameExtension: (safeName as NSString).pathExtension)) }
    /// Nil if the sender's app only said that it is a file.
    private var declared: UTType? { Self.known(UTType(mimeType: type)) }
    private static func known(_ type: UTType?) -> UTType? { type.flatMap { $0.isDynamic || $0 == .data || $0 == .item || $0 == .content ? nil : $0 } }
    private static func isAny(_ type: UTType, of kinds: [UTType]) -> Bool { kinds.contains { type.conforms(to: $0) } }

    /// Whether Quick Look can show it safely. Its name and its declared type both have to be harmless, because either could be wrong.
    var opening: Opening {
        let end = (safeName as NSString).pathExtension.lowercased(), types = [named, declared].compactMap(\.self)
        if Self.webNames.contains(end) || ["html", "svg", "javascript", "webarchive"].contains(where: type.lowercased().contains)
            || types.contains(where: { Self.isAny($0, of: Self.refused) }) { return .webContent }
        guard let named, !Self.isAny(named, of: Self.office), !named.conforms(to: .text) || Self.isAny(named, of: Self.texts) else { return .unsupported }
        // Windows calls a list of values an Excel file.
        let isList = named.conforms(to: .delimitedText) && declared.map { Self.isAny($0, of: Self.excel) } == true
        // The name and the declared type have to be of one kind. A picture that says it is a document may be neither.
        return Self.shown.contains { kind in named.conforms(to: kind) && (isList || declared.map { $0.conforms(to: kind) } ?? true) } ? .here : .unsupported
    }

    enum Media { case photo, video }
    /// What it would be in the photo library, if it belongs there.
    var media: Media? {
        guard opening == .here, let named else { return nil }
        return named.conforms(to: .image) ? .photo : named.conforms(to: .movie) ? .video : nil
    }
}
