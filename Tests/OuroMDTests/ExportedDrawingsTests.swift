import AppKit
import PDFKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// An exported PDF or HTML file shows diagrams and formulas as the window does, not the text they are written in (#464).
@MainActor
final class ExportedDrawingsTests: XCTestCase {
    private var window: NSWindow!
    private var model: AppModel!
    private var web: WKWebView!

    /// The real editor, off screen, with `markdown` in it.
    private func open(_ markdown: String, theme: String = "quartz") async throws {
        model = AppModel()
        model.setTheme(id: theme)
        let host = NSHostingView(rootView: EditorWebView(model: model, headerInset: 0))
        window = NonActivatingHeadlessHostWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 900, height: 700),
                                                 styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        addTeardownBlock { @MainActor [window, model] in
            model?.setTheme(id: "quartz")
            window?.close()
        }
        host.layoutSubtreeIfNeeded()
        func editor(in view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        web = try XCTUnwrap(editor(in: host))
        web.configuration.preferences.inactiveSchedulingPolicy = .none
        try await wait(for: "the editor") { self.model.isReady }
        model.bridge?.setMarkdown(markdown)
    }

    private func wait(for what: String, until done: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while !done() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return XCTFail("gave up waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func exportedHTML() async throws -> String {
        let html: String? = await withCheckedContinuation { continuation in
            model.bridge?.getHTML { continuation.resume(returning: $0) }
        }
        return try XCTUnwrap(html)
    }

    private func exportedPDF() async throws -> PDFDocument {
        let folder = try PrintLayoutTestPaths.makeScratchDirectory(label: "preview-state-screenshots")
        let file = folder.appendingPathComponent("export.pdf")
        let written: Result<Bool, Error> = await withCheckedContinuation { continuation in
            model.bridge?.exportPDF(to: file, settings: .default) { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(try written.get())
        let pdf = try XCTUnwrap(PDFDocument(url: file))
        for index in 0..<pdf.pageCount {
            // CI keeps these, so somebody can look at them.
            let page = try XCTUnwrap(pdf.page(at: index))
            let image = page.thumbnail(of: NSSize(width: 1224, height: 1584), for: .mediaBox)
            let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("export-\(index + 1).png"))
        }
        return pdf
    }

    /// What a reader of the file sees, without the styles and the names given to VoiceOver.
    private func visibleText(_ html: String) async throws -> String {
        let text = try await web.callAsyncJavaScript("""
        const page = new DOMParser().parseFromString(html, "text/html");
        page.querySelectorAll("style").forEach(node => node.remove());
        return page.body.textContent;
        """, arguments: ["html": html], contentWorld: .page)
        return try XCTUnwrap(text as? String)
    }

    private static let reading = """
    # How a reading travels

    ```mermaid
    flowchart LR
      Sensor --> Controller --> Vent
      Controller --> Log
    ```

    The flow is $Q = A \\cdot v$, so a wider pipe needs a slower pump.

    $$
    x = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a} + \\sum_{i=1}^{12} \\frac{\\alpha_i \\beta_i \\gamma_i}{\\delta_i + \\epsilon_i} + \\int_0^\\infty e^{-t} \\, dt + \\prod_{k=1}^{9} (k + 1)(k + 2)(k + 3)(k + 4)(k + 5)
    $$

    ```swift
    let flow = area * speed
    ```

    ```mermaid
    flowchart TD
      A1 --> A2 --> A3 --> A4 --> A5 --> A6 --> A7 --> A8 --> A9 --> A10 --> A11 --> Bottom
    ```

    After the tall one.
    """

    func testThePDFShowsTheDiagramAndTheFormula() async throws {
        // The window is dark and the paper is white.
        try await open(Self.reading, theme: "graphite")
        let pdf = try await exportedPDF()
        let text = try XCTUnwrap(pdf.string)
        for word in ["Sensor", "Controller", "Vent", "Log", "Bottom", "After the tall one"] {
            XCTAssertTrue(text.contains(word), "\(word) is missing from: \(text)")
        }
        for source in ["flowchart", "-->", "cdot", "frac"] {
            XCTAssertFalse(text.contains(source), "the page shows source: \(text)")
        }
        XCTAssertTrue(PrintEmbeddedFontProof.fonts(in: pdf).contains { $0.name.contains("KaTeX") && $0.embedded })
        XCTAssertLessThanOrEqual(pdf.pageCount, 3)

        for index in 0..<pdf.pageCount {
            let page = try XCTUnwrap(pdf.page(at: index)), whole = page.bounds(for: .mediaBox)
            let words = page.selection(for: whole)?.selectionsByLine().map { $0.bounds(for: page) } ?? []
            for word in words {
                XCTAssertGreaterThanOrEqual(word.minX, 36, "page \(index + 1) runs off the left")
                XCTAssertLessThanOrEqual(word.maxX, whole.maxX - 36, "page \(index + 1) runs off the right")
                XCTAssertGreaterThanOrEqual(word.minY, 36, "page \(index + 1) runs off the bottom")
            }
        }
    }

    func testTheHTMLHoldsTheDrawnDiagramAndFormula() async throws {
        try await open(Self.reading)
        let html = try await exportedHTML()
        let text = try await visibleText(html)
        XCTAssertTrue(text.contains("Sensor"))
        XCTAssertTrue(text.contains("let flow = area * speed"), "code stays code")
        for source in ["flowchart LR", "-->", "\\cdot", "\\frac"] {
            XCTAssertFalse(text.contains(source), "the file shows source: \(text)")
        }
        XCTAssertTrue(html.contains("<svg"))
        XCTAssertTrue(html.contains("aria-label=\"Q = A \\cdot v\""), "VoiceOver reads the formula")
        XCTAssertTrue(html.contains("data:font/woff2;base64,"))
        XCTAssertFalse(html.contains("url(fonts/"), "the file must not need fonts beside it")
        XCTAssertTrue(html.hasPrefix("<h1"), "the first heading stays first, or it would start a second page")
        let left = try await web.evaluateJavaScript("document.body.children.length")
        let again = try await exportedHTML()
        XCTAssertTrue(again.contains("<svg"))
        let after = try await web.evaluateJavaScript("document.body.children.length")
        XCTAssertEqual(left as? Int, after as? Int, "exporting leaves nothing behind in the window")
    }

    func testEveryKindOfDiagramIsDrawnAndABrokenOneKeepsItsLines() async throws {
        try await open("""
        ```flowchart
        st=>start: Begin
        e=>end: Finish
        st->e
        ```

        ```flowchart
        first->nowhere
        second line
        ```

        ```graphviz
        digraph { Reader -> Writer }
        ```

        ```echarts
        {"xAxis": {"data": ["Mon", "Tue"]}, "yAxis": {}, "series": [{"type": "bar", "data": [3, 5]}]}
        ```

        ```mindmap
        - Trunk
          - Branch
        ```

        ```markmap
        # Root
        ## Twig
        ```

        ```abc
        X:1
        K:C
        CDEF|
        ```
        """)
        let html = try await exportedHTML()
        let text = try await visibleText(html)
        for word in ["Begin", "Finish", "Reader", "Writer", "Root", "Twig"] { XCTAssertTrue(text.contains(word), "\(word) is missing") }
        for source in ["st=>start", "digraph", "xAxis", "- Trunk", "## Twig", "CDEF|"] {
            XCTAssertFalse(text.contains(source), "still source: \(source)")
        }
        XCTAssertEqual(html.components(separatedBy: "src=\"data:image/png;base64,").count - 1, 2, "a chart is a canvas, so it is kept as a picture")
        XCTAssertTrue(text.contains("first->nowhere\nsecond line"), "a diagram that can't be drawn stays readable")
    }

    func testADocumentWithoutDrawingsIsLeftAlone() {
        XCTAssertFalse(ExportedDrawings.areNeeded(in: "<p>Plain words</p>"))
        XCTAssertEqual(ExportedDrawings.withFormulaStyle("<p>Plain words</p>"), "<p>Plain words</p>")
    }

    func testEveryFormulaFontIsInTheStyleSheet() {
        XCTAssertFalse(ExportedDrawings.formulaCSS.contains("url(fonts/"))
        XCTAssertEqual(ExportedDrawings.formulaCSS.components(separatedBy: "url(data:font/woff2").count - 1,
                       ExportedDrawings.formulaCSS.components(separatedBy: "@font-face").count - 1)
    }
}
