import QuickLook
import SwiftUI

/// Shows a fetched file in Quick Look, or hands it to one of Apple's pickers, and says when that is over so the file can go.
///
/// It uses UIKit because SwiftUI's own versions don't say for certain that they have finished with the file. Put it
/// outside anything that changes when the Duo folds.
struct FilePresenter: UIViewControllerRepresentable {
    let shown: ReceivedFiles.Shown?
    let close: (_ saved: Bool) -> Void

    func makeUIViewController(context: Context) -> Anchor { Anchor() }
    func updateUIViewController(_ anchor: Anchor, context: Context) {
        anchor.close = close
        anchor.show(shown)
    }
    static func dismantleUIViewController(_ anchor: Anchor, coordinator: ()) { anchor.show(nil) }

    final class Anchor: UIViewController, QLPreviewControllerDataSource, @preconcurrency QLPreviewControllerDelegate, UIDocumentPickerDelegate {
        var close: (Bool) -> Void = { _ in }
        private var shown: ReceivedFiles.Shown?
        private weak var current: UIViewController?
        private var opening: Task<Void, Never>?

        func show(_ new: ReceivedFiles.Shown?) {
            guard new?.id != shown?.id else { return }
            opening?.cancel()
            // Still there only if you signed out, or it was closed from somewhere else.
            if let current, !current.isBeingDismissed { current.dismiss(animated: false) }
            shown = new
            guard let new else { return }
            opening = Task {
                // A menu can take a moment to leave, and nothing can open until it has.
                for _ in 0..<40 {
                    if let root = view.window?.rootViewController, root.presentedViewController == nil {
                        let controller = controller(for: new)
                        current = controller
                        return root.present(controller, animated: true)
                    }
                    guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
                }
                close(false)
            }
        }

        private func controller(for new: ReceivedFiles.Shown) -> UIViewController {
            switch new.action {
            case .open:
                let preview = QLPreviewController()
                (preview.dataSource, preview.delegate) = (self, self)
                return preview
            case .files, .photos:
                let picker = UIDocumentPickerViewController(forExporting: new.urls, asCopy: true)
                picker.delegate = self
                return picker
            case .share:
                let sheet = UIActivityViewController(activityItems: new.urls, applicationActivities: nil)
                sheet.completionWithItemsHandler = { [weak self, weak sheet] activity, isDone, _, _ in
                    // Backing out of one app can return to the list of them.
                    if !isDone, activity != nil, let sheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed { self?.waitForEnd(of: sheet, new.id); return }
                    self?.close(false)
                }
                // Where there is room it is a popover, which has to point at something.
                sheet.popoverPresentationController?.sourceView = view.window
                sheet.popoverPresentationController?.sourceRect = view.window.map { CGRect(x: $0.bounds.midX, y: $0.bounds.midY, width: 0, height: 0) } ?? .zero
                sheet.popoverPresentationController?.permittedArrowDirections = []
                return sheet
            }
        }

        /// Swiping the list of apps away after backing out of one isn't always reported, and the file has to go.
        private func waitForEnd(of sheet: UIViewController, _ id: UUID) {
            Task { [weak self, weak sheet] in
                while sheet?.presentingViewController != nil { try? await Task.sleep(for: .milliseconds(500)) }
                if let self, shown?.id == id { close(false) }
            }
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { shown?.urls.count ?? 0 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { (shown?.urls[index] ?? URL(filePath: "/")) as NSURL }
        // It is someone else's file, so there is nowhere to keep changes to it.
        func previewController(_ controller: QLPreviewController, editingModeFor previewItem: any QLPreviewItem) -> QLPreviewItemEditingMode { .disabled }
        // The same links that an email itself may open.
        func previewController(_ controller: QLPreviewController, shouldOpen url: URL, for item: any QLPreviewItem) -> Bool { ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased()) }
        func previewControllerDidDismiss(_ controller: QLPreviewController) { close(false) }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { close(true) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { close(false) }
    }
}
