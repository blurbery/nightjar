import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

/// Apple's camera, for one photo or video.
struct PhotoCamera: UIViewControllerRepresentable {
    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }
    /// Turned off for Opal Mail in Settings, so the camera would only show black.
    static var isRefused: Bool { [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video)) }
    enum Shot { case photo(UIImage), video(URL) }
    let done: (Shot?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        // Full quality would pass the limit for an email within seconds.
        camera.videoQuality = .typeMedium
        camera.delegate = context.coordinator
        return camera
    }
    func updateUIViewController(_ camera: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (Shot?) -> Void
        init(done: @escaping (Shot?) -> Void) { self.done = done }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done((info[.mediaURL] as? URL).map(Shot.video) ?? (info[.originalImage] as? UIImage).map(Shot.photo))
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }
}

/// Scanned pages, fetched one at a time because each is as big as a photo.
struct ScannedPages: Sendable {
    let count: Int
    let page: @MainActor (Int) -> UIImage
}

/// Apple's document scanner, which can take several pages.
struct DocumentScanner: UIViewControllerRepresentable {
    static var isAvailable: Bool { VNDocumentCameraViewController.isSupported }
    /// The pages, or nil if it failed. Empty when cancelled.
    let done: (ScannedPages?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }
    func updateUIViewController(_ scanner: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let done: (ScannedPages?) -> Void
        init(done: @escaping (ScannedPages?) -> Void) { self.done = done }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            // Only ever used on the main thread, one page after another.
            nonisolated(unsafe) let scan = scan
            done(ScannedPages(count: scan.pageCount) { scan.imageOfPage(at: $0) })
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { done(ScannedPages(count: 0) { _ in UIImage() }) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: any Error) { done(nil) }
    }
}

extension DraftFile {
    /// Scanned pages as one PDF.
    @concurrent static func scan(_ pages: ScannedPages, name: String) async throws -> DraftFile {
        var small: [Data] = [], size = 0
        for index in 0..<pages.count {
            let page = await pages.page(index)
            guard let data = autoreleasepool(invoking: { page.jpegData(compressionQuality: 0.9).flatMap { image($0, name: name)?.data } }) else { throw Problem.unreadable }
            size += data.count
            // Stops here rather than after every page, because a long scan could use up the memory.
            guard size <= limit else { throw Problem.tooBig }
            small.append(data)
        }
        guard let first = small.first else { throw Problem.unreadable }
        let result = UIGraphicsPDFRenderer(bounds: .zero).pdfData { pdf in
            for data in small {
                autoreleasepool {
                    guard let page = UIImage(data: data) else { return }
                    // A4 is about 595 points wide, and three pixels a point keeps small print clear.
                    let bounds = CGRect(x: 0, y: 0, width: 595, height: 595 * page.size.height / max(page.size.width, 1))
                    pdf.beginPage(withBounds: bounds, pageInfo: [:])
                    page.draw(in: bounds)
                }
            }
        }
        return DraftFile(name: name + ".pdf", type: "application/pdf", data: result, preview: preview(first))
    }
}
