import SwiftUI
import WebKit

/// Shows an email's own HTML with scripts off, nothing loaded from the internet unless asked, and links opened outside.
struct HTMLMessage: View {
    let html: String
    let loadsImages: Bool
    @State private var height: CGFloat = 120

    var body: some View {
        WebContent(page: Self.page(html, loadsImages: loadsImages), height: $height)
            .frame(height: height)
            .clipShape(.rect(cornerRadius: 12))
    }

    /// Emails that choose their own colours were designed on white, so they stay on white. The rest follow light or dark mode.
    static func followsDarkMode(_ html: String) -> Bool {
        html.firstMatch(of: /(?:bgcolor|background|color)(?:-color)?\s*[:=]/.ignoresCase()) == nil
    }

    static func page(_ html: String, loadsImages: Bool) -> String {
        let colors = followsDarkMode(html) ? "color-scheme:light dark;background:transparent" : "color-scheme:light;background:#fff;color:#111"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:\(loadsImages ? " https: http:" : ""); form-action 'none'; base-uri 'none'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>html,body{\(colors);margin:0;font:17px/1.45 -apple-system,sans-serif;overflow-wrap:break-word;height:auto!important}body{padding:8px;box-sizing:border-box}img{max-width:100%;height:auto}</style>
        </head><body>\(html)</body></html>
        """
    }
}

private struct WebContent: UIViewRepresentable {
    let page: String
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MeasuringWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let view = MeasuringWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.scrollView.bounces = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.contentInsetAdjustmentBehavior = .never
        return view
    }

    func updateUIView(_ view: MeasuringWebView, context: Context) {
        view.onHeight = { if abs($0 - height) > 1 { height = $0 } }
        guard context.coordinator.page != page else { return }
        context.coordinator.page = page
        view.loadHTMLString(page, baseURL: nil)
    }

    static func dismantleUIView(_ view: MeasuringWebView, coordinator: Coordinator) { view.stopMeasuring() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var page: String?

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
    }

    /// Shrinks emails designed for a wider screen, then measures them.
    func fit() {
        Task {
            _ = try? await evaluateJavaScript("""
            (() => { const b = document.body; b.style.zoom = 1;
            b.style.zoom = Math.max(0.5, Math.min(1, window.innerWidth / document.documentElement.scrollWidth)); return true; })()
            """)
            measure()
        }
    }

    func measure() {
        Task {
            let value = try? await evaluateJavaScript("Math.ceil(document.documentElement.getBoundingClientRect().height)")
            if let height = value as? Double, height > 0 { onHeight?(height) }
        }
    }
}
