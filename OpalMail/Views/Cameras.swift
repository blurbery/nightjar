import SwiftUI
import UniformTypeIdentifiers
import VisionKit

/// Apple's camera, for one photo or video.
struct PhotoCamera: UIViewControllerRepresentable {
    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }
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

/// Apple's document scanner, which can take several pages.
struct DocumentScanner: UIViewControllerRepresentable {
    static var isAvailable: Bool { VNDocumentCameraViewController.isSupported }
    /// The pages, or nil if it failed. Empty when cancelled.
    let done: ([UIImage]?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }
    func updateUIViewController(_ scanner: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let done: ([UIImage]?) -> Void
        init(done: @escaping ([UIImage]?) -> Void) { self.done = done }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) { done((0..<scan.pageCount).map(scan.imageOfPage)) }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { done([]) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: any Error) { done(nil) }
    }
}

extension DraftFile {
    /// Scanned pages as one PDF.
    static func scan(_ pages: [UIImage], name: String) -> DraftFile? {
        // A4 is about 595 points wide, and three pixels a point keeps small print clear.
        let small = pages.compactMap { page in page.jpegData(compressionQuality: 0.9).flatMap { DraftFile.image($0, name: name)?.data }.flatMap(UIImage.init) }
        guard !small.isEmpty, small.count == pages.count else { return nil }
        let data = UIGraphicsPDFRenderer(bounds: .zero).pdfData { pdf in
            for page in small {
                let bounds = CGRect(x: 0, y: 0, width: 595, height: 595 * page.size.height / max(page.size.width, 1))
                pdf.beginPage(withBounds: bounds, pageInfo: [:])
                page.draw(in: bounds)
            }
        }
        return DraftFile(name: name + ".pdf", type: "application/pdf", data: data, preview: small.first?.jpegData(compressionQuality: 0.8).flatMap(preview))
    }
}
