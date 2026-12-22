import SwiftUI
import WebKit

/// Shows an email's own HTML with scripts off, nothing loaded from the internet unless asked, and links opened outside.
struct HTMLMessage: View {
    let messageID: String
    let html: HTMLBody
    let loadsImages: Bool
    let reading: Reading?
    @State private var height: CGFloat?
    @State private var width: CGFloat = 0

    var body: some View {
        WebContent(page: page, height: Binding { shownHeight } set: { new in
            height = new
            reading?.heights[key] = new
        })
        .frame(height: shownHeight)
        .clipShape(.rect(cornerRadius: 12))
        .overlay { if height == nil, reading?.heights[key] == nil { ProgressView() } }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; height = nil }
    }

    private var key: String { "\(messageID) \(Int(width)) \(loadsImages)" }
    private var shownHeight: CGFloat { height ?? reading?.heights[key] ?? 120 }
    private var page: WebContent.Page { WebContent.Page(messageID: messageID, loadsImages: loadsImages, html: html) }
}

@MainActor
enum WebEngine {
    /// Kept in memory only, and emptied after every email. Sharing it lets a waiting web view be used at once.
    private static let data = WKWebsiteDataStore.nonPersistent()

    private static var configuration: WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = data
        return config
    }

    private static var spares: [MeasuringWebView] = []

    /// Starting a web view takes a second or so. Two are kept ready, so opening an email doesn't have to wait.
    static func warmUp() {
        while spares.count < 2 {
            let view = MeasuringWebView(frame: CGRect(x: 0, y: 0, width: 360, height: 100), configuration: configuration)
            view.loadHTMLString("<!doctype html><html><body></body></html>", baseURL: nil)
            spares.append(view)
        }
    }

    static func take() -> MeasuringWebView {
        if spares.isEmpty { warmUp() }
        let view = spares.removeFirst()
        // Replaced once this email has had its turn to draw.
        Task {
            try? await Task.sleep(for: .seconds(1))
            warmUp()
        }
        return view
    }

    static func forget() { data.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {} }
}

private struct WebContent: UIViewRepresentable {
    /// What to show. The full page is put together only when this changes.
    struct Page: Equatable { let messageID: String, loadsImages: Bool, html: HTMLBody }
    let page: Page
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MeasuringWebView {
        let view = WebEngine.take()
        view.navigationDelegate = context.coordinator
        view.scrollView.isScrollEnabled = false
        view.allowsLinkPreview = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.contentInsetAdjustmentBehavior = .never
        return view
    }

    func updateUIView(_ view: MeasuringWebView, context: Context) {
        view.onHeight = { if abs($0 - height) > 1 { height = $0 } }
        guard context.coordinator.page != page else { return }
        context.coordinator.page = page
        view.loadHTMLString(page.html.page(loadsImages: page.loadsImages), baseURL: nil)
    }

    static func dismantleUIView(_ view: MeasuringWebView, coordinator: Coordinator) {
        view.stopMeasuring()
        WebEngine.forget()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var page: Page?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .linkActivated {
                if let url = action.request.url, ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased()) { await UIApplication.shared.open(url) }
                return .cancel
            }
            return action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { (webView as? MeasuringWebView)?.fit() }
    }
}

/// Reports how tall its page is, again whenever the width changes (such as when the Duo opens) or images arrive.
final class MeasuringWebView: WKWebView {
    var onHeight: ((CGFloat) -> Void)?
    private var measuredWidth: CGFloat = 0
    private var observation: NSKeyValueObservation?
    private var fitting: Task<Void, Never>?
    private var measuring: Task<Void, Never>?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        observation = scrollView.observe(\.contentSize) { [weak self] _, _ in Task { @MainActor in self?.measure() } }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != measuredWidth {
            measuredWidth = bounds.width
            fit()
        }
    }

    func stopMeasuring() {
        observation = nil
        onHeight = nil
        fitting?.cancel()
        measuring?.cancel()
    }

    /// Reflows emails designed for a wider screen so their text stays readable, and shrinks only what still doesn't fit.
    func fit() {
        fitting?.cancel()
        fitting = Task {
            _ = try? await evaluateJavaScript("""
            (() => { const b = document.body, h = document.documentElement; b.style.zoom = 1; h.classList.remove("narrow");
            if (h.scrollWidth > window.innerWidth + 1) h.classList.add("narrow");
            b.style.zoom = Math.max(0.25, Math.min(1, window.innerWidth / h.scrollWidth)); return true; })()
            """)
            if !Task.isCancelled { measure() }
        }
    }

    func measure() {
        measuring?.cancel()
        measuring = Task {
            let value = try? await evaluateJavaScript("Math.ceil(document.documentElement.getBoundingClientRect().height)")
            if !Task.isCancelled, let height = value as? Double, height > 0 { onHeight?(height) }
        }
    }
}
