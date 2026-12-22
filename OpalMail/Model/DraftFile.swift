import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A file added to an email being written.
struct DraftFile: Identifiable, Hashable, Sendable {
    let id = UUID()
    var name: String
    let type: String
    let data: Data
    /// A small version for the screen.
    var preview: Data?

    /// Gmail takes emails up to 25 MB, and files grow by about a third on the way.
    static let limit = 18_000_000

    /// Gets a photo ready to send: a sensible size, in a format every email app can open, and without the place it
    /// was taken or anything else the camera recorded. Returns nil if it isn't an image.
    static func image(_ data: Data, name: String) -> DraftFile? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let small = resized(source, to: 240), let preview = encoded(small, as: .jpeg) else { return nil }
        let base = (name as NSString).deletingPathExtension
        // Making a moving picture smaller would stop it moving.
        if CGImageSourceGetCount(source) > 1, CGImageSourceGetType(source) as String? == UTType.gif.identifier {
            return DraftFile(name: base + ".gif", type: "image/gif", data: data, preview: preview)
        }
        guard let image = resized(source, to: 2560) else { return nil }
        let isClear = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo), type: UTType = isClear ? .png : .jpeg
        guard let result = encoded(image, as: type) else { return nil }
        return DraftFile(name: base + (isClear ? ".png" : ".jpg"), type: isClear ? "image/png" : "image/jpeg", data: result, preview: preview)
    }

    enum Problem: Error { case tooBig, unreadable }

    /// Any file, sent exactly as it is.
    static func file(at url: URL) throws -> DraftFile {
        let isOpen = url.startAccessingSecurityScopedResource()
        defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
        // Checked before reading, because a video can be bigger than the memory.
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit { throw Problem.tooBig }
        guard let data = try? Data(contentsOf: url) else { throw Problem.unreadable }
        let type = UTType(filenameExtension: url.pathExtension)
        return DraftFile(name: url.lastPathComponent, type: type?.preferredMIMEType ?? "application/octet-stream", data: data, preview: type?.conforms(to: .image) == true ? preview(data) : nil)
    }

    static func preview(_ data: Data) -> Data? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { resized($0, to: 240) }.flatMap { encoded($0, as: .jpeg) }
    }

    private static func resized(_ source: CGImageSource, to size: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: size,
        ] as CFDictionary)
    }

    private static func encoded(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
