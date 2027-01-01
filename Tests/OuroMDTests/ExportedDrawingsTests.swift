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

    private func exportedPDF(_ settings: PrintLayoutSettings = .default) async throws -> PDFDocument {
        let folder = try PrintLayoutTestPaths.makeScratchDirectory(label: "preview-state-screenshots")
        let file = folder.appendingPathComponent("export.pdf")
        let written: Result<Bool, Error> = await withCheckedContinuation { continuation in
            model.bridge?.exportPDF(to: file, settings: settings) { continuation.resume(returning: $0) }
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

    /// Words can have a place in the margin and not show there, so this looks at the ink.
    private func assertNothingInTheMargins(_ pdf: PDFDocument) throws {
        for index in 0..<pdf.pageCount {
            let page = try XCTUnwrap(pdf.page(at: index)), whole = page.bounds(for: .mediaBox)
            let image = page.thumbnail(of: NSSize(width: whole.width, height: whole.height), for: .mediaBox)
            let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            let wide = bitmap.pixelsWide, high = bitmap.pixelsHigh, margin = Int(40 * Double(wide) / whole.width)
            var inked: [String] = []
            for y in 0..<high {
                for x in 0..<wide where x < margin || x >= wide - margin || y < margin || y >= high - margin {
                    if (bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceGray)?.whiteComponent ?? 1) < 0.9 { inked.append("\(x),\(y)") }
                }
            }
            let outside = page.selection(for: whole)?.selectionsByLine().filter { !whole.insetBy(dx: 36, dy: 36).contains($0.bounds(for: page)) } ?? []
            print("page \(index + 1), words placed in the margin:", outside.map { "\($0.bounds(for: page)) \($0.string ?? "")" })
            XCTAssertEqual(inked.count, 0, "page \(index + 1) has ink in its margin, first at \(inked.first ?? "")")
        }
    }

    /// How light the darkest page is on average, from 0 (black) to 1 (white).
    private func darkestPageLightness(_ pdf: PDFDocument) throws -> Double {
        try (0..<pdf.pageCount).map { index -> Double in
            let page = try XCTUnwrap(pdf.page(at: index)), image = page.thumbnail(of: NSSize(width: 153, height: 198), for: .mediaBox)
            let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            var total = 0.0
            for x in 0..<bitmap.pixelsWide {
                for y in 0..<bitmap.pixelsHigh { total += Double(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceGray)?.whiteComponent ?? 1) }
            }
            return total / Double(bitmap.pixelsWide * bitmap.pixelsHigh)
        }.min() ?? 0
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
        XCTAssertGreaterThan(try darkestPageLightness(pdf), 0.75, "a dark window's diagram is drawn for white paper")

        try assertNothingInTheMargins(pdf)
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
        for word in ["Begin", "Finish", "Reader", "Writer", "Mon", "Tue", "Trunk", "Branch", "Root", "Twig"] { XCTAssertTrue(text.contains(word), "\(word) is missing") }
        for source in ["st=>start", "digraph", "xAxis", "- Trunk", "## Twig", "CDEF|"] {
            XCTAssertFalse(text.contains(source), "still source: \(source)")
        }
        XCTAssertEqual(html.components(separatedBy: "aria-label=\"Chart\"").count - 1, 2)
        XCTAssertFalse(html.contains("<canvas") || html.contains("<img"), "a canvas comes back empty on some Macs (ourostack/ouro-md#591)")
        XCTAssertTrue(text.contains("first->nowhere\nsecond line"), "a diagram that can't be drawn stays readable")
    }

    func testAChartIsWholeAndAtRest() async throws {
        func points(_ count: Int) -> String { (0..<count).map { "[\($0),\($0 % 97)]" }.joined(separator: ",") }
        func chart(_ series: String, _ more: String = "") -> String {
            "```echarts\n{\"xAxis\": {}, \"yAxis\": {}, \(more)\"series\": [{\(series)}]}\n```\n\n"
        }
        try await open(
            chart("\"type\": \"scatter\", \"large\": true, \"data\": [\(points(10_000))]")
            + chart("\"type\": \"scatter\", \"data\": [\(points(4_000))]")
            + chart("\"type\": \"effectScatter\", \"data\": [[1, 2], [3, 4]]", #""title": {"text": "Quoted", "textStyle": {"fontFamily": "\"Times New Roman\", serif"}}, "#)
            + chart("\"type\": \"bar\", \"itemStyle\": {\"color\": \"url(https://example.invalid/a.svg)\"}, \"data\": [[1, 2]]")
        )
        let html = try await exportedHTML()
        let found = try await web.callAsyncJavaScript("""
        const page = new DOMParser().parseFromString(html, "text/html");
        const charts = [...page.querySelectorAll("svg[aria-label=Chart]")];
        const strokes = chart => [...chart.querySelectorAll("path")].reduce((sum, path) => sum + (path.getAttribute("d").match(/M/g) || []).length, 0);
        return {
          charts: charts.length, large: strokes(charts[0]), many: strokes(charts[1]),
          moving: /@keyframes|:hover|<animate/.test(charts.map(chart => chart.outerHTML).join("")),
          font: [...charts[2].querySelectorAll("text")].find(text => text.textContent === "Quoted").style.fontFamily
        };
        """, arguments: ["html": html], contentWorld: .page) as? [String: Any]
        XCTAssertEqual(found?["charts"] as? Int, 3, "a chart that needs a server stays text")
        XCTAssertTrue(html.contains("example.invalid"), "and that text is readable")
        XCTAssertGreaterThanOrEqual(found?["large"] as? Int ?? 0, 10_000, "every point")
        XCTAssertGreaterThanOrEqual(found?["many"] as? Int ?? 0, 4_000, "every point")
        XCTAssertEqual(found?["moving"] as? Bool, false)
        XCTAssertTrue((found?["font"] as? String ?? "").contains("Times New Roman"), "\(found ?? [:])")
    }

    func testAChartThatMovesIsKeptAsItEnds() async throws {
        let nodes = (0..<12).map { "{\"name\": \"n\($0)\"}" }.joined(separator: ",")
        let links = (1..<12).map { "{\"source\": \"n\($0)\", \"target\": \"n\(($0 - 1) / 2)\"}" }.joined(separator: ",")
        let many = (0..<12_000).map { "[\($0),\($0 % 97)]" }.joined(separator: ",")
        let icon = "data:image/gif;base64,R0lGODlhAQABAAAAACwAAAAAAQABAAA="
        try await open("""
        ```echarts
        {"graphic": {"elements": [{"type": "rect", "scaleX": 0, "shape": {"width": 50, "height": 50}, "keyframeAnimation": {"duration": 9000, "keyframes": [{"percent": 1, "scaleX": 1}]}}]}}
        ```

        ```echarts
        {"series": [{"type": "graph", "layout": "force", "symbolSize": 20, "force": {"repulsion": 100}, "data": [\(nodes)], "links": [\(links)]}]}
        ```

        ```echarts
        {"baseOption": {"xAxis": {}, "yAxis": {}}, "media": [{"option": {"series": [{"type": "scatter", "large": true, "data": [\(many)]}]}}]}
        ```

        ```echarts
        {"title": {"text": "{icon|}Unsized", "textStyle": {"rich": {"icon": {"height": 30, "backgroundColor": {"image": "\(icon)"}}}}}}
        ```

        ```echarts
        {"title": {"text": "Spaced", "textStyle": {"fontFamily": "x;mask-image:url(\\" http://example.invalid/a\\")"}}}
        ```
        """)
        let found = try await web.callAsyncJavaScript("""
        const stage = document.createElement("div");
        stage.style.cssText = "position:fixed;left:0;top:0;width:720px";
        stage.innerHTML = html;
        document.body.appendChild(stage);
        const charts = [...stage.querySelectorAll("svg[aria-label=Chart]")];
        // By its curve: a line at 45 degrees has a square box too, and the layout starts from random places.
        const boxes = [...charts[1].querySelectorAll("path")].filter(path => /A/.test(path.getAttribute("d"))).map(path => path.getBoundingClientRect()).filter(box => Math.abs(box.width - box.height) < 1 && box.width > 15);
        let nearest = Infinity;
        boxes.forEach((a, i) => boxes.slice(i + 1).forEach(b => { nearest = Math.min(nearest, Math.hypot(a.x - b.x, a.y - b.y) / a.width); }));
        const result = {
          charts: charts.length, grown: Math.max(...[...charts[0].querySelectorAll("path")].map(path => path.getBoundingClientRect().width)),
          nodes: boxes.length, nearest, points: [...charts[2].querySelectorAll("path")].reduce((sum, path) => sum + (path.getAttribute("d").match(/M/g) || []).length, 0)
        };
        stage.remove();
        return result;
        """, arguments: ["html": try await exportedHTML()], contentWorld: .page) as? [String: Any]
        XCTAssertEqual(found?["charts"] as? Int, 3, "a picture of unknown size, or one on a server, leaves the chart as text")
        XCTAssertGreaterThan(found?["grown"] as? Double ?? 0, 40, "\(found ?? [:])")
        XCTAssertEqual(found?["nodes"] as? Int, 12)
        XCTAssertGreaterThan(found?["nearest"] as? Double ?? 0, 1, "no circle covers another")
        XCTAssertGreaterThanOrEqual(found?["points"] as? Int ?? 0, 12_000, "every point")
    }

    func testAWideFormulaIsAllOnThePageWhereverItStands() async throws {
        let terms = (1...40).map { "a_{\($0)}" }.joined(separator: " + ")
        try await open("""
        A root $\\sqrt{\(terms) + y}$ in a line, and a short $z^2$ after it.

        ```math
        \\left( \(terms) + w \\right)
        ```

        | Name | Formula | Note |
        | --- | --- | --- |
        | Sum | $\\left( b_1 + b_2 + b_3 + b_4 + b_5 + b_6 + b_7 + b_8 + v \\right)$ | Beside |
        """)
        let pdf = try await exportedPDF()
        let text = try XCTUnwrap(pdf.string)
        for last in ["y", "z", "w", "v"] { XCTAssertTrue(text.contains(last), "\(last) is missing from: \(text)") }
        // What is cut off at the edge of the text keeps its place in the file, so its place tells.
        let page = try XCTUnwrap(pdf.page(at: 0)), whole = page.bounds(for: .mediaBox)
        let places = (0..<page.numberOfCharacters).map { page.characterBounds(at: $0) }.filter { $0.width > 0 }
        XCTAssertLessThanOrEqual(try XCTUnwrap(places.map(\.maxX).max()), whole.maxX - 53)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(places.map(\.minX).min()), 53)
    }

    func testALongDerivationIsAllOnOnePage() async throws {
        let rows = (1...35).map { "x_{\($0)} &= \\frac{\(100 + $0)}{\(200 + $0)}" }.joined(separator: " \\\\ ")
        try await open("Before.\n\n$$\n\\begin{aligned} \(rows) \\end{aligned}\n$$\n\nAfter.")
        let pdf = try await exportedPDF()
        let pages = (0..<pdf.pageCount).compactMap { pdf.page(at: $0) }
        let page = try XCTUnwrap(pages.first { $0.string?.contains("101") == true })
        for row in 1...35 { XCTAssertTrue(page.string?.contains("\(200 + row)") == true, "row \(row)") }
        let places = (0..<page.numberOfCharacters).map { page.characterBounds(at: $0) }.filter { $0.height > 0 }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(places.map(\.minY).min()), 50, "a row is cut off at the bottom")
    }

    func testADiagramInAFootnoteKeepsItsColours() async throws {
        try await open("One[^1].\n\n[^1]: A note\n\n    ```mermaid\n    flowchart LR\n      Inside --> Outside\n    ```\n")
        let pdf = try await exportedPDF()
        XCTAssertTrue(pdf.string?.contains("Outside") == true)
        XCTAssertGreaterThan(try darkestPageLightness(pdf), 0.985, "without its own styles a diagram's boxes are black")
    }

    func testATallDiagramAndFormulaInNotesAreAllOnThePage() async throws {
        let boxes = (1...12).map { "Box\($0)" }.joined(separator: " --> ")
        let rows = (1...35).map { "x_{\($0)} &= \\frac{\(100 + $0)}{\(200 + $0)}" }.joined(separator: " \\\\ ")
        try await open("""
        One[^1] and two[^2].

        [^1]: A diagram

            ```mermaid
            flowchart TD
              \(boxes)
            ```

        [^2]: A formula

            ```math
            \\begin{aligned} \(rows) \\end{aligned}
            ```
        """)
        let pdf = try await exportedPDF()
        XCTAssertEqual(pdf.pageCount, 1)
        let page = try XCTUnwrap(pdf.page(at: 0)), text = page.string ?? ""
        for word in (1...12).map({ "Box\($0)" }) + (201...235).map(String.init) { XCTAssertTrue(text.contains(word), "\(word) is missing") }
        let places = (0..<page.numberOfCharacters).map { page.characterBounds(at: $0) }.filter { $0.height > 0 }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(places.map(\.minY).min()), 50, "the notes are cut off at the bottom")
    }

    func testLongNotesDoNotShrinkAFormulaThatFits() async throws {
        var settings = PrintLayoutSettings.default
        settings.fontSize = 24
        let more = (1...18).map { "\n\n    line \($0)" }.joined()
        var widths: [CGFloat] = []
        for note in ["line 0", "line 0" + more] {
            try await open("One[^1].\n\n$$\nQ^2\n$$\n\n[^1]: \(note)\n")
            let pdf = try await exportedPDF(settings)
            let page = try XCTUnwrap(pdf.page(at: 0))
            // A place in the page's text isn't always the same place in characterBounds, so ask for the letter itself.
            let letter = try XCTUnwrap(pdf.findString("Q", withOptions: .literal).first, "no formula in: \(page.string ?? "")")
            widths.append(letter.bounds(for: page).width)
        }
        XCTAssertGreaterThan(widths[0], 5)
        XCTAssertEqual(widths[1], widths[0], accuracy: 0.5)
    }

    func testADrawingCarriesItsOwnPartsAndLeavesTheDocumentsLinksAlone() async throws {
        try await open("""
        ```mermaid
        sequenceDiagram
          Reader->>Writer: Asks
        ```

        ```flowchart
        setup=>start: Begin
        e=>end: Finish
        setup->e
        ```

        ```flowchart
        st=>start: Again
        e=>end: Done
        st->e
        ```

        ## Database

        ## Setup

        [to the data](#database) and [to the start](#setup)
        """)
        // The window has drawn its own, whose names an export must not lean on.
        try await waitInPage(for: "document.querySelectorAll('.vditor-ir__preview svg').length >= 3")
        for _ in 0..<2 {
            let found = try await web.callAsyncJavaScript("""
            const page = new DOMParser().parseFromString(html, "text/html"), missing = [];
            let references = 0;
            page.querySelectorAll("svg *").forEach(node => [...node.attributes].forEach(({ localName, value }) => {
              const name = localName === "href" && value[0] === "#" ? value.slice(1) : (/url\\(["']?#([^"')]+)/.exec(value) || [])[1];
              if (!name) { return; }
              references++;
              const target = page.getElementById(name);
              if (!target || target.closest("svg") !== node.closest("svg")) { missing.push(name); }
            }));
            return { missing: missing.join(" "), references, targets: ["database", "setup"].map(name => (page.getElementById(name) || {}).tagName).join(" ") };
            """, arguments: ["html": try await exportedHTML()], contentWorld: .page) as? [String: Any]
            XCTAssertEqual(found?["missing"] as? String, "")
            XCTAssertGreaterThan(found?["references"] as? Int ?? 0, 3, "the arrowheads")
            XCTAssertEqual(found?["targets"] as? String, "H2 H2")
        }
    }

    func testOneBadDrawingDoesNotCostTheRest() async throws {
        try await open("""
        ```mermaid
        flowchart LR
          Good --> Fine
        ```

        ```echarts
        {"series": [{"type": "scatter", "symbol": "image://https://github.githubassets.com/favicons/favicon.png", "symbolSize": 40, "data": [[1, 2]]}], "xAxis": {}, "yAxis": {}}
        ```

        ```mermaid
        flowchart LR
          First line --> kept
          Second --> line
          Broken --> --> [
          Last --> of all
        ```

        ```smiles
        C1CC(
        ```

        ```smiles
        CCO
        ```

        ```plantuml
        Alice -> Bob: Hello
        ```

        The end.
        """)
        let html = try await exportedHTML(), text = try await visibleText(html)
        XCTAssertTrue(text.contains("Fine") && !text.contains("Good --> Fine"))
        XCTAssertTrue(text.contains("Broken --> --> ["), "a diagram that can't be drawn stays readable")
        XCTAssertTrue(text.contains("Second --> line") && text.contains("Last --> of all"), "all its lines")
        XCTAssertFalse(text.contains("Syntax error"))
        XCTAssertTrue(text.contains("C1CC("), "a formula that can't be read stays readable")
        XCTAssertFalse(text.contains("CCO"), "a good one is drawn")
        XCTAssertTrue(text.contains("The end."))
        XCTAssertFalse(html.contains("plantuml.com"), "the file must not need a server")
        XCTAssertTrue(text.contains("Alice -> Bob: Hello") || html.contains("data:image/svg+xml;base64,"), "drawn, or readable without its server")
        XCTAssertTrue(html.contains("data:image/png;base64,") || text.contains("scatter"), "drawn, or readable")
    }

    private func waitInPage(for condition: String) async throws {
        for _ in 0..<1_000 {
            if try await web.evaluateJavaScript(condition) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("gave up waiting for \(condition)")
    }

    func testADocumentWithoutDrawingsIsLeftAlone() {
        XCTAssertFalse(ExportedDrawings.areNeeded(in: "<p>Plain words</p>"))
        XCTAssertFalse(ExportedDrawings.areNeeded(in: "<pre><code class=\"language-swift\">let a = 1</code></pre>"))
        XCTAssertTrue(ExportedDrawings.areNeeded(in: "<span class=\"language-math\">a</span>"))
        XCTAssertEqual(ExportedDrawings.withFormulaStyle("<p>Plain words</p>"), "<p>Plain words</p>")
    }

    func testEveryFormulaFontIsInTheStyleSheet() {
        XCTAssertFalse(ExportedDrawings.formulaCSS.contains("url(fonts/"))
        XCTAssertEqual(ExportedDrawings.formulaCSS.components(separatedBy: "url(data:font/woff2").count - 1,
                       ExportedDrawings.formulaCSS.components(separatedBy: "@font-face").count - 1)
    }
}
