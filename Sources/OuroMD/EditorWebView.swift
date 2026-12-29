import AppKit
import OuroHX
import OuroMDAppSupport
import SwiftUI
import WebKit

/// Hosts the Vditor editor in a WKWebView and bridges it to `AppModel`.
struct EditorWebView: NSViewRepresentable {
    let model: AppModel
    var headerInset: CGFloat = 0

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSView {
        let configuration = WKWebViewConfiguration()
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(
            source: Self.initialThemeBootstrapScript(for: model.theme, headerInset: headerInset / CGFloat(model.zoom)),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        controller.add(context.coordinator, name: "ouro")
        configuration.userContentController = controller
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        EditorWritingTools.enableInlineEditing(on: configuration)

        let webView = EditorDropWebView(frame: .zero, configuration: configuration)
        webView.model = model
        Self.applyLayerBackground(model.theme.backgroundHex, to: webView)
        webView.navigationDelegate = context.coordinator
        // Pinch changes text size (see EditorDropWebView.magnify) instead of
        // WebKit's view magnification, which scales without reflowing.
        webView.allowsMagnification = false
        // Apply the saved text size before the first load so a new window does
        // not paint at 100% and then reflow.
        EditorZoom.apply(model.zoom, to: webView)
        webView.allowsBackForwardNavigationGestures = false
        webView.registerForDraggedTypes([.fileURL])
        context.coordinator.webView = webView
        context.coordinator.setHeaderInset(headerInset)
        context.coordinator.observeWritingTools(on: webView)
        model.bridge = context.coordinator

        if let indexURL = OuroResources.web("index", "html") {
            // Read access at root lets the editor display images a document
            // references by absolute or (resolved) relative file paths.
            webView.loadFileURL(indexURL, allowingReadAccessTo: URL(fileURLWithPath: "/"))
        }
        return webView
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let webView = context.coordinator.webView else { return }
        Self.applyLayerBackground(model.theme.backgroundHex, to: webView)
        context.coordinator.setHeaderInset(headerInset)
    }

    /// Ouro HX's motion for the editor page: under Reduce Motion, what moves becomes a crossfade of this length.
    static var motionTokens: String {
        "{reducedMotionCrossfadeMs:\(Int((OuroMotion.reducedMotionCrossfade * 1000).rounded()))}"
    }

    static func initialThemeBootstrapScript(for theme: Theme, headerInset: CGFloat = 0) -> String {
        let codeTheme = theme.uiMode == "dark" ? "github-dark" : "github"
        return """
        (function () {
          window.__ouroMotion = \(motionTokens);
          var theme = {
            uiMode: \(Coordinator.jsString(theme.uiMode)),
            codeTheme: \(Coordinator.jsString(codeTheme)),
            background: \(Coordinator.jsString(theme.backgroundHex)),
            css: \(Coordinator.jsString(theme.editorCSS))
          };
          window.__ouroInitialTheme = theme;
          function backgroundCSS(background) {
            return "html,body,#editor,.vditor,.vditor-content{background:" + background + " !important;background-color:" + background + " !important;}";
          }
          function setBackground(el) {
            if (!el || !el.style) { return; }
            el.style.setProperty("background", theme.background, "important");
            el.style.setProperty("background-color", theme.background, "important");
          }
          function ensureInitialBackgroundStyle() {
            var target = document.head || document.documentElement;
            var tag = document.getElementById("ouro-initial-background");
            if (!tag && target) {
              tag = document.createElement("style");
              tag.id = "ouro-initial-background";
              target.appendChild(tag);
            }
            if (tag) { tag.textContent = backgroundCSS(theme.background); }
          }
          setBackground(document.documentElement);
          ensureInitialBackgroundStyle();
          function applyInitialTheme() {
            if (document.documentElement && !document.documentElement.style.getPropertyValue("--ouro-header-inset")) {
              document.documentElement.style.setProperty("--ouro-header-inset", "\(headerInset)px");
            }
            var target = document.head || document.documentElement;
            var tag = document.getElementById("ouro-theme");
            if (!tag && target) {
              tag = document.createElement("style");
              tag.id = "ouro-theme";
              target.appendChild(tag);
            }
            if (tag) { tag.textContent = theme.css; }
            ensureInitialBackgroundStyle();
            setBackground(document.body);
            var editor = document.getElementById("editor");
            setBackground(editor);
          }
          applyInitialTheme();
          if (document.readyState === "loading") {
            document.addEventListener("DOMContentLoaded", applyInitialTheme, { once: true });
          }
        })();
        """
    }

    private static func applyLayerBackground(_ hex: String, to webView: WKWebView) {
        guard let background = NSColor(hex: hex) else { return }
        webView.wantsLayer = true
        webView.layer?.backgroundColor = background.cgColor
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, EditorBridge {
        let model: AppModel
        let externalURLOpener: (URL) -> Void
        let anchorScroller: ((String) -> Void)?
        let printSettingsStore: PrintLayoutSettingsStore
        var onPrintPhase: (@MainActor (PrintPreviewPhase) -> Void)?
        var profilePrintLayout = false
        private(set) var printPreparationProfile: [String: Double] = [:]
        var printPresentation = PrintLayoutSession.Presentation.sheet
        let pageSetupChooser: (NSPrintInfo) -> Bool
        let printPanelChooser: (NSPrintInfo) -> Bool
        weak var webView: WKWebView?
        private var headerInset: CGFloat = 0

        init(
            model: AppModel,
            externalURLOpener: @escaping (URL) -> Void = { _ = NSWorkspace.shared.open($0) },
            anchorScroller: ((String) -> Void)? = nil,
            printSettingsStore: PrintLayoutSettingsStore = PrintLayoutSettingsStore(),
            pageSetupChooser: @escaping (NSPrintInfo) -> Bool = { NSPageLayout().runModal(with: $0) == NSApplication.ModalResponse.OK.rawValue },
            printPanelChooser: @escaping (NSPrintInfo) -> Bool = { NSPrintPanel().runModal(with: $0) == NSApplication.ModalResponse.OK.rawValue }
        ) {
            self.model = model
            self.externalURLOpener = externalURLOpener
            self.anchorScroller = anchorScroller
            self.printSettingsStore = printSettingsStore
            self.pageSetupChooser = pageSetupChooser
            self.printPanelChooser = printPanelChooser
        }

        // MARK: JS -> native

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                applyHeaderInset()
                model.editorDidBecomeReady()
            case "dirty":
                if let dirty = body["dirty"] as? Bool { model.setDirty(dirty, typing: body["typing"] as? Bool ?? false) }
            case "count":
                if let words = body["words"] as? Int {
                    model.setCounts(words: words, chars: body["chars"] as? Int ?? 0)
                }
            case "outline":
                if let items = body["items"] as? [[String: Any]] {
                    let parsed = items.compactMap { dict -> OutlineItem? in
                        guard let index = dict["index"] as? Int,
                              let level = dict["level"] as? Int,
                              let text = dict["text"] as? String else { return nil }
                        return OutlineItem(index: index, level: level, text: text)
                    }
                    model.updateOutline(parsed)
                }
            case "activeHeading":
                if let index = body["index"] as? Int { model.setActiveHeading(index) }
            case "openURL":
                if let rawTarget = body["url"] as? String { handleOpenURL(rawTarget) }
            default:
                break
            }
        }

        func handleOpenURL(_ rawTarget: String) {
            switch DocumentLinkResolver.resolve(rawTarget, relativeTo: model.currentURL) {
            case .external(let url):
                externalURLOpener(url)
            case .markdownFile(let url, let fragment):
                model.openLinkedDocument(url, fragment: fragment)
            case .inDocumentAnchor(let fragment):
                if let anchorScroller {
                    anchorScroller(fragment)
                } else {
                    scrollToAnchor(fragment)
                }
            case .unsupported:
                break
            }
        }

        // Open external links in the default browser instead of navigating in-app.
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               ["http", "https", "mailto"].contains(scheme) {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        // Recover if the web content process is terminated (crash / jetsam):
        // restore content and reload rather than leaving a blank editor.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            model.editorCrashed()
            if let indexURL = OuroResources.web("index", "html") {
                webView.loadFileURL(indexURL, allowingReadAccessTo: URL(fileURLWithPath: "/"))
            } else {
                webView.reload()
            }
        }

        // MARK: native -> JS (EditorBridge)

        func setMarkdown(_ markdown: String) {
            eval("window.ouro && window.ouro.setValue(\(Coordinator.jsString(markdown)))")
        }
        func reloadMarkdown(_ markdown: String) {
            eval("window.ouro && window.ouro.reloadValue(\(Coordinator.jsString(markdown)))")
        }

        func applyEdit(_ markdown: String) {
            eval("window.ouro && window.ouro.applyEdit(\(Coordinator.jsString(markdown)))")
        }

        func getMarkdown(_ completion: @escaping (String?) -> Void) {
            guard let webView else { completion(nil); return }
            webView.evaluateJavaScript("window.ouro ? window.ouro.getValue() : null") { result, _ in
                completion(result as? String)
            }
        }

        func getHTML(_ completion: @escaping (String?) -> Void) {
            // A page is read in the theme it is saved with.
            getHTML(profilePreparation: false, drawingsFor: model.theme.uiMode) { body, _ in completion(body) }
        }

        /// The document's HTML, with its diagrams and formulas drawn for the light or dark page they go on.
        private func getHTML(profilePreparation: Bool, drawingsFor uiMode: String, _ completion: @escaping (String?, [String: Double]) -> Void) {
            getHTML(profilePreparation: profilePreparation) { [weak self] body, timings in
                guard let body, ExportedDrawings.areNeeded(in: body), let webView = self?.webView else {
                    completion(body, timings)
                    return
                }
                webView.callAsyncJavaScript(
                    "return await window.ouroDrawForExport(html, uiMode);",
                    arguments: ["html": body, "uiMode": uiMode], in: nil, in: .page
                ) { result in
                    // Without the pictures the page would show their source, and nobody would know until somebody read it.
                    guard case .success(let value) = result, let drawn = value as? String else {
                        completion(nil, timings)
                        return
                    }
                    completion(ExportedDrawings.withFormulaStyle(drawn), timings)
                }
            }
        }

        private func getHTML(profilePreparation: Bool, _ completion: @escaping (String?, [String: Double]) -> Void) {
            guard let webView else { completion(nil, [:]); return }
            let requested = profilePreparation ? floor(Date().timeIntervalSince1970 * 1_000) : 0
            let script = profilePreparation ? """
            (function(){
              var entered=Date.now();
              var body=window.ouro ? window.ouro.getHTML(true) : null;
              return {body:body,entered:entered,finished:Date.now(),profile:window.__ouroPrintHTMLProfile};
            })()
            """ : "window.ouro ? window.ouro.getHTML(false) : null"
            webView.evaluateJavaScript(script) { result, _ in
                guard profilePreparation else { completion(result as? String, [:]); return }
                let returned = floor(Date().timeIntervalSince1970 * 1_000)
                let payload = result as? [String: Any]
                var timings: [String: Double] = [:]
                if let entered = payload?["entered"] as? Double,
                   let finished = payload?["finished"] as? Double,
                   let profile = payload?["profile"] as? [String: Double],
                   let render = profile["render_html"], let normalize = profile["normalize_headings"] {
                    // Queue and return transfer use millisecond wall clocks across the WebKit process boundary.
                    timings["html_queue"] = entered - requested
                    timings["html_render"] = render
                    timings["html_normalize"] = normalize
                    timings["html_return_transfer"] = returned - finished
                }
                completion(payload?["body"] as? String, timings)
            }
        }

        func applyTheme(uiMode: String, css: String, codeTheme: String, background: String) {
            if let webView {
                EditorWebView.applyLayerBackground(background, to: webView)
            }
            eval("window.ouro && window.ouro.setTheme(\(Coordinator.jsString(uiMode)),\(Coordinator.jsString(css)),\(Coordinator.jsString(codeTheme)),\(Coordinator.jsString(background)))")
        }

        func setMode(_ mode: String) {
            eval("window.ouro && window.ouro.setMode(\(Coordinator.jsString(mode)))")
        }

        func setOutline(_ on: Bool) {
            eval("window.ouro && window.ouro.setOutline(\(on ? "true" : "false"))")
        }

        func setFocusMode(_ on: Bool) {
            eval("window.ouro && window.ouro.setFocusMode(\(on ? "true" : "false"))")
        }

        func setTypewriter(_ on: Bool) {
            eval("window.ouro && window.ouro.setTypewriter(\(on ? "true" : "false"))")
        }

        func setAutoPair(_ on: Bool) {
            eval("window.ouro && window.ouro.setAutoPair(\(on ? "true" : "false"))")
        }

        func setEditable(_ editable: Bool) {
            eval("window.ouro && window.ouro.setEditable(\(editable ? "true" : "false"))")
        }

        func scrollToHeading(_ index: Int) {
            eval("window.ouro && window.ouro.scrollToHeading(\(index))")
        }

        func scrollToAnchor(_ fragment: String) {
            eval(Self.anchorScript(fragment: fragment))
        }

        static func anchorScript(fragment: String) -> String {
            "window.ouro && window.ouro.scrollToAnchorWhenReady(\(jsString(fragment)))"
        }

        func find(_ query: String, backward: Bool, caseSensitive: Bool, wholeWord: Bool, regexp: Bool) {
            let opts = "{backward:\(backward),caseSensitive:\(caseSensitive),wholeWord:\(wholeWord),regexp:\(regexp)}"
            eval("window.ouro && window.ouro.find(\(Coordinator.jsString(query)),\(opts))")
        }

        func revealSearchMatch(
            lineNumber: Int,
            sourceColumn: Int,
            sourceLength: Int,
            matchOrdinal: Int,
            matchedText: String,
            query: String,
            caseSensitive: Bool,
            wholeWord: Bool,
            regexp: Bool
        ) {
            let opts = """
            {lineNumber:\(lineNumber),sourceColumn:\(sourceColumn),sourceLength:\(sourceLength),matchOrdinal:\(matchOrdinal),matchedText:\(Coordinator.jsString(matchedText)),query:\(Coordinator.jsString(query)),caseSensitive:\(caseSensitive),wholeWord:\(wholeWord),regexp:\(regexp)}
            """
            eval("window.ouro && window.ouro.revealSearchMatch(\(opts))")
        }

        func replace(_ query: String, with replacement: String, all: Bool, caseSensitive: Bool, wholeWord: Bool, regexp: Bool, completion: @escaping (Int) -> Void) {
            let opts = "{caseSensitive:\(caseSensitive),wholeWord:\(wholeWord),regexp:\(regexp)}"
            let fn = all ? "replaceAll" : "replaceNext"
            let js = "window.ouro ? window.ouro.\(fn)(\(Coordinator.jsString(query)),\(Coordinator.jsString(replacement)),\(opts)) : 0"
            webView?.evaluateJavaScript(js) { result, _ in
                completion((result as? NSNumber)?.intValue ?? 0)
            }
        }

        func clearFind() {
            eval("window.ouro && window.ouro.clearFind()")
        }

        func execCommand(_ command: String) {
            eval("window.ouro && window.ouro.exec(\(Coordinator.jsString(command)))")
        }

        func insertText(_ text: String) {
            eval("window.ouro && window.ouro.insertText(\(Coordinator.jsString(text)))")
        }

        func copyAs(_ mode: String) {
            eval("window.ouro && window.ouro.copyAs(\(Coordinator.jsString(mode)))")
        }

        func setDocBase(_ directory: String?) {
            eval("window.ouro && window.ouro.setDocBase(\(Coordinator.jsString(directory ?? "")))")
        }

        func markSaved() { eval("window.ouro && window.ouro.markSaved()") }
        func undo() { eval("window.ouro && window.ouro.undo()") }
        func redo() { eval("window.ouro && window.ouro.redo()") }

        func focusEditor() {
            // Route keystrokes to the editor: the WKWebView must be the window's
            // first responder AND the contenteditable must hold the caret. Without
            // the first-responder step, a freshly opened window swallows typing
            // until the user clicks into the page.
            if let webView { webView.window?.makeFirstResponder(webView) }
            eval("window.ouro && window.ouro.focus()")
        }

        func printDocument() {
            guard let webView, let window = webView.window else {
                reportPrintError(PrintLayoutSession.SessionError.unavailable("No editor window is available for printing."))
                return
            }
            if let existing = PrintLayoutSession.activeSession(for: window) {
                if existing.isPrintRequest {
                    existing.bringToFront()
                } else {
                    reportPrintError(PrintLayoutSession.SessionError.unavailable("Another print or export request is already open for this document."))
                }
                return
            }
            makeInteractivePrintSession(parentWindow: window, action: .print).begin()
        }

        func exportPDF(
            to url: URL,
            settings: PrintLayoutSettings? = nil,
            completion: @escaping (Result<Bool, Error>) -> Void
        ) {
            if let settings {
                preparePrintDocument(settings: settings) { result in
                    switch result {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success(let prepared):
                        Task { @MainActor in
                            defer { prepared.releaseHold() }
                            do {
                                try await prepared.writePDF(to: url)
                                completion(.success(true))
                            } catch {
                                completion(.failure(error))
                            }
                        }
                    }
                }
                return
            }
            guard let webView, let window = webView.window else {
                completion(.failure(PrintLayoutSession.SessionError.unavailable("No editor window is available for interactive PDF export.")))
                return
            }
            guard PrintLayoutSession.activeSession(for: window) == nil, window.attachedSheet == nil else {
                completion(.failure(PrintLayoutSession.SessionError.unavailable("Another sheet or print layout is already open for this document.")))
                return
            }
            makeInteractivePrintSession(parentWindow: window, action: .export(url, completion)).begin()
        }

        private func makeInteractivePrintSession(parentWindow: NSWindow, action: PrintLayoutSession.Action) -> PrintLayoutSession {
            PrintLayoutSession(
                settings: printSettingsStore.load(),
                printInfo: .shared,
                documentLoader: { [weak self] settings, info, onPhase in
                    guard let self else { throw PrintLayoutSession.SessionError.unavailable("The editor is no longer available.") }
                    self.printPreparationProfile = [:]
                    let htmlStart = self.profilePrintLayout ? ProcessInfo.processInfo.systemUptime : nil
                    let body = try await self.printHTML()
                    if let htmlStart { self.printPreparationProfile["html_callback"] = (ProcessInfo.processInfo.systemUptime - htmlStart) * 1_000 }
                    try Task.checkCancellation()
                    let typographyStart = self.profilePrintLayout ? ProcessInfo.processInfo.systemUptime : nil
                    let typography = try self.activePrintTypography()
                    if let typographyStart { self.printPreparationProfile["typography_snapshot"] = (ProcessInfo.processInfo.systemUptime - typographyStart) * 1_000 }
                    return try await PrintDocumentRenderer(profileLayout: self.profilePrintLayout).prepareDocument(
                        bodyHTML: body, title: self.model.windowTitle,
                        baseURL: self.model.currentURL?.deletingLastPathComponent(),
                        settings: settings, printInfo: info,
                        typography: typography,
                        onPhase: onPhase
                    )
                },
                parentWindow: parentWindow, action: action,
                settingsStore: printSettingsStore,
                pageSetupChooser: pageSetupChooser, printPanelChooser: printPanelChooser,
                reportError: { [weak self] _, error in self?.reportPrintError(error) },
                telemetry: { [weak self] event, properties in self?.model.telemetryHandler?(event, properties) },
                onPhase: onPrintPhase,
                presentation: printPresentation
            )
        }

        /// Paper is white, whatever theme the window has.
        private static let paperMode = "classic"

        private func activePrintTypography() throws -> PrintThemeTypography {
            // Source mode prints rendered-document type, not the raw Markdown editor's monospace UI.
            try PrintThemeTypography(theme: model.theme, editorMode: model.mode == "wysiwyg" ? .wysiwyg : .ir, onFontResourcesPrepared: profilePrintLayout ? { milliseconds in
                self.printPreparationProfile["font_resources"] = milliseconds
            } : nil)
        }

        @MainActor
        private final class PrintHTMLRequest {
            var continuation: CheckedContinuation<String, Error>?
            var cancelled = false

            func cancel() {
                cancelled = true
                let pending = continuation
                continuation = nil
                pending?.resume(throwing: CancellationError())
            }

            func resolve(_ body: String?) {
                guard let pending = continuation else { return }
                continuation = nil
                if let body {
                    pending.resume(returning: body)
                } else {
                    pending.resume(throwing: PrintLayoutSession.SessionError.unavailable("Print preview HTML is unavailable."))
                }
            }
        }

        @MainActor
        private func printHTML() async throws -> String {
            guard webView != nil else { throw PrintLayoutSession.SessionError.unavailable("The editor web view is unavailable.") }
            let request = PrintHTMLRequest()
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { continuation in
                    guard !request.cancelled else { continuation.resume(throwing: CancellationError()); return }
                    request.continuation = continuation
                    getHTML(profilePreparation: profilePrintLayout, drawingsFor: Self.paperMode) { [weak self] body, timings in
                        guard !request.cancelled else { return }
                        self?.printPreparationProfile.merge(timings) { _, latest in latest }
                        request.resolve(body)
                    }
                }
            } onCancel: {
                Task { @MainActor in request.cancel() }
            }
        }

        private func preparePrintDocument(
            settings: PrintLayoutSettings? = nil,
            completion: @escaping (Result<PreparedPrintDocument, Error>) -> Void
        ) {
            guard webView != nil else {
                completion(.failure(PrintLayoutSession.SessionError.unavailable("The editor web view is unavailable.")))
                return
            }
            onPrintPhase?(.extractingHTML)
            getHTML(profilePreparation: false, drawingsFor: Self.paperMode) { [weak self] body, _ in
                guard let self else {
                    completion(.failure(PrintLayoutSession.SessionError.unavailable("The editor is no longer available for PDF preparation.")))
                    return
                }
                guard let body else {
                    completion(.failure(NSError(
                        domain: "ouro-md",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Print preview HTML is unavailable."]
                    )))
                    return
                }
                Task { @MainActor in
                    do {
                        let renderer = PrintDocumentRenderer(profileLayout: self.profilePrintLayout)
                        let settingsStore = self.printSettingsStore
                        let prepared = try await renderer.prepareDocument(
                            bodyHTML: body,
                            title: self.model.windowTitle,
                            baseURL: self.model.currentURL?.deletingLastPathComponent(),
                            settings: settings ?? settingsStore.load(),
                            printInfo: .shared,
                            typography: try self.activePrintTypography(),
                            onPhase: self.onPrintPhase
                        )
                        completion(.success(prepared))
                    } catch {
                        completion(.failure(error))
                    }
                }
            }
        }

        private func reportPrintError(_ error: Error) {
            if case PrintLayoutSession.SessionError.cancelled = error {
                return
            }
            model.reportPrintError(error)
        }

        private var writingToolsObservation: NSKeyValueObservation?

        /// Tells the editor and the model when a Writing Tools session (a
        /// rewrite, proofread or "Write with Siri" edit) starts and ends.
        func observeWritingTools(on webView: WKWebView) {
            guard #available(macOS 15, *) else { return }
            writingToolsObservation = webView.observe(\.isWritingToolsActive, options: [.new]) { [weak self] view, _ in
                let active = view.isWritingToolsActive
                DispatchQueue.main.async { self?.writingToolsDidChange(active) }
            }
        }

        private func writingToolsDidChange(_ active: Bool) {
            guard !active else {
                eval("window.ouro && window.ouro.setWritingToolsActive(true)")
                model.setWritingToolsActive(true)
                return
            }
            // The editor folds the session's edits back in first and reports
            // whether the text changed; only then may the model reconcile a
            // file change that arrived during the session, so it sees the
            // edits as unsaved instead of reloading over them.
            guard let webView else { model.setWritingToolsActive(false); return }
            webView.evaluateJavaScript("window.ouro ? window.ouro.setWritingToolsActive(false) === true : false") { [weak self] result, _ in
                self?.model.setWritingToolsActive(false, editorChanged: (result as? Bool) ?? false)
            }
        }

        func setZoom(_ factor: Double) {
            guard let webView else { return }
            EditorZoom.apply(factor, to: webView)
            applyHeaderInset()
        }

        func setHeaderInset(_ inset: CGFloat) {
            guard headerInset != inset else { return }
            headerInset = inset
            applyHeaderInset()
        }

        private func applyHeaderInset() {
            guard let webView else { return }
            (webView as? EditorDropWebView)?.titleBarClicks.setHeight(headerInset)
            let inset = headerInset / webView.pageZoom
            eval("document.documentElement && document.documentElement.style.setProperty('--ouro-header-inset', '\(inset)px')")
        }

        private func eval(_ js: String) {
            webView?.evaluateJavaScript(js, completionHandler: nil)
        }

        /// Encodes a Swift string as a safe JavaScript string literal.
        static func jsString(_ value: String) -> String {
            if let data = try? JSONSerialization.data(withJSONObject: [value]),
               let json = String(data: data, encoding: .utf8) {
                return String(json.dropFirst().dropLast())
            }
            return "\"\""
        }
    }
}

final class EditorDropWebView: WKWebView {
    weak var model: AppModel?
    let titleBarClicks = TitleBarClickArea()
    private var pinching = false

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        titleBarClicks.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 0)
        titleBarClicks.autoresizingMask = [.width, .maxYMargin]
        titleBarClicks.isHidden = true
        addSubview(titleBarClicks)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// A trackpad pinch adjusts text size, the same setting as View > Zoom In
    /// and Zoom Out, so the page reflows instead of being magnified. Each event
    /// carries the change since the previous one; the end snaps to 5% steps.
    override func magnify(with event: NSEvent) {
        guard let model else { return }
        switch event.phase {
        case .began, .changed:
            pinching = true
            model.setTextScale(model.zoom * (1 + event.magnification))
        default:
            if pinching {
                model.setTextScale((model.zoom * 20).rounded() / 20)
            }
            pinching = false
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.openableMarkdownURL(from: sender.draggingPasteboard) == nil ? super.draggingEntered(sender) : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = Self.openableMarkdownURL(from: sender.draggingPasteboard) else {
            return super.performDragOperation(sender)
        }
        model?.open(url: url)
        return true
    }

    static func openableMarkdownURL(from pasteboard: NSPasteboard) -> URL? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
        ]
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        return urls.first(where: FolderScanner.canOpen)
    }
}

/// The page scrolls under the title bar, so a click on an empty part of the bar would reach the text behind it. This
/// takes the clicks and does what a title bar does with them; scrolling and dropped files still reach the page.
final class TitleBarClickArea: NSView {
    var eventType: () -> NSEvent.EventType? = { NSApp.currentEvent?.type }
    var doubleClickAction: () -> String? = { UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") }

    override var mouseDownCanMoveWindow: Bool { false }

    // A window behind another app's moves at the first press, as its title bar does.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setHeight(_ height: CGFloat) {
        setFrameSize(NSSize(width: frame.width, height: height))
        isHidden = height <= 0
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        switch eventType() {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: return super.hitTest(point)
        default: return nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 2 else {
            window?.performDrag(with: event)
            return
        }
        switch doubleClickAction() {
        case "None": break
        case "Minimize": window?.performMiniaturize(nil)
        default: window?.performZoom(nil)
        }
    }

    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
}
