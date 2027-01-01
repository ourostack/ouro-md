import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

@MainActor
final class PasteCaretVisibilityTests: XCTestCase {
    private enum Pasted { case lines, table, code, plainText }

    func testLongPasteAndRedoInSourceMode() async throws {
        try await checkPasteAndRedo(mode: "sv", .lines)
    }

    func testPastedTableAndRedoInSourceMode() async throws {
        try await checkPasteAndRedo(mode: "sv", .table)
    }

    func testPastedCodeAndRedoInSourceMode() async throws {
        try await checkPasteAndRedo(mode: "sv", .code)
    }

    func testLongPlainTextPasteAndRedoInSourceMode() async throws {
        try await checkPasteAndRedo(mode: "sv", .plainText)
    }

    func testLongPasteAndRedoInNormalMode() async throws {
        try await checkPasteAndRedo(mode: "ir", .lines)
    }

    func testPastedTableAndRedoInNormalMode() async throws {
        try await checkPasteAndRedo(mode: "ir", .table)
    }

    func testPastedCodeAndRedoInNormalMode() async throws {
        try await checkPasteAndRedo(mode: "ir", .code)
    }

    func testLongPlainTextPasteAndRedoInNormalMode() async throws {
        try await checkPasteAndRedo(mode: "ir", .plainText)
    }

    func testTypingAfterAPastedTableOrRuleGoesBelowIt() async throws {
        for (pasted, found, end) in [("| Boat |\n| --- |\n| zebra |", "zebra", "|"), ("* * *", "\\n---\\n", "---")] {
            let (_, web, close) = try await editor(mode: "ir", text: "Before.\n\nAfter.\n")
            defer { close() }
            try await select("Before.", in: web, words: false)
            try pasteboard(pasted)
            XCTAssertTrue(NSApp.sendAction(#selector(NSText.paste(_:)), to: web, from: nil))
            try await waitForText(web, found, present: true)
            try await waitForCaretInEditor(web)
            _ = try await web.evaluateJavaScript("document.execCommand('insertText', false, 'walrus'); 1")
            try await waitForText(web, "walrus", present: true)
            let typed = try await value(of: web)
            XCTAssertTrue(typed.hasPrefix("Before.\n"), typed)
            XCTAssertTrue(typed.hasSuffix("\(end)\n\nwalrus\n\nAfter.\n"), typed)
        }
    }

    func testPasteAsPlainTextKeepsItsLinesAndTheirPlace() async throws {
        for mode in ["ir", "sv"] {
            let start = mode == "ir" ? "Boat harbour\n\nAfter.\n" : "Boat\n\nAfter.\n"
            let (model, web, close) = try await editor(mode: mode, text: start)
            defer { close() }
            try await select("Boat", in: web, words: false)
            try pasteboard(mode == "ir" ? "one\ntwo\n\nzebra" : "\none\ntwo\n\nzebra")
            model.pasteAsPlainText()
            try await waitForText(web, present: true)
            let text = try await value(of: web).replacingOccurrences(of: "\n\n harbour", with: "\n\nharbour")
            XCTAssertEqual(text.trimmingCharacters(in: .newlines),
                           mode == "ir" ? "Boat\n\none\ntwo\n\nzebra\n\nharbour\n\nAfter." : "Boat\none\ntwo\n\nzebra\n\nAfter.", mode)
        }
    }

    func testPasteAsPlainTextKeepsTheLineEndsAroundIt() async throws {
        let (model, web, close) = try await editor(mode: "ir", text: "leftright\n\nAfter.\n")
        defer { close() }
        try await select("left", in: web, words: false)
        try pasteboard("\n\nzebra\n\n")
        model.pasteAsPlainText()
        try await waitForText(web, present: true)
        let text = try await value(of: web)
        XCTAssertEqual(text, "left\n\nzebra\n\nright\n\nAfter.\n")
    }

    func testParagraphsPastedIntoALineStayWhereTheCursorIs() async throws {
        let boat = "leftBoatright\n\nAfter.\n"
        for (text, at, words, html, expected) in [
            (boat, "left", false, nil, "left\n\none\n\nzebra\n\nBoatright\n\nAfter.\n"),
            (boat, "Boat", true, nil, "left\n\none\n\nzebra\n\nright\n\nAfter.\n"),
            (boat, "left", false, "<p><b>one</b></p><p>zebra</p>", "left\n\n**one**\n\nzebra\n\nBoatright\n\nAfter.\n"),
            ("> leftBoat\n\nAfter.\n", "left", false, nil, "> left\n>\n> one\n>\n> zebra\n>\n> Boat\n\nAfter.\n"),
            ("Some **left words** here\n", "left", false, nil, "Some **left words**\n\none\n\nzebra\n\n here\n"),
            ("left![](image.png)\n\nAfter.\n", "left", false, nil, "left\n\none\n\nzebra\n\n![](image.png)\n\nAfter.\n"),
        ] as [(String, String, Bool, String?, String)] {
            let (_, web, close) = try await editor(mode: "ir", text: text)
            defer { close() }
            try await select(at, in: web, words: words)
            try pasteboard("one\n\nzebra")
            if let html { XCTAssertTrue(NSPasteboard.general.setString(html, forType: .html)) }
            XCTAssertTrue(NSApp.sendAction(#selector(NSText.paste(_:)), to: web, from: nil))
            try await waitForText(web, present: true)
            let pasted = try await value(of: web)
            XCTAssertEqual(pasted, expected)
        }
    }

    func testParagraphsPastedAtAQuotesStartGoAboveItsWords() async throws {
        let (_, web, close) = try await editor(mode: "ir", text: "> Boat\n\nAfter.\n")
        defer { close() }
        _ = try await web.evaluateJavaScript("""
        (() => {
          const root = window.__ouroEditor.vditor.ir.element;
          root.focus(); getSelection().collapse(root.querySelector('blockquote p').firstChild, 0);
          return 1;
        })()
        """)
        try pasteboard("one\n\nzebra")
        XCTAssertTrue(NSApp.sendAction(#selector(NSText.paste(_:)), to: web, from: nil))
        try await waitForText(web, present: true)
        let pasted = try await value(of: web)
        XCTAssertEqual(pasted, "> one\n>\n> zebra\n>\n> Boat\n\nAfter.\n")
    }

    func testPastingOnlyALineEndKeepsTheSelectedWords() async throws {
        let (_, web, close) = try await editor(mode: "ir", text: "leftBoatright\n\nAfter.\n")
        defer { close() }
        try await select("Boat", in: web, words: true)
        let kept = try await web.callAsyncJavaScript("""
        const clip = new DataTransfer();
        clip.setData('text/plain', '\\n');
        getSelection().anchorNode.parentElement.dispatchEvent(new ClipboardEvent('paste', { bubbles: true, cancelable: true, clipboardData: clip }));
        await new Promise(done => setTimeout(done, 100));
        return window.__ouroEditor.getValue();
        """, contentWorld: .page) as? String
        XCTAssertEqual(kept, "leftBoatright\n\nAfter.\n")
    }

    func testWordsPastedAfterARuleStayWords() async throws {
        for html in [nil, "<hr><p><b>zebra</b></p>"] {
            let (_, web, close) = try await editor(mode: "ir", text: "Before.\n\nAfter.\n")
            defer { close() }
            try await select("Before.", in: web, words: false)
            try pasteboard("---\n\nzebra")
            if let html { XCTAssertTrue(NSPasteboard.general.setString(html, forType: .html)) }
            XCTAssertTrue(NSApp.sendAction(#selector(NSText.paste(_:)), to: web, from: nil))
            try await waitForText(web, present: true)
            let lines = try await value(of: web).split(separator: "\n").map(String.init)
            XCTAssertEqual(lines, ["Before.", "---", html == nil ? "zebra" : "**zebra**", "After."])
        }
    }

    func testFrontMatterPastedAtTheTopStaysFrontMatter() async throws {
        let (_, web, close) = try await editor(mode: "ir", text: "After.\n")
        defer { close() }
        _ = try await web.evaluateJavaScript("""
        (() => {
          const root = window.__ouroEditor.vditor.ir.element;
          root.focus(); getSelection().collapse(root.querySelector('p').firstChild, 0);
          return 1;
        })()
        """)
        try pasteboard("---\ntitle: zebra\n---\n")
        XCTAssertTrue(NSApp.sendAction(#selector(NSText.paste(_:)), to: web, from: nil))
        try await waitForText(web, present: true)
        let pasted = try await value(of: web)
        XCTAssertTrue(pasted.hasPrefix("---\ntitle: zebra\n---\n"), pasted)
        XCTAssertTrue(pasted.hasSuffix("\n\nAfter.\n"), pasted)
    }

    func testAnAddressPastedAsPlainTextOverWordsReplacesThem() async throws {
        for mode in ["ir", "sv"] {
            let (model, web, close) = try await editor(mode: mode, text: "Before.\n\nBoat harbour\n\nAfter.\n")
            defer { close() }
            try await select("Boat ", in: web, words: true)
            try pasteboard("www.example.com/zebra\n")
            model.pasteAsPlainText()
            try await waitForText(web, present: true)
            let text = try await value(of: web)
            let lineEnd = mode == "ir" ? "\n\n" : "\n"
            XCTAssertEqual(text.trimmingCharacters(in: .newlines),
                           "Before.\n\nwww.example.com/zebra\(lineEnd)harbour\n\nAfter.", mode)
        }
    }

    func testTextAfterAListPastedIntoAListStaysBehindIt() async throws {
        for item in ["first", "second"] {
            let (_, web, close) = try await editor(mode: "ir", text: "* first\n* second\n")
            defer { close() }
            try await select(item, in: web, words: false)
            try pasteboard("* third\n* fourth\n\nzebra")
            XCTAssertTrue(NSApp.sendAction(#selector(NSText.paste(_:)), to: web, from: nil))
            try await waitForText(web, present: true)
            let words = try await value(of: web).split { !$0.isLetter }.map(String.init)
            XCTAssertEqual(words, item == "first" ? ["first", "third", "fourth", "zebra", "second"]
                                                  : ["first", "second", "third", "fourth", "zebra"])
        }
    }

    func testUndoingADeletionLeavesTheCursorBehindWhatCameBack() async throws {
        for mode in ["ir", "sv"] {
            let (_, web, close) = try await editor(mode: mode, text: "Boat harbour\n")
            defer { close() }
            // Let Vditor record its initial document/cursor snapshot before editing.
            try await Task.sleep(for: .seconds(1.2))
            try await select("Boat", in: web, words: false)
            for script in ["document.execCommand('insertText', false, 'zebra')", "document.execCommand('delete')", "window.ouro.undo()"] {
                _ = try await web.evaluateJavaScript("\(script); 1")
                // Separate these edits into undo groups (Vditor coalesces nearby changes).
                try await Task.sleep(for: .seconds(1.2))
            }
            _ = try await web.evaluateJavaScript("document.execCommand('insertText', false, 'walrus'); 1")
            try await waitForText(web, "walrus", present: true)
            let typed = try await value(of: web).trimmingCharacters(in: .newlines)
            XCTAssertEqual(typed, "Boatzebrawalrus harbour", mode)
        }
    }

    func testUndoReturnsToWhereThePasteWas() async throws {
        for mode in ["ir", "sv"] {
            let text = (1...40).map { "Paragraph \($0)." }.joined(separator: "\n\n") + "\n"
            let (_, web, close) = try await editor(mode: mode, text: text)
            defer { close() }
            // Vditor notes the opened document, and the cursor in it, 0.8 seconds after opening.
            _ = try await web.evaluateJavaScript("""
            (() => {
              const inner = window.__ouroEditor.vditor, root = inner[inner.currentMode].element;
              root.focus(); getSelection().collapse(root, 0);
              return 1;
            })()
            """)
            // Vditor records the opened document and initial cursor after this startup window.
            try await Task.sleep(for: .seconds(1.2))
            try await select("Paragraph 40.", in: web, words: false)
            try pasteboard("\n\nharbour\n\nzebra")
            XCTAssertTrue(NSApp.sendAction(#selector(NSText.paste(_:)), to: web, from: nil))
            try await waitForText(web, present: true)
            // Let the paste close its undo group before undoing it.
            try await Task.sleep(for: .seconds(1.2))
            _ = try await web.evaluateJavaScript("""
            (() => {
              const inner = window.__ouroEditor.vditor;
              document.scrollingElement.scrollTop = 0; inner[inner.currentMode].element.scrollTop = 0;
              window.ouro.undo();
              return 1;
            })()
            """)
            try await waitForText(web, present: false)
            var top = -1.0
            for _ in 0..<40 where !(52...620).contains(top) {
                try await Task.sleep(for: .milliseconds(50))
                top = try await web.evaluateJavaScript("getSelection().getRangeAt(0).getBoundingClientRect().top") as? Double ?? -1
            }
            XCTAssertTrue((52...620).contains(top), "\(mode): the window shows the cursor: \(top)")
            _ = try await web.evaluateJavaScript("document.execCommand('insertText', false, 'walrus'); 1")
            try await waitForText(web, "walrus", present: true)
            let typed = try await value(of: web).trimmingCharacters(in: .newlines)
            XCTAssertTrue(typed.hasSuffix("Paragraph 40.walrus"), "\(mode): \(typed.suffix(60))")
            XCTAssertTrue(typed.hasPrefix("Paragraph 1.\n"), "\(mode): \(typed.prefix(40))")
        }
    }

    private func pasteboard(_ text: String) throws {
        NSPasteboard.general.clearContents()
        XCTAssertTrue(NSPasteboard.general.setString(text, forType: .string))
    }

    private func value(of web: WKWebView) async throws -> String {
        let text = try await web.evaluateJavaScript("window.ouro.getValue()") as? String
        return try XCTUnwrap(text)
    }

    /// Selects the text, or puts the cursor right after it.
    private func select(_ text: String, in web: WKWebView, words: Bool) async throws {
        let found = try await web.evaluateJavaScript("""
        (() => {
          const inner = window.__ouroEditor.vditor, root = inner[inner.currentMode].element;
          const walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
          root.focus();
          while (walk.nextNode()) {
            const at = walk.currentNode.data.indexOf('\(text)');
            if (at < 0) { continue; }
            const end = at + \(text.count);
            getSelection().setBaseAndExtent(walk.currentNode, \(words) ? at : end, walk.currentNode, end);
            return true;
          }
          return false;
        })()
        """) as? Bool
        XCTAssertEqual(found, true)
    }

    private func waitForCaretInEditor(_ web: WKWebView) async throws {
        var ready = false
        for _ in 0..<40 {
            ready = try await web.evaluateJavaScript("(() => { const r = window.__ouroEditor.vditor[window.__ouroEditor.vditor.currentMode].element; const s = getSelection(); return s.isCollapsed && s.rangeCount > 0 && r.contains(s.focusNode); })()") as? Bool ?? false
            if ready { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(ready, "caret did not become observable in the editor")
    }

    private func editor(mode: String, text: String) async throws -> (AppModel, WKWebView, () -> Void) {
        let model = AppModel()
        model.setMode(mode)
        let host = NSHostingView(rootView: EditorWebView(model: model, headerInset: 52))
        let window = NonActivatingHeadlessHostWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                                                    styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        func webView(in view: NSView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap { webView(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        for _ in 0..<200 where !model.isReady { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(model.isReady)
        let web = try XCTUnwrap(webView(in: host))
        web.configuration.preferences.inactiveSchedulingPolicy = .none
        model.bridge?.setMarkdown(text)
        let last = try XCTUnwrap(text.split(separator: "\n").last)
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("window.__ouroEditor.getValue().includes('\(last)')") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(window.makeFirstResponder(web))
        return (model, web, { model.teardown(); window.close() })
    }

    private func checkPasteAndRedo(mode: String, _ pasted: Pasted) async throws {
        let text = (1...40).map { "Paragraph \($0)." }.joined(separator: "\n\n") + "\n"
        let (model, web, close) = try await editor(mode: mode, text: text)
        defer { close() }
        _ = try await web.evaluateJavaScript("""
        (() => {
          const inner = window.__ouroEditor.vditor, root = inner[inner.currentMode].element;
          root.focus(); getSelection().selectAllChildren(root); getSelection().collapseToEnd();
          return 1;
        })()
        """)
        try await waitForCaretInEditor(web)
        // Code taller than the window scrolls inside its own box in the preview. Vditor asks for the window's
        // outer height, which this test's window gives as 0.
        if pasted == .code {
            _ = try await web.evaluateJavaScript("Object.defineProperty(window, 'outerHeight', { value: innerHeight }); 1")
        }
        let harbours = (1...(pasted == .code ? 90 : 30)).map { "Harbour \($0)" }
        let paste = switch pasted {
        case .lines: "\n\n" + (harbours + ["zebra"]).joined(separator: "\n\n")
        case .table: "\n\n| Boat | Place |\n| --- | --- |\n" + (harbours + ["zebra"]).map { "| Boat | \($0) |" }.joined(separator: "\n")
        case .code: "\n\n```\n" + (harbours + ["zebra"]).joined(separator: "\n") + "\n```"
        case .plainText: (harbours + ["zebra"]).joined(separator: "\n\n")
        }
        try pasteboard(paste)
        if pasted == .plainText {
            model.pasteAsPlainText()
        } else {
            XCTAssertTrue(NSApp.sendAction(#selector(NSText.paste(_:)), to: web, from: nil))
        }
        try await waitForText(web, present: true)
        // The view can look right before the preview redraws and code highlighting changes its height, and assertVisible
        // passes on the first look that is right. This also lets the paste close its undo step.
        try await Task.sleep(for: .seconds(1.6))
        try await assertVisible(web, mode: mode, action: "paste", inTallCode: pasted == .code)

        _ = try await web.evaluateJavaScript("window.ouro.undo(); 1")
        try await waitForText(web, present: false)
        _ = try await web.evaluateJavaScript("window.ouro.redo(); 1")
        try await waitForText(web, present: true)
        // As after the paste: until it redraws, the preview still shows the text from before the undo.
        try await Task.sleep(for: .seconds(1.6))
        try await assertVisible(web, mode: mode, action: "redo", inTallCode: pasted == .code)
    }

    private func waitForText(_ web: WKWebView, _ text: String = "zebra", present: Bool) async throws {
        var found = !present
        for _ in 0..<100 {
            found = try await web.evaluateJavaScript("window.__ouroEditor.getValue().includes('\(text)')") as? Bool ?? false
            if found == present { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(found, present)
    }

    private func assertVisible(_ web: WKWebView, mode: String, action: String, inTallCode: Bool = false) async throws {
        let script = """
        (() => {
          const inner = window.__ouroEditor.vditor, root = inner[inner.currentMode].element;
          const sel = getSelection();
          let caret = sel.rangeCount && sel.getRangeAt(0).getBoundingClientRect();
          if (caret && !caret.height) {
            // WebKit gives a caret on an empty line no size, so measure its paragraph, or the words just above it.
            const walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT), above = document.createRange();
            while (walk.nextNode()) if (walk.currentNode.data.includes('zebra')) above.selectNodeContents(walk.currentNode);
            caret = Array.from(above.getClientRects()).pop();
            const at = sel.focusNode && (sel.focusNode.nodeType === 1 ? sel.focusNode : sel.focusNode.parentElement);
            const line = at && at !== root && root.contains(at) && at.closest('p');
            if (line && !line.textContent.trim() && line.offsetHeight) caret = line.getBoundingClientRect();
          }
          const side = inner.currentMode === 'sv' ? root : document.scrollingElement;
          const bounds = inner.currentMode === 'sv' ? side.getBoundingClientRect() : { top: 0, bottom: innerHeight };
          const header = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--ouro-header-inset')) || 0;
          const rest = document.createRange();
          if (sel.focusNode && root.contains(sel.focusNode)) {
            rest.selectNodeContents(root); rest.setStart(sel.focusNode, sel.focusOffset);
          }
          const preview = document.querySelector('.vditor-preview');
          const walk = preview && document.createTreeWalker(preview, NodeFilter.SHOW_TEXT);
          let last;
          if (walk) while (walk.nextNode()) if (walk.currentNode.data.includes('zebra')) last = walk.currentNode;
          const line = document.createRange();
          if (last) {
            const at = last.data.lastIndexOf('zebra');
            line.setStart(last, at); line.setEnd(last, at + 5);
          }
          const rect = last && line.getBoundingClientRect(), shown = preview && preview.getBoundingClientRect();
          const box = last && last.parentElement.closest('pre > code'), code = box && box.getBoundingClientRect();
          return {
            caret: !!caret && caret.height > 0 && sel.isCollapsed && root.contains(sel.focusNode) &&
              caret.top >= Math.max(header, bounds.top) - 1 && caret.bottom <= Math.min(innerHeight, bounds.bottom) + 1,
            atEnd: !!sel.focusNode && root.contains(sel.focusNode) && !/[^\\s\\u200b`]/.test(rest.toString()),
            preview: !!rect && rect.height > 0 && rect.top >= shown.top && rect.bottom <= shown.bottom + 1 &&
              (\(inTallCode) ? !!code && box.scrollHeight > box.clientHeight + 1 : true) &&
              (!code || (rect.top >= code.top - 1 && rect.bottom <= code.bottom + 1))
          };
        })()
        """
        var result: [String: Bool] = [:]
        for _ in 0..<40 {
            result = try await web.evaluateJavaScript(script) as? [String: Bool] ?? [:]
            if result["caret"] == true && result["atEnd"] == true && (mode != "sv" || result["preview"] == true) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(result["caret"], true, "\(action): caret is visible: \(result)")
        XCTAssertEqual(result["atEnd"], true, "\(action): caret follows the pasted text: \(result)")
        if mode == "sv" { XCTAssertEqual(result["preview"], true, "\(action): preview shows the end: \(result)") }
    }
}
