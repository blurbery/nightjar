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
    /// No scripts, and nothing kept from one email to the next.
    static var configuration: WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        return config
    }

    private static var spare: WKWebView?

    /// Starting the web engine takes a moment, so do it before the first designed email is opened.
    static func warmUp() {
        guard spare == nil else { return }
        spare = WKWebView(frame: .zero, configuration: configuration)
        spare?.loadHTMLString("", baseURL: nil)
    }
}

private struct WebContent: UIViewRepresentable {
    /// What to show. The full page is put together only when this changes.
    struct Page: Equatable { let messageID: String, loadsImages: Bool, html: HTMLBody }
    let page: Page
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MeasuringWebView {
        let view = MeasuringWebView(frame: .zero, configuration: WebEngine.configuration)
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

    static func dismantleUIView(_ view: MeasuringWebView, coordinator: Coordinator) { view.stopMeasuring() }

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
