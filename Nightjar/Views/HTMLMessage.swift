import SwiftUI
import WebKit

/// Shows an email's own HTML with scripts off, nothing loaded from the internet unless asked, and links opened outside.
struct HTMLMessage: View {
    let messageID: String
    let html: HTMLBody
    let loadsImages: Bool
    var isDarkened = false
    let reading: Reading?
    var snippet = ""
    var revealFiles: (() -> Void)?
    @State private var height: CGFloat?
    @State private var width: CGFloat = 0

    var body: some View {
        // The preview sets the initial height. WebKit measures in the same space, so it
        // doesn't replace the first words with a spinner or leave a gap above them.
        VStack(alignment: .leading, spacing: 0) {
            if let shownHeightIfKnown {
                Color.clear.frame(height: shownHeightIfKnown)
            } else if !snippet.isEmpty {
                Text(snippet).foregroundStyle(Color.nightjarGrey).lineSpacing(4)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 80)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            WebContent(page: page) { new in
                reading?.heights[key] = new
                if height == nil || abs(new - (height ?? 0)) > 1 { height = new }
            }
            .clipShape(.rect(cornerRadius: 12))
            .opacity(shownHeightIfKnown == nil ? 0 : 1)
            .allowsHitTesting(shownHeightIfKnown != nil)
            .accessibilityHidden(shownHeightIfKnown == nil)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { new in
            // Until it has been measured at this width it stays as tall as it was, so the page doesn't shrink and lose your place.
            height = shownHeightIfKnown
            width = new
            if let known = reading?.heights[key(at: new)] { height = known }
        }
        .task(id: shownHeightIfKnown != nil) {
            guard let revealFiles else { return }
            // Put the files below the measured email, not immediately below its short
            // preview. Keep the files accessible even if WebKit never responds.
            if shownHeightIfKnown == nil {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
            revealFiles()
        }
    }

    private var key: String { key(at: width) }
    private func key(at width: CGFloat) -> String { "\(messageID) \(Int(width)) \(loadsImages)" }
    private var shownHeightIfKnown: CGFloat? { height ?? reading?.heights[key] }
    private var page: WebContent.Page { WebContent.Page(messageID: messageID, loadsImages: loadsImages, isDarkened: isDarkened, html: html) }
}

@MainActor
enum WebEngine {
    private static var configuration: WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        // Its own, in memory only, so nothing one email's images leave behind can be read by another.
        config.websiteDataStore = .nonPersistent()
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
}

private struct WebContent: UIViewRepresentable {
    /// What to show. The full page is put together only when this changes.
    struct Page: Equatable { let messageID: String, loadsImages: Bool, isDarkened: Bool, html: HTMLBody }
    let page: Page
    let measured: (CGFloat) -> Void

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
        view.onHeight = measured
        guard context.coordinator.page != page else { return }
        context.coordinator.page = page
        view.show(page.html, loadsImages: page.loadsImages, isDarkened: page.isDarkened)
    }

    static func dismantleUIView(_ view: MeasuringWebView, coordinator: Coordinator) {
        view.stopMeasuring()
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

    func show(_ html: HTMLBody, loadsImages: Bool, isDarkened: Bool) {
        let scripts = configuration.userContentController
        scripts.removeAllUserScripts()
        // As soon as the words are there, without waiting for pictures, which can take a while or never come.
        scripts.addUserScript(WKUserScript(source: Self.fitting, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        if isDarkened, !html.followsDarkMode { scripts.addUserScript(WKUserScript(source: DarkEmail.script(loadsImages: loadsImages), injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)) }
        loadHTMLString(html.page(loadsImages: loadsImages, isDarkened: isDarkened), baseURL: nil)
    }

    func stopMeasuring() {
        observation = nil
        onHeight = nil
        fitting?.cancel()
        measuring?.cancel()
    }

    private static let fitting = """
        (() => { const b = document.body, h = document.documentElement; b.style.zoom = 1; h.classList.remove("narrow");
        if (h.scrollWidth > h.clientWidth + 1) h.classList.add("narrow");
        b.style.zoom = Math.max(0.25, Math.min(1, h.clientWidth / h.scrollWidth)); return true; })()
        """

    /// Reflows emails designed for a wider screen so their text stays readable, and shrinks only what still doesn't fit.
    func fit() {
        fitting?.cancel()
        fitting = Task {
            _ = try? await evaluateJavaScript(Self.fitting)
            if !Task.isCancelled { measure() }
        }
    }

    func measure() {
        measuring?.cancel()
        measuring = Task {
            // The warm-up document has no viewport. Its height can't tell us when the email is ready.
            let value = try? await evaluateJavaScript("document.querySelector('meta[name=viewport]') && Math.ceil(document.documentElement.getBoundingClientRect().height)")
            if !Task.isCancelled, let height = value as? Double, height > 0 { onHeight?(height) }
        }
    }
}
