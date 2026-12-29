import AppKit
import WebKit

/// The drawn diagrams and formulas in an exported page (`web/export-drawings.js` draws them).
enum ExportedDrawings {
    /// Whether the HTML may hold a diagram or formula. A page without one skips the drawing step.
    static func areNeeded(in html: String) -> Bool {
        html.range(of: #"language-(math|mermaid|graphviz|plantuml|echarts|mindmap|flowchart|abc|smiles|markmap)\b"#, options: .regularExpression) != nil
    }

    /// The HTML with its diagrams and formulas drawn for a light or dark page, or nil when that couldn't be done.
    @MainActor static func draw(in html: String, uiMode: String, completion: @escaping (String?) -> Void) {
        DrawingPage.draw(html, uiMode: uiMode) { completion($0.map(withFormulaStyle)) }
    }

    /// Adds KaTeX's styles and fonts to a page with a formula in it, so the page needs nothing beside it. They go last:
    /// as the first thing in the page they would take the first heading's place in the rules for page breaks.
    static func withFormulaStyle(_ html: String) -> String {
        guard html.contains("class=\"katex\"") else { return html }
        return html + "\n<style>\(formulaCSS)</style>\n"
    }

    static let formulaCSS: String = {
        guard let sheet = OuroResources.web("vditor/dist/js/katex/katex.min", "css"),
              let css = try? String(contentsOf: sheet, encoding: .utf8) else { return "" }
        return embeddingFonts(in: css) { name in
            OuroResources.web("vditor/dist/js/katex/fonts/\(name)", "woff2").flatMap { try? Data(contentsOf: $0) }
        }
    }()

    /// Replaces each `@font-face` source list with its WOFF2 file, in the style sheet itself.
    static func embeddingFonts(in css: String, font: (String) -> Data?) -> String {
        guard let sources = try? NSRegularExpression(pattern: #"src:url\(fonts/([\w-]+)\.woff2\)[^}]*"#) else { return css }
        var result = css
        for match in sources.matches(in: css, range: NSRange(css.startIndex..., in: css)).reversed() {
            guard let whole = Range(match.range, in: result), let name = Range(match.range(at: 1), in: result),
                  let data = font(String(result[name])) else { continue }
            result.replaceSubrange(whole, with: "src:url(data:font/woff2;base64,\(data.base64EncodedString())) format(\"woff2\")")
        }
        return result
    }
}

/// A page nobody sees, for one export. The renderers share names, styles and settings across a page, so drawing beside
/// the window's own diagrams would change them, and the exported ones.
@MainActor
private final class DrawingPage: NSObject, WKNavigationDelegate {
    private static var working: Set<DrawingPage> = []

    private let html: String
    private let uiMode: String
    private var completion: ((String?) -> Void)?
    private let webView: WKWebView
    private let window: NSWindow

    static func draw(_ html: String, uiMode: String, completion: @escaping (String?) -> Void) {
        guard let page = OuroResources.web("export-drawings", "html") else { completion(nil); return }
        let drawing = DrawingPage(html: html, uiMode: uiMode, completion: completion)
        working.insert(drawing)
        drawing.webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    private init(html: String, uiMode: String, completion: @escaping (String?) -> Void) {
        self.html = html
        self.uiMode = uiMode
        self.completion = completion
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // WebKit slows a page nobody can see down to about a step a second, and somebody is waiting for this one (#190).
        configuration.preferences.inactiveSchedulingPolicy = .none
        let size = NSRect(x: 0, y: 0, width: 900, height: 700)
        webView = WKWebView(frame: size, configuration: configuration)
        window = NonActivatingHeadlessHostWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = webView
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFront(nil)
        webView.navigationDelegate = self
    }

    private func finish(_ drawn: String?) {
        guard let completion else { return }
        self.completion = nil
        webView.navigationDelegate = nil
        webView.stopLoading()
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        completion(drawn)
        Self.working.remove(self)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.callAsyncJavaScript(
            "return await window.ouroDrawForExport(html, uiMode);",
            arguments: ["html": html, "uiMode": uiMode], in: nil, in: .page
        ) { [weak self] result in
            self?.finish((try? result.get()) as? String)
        }
    }

    // A diagram can hold a link, and nothing in it may take this page somewhere else.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        decisionHandler(mainFrame && navigationAction.request.url?.lastPathComponent != "export-drawings.html" ? .cancel : .allow)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(nil) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(nil) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(nil) }
}
