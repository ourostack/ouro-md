import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// Themes let the editor grow with its text, so in Source mode the side you type in had nothing to scroll
/// (ourostack/ouro-md#306).
@MainActor
final class SourceModeTypingSideScrollsTests: XCTestCase {
    private var model: AppModel!
    private var window: NSWindow!
    private var web: WKWebView!
    private let text = (1...70).map { "Paragraph \($0)." }.joined(separator: "\n\n") + "\n"

    override func setUp() async throws {
        model = AppModel()
        model.setMode("sv")
        let host = NSHostingView(rootView: EditorWebView(model: model, headerInset: 52))
        window = NonActivatingHeadlessHostWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                                                 styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        func editor(in view: NSView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        web = try XCTUnwrap(editor(in: host))
        // Before the page loads: WebKit slows a hidden page, its loading included.
        web.configuration.preferences.inactiveSchedulingPolicy = .none
        for _ in 0..<1200 where !model.isReady { try await Task.sleep(for: .milliseconds(50)) }
        guard model.isReady else { throw EditorNeverLoaded() }
        model.bridge?.setMarkdown(text)
        try await wait("the text") { $0.length > 3 * $0.height && $0.preview.length > 3 * $0.height }
    }

    override func tearDown() async throws {
        model.teardown()
        window.close()
        // XCTest keeps every test case until the run ends, and with it what it holds: an editor page is a process of its own.
        web = nil
        model = nil
        window = nil
    }

    private struct EditorNeverLoaded: Error {}

    private struct Place {
        var top = 0.0, length = 0.0, height = 0.0, page = 0.0
        var preview = (top: 0.0, length: 0.0)
    }

    private func place() async throws -> Place {
        let all = try await web.evaluateJavaScript("""
        (() => {
          const side = document.querySelector('.vditor-sv'), preview = document.querySelector('.vditor-preview');
          return [side.scrollTop, side.scrollHeight, side.clientHeight, document.scrollingElement.scrollTop,
                  preview.scrollTop, preview.scrollHeight];
        })()
        """) as? [Double] ?? []
        guard all.count == 6 else { return Place() }
        return Place(top: all[0], length: all[1], height: all[2], page: all[3], preview: (all[4], all[5]))
    }

    @discardableResult
    private func wait(_ what: String, until done: (Place) -> Bool) async throws -> Place {
        var now = Place()
        for _ in 0..<100 {
            now = try await place()
            if done(now) { return now }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out waiting for \(what): \(now)")
        return now
    }

    /// Turns the wheel over the middle of the typing side.
    private func turnWheel(_ lines: Int32) throws {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0))
        let point = window.convertPoint(toScreen: NSPoint(x: 250, y: 300))
        let screen = try XCTUnwrap(NSScreen.screens.first).frame.height
        cg.location = CGPoint(x: point.x, y: screen - point.y)
        web.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cg)))
    }

    func testTheWheelMovesTheTypingSideAndThePreviewFollows() async throws {
        for _ in 0..<5 { try turnWheel(-10) }
        let down = try await wait("the wheel to move the text") { $0.top > 100 && $0.preview.top > 0 }
        XCTAssertEqual(down.page, 0, "the page itself stays put")
        for _ in 0..<10 { try turnWheel(10) }
        try await wait("the wheel to bring the text back") { $0.top == 0 }
    }

    func testTheEndCanBeReachedAndTheHeaderClearsTheFirstLine() async throws {
        _ = try await web.evaluateJavaScript("document.querySelector('.vditor-sv').scrollTo(0, 1e6); 1")
        let end = try await wait("the end") { $0.top > 0 && $0.preview.top > 0 }
        XCTAssertEqual(end.top + end.height, end.length, accuracy: 2)
        XCTAssertEqual(end.page, 0)
        let last = try await web.evaluateJavaScript("""
        (() => {
          const side = document.querySelector('.vditor-sv'), range = document.createRange();
          const walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT); let last, first;
          while (walk.nextNode()) if (/Paragraph/.test(walk.currentNode.data)) { first = first || walk.currentNode; last = walk.currentNode; }
          range.selectNodeContents(last); const bottom = range.getBoundingClientRect().bottom;
          side.scrollTo(0, 0); range.selectNodeContents(first);
          return [last.data, bottom <= innerHeight, range.getBoundingClientRect().top >= 52];
        })()
        """) as? [Any]
        XCTAssertEqual(last?[0] as? String, "Paragraph 70.")
        XCTAssertEqual(last?[1] as? Bool, true, "the last paragraph is on screen at the end")
        XCTAssertEqual(last?[2] as? Bool, true, "the first line starts below the header")
    }

    func testMovingUpKeepsTheCaretBelowTheHeader() async throws {
        let caret = "(() => { const r = getSelection().getRangeAt(0).getBoundingClientRect(); return [r.top, r.height]; })()"
        XCTAssertTrue(window.makeFirstResponder(web))
        _ = try await web.evaluateJavaScript("""
        (() => {
          const side = document.querySelector('.vditor-sv'), walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
          while (walk.nextNode() && !walk.currentNode.data.includes('Paragraph 40.')) {}
          side.focus({ preventScroll: true });
          getSelection().collapse(walk.currentNode, 3);
          return 1;
        })()
        """)
        // Placing the caret brings it into view a moment later. Only then put its line just below the header.
        try await Task.sleep(for: .milliseconds(500))
        _ = try await web.evaluateJavaScript("document.querySelector('.vditor-sv').scrollTop += \(caret)[0] - 57; 1")
        try await Task.sleep(for: .milliseconds(200))
        let first = try await web.evaluateJavaScript(caret) as? [Double] ?? []
        XCTAssertEqual(first.first ?? 0, 57, accuracy: 2, "the caret starts just below the header")
        let start = try await place().top
        XCTAssertGreaterThan(start, 700)
        XCTAssertTrue(window.makeFirstResponder(web))
        for _ in 0..<8 {
            NSApp.sendAction(#selector(NSResponder.moveUp(_:)), to: web, from: nil)
            try await Task.sleep(for: .milliseconds(100))
            let line = try await web.evaluateJavaScript(caret) as? [Double] ?? []
            // An empty line has no box to measure.
            if line.count == 2, line[1] > 0 { XCTAssertGreaterThanOrEqual(line[0], 51, "the caret is behind the header") }
        }
        let end = try await place().top
        XCTAssertLessThan(end, start - 40, "the text follows the caret up")
    }

    func testAnotherProgramsWriteKeepsYourPlace() async throws {
        _ = try await web.evaluateJavaScript("document.querySelector('.vditor-sv').scrollTo(0, 700); 1")
        try await wait("the scroll") { $0.top == 700 }
        model.bridge?.reloadMarkdown(text + "\nAnother program's paragraph.\n")
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("document.querySelector('.vditor-sv').textContent.includes('Another program')") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(400))
        let now = try await wait("your place") { abs($0.top - 700) < 2 }
        XCTAssertEqual(now.page, 0)
    }

    /// ourostack/ouro-md#350: the preview moved before the new line was drawn in it, so it fell further behind with each line.
    func testThePreviewShowsWhatYouTypeAtTheEnd() async throws {
        try await typeAtTheEnd()
    }

    func testThePreviewShowsWhatYouTypeAtTheEndInTypewriterMode() async throws {
        model.bridge?.setTypewriter(true)
        try await wait("the text again") { $0.length > 3 * $0.height && $0.preview.length > 3 * $0.height }
        try await typeAtTheEnd()
    }

    private func typeAtTheEnd() async throws {
        XCTAssertTrue(window.makeFirstResponder(web))
        _ = try await web.evaluateJavaScript("document.querySelector('.vditor-sv').scrollTo(0, 1e6); 1")
        try await wait("the end") { $0.top > 700 && $0.preview.top > 700 }
        for word in ["Lantern", "Harbour", "Zebra", "Anchor", "Compass", "Rudder"] {
            _ = try await web.evaluateJavaScript("""
            (() => {
              const side = document.querySelector('.vditor-sv');
              side.focus({ preventScroll: true });
              getSelection().selectAllChildren(side); getSelection().collapseToEnd();
              for (let i = 0; i < 2; i++) {
                getSelection().anchorNode.parentElement.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', bubbles: true, cancelable: true }));
              }
              return 1;
            })()
            """)
            // Only typing that comes through the app brings the caret into view, as a person's does.
            NSApp.sendAction(#selector(NSResponder.insertText(_:)), to: web, from: "## \(word)")
            var shown: [Double] = []
            for _ in 0..<100 where shown.first ?? 0 == 0 {
                try await Task.sleep(for: .milliseconds(50))
                shown = try await lineInPreview(word)
            }
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(300))
                shown = try await lineInPreview(word)
                if shown.last ?? -1 >= 0 { break }
            }
            XCTAssertGreaterThan(shown.first ?? 0, 0, "the preview has \(word): \(shown)")
            XCTAssertGreaterThanOrEqual(shown.last ?? -1, 0, "\(word) is on screen in the preview: \(shown)")
        }
    }

    /// ourostack/ouro-md#376: with the cursor at the end, the preview wasn't redrawn at all.
    func testAnotherProgramsLineReachesThePreviewWithTheCursorAtTheEnd() async throws {
        try await putCursorAtTheEnd()
        // Typing splits the typing side into a piece for each paragraph. Replacing the text leaves one.
        NSApp.sendAction(#selector(NSResponder.insertText(_:)), to: web, from: "Harbor")
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("document.querySelector('.vditor-sv').childNodes.length > 50") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(300))
        // Below a blank line Cmd-Down leaves the cursor on the typing side itself, which is what went wrong.
        let places = try await web.evaluateJavaScript("""
        (() => {
          const side = document.querySelector('.vditor-sv'), selection = getSelection();
          selection.collapse(side, side.childNodes.length);
          return selection.focusNode === side ? selection.focusOffset : 0;
        })()
        """) as? Int ?? 0
        XCTAssertGreaterThan(places, 1, "the cursor is on the typing side itself, past where the new text's one piece ends")
        model.bridge?.reloadMarkdown(text + "\nLantern by another program.\n")
        var shown: [Double] = []
        for _ in 0..<60 where shown.first ?? 0 == 0 {
            try await Task.sleep(for: .milliseconds(50))
            shown = try await lineInPreview("Lantern")
        }
        XCTAssertGreaterThan(shown.first ?? 0, 0, "the preview has the line: \(shown)")
    }

    /// ourostack/ouro-md#350: a picture gets its height only once it has loaded, after the preview was put at its end.
    func testThePreviewShowsWhatYouTypeBelowAPicture() async throws {
        try await putCursorAtTheEnd()
        NSApp.sendAction(#selector(NSResponder.insertText(_:)), to: web, from: "![boat](\(try picture(1))) Lantern")
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(50))
            if try await lineInPreview("Lantern").first ?? 0 > 0 { break }
        }
        try await Task.sleep(for: .milliseconds(300))
        // Stands in for a picture that takes a while: its height arrives after the preview was redrawn.
        _ = try await web.evaluateJavaScript("document.querySelector('.vditor-preview img').src = '\(try picture(400))'; 1")
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("document.querySelector('.vditor-preview img').offsetHeight > 300") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(300))
        let shown = try await lineInPreview("Lantern")
        let place = try await place()
        XCTAssertGreaterThan(shown.first ?? 0, 0, "the preview has the line: \(shown)")
        XCTAssertGreaterThanOrEqual(shown.last ?? -1, 0, "the line is on screen in the preview: \(shown), \(place)")

        let moved = try await web.evaluateJavaScript("""
        (() => {
          const preview = document.querySelector('.vditor-preview'), up = preview.scrollTop -= 200;
          preview.querySelector('img').dispatchEvent(new Event('load'));
          return preview.scrollTop - up;
        })()
        """) as? Double
        XCTAssertEqual(moved ?? -1, 0, accuracy: 1, "a preview you've scrolled up stays there when a picture loads")
    }

    /// ourostack/ouro-md#350: typed by hand, a picture is drawn while its closing bracket is still after the cursor.
    func testThePreviewShowsWhatYouTypeBelowAPictureTypedByHand() async throws {
        try await putCursorAtTheEnd()
        NSApp.sendAction(#selector(NSResponder.insertText(_:)), to: web, from: "![boat]()")
        NSApp.sendAction(#selector(NSResponder.moveBackward(_:)), to: web, from: nil)
        NSApp.sendAction(#selector(NSResponder.insertText(_:)), to: web, from: try picture(400))
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("(document.querySelector('.vditor-preview img') || {}).offsetHeight > 300") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(300))
        NSApp.sendAction(#selector(NSResponder.moveForward(_:)), to: web, from: nil)
        NSApp.sendAction(#selector(NSResponder.insertText(_:)), to: web, from: " Lantern")
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(50))
            if try await lineInPreview("Lantern").first ?? 0 > 0 { break }
        }
        try await Task.sleep(for: .milliseconds(500))
        let shown = try await lineInPreview("Lantern")
        let height = try await web.evaluateJavaScript("document.querySelector('.vditor-preview img').offsetHeight") as? Int ?? 0
        XCTAssertGreaterThan(height, 300, "the picture is drawn")
        XCTAssertGreaterThan(shown.first ?? 0, 0, "the preview has the line: \(shown)")
        XCTAssertGreaterThanOrEqual(shown.last ?? -1, 0, "the line is on screen in the preview: \(shown)")
    }

    private func picture(_ height: Int) throws -> String {
        let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return "data:image/png;base64," + (try XCTUnwrap(image.representation(using: .png, properties: [:])).base64EncodedString())
    }

    private func putCursorAtTheEnd() async throws {
        XCTAssertTrue(window.makeFirstResponder(web))
        _ = try await web.evaluateJavaScript("document.querySelector('.vditor-sv').focus({ preventScroll: true }); 1")
        NSApp.sendAction(#selector(NSResponder.moveToEndOfDocument(_:)), to: web, from: nil)
        try await wait("the end") { $0.top > 700 && $0.preview.top > 700 }
        try await Task.sleep(for: .milliseconds(300))
    }

    /// The height of a line in the preview, and how far its bottom is above the preview's.
    private func lineInPreview(_ word: String) async throws -> [Double] {
        try await web.evaluateJavaScript("""
        (() => {
          const preview = document.querySelector('.vditor-preview'), range = document.createRange();
          const walk = document.createTreeWalker(preview, NodeFilter.SHOW_TEXT);
          while (walk.nextNode()) if (walk.currentNode.data.includes('\(word)')) range.selectNodeContents(walk.currentNode);
          const line = range.getBoundingClientRect();
          return [line.height, preview.getBoundingClientRect().bottom - line.bottom];
        })()
        """) as? [Double] ?? []
    }

    /// Line breaks take little room where you type and a line each in the preview, so all the text shows on one side only.
    func testATallPreviewOfAShortTextStaysAtTheTop() async throws {
        func lines(_ count: Int) -> String { (1...count).map { "\($0)<br>" }.joined() + "end\n" }
        func settled(_ what: String, _ count: Int) async throws -> Place {
            var now: [Int] = []
            for _ in 0..<100 where now.first != count {
                try await Task.sleep(for: .milliseconds(50))
                now = try await web.evaluateJavaScript("""
                (() => {
                  const side = document.querySelector('.vditor-sv'), last = side.lastElementChild;
                  const fits = last && last.getBoundingClientRect().bottom < side.getBoundingClientRect().bottom;
                  return [document.querySelectorAll('.vditor-preview br').length, fits ? 1 : 0];
                })()
                """) as? [Int] ?? []
            }
            XCTAssertEqual(now, [count, 1], "\(what): the preview is drawn and the text fits")
            try await Task.sleep(for: .milliseconds(300))
            return try await place()
        }
        model.bridge?.setMarkdown(lines(4))
        let short = try await settled("a short document", 4)
        XCTAssertLessThanOrEqual(short.preview.length, short.height + 1, "its preview fits too")
        model.bridge?.reloadMarkdown(lines(60))
        let rewritten = try await settled("another program's rewrite", 60)
        XCTAssertGreaterThan(rewritten.preview.length, rewritten.height + 100)
        XCTAssertEqual(rewritten.preview.top, 0, "another program's rewrite")
        model.bridge?.setTypewriter(true)
        let opened = try await settled("opening it again", 60)
        XCTAssertEqual(opened.preview.top, 0, "opening it again")
    }

    func testARedrawLeavesAPreviewYouScrolledUpWhereItIs() async throws {
        _ = try await web.evaluateJavaScript("document.querySelector('.vditor-sv').scrollTo(0, 1e6); 1")
        try await wait("the end") { $0.top > 700 && $0.preview.top > 700 }
        _ = try await web.evaluateJavaScript("document.querySelector('.vditor-preview').scrollTop -= 300; 1")
        let before = try await place()
        _ = try await web.evaluateJavaScript("window.__ouroEditor.vditor.preview.render(window.__ouroEditor.vditor); 1")
        try await Task.sleep(for: .milliseconds(400))
        let after = try await place()
        XCTAssertEqual(after.preview.top, before.preview.top, accuracy: 2)
    }

    /// Waits until both sides show the heading below the header, then checks that it stays there. The preview follows the typing side's
    /// scroll event, which comes with the next drawn frame, and a busy Mac can take over 700 ms to draw one (ourostack/ouro-md#477).
    private func waitForBothSidesToShowTheHeading(_ tops: () async throws -> [Double]) async throws {
        func shown(_ now: [Double]) -> Bool { now.count == 2 && now.allSatisfy { (48...130).contains($0) } }
        var now: [Double] = []
        for _ in 0..<100 {
            now = try await tops()
            if shown(now) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(shown(now), "the typing side and the preview show the heading below the header: \(now)")
        guard shown(now) else { return }
        try await Task.sleep(for: .milliseconds(300))
        now = try await tops()
        XCTAssertTrue(shown(now), "and keep it there: \(now)")
    }

    /// ourostack/ouro-md#331
    func testTheOutlineMovesBothSides() async throws {
        let filler = (1...30).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        model.bridge?.setMarkdown("# Boats\n\n\(filler)\n\n```\n# not a heading\n```\n\nHarbour\n---\n\n\(filler)\n\n## Tide\n\n\(filler)\n")
        let tops = """
        (() => {
          const top = (root, word) => {
            const walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT), range = document.createRange();
            while (walk.nextNode()) if (walk.currentNode.data.trim() === word) {
              range.selectNodeContents(walk.currentNode); return range.getBoundingClientRect().top;
            }
            return -1e6;
          };
          return ['Harbour', 'Tide'].flatMap(w => [top(document.querySelector('.vditor-sv'), w), top(document.querySelector('.vditor-preview'), w)]);
        })()
        """
        func read() async throws -> [Double] { try await web.evaluateJavaScript(tops) as? [Double] ?? [] }
        for _ in 0..<100 where try await read().contains(-1e6) { try await Task.sleep(for: .milliseconds(50)) }
        let drawn = try await read()
        XCTAssertTrue(drawn.count == 4 && !drawn.contains(-1e6), "both sides have the headings: \(drawn)")
        for (index, at) in [(2, 2), (1, 0)] {
            model.selectHeading(index: index)
            try await waitForBothSidesToShowTheHeading { Array(try await read().dropFirst(at).prefix(2)) }
        }
    }

    /// ourostack/ouro-md#331: a click in the preview threw both sides back to the cursor.
    func testClickingThePreviewKeepsYourPlace() async throws {
        XCTAssertTrue(window.makeFirstResponder(web))
        _ = try await web.evaluateJavaScript("""
        (() => {
          const side = document.querySelector('.vditor-sv');
          side.focus({ preventScroll: true });
          getSelection().collapse(side, 0);
          side.scrollTo(0, 900);
          return 1;
        })()
        """)
        let before = try await wait("both sides to move") { $0.top == 900 && $0.preview.top > 300 }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: 650, y: 300), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
        }
        try await Task.sleep(for: .milliseconds(700))
        let inPreview = try await web.evaluateJavaScript("!!getSelection().anchorNode && document.querySelector('.vditor-preview').contains(getSelection().anchorNode)")
        XCTAssertEqual(inPreview as? Bool, true, "the click landed in the preview")
        let after = try await place()
        XCTAssertEqual(after.top, before.top, accuracy: 1, "the typing side stays")
        XCTAssertEqual(after.preview.top, before.preview.top, accuracy: 1, "so does the preview")
    }

    /// ourostack/ouro-md#331: typing after a click in the outline went in wherever the cursor was before.
    func testTypingAfterTheOutlineGoesInAtTheHeading() async throws { try await typeAtHeadings("sv", headings) }
    func testTypingAfterTheOutlineGoesInAtTheHeadingInTheNormalView() async throws { try await typeAtHeadings("ir", headings) }

    /// The outline counts the preview's headings, which aren't always the ones the text marks, or in its order.
    func testTheOutlineFindsTheHeadingAmongOddOnes() async throws {
        try await typeAtHeadings("sv", [
            ("# Boats[^1]\n\n[^1]: # Note\n\n# Tide\n", 1, "\n# Tidezebra\n"),
            ("# Boats\n\n1.  One\n\n    ## Two\n\n# Tide\n", 2, "\n# Tidezebra\n"),
            ("# Boats\n\n| A |\n| --- |\n| <h3>In</h3> |\n\n# Tide\n", 2, "\n# Tidezebra\n"),
            ("# Boats\n\n## `{#if}`\n\nText.\n", 1, "## `{#if}`zebra\n"),
            ("# Boats[^1]\n\n| A |\n| --- |\n| <h3>In</h3> |\n\n## Tide\n\n## Reef\n\n[^1]: Note\n\n    <h2>Q</h2>\n", 2, "\n## Tidezebra\n"),
            ("# Boats[^1]\n\n| A |\n| --- |\n| <h2>In</h2> |\n\n## Tide\n\n## Reef\n\n[^1]: Note\n\n    Q\n    ---\n", 2, "\n## Tidezebra\n"),
            ("# Boats\n\n## Tide ##\n\nText.\n", 1, "## Tidezebra ##\n"),
        ])
    }

    /// One block of raw HTML is one element, and a heading can be far down it.
    func testTheOutlineShowsAHeadingFarDownRawHTML() async throws {
        let filler = (1...60).map { "Line \($0)<br>" }.joined(separator: "\n")
        // The comments take room on the typing side only, so keeping both sides at the same share of their length isn't enough.
        let unseen = (1...30).map { "<!-- \($0) -->" }.joined(separator: "\n")
        model.bridge?.setMarkdown("<div>\n<h2>Boats</h2>\n\(filler)\n\(unseen)\n<h2>Tide</h2>\n\(filler)\n</div>\n")
        var drawn = 0
        for _ in 0..<100 where drawn != 2 {
            try await Task.sleep(for: .milliseconds(50))
            drawn = try await web.evaluateJavaScript("document.querySelectorAll('.vditor-preview h2').length") as? Int ?? 0
        }
        XCTAssertEqual(drawn, 2, "the preview has both headings")
        model.selectHeading(index: 1)
        try await waitForBothSidesToShowTheHeading {
            try await web.evaluateJavaScript("""
            (() => {
              const caret = getSelection(), range = document.createRange();
              if (!caret.anchorNode || !caret.anchorOffset) return [];
              range.setStart(caret.anchorNode, caret.anchorOffset - 1); range.setEnd(caret.anchorNode, caret.anchorOffset);
              return [range, document.querySelectorAll('.vditor-preview h2')[1]].map(x => x.getBoundingClientRect().top);
            })()
            """) as? [Double] ?? []
        }
    }

    private var headings: [(String, Int, String)] {
        let readme = "<h1 align=\"center\">Boats</h1>\n\n<!-- <h2>Not this</h2> -->\n\n## Harbour\n\nText.\n"
        return [
            ("# Boats\n\nText.\n\nHarbour\n---\n\nText.\n", 1, "\n\nHarbourzebra\n--"),
            ("# Boats\n\n## The **Tide**\n\nText.\n", 1, "## The **Tide**zebra\n"),
            (readme, 0, "<h1 align=\"center\">Boatszebra</h1>"),
            (readme, 1, "## Harbourzebra\n"),
            ("# Boats\n\n## Tide &reg;\n\nText.\n", 1, "## Tide &reg;zebra\n"),
            ("# Boats\n\n## Tide {#id}\n\nText.\n", 1, "## Tidezebra {#id}\n"),
            ("# Boats\n\nTide {#id}\n---\n\nText.\n", 1, "\nTidezebra {#id}\n--"),
            ("Text.\n\n:smile:\n---\n\nText.\n", 0, ":smile:zebra\n--"),
            ("# Boats\n\nHarbour\n  -\n\nText.\n", 1, "\n\nHarbourzebra\n"),
        ]
    }

    private func typeAtHeadings(_ mode: String, _ cases: [(String, Int, String)]) async throws {
        model.setMode(mode)
        for (number, (text, index, line)) in cases.enumerated() {
            model.bridge?.setMarkdown(text + "\n###### End \(number)\n")
            for _ in 0..<100 {
                let ready = try? await web.evaluateJavaScript("""
                window.__ouroEditor.vditor.currentMode === '\(mode)' &&
                  [...document.querySelectorAll('.vditor-reset h6')].some(h => h.textContent.includes('End \(number)'))
                """)
                if ready as? Bool == true { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertTrue(window.makeFirstResponder(web))
            model.selectHeading(index: index)
            _ = try await web.evaluateJavaScript("1")
            for part in ["z", "ebra"] { NSApp.sendAction(#selector(NSResponder.insertText(_:)), to: web, from: part) }
            var now = ""
            for _ in 0..<30 where !now.contains(line) {
                try await Task.sleep(for: .milliseconds(50))
                now = try await web.evaluateJavaScript("window.__ouroEditor.getValue()") as? String ?? ""
            }
            XCTAssertTrue(now.contains(line), "\(mode), \(line.debugDescription) is missing: \(now.debugDescription)")
        }
    }

    /// ourostack/ouro-md#335: the first key pressed after opening a document dropped the selection, so Command-C copied nothing.
    func testAKeyKeepsTheSelection() async throws {
        let kept = try await web.evaluateJavaScript("""
        (() => {
          const side = document.querySelector('.vditor-sv'), walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
          while (walk.nextNode() && !walk.currentNode.data.includes('Paragraph 2.')) {}
          const text = walk.currentNode, at = text.data.indexOf('Paragraph 2.');
          side.focus({ preventScroll: true });
          getSelection().setBaseAndExtent(text, at, text, at + 9);
          const key = init => text.parentElement.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, cancelable: true, ...init }));
          key({ key: 'c', code: 'KeyC', metaKey: true });
          const after = getSelection().toString();
          key({ key: 'X', code: 'KeyX' });
          document.execCommand('insertText', false, 'X');
          return [after, window.__ouroEditor.getValue().includes('\\n\\nX 2.\\n\\n')];
        })()
        """) as? [Any]
        XCTAssertEqual(kept?.first as? String, "Paragraph")
        XCTAssertEqual(kept?.last as? Bool, true, "typing replaces the selected word")
    }

    /// ourostack/ouro-md#335: Return left the selected words in place.
    func testReturnReplacesTheSelection() async throws {
        for (from, to, expected) in [("First", "First", ["X line.", "Second line.", "Third line."]),
                                     ("line.", "line.", ["First", "X", "Second line.", "Third line."]),
                                     ("Second", "Second", ["First line.", "X line.", "Third line."]),
                                     ("line.", "Third", ["First", "X line."])] {
            model.bridge?.setMarkdown("First line.\n\nSecond line.\n\nThird line.\n")
            try await Task.sleep(for: .milliseconds(300))
            let now = try await web.evaluateJavaScript("""
            (() => {
              const side = document.querySelector('.vditor-sv');
              const find = words => {
                const walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
                while (walk.nextNode()) {
                  const at = walk.currentNode.data.indexOf(words);
                  if (at >= 0) { return [walk.currentNode, at]; }
                }
              };
              const [start, at] = find('\(from)'), [end, stop] = find('\(to)');
              side.focus({ preventScroll: true });
              getSelection().setBaseAndExtent(start, at, end, stop + '\(to)'.length);
              start.parentElement.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, cancelable: true, key: 'Enter', code: 'Enter' }));
              document.execCommand('insertText', false, 'X');
              return window.__ouroEditor.getValue();
            })()
            """) as? String ?? ""
            // Vditor tidies blank lines and the spaces at a line's edge.
            let lines = now.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            XCTAssertEqual(lines, expected, "Return over \(from) to \(to)")
        }
    }

    /// The marker of an emptied item stays, code stays closed, and a selected line break isn't taken twice.
    func testReturnReplacesAWholeLine() async throws {
        for (text, words, expected) in [("- one\n- two\n- three\n\nend", "two", "- one\n- \n- X\n- three\n\nend"),
                                        ("1. one\n2. two\n3. three\n\nend", "two", "1. one\n2. \n3. X\n4. three\n\nend"),
                                        ("- [ ] one\n- [ ] two\n\nend", "two", "- [ ] one\n- [ ] \n- [ ] X\n\nend"),
                                        ("> one\n> two\n\nend", "one", "> \n> X\n> two\n\nend"),
                                        ("```\nabc\n```\n\nend", "abc", "```\nX\n```\n\nend"),
                                        ("one\ntwo\nthree\n\nend", "two\n", "one\n\nXthree\n\nend"),
                                        ("```\none\ntwo\n```\n\nend", "two\n", "```\none\nX\n```\n\nend"),
                                        ("one\ntwo\nthree\nfour\n\nend", "two\nthree\n", "one\n\nXfour\n\nend"),
                                        ("a [txt](http://x) c", "txt", "a [\nX](http://x) c")] {
            model.bridge?.setMarkdown(text + "\n")
            try await Task.sleep(for: .milliseconds(300))
            let now = try await web.callAsyncJavaScript("""
            const side = document.querySelector('.vditor-sv'), from = side.textContent.indexOf(words);
            const place = at => {
              const walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
              while (walk.nextNode()) {
                if (at <= walk.currentNode.data.length) { return [walk.currentNode, at]; }
                at -= walk.currentNode.data.length;
              }
            };
            side.focus({ preventScroll: true });
            getSelection().setBaseAndExtent(...place(from), ...place(from + words.length));
            side.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, cancelable: true, key: 'Enter', code: 'Enter' }));
            document.execCommand('insertText', false, 'X');
            return window.__ouroEditor.getValue().trimEnd();
            """, arguments: ["words": words], contentWorld: .page) as? String
            XCTAssertEqual(now, expected, "Return over \(words) in \(text)")
        }
    }

    /// ourostack/ouro-md#387: deleting a paragraph's first word took the line end above it too, so the paragraph joined that one.
    func testDeletingAtALinesStartKeepsTheLineEndAboveIt() async throws {
        let text = "# Title\n\nFirst line.\n\nSecond one.\n"
        for (words, command, expected) in [("First", "delete", "# Title\n\n line.\n\nSecond one."),
                                           ("Second", "insertText", "# Title\n\nFirst line.\n\n  one."),
                                           ("Second", "delete", "# Title\n\nFirst line.\n\n one."),
                                           ("First line.\n\nSecond", "delete", "# Title\n\n one."),
                                           ("", "delete", "# Title\n\nFirst line.\nSecond one.")] {
            model.bridge?.setMarkdown(text)
            try await Task.sleep(for: .milliseconds(300))
            let now = try await web.callAsyncJavaScript("""
            const side = document.querySelector('.vditor-sv');
            const find = word => {
              const walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
              while (walk.nextNode()) {
                const at = walk.currentNode.data.indexOf(word);
                if (at >= 0) { return [walk.currentNode, at]; }
              }
            };
            side.focus({ preventScroll: true });
            if (words) {
              const last = words.split('\\n').pop(), [end, stop] = find(last);
              getSelection().setBaseAndExtent(...find(words.split('\\n')[0]), end, stop + last.length);
            } else {
              getSelection().collapse(...find('Second'));
            }
            document.execCommand(command, false, ' ');
            return window.__ouroEditor.getValue().trimEnd();
            """, arguments: ["words": words, "command": command], contentWorld: .page) as? String
            XCTAssertEqual(now, expected, "\(command) over \(words.debugDescription)")
        }
    }

    /// ourostack/ouro-md#394: switching views put the cursor at the start of the document and scrolled there.
    func testSwitchingViewsKeepsTheCursorAndTheLine() async throws {
        let around = (1...30).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        let code = "```js\nlet anchor = 1;\n```"
        let document = "# The `first` one\n\n\(around)\n\n- a **bold walrus** here\n\nBoat.[^mill]\n\n\(code)\n\n\(around)\n\n[^mill]: foot\n"
        // The words the cursor goes after, and what typing there gives. Without words, it's at the very start.
        for (words, expected) in [("bold walrus", "**bold walrusX** here"), ("[^mill]", "Boat.[^mill]X\n"),
                                  ("let anchor", "let anchorX = 1;"), ("", "# X")] {
            for (from, to) in [("sv", "ir"), ("ir", "sv")] {
                let what = "\(words.debugDescription), \(from) to \(to)"
                model.setMode(from)
                try await waitForMode(from)
                model.bridge?.setMarkdown(document)
                try await Task.sleep(for: .milliseconds(400))
                let before = try await web.callAsyncJavaScript("""
                const inner = window.__ouroEditor.vditor, side = inner[inner.currentMode].element, spots = [];
                const walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
                let text = '';
                while (walk.nextNode()) {
                  if (walk.currentNode.parentElement.closest('.vditor-ir__preview, .vditor-ir__marker--hide')) { continue; }
                  spots.push([walk.currentNode, text.length]);
                  text += walk.currentNode.data;
                }
                side.focus({ preventScroll: true });
                if (!words) { getSelection().collapse(side, 0); return 0; }
                const end = text.indexOf(words) + words.length, [node, start] = spots.find(([node, start]) => end > start && end <= start + node.length);
                for (let el = node.parentElement; el !== side; el = el.parentElement) {
                  if (el.classList.contains('vditor-ir__node')) { el.classList.add('vditor-ir__node--expand'); }
                }
                getSelection().collapse(node, end - start);
                node.parentElement.scrollIntoView({ block: 'center' });
                return node.parentElement.getBoundingClientRect().top;
                """, arguments: ["words": words], contentWorld: .page) as? Double
                model.setMode(to)
                try await waitForMode(to)
                try await Task.sleep(for: .milliseconds(300))
                let after = try await web.evaluateJavaScript("getSelection().focusNode.parentElement.getBoundingClientRect().top") as? Double
                if !words.isEmpty {
                    XCTAssertEqual(try XCTUnwrap(after), try XCTUnwrap(before), accuracy: 40, "the line's height in the window: \(what)")
                }
                let now = try await web.evaluateJavaScript("document.execCommand('insertText', false, 'X'), window.__ouroEditor.getValue()") as? String ?? ""
                XCTAssertTrue(now.contains(expected), "\(what): \(now.debugDescription)")
            }
        }
    }

    /// Vditor splits the text at the cursor 0.8 s after a switch, and the normal view has an emoji beside its name.
    func testSwitchingViewsKeepsTheStartOfALineAndTheRightOneOfSeveralAlike() async throws {
        let around = (1...30).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        let alike = Array(repeating: "- :x: No", count: 20).joined(separator: "\n")
        let document = "\(alike)\n\n\(around)\n\nfirst alpha\nsecond beta\nthird gamma\n\n\(around)\n"
        for (words, nth, expected) in [("No", 18, 18.0), ("third", 0, 83.0)] {
            model.setMode("sv")
            try await waitForMode("sv")
            model.bridge?.setMarkdown(document)
            try await Task.sleep(for: .milliseconds(400))
            let before = try await web.callAsyncJavaScript(letterAt + """
            const side = window.__ouroEditor.vditor.sv.element, walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT), spots = [];
            let text = '', at = -1;
            while (walk.nextNode()) { spots.push([walk.currentNode, text.length]); text += walk.currentNode.data; }
            for (let i = 0; i <= nth; i++) { at = text.indexOf(words, at + 1); }
            const [node, start] = spots.find(([node, start]) => at >= start && at < start + node.length);
            side.focus({ preventScroll: true });
            getSelection().collapse(node, at - start);
            side.scrollTop += letterAt(node, at - start + 1) - 300;
            return letterAt(node, at - start + 1);
            """, arguments: ["words": words, "nth": nth], contentWorld: .page) as? Double
            model.setMode("ir")
            try await waitForMode("ir")
            let start = try XCTUnwrap(before)
            // Until after Vditor has split the text and the app has stopped putting the line back.
            let seen = try await tops(for: 2500, "return letterAt(getSelection().focusNode, getSelection().focusOffset + 1);")
            for top in seen { XCTAssertEqual(top, start, accuracy: 15, "the line's height in the window: \(words)") }
            XCTAssertEqual(seen[0], seen[1], accuracy: 5, "the line moved after the switch: \(words)")
            let after = try await web.callAsyncJavaScript(letterAt + """
            document.execCommand('insertText', false, 'X');
            const typed = getSelection(), lines = window.__ouroEditor.getValue().split('\\n');
            return [letterAt(typed.focusNode, typed.focusOffset + 1), lines.findIndex((line) => line.includes('X' + words))];
            """, arguments: ["words": words], contentWorld: .page) as? [Double]
            let found = try XCTUnwrap(after)
            XCTAssertEqual(found[1], expected, "the line the cursor is in: \(words)")
            XCTAssertEqual(found[0], start, accuracy: 15, "the line's height once typed in: \(words)")
        }
    }

    /// Typing beside an emoji's hidden name loses the letter.
    func testSwitchingViewsKeepsACursorBeforeALinesFirstMark() async throws {
        for line in ["- :x: Done", "\"Quoted\" words", "-5 degrees"] {
            let marker = line.hasPrefix("- ") ? "- " : "", words = String(line.dropFirst(marker.count))
            for (from, to) in [("sv", "ir"), ("ir", "sv")] {
                model.setMode("sv")
                try await waitForMode("sv")
                model.bridge?.setMarkdown("Before this.\n\n\(line)\n")
                try await Task.sleep(for: .milliseconds(200))
                model.setMode(from)
                try await waitForMode(from)
                _ = try await web.callAsyncJavaScript("""
                const vditor = window.__ouroEditor.vditor, side = vditor[vditor.currentMode].element;
                const walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
                side.focus({ preventScroll: true });
                let text = '';
                while (walk.nextNode()) {
                  const at = side === vditor.sv.element ? side.textContent.indexOf(words) - text.length : 0;
                  const mark = walk.currentNode.data.search(/[^\\s\\u200b]/);
                  if (side === vditor.sv.element ? at >= 0 && at < walk.currentNode.length : text.includes('this.') && mark >= 0) {
                    getSelection().collapse(walk.currentNode, Math.max(at, mark));
                    return;
                  }
                  text += walk.currentNode.data;
                }
                """, arguments: ["words": words], contentWorld: .page)
                model.setMode(to)
                try await waitForMode(to)
                try await Task.sleep(for: .milliseconds(300))
                let now = try await web.evaluateJavaScript("document.execCommand('insertText', false, 'X'), window.__ouroEditor.getValue()") as? String ?? ""
                XCTAssertTrue(now.contains("\n\(marker)X\(words)"), "from \(from): \(now.debugDescription)")
            }
        }
    }

    /// The cursor is above the lines being read, in the text Vditor splits.
    func testSwitchingViewsKeepsTheLinesBeingReadInACodeBlock() async throws {
        let around = (1...30).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        let code = (1...100).map { "let row\($0) = \($0);" }.joined(separator: "\n")
        let top = """
        const letters = (root, words) => {
          const walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT), spots = [], letter = document.createRange();
          let text = '';
          while (walk.nextNode()) {
            if (walk.currentNode.parentElement.closest('.vditor-ir__preview')) { continue; }
            spots.push([walk.currentNode, text.length]);
            text += walk.currentNode.data;
          }
          const at = text.indexOf(words), [node, start] = spots.find(([node, start]) => at >= start && at < start + node.length);
          letter.setStart(node, at - start);
          letter.setEnd(node, at - start + 1);
          return letter;
        };
        const vditor = window.__ouroEditor.vditor, side = vditor[vditor.currentMode].element;
        """
        model.setMode("sv")
        try await waitForMode("sv")
        model.bridge?.setMarkdown("\(around)\n\n```js\n\(code)\n```\n\n\(around)\n")
        try await Task.sleep(for: .milliseconds(400))
        let before = try await web.callAsyncJavaScript(top + """
        side.focus({ preventScroll: true });
        const cursor = letters(side, 'let row2 ');
        getSelection().collapse(cursor.startContainer, cursor.startOffset);
        side.scrollTop += letters(side, 'row61 ').getBoundingClientRect().top - 60;
        return letters(side, 'row61 ').getBoundingClientRect().top;
        """, contentWorld: .page) as? Double
        model.setMode("ir")
        try await waitForMode("ir")
        let start = try XCTUnwrap(before)
        for now in try await tops(for: 2500, top + "return letters(side, 'row61 ').getBoundingClientRect().top;") {
            XCTAssertEqual(now, start, accuracy: 25, "the line's height in the window")
        }
    }

    private func waitForMode(_ mode: String) async throws {
        for _ in 0..<100 {
            let ready = try? await web.evaluateJavaScript("window.__ouroEditor.vditor.currentMode === '\(mode)'")
            if ready as? Bool == true, model.isReady { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("the \(mode) view never came")
    }

    /// How far down the window a letter is. Vditor splits the text at the cursor, so it can be in the next piece.
    /// Ask for a line's second letter: WebKit on a Mac counts the end of the line above as part of the first one.
    private let letterAt = """
    const letterAt = (node, offset) => {
      while (offset >= node.length && node.nextSibling) { offset -= node.length; node = node.nextSibling; }
      const letter = document.createRange();
      letter.setStart(node, offset);
      letter.setEnd(node, offset + 1);
      return letter.getBoundingClientRect().top;
    };

    """

    /// The highest and lowest that `read` returned, a frame apart, so a line that jumps and comes back is seen too.
    private func tops(for milliseconds: Int, _ read: String) async throws -> [Double] {
        let all = try await web.callAsyncJavaScript(letterAt + """
        const read = () => { \(read) }, tops = [], until = performance.now() + \(milliseconds);
        while (performance.now() < until) {
          tops.push(read());
          await new Promise((done) => setTimeout(done, 16));
        }
        return [Math.min(...tops), Math.max(...tops)];
        """, contentWorld: .page) as? [Double]
        return try XCTUnwrap(all)
    }

    /// ourostack/ouro-md#387: once anything was edited, Vditor's own Backspace still joined the paragraph to the one above.
    func testDeletingSelectedWordsAfterAnEditTakesOnlyThem() async throws {
        for (words, expected) in [("First", "Title.\n\n line.\n\nMore below.\n\nLast wordsX"),
                                  ("irst", "Title.\n\nF line.\n\nMore below.\n\nLast wordsX"),
                                  ("line", "Title.\n\nFirst .\n\nMore below.\n\nLast wordsX"),
                                  ("line.\n\nMore", "Title.\n\nFirst  below.\n\nLast wordsX")] {
            try await loadAndEdit()
            let now = try await inSource("""
            select(words);
            if (side.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, cancelable: true, key: 'Backspace', code: 'Backspace' }))) {
              document.execCommand('delete');
            }
            await settle();
            return window.__ouroEditor.getValue().trimEnd();
            """, ["words": words])
            XCTAssertEqual(now, expected, "Delete over \(words.debugDescription)")
        }
    }

    func testDeletingDownToABlockLeavesTheBlockAlone() async throws {
        for block in ["```js\nx\n```", "- a\n- b", "> a\n> b", "$$\nx\n$$"] {
            model.bridge?.setMarkdown("Title.\n\nPara one.\n\n\(block)\n\nLast.\n")
            try await Task.sleep(for: .milliseconds(300))
            let now = try await inSource("""
            select('Para one.\\n\\n');
            side.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, cancelable: true, key: 'Backspace', code: 'Backspace' }));
            await settle();
            return window.__ouroEditor.getValue().trimEnd();
            """)
            XCTAssertEqual(now, "Title.\n\n\(block)\n\nLast.")
        }
    }

    func testDraggingWordsKeepsEveryLineEnd() async throws {
        for (words, onto, after, expected) in [
            ("First", "More below.", 4, "Title.\n\nline.\n\nMore First below.\n\nLast wordsX"),
            ("More", "First line.", 5, "Title.\n\nFirst More line.\n\nbelow.\n\nLast wordsX"),
            ("line", "Title.", 5, "Title line.\n\nFirst.\n\nMore below.\n\nLast wordsX"),
            ("First", "line.", 0, "Title.\n\nFirst line.\n\nMore below.\n\nLast wordsX")
        ] {
            try await loadAndEdit()
            let now = try await drag(words, onto: onto, after: after)
            XCTAssertEqual(now, expected, "dragging \(words) into \(onto)")
        }
    }

    /// ourostack/ouro-md#502: a word selected with Option-Shift-Right was copied when dragged, because WebKit gives the drop the
    /// modifiers of the last key press the page saw. Whether Option is down during the drag shows in what the drag allows.
    func testDraggingCopiesOnlyWhileOptionIsHeld() async throws {
        let moved = "Title.\n\nline.\n\nMore First below.\n\nLast wordsX"
        let copied = "Title.\n\nFirst line.\n\nMore First below.\n\nLast wordsX"
        for (lastKeyHadOption, allowed, expected) in [(true, "all", moved), (false, "copy", copied), (true, "copy", copied)] {
            try await loadAndEdit()
            let now = try await drag("First", onto: "More below.", after: 4, altKey: lastKeyHadOption, allowed: allowed)
            XCTAssertEqual(now, expected, "altKey \(lastKeyHadOption), the drag allows \(allowed)")
        }
    }

    /// A page can't read another window's `application/editor`, so a drop without it is what one from another window or app looks like.
    func testTextDroppedFromElsewhereLeavesTheSelectionAlone() async throws {
        for (dropped, html, expected) in [("Boats", nil, "More Boats below."), ("**a_b**\n\nTwo", nil, "More**a_b**\n\nTwo below."),
                                          ("one two", "<b>one </b>two", "More**one** two below.")] {
            try await loadAndEdit()
            let now = try await drag("First", onto: "More below.", after: 4, dropped: dropped, html: html, fromHere: false)
            XCTAssertEqual(now, "Title.\n\nFirst line.\n\n\(expected)\n\nLast wordsX")
        }
    }

    func testDraggedSourceTextLeavesTheWindowAsItsExactMarkdown() async throws {
        try await loadAndEdit()
        let carried = try await inSource("""
        select('line.\\n\\nMore');
        const data = new DataTransfer();
        data.setData('text/html', 'line.<br><br>More');
        side.firstElementChild.dispatchEvent(new DragEvent('dragstart', { bubbles: true, dataTransfer: data }));
        return data.getData('text/plain') + '|' + data.getData('text/html');
        """)
        XCTAssertEqual(carried, "line.\n\nMore|")
    }

    func testUndoRightAfterADragTakesBackTheDragAlone() async throws {
        try await loadAndEdit()
        let states = try await drag("First", onto: "More below.", after: 4, typingFirst: true, then: """
        const read = () => window.__ouroEditor.getValue().trimEnd(), seen = [read()];
        for (const step of ['undo', 'undo', 'redo', 'redo']) { window.ouro[step](); seen.push(read()); }
        return seen.join('|');
        """)
        let opened = "Title.\n\nFirst line.\n\nMore below.\n\nLast wordsX", typed = opened + "Y"
        let dragged = "Title.\n\nline.\n\nMore First below.\n\nLast wordsXY"
        XCTAssertEqual(states, [dragged, typed, opened, typed, dragged].joined(separator: "|"))
    }

    /// Drops `dropped`, or the selected `words`, `after` letters into `onto`.
    private func drag(_ words: String, onto: String, after: Int, altKey: Bool = false, allowed: String = "all", dropped: String? = nil,
                      html: String? = nil, fromHere: Bool = true, typingFirst: Bool = false,
                      then: String = "await settle(); return window.__ouroEditor.getValue().trimEnd();") async throws -> String? {
        try await inSource("""
        if (typingFirst) {
          getSelection().collapse(...place(side.textContent.trimEnd().length));
          document.execCommand('insertText', false, 'Y');
        }
        const [node, at] = place(side.textContent.indexOf(onto) + after), spot = document.createRange();
        spot.setStart(node, at); spot.setEnd(node, at);
        const box = spot.getClientRects()[0] || spot.getBoundingClientRect(), data = new DataTransfer();
        if (fromHere) { data.setData('application/editor', '1'); }
        if (html) { data.setData('text/html', html); }
        data.setData('text/plain', dropped);
        Object.defineProperty(data, 'effectAllowed', { value: allowed });
        select(words);
        const drop = new DragEvent('drop', { bubbles: true, cancelable: true, dataTransfer: data,
                                             altKey, clientX: box.left, clientY: box.top + box.height / 2 });
        node.parentElement.dispatchEvent(drop);
        \(then)
        """, ["words": words, "onto": onto, "after": after, "altKey": altKey, "allowed": allowed, "dropped": dropped ?? words,
              "html": html ?? "", "fromHere": fromHere, "typingFirst": typingFirst])
    }

    private func loadAndEdit() async throws {
        model.bridge?.setMarkdown("Title.\n\nFirst line.\n\nMore below.\n\nLast words\n")
        try await Task.sleep(for: .milliseconds(300))
        let edited = try await inSource("""
        getSelection().collapse(...place(side.textContent.indexOf('Last words') + 10));
        document.execCommand('insertText', false, 'X');
        await settle();
        return window.__ouroEditor.getValue().trimEnd();
        """)
        XCTAssertEqual(edited, "Title.\n\nFirst line.\n\nMore below.\n\nLast wordsX")
    }

    private func inSource(_ body: String, _ arguments: [String: Any] = [:]) async throws -> String? {
        try await web.callAsyncJavaScript("""
        const side = document.querySelector('.vditor-sv'), settle = () => new Promise(done => setTimeout(done, 900));
        const place = (at, end = true) => {
          const walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
          while (walk.nextNode()) {
            const length = walk.currentNode.data.length;
            if (end ? at <= length : at < length) { return [walk.currentNode, at]; }
            at -= length;
          }
        };
        const select = words => {
          const from = side.textContent.indexOf(words);
          getSelection().setBaseAndExtent(...place(from, false), ...place(from + words.length));
        };
        side.focus({ preventScroll: true });
        \(body)
        """, arguments: arguments, contentWorld: .page) as? String
    }
}
