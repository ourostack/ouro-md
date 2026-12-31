import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// ourostack/ouro-md#359 and #361
@MainActor
final class PasteTableAndFormattingTests: XCTestCase {
    private var file: URL!
    private var model: AppModel!
    private var window: NSWindow!
    private var web: WKWebView!

    override func setUp() async throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("paste-\(UUID().uuidString).md")
        try "Ready.\n".write(to: file, atomically: true, encoding: .utf8)
        model = AppModel()
        model.autoSaveEnabled = false
        model.setMode("ir")
        let host = NSHostingView(rootView: EditorWebView(model: model))
        window = NonActivatingHeadlessHostWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                                 styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        func editor(in view: NSView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        for _ in 0..<200 where !model.isReady { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(model.isReady)
        web = try XCTUnwrap(editor(in: host))
        model.loadInitialFile(file.path)
        for _ in 0..<200 {
            let text = try await web.evaluateJavaScript("document.querySelector('.vditor-ir .vditor-reset')?.textContent ?? ''") as? String
            if text?.contains("Ready.") == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out waiting for the initial document")
    }

    override func tearDown() async throws {
        model.teardown()
        window.close()
        try? FileManager.default.removeItem(at: file)
    }

    private func paste(_ plain: String, html: String? = nil, in markdown: String,
                       at target: String, after: Int = 0, selecting: Int = 0,
                       replacingDocument: Bool = true) async throws -> String {
        if replacingDocument { model.bridge?.setMarkdown(markdown + "\n") }
        let result = try await web.callAsyncJavaScript("""
        const page = document.querySelector(window.__ouroEditor.vditor.currentMode === 'sv' ? '.vditor-sv' : '.vditor-ir .vditor-reset');
        const pause = ms => new Promise(done => setTimeout(done, ms));
        let node;
        for (let i = 0; i < 100 && !node; i++) {
          const walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
          while (walk.nextNode()) if (walk.currentNode.data.includes(target)) { node = walk.currentNode; break; }
          if (!node) await pause(20);
        }
        if (!node) throw new Error('Paste target not found: ' + target);
        page.focus();
        const offset = node.data.indexOf(target) + after;
        getSelection().setBaseAndExtent(node, offset, node, offset + selecting);
        const data = new DataTransfer();
        data.setData('text/plain', plain);
        if (html) data.setData('text/html', html);
        node.parentElement.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
        await pause(300);
        return window.ouro.getValue();
        """, arguments: ["plain": plain, "html": html ?? NSNull(), "target": target,
                           "after": after, "selecting": selecting], contentWorld: .page)
        return (result as? String ?? "").trimmingCharacters(in: .newlines)
    }

    /// ourostack/ouro-md#409
    func testAFileThatStartsWithARuleKeepsItsText() async throws {
        let markdown = "---\n\nBoat harbour here\n\nAfter"
        try (markdown + "\n").write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(model.loadInitialFile(file.path))
        let edited = try await paste("x", in: markdown, at: "harbour", replacingDocument: false)
        XCTAssertEqual(edited, "---\n\nBoat xharbour here\n\nAfter")

        // Going to Source mode and back builds the editor again, from the text.
        for mode in ["sv", "ir"] {
            model.setMode(mode)
            let drawn = try await web.callAsyncJavaScript("""
            for (let i = 0; i < 200; i++) {
              const page = document.querySelector(mode === 'sv' ? '.vditor-preview .vditor-reset' : '.vditor-ir .vditor-reset');
              if (page && page.textContent.includes('Boat xharbour here')) {
                return !!page.querySelector('hr') && !page.querySelector('.vditor-yml-front-matter,[data-type="yaml-front-matter"]');
              }
              await new Promise(done => setTimeout(done, 20));
            }
            return null;
            """, arguments: ["mode": mode], contentWorld: .page) as? Bool
            XCTAssertEqual(drawn, true, mode)
            let kept = try await web.evaluateJavaScript("window.ouro.getValue()") as? String
            XCTAssertEqual(kept?.trimmingCharacters(in: .newlines), edited, mode)
        }
    }

    /// The editor draws the whole page again when a link's address is edited.
    func testAnOpeningRuleStaysOneWhenALinksAddressIsEdited() async throws {
        let markdown = "---\n\n````text\n---\n````\n\nBoat harbour here\n\n[id]: https://example.com/a"
        _ = try await paste("x", in: markdown, at: "harbour")
        let edited = try await web.callAsyncJavaScript("""
        const walk = document.createTreeWalker(document.querySelector('.vditor-ir .vditor-reset'), NodeFilter.SHOW_TEXT);
        while (walk.nextNode()) {
          const at = walk.currentNode.data.indexOf('example.com/a');
          if (at < 0) continue;
          getSelection().collapse(walk.currentNode, at + 'example.com/a'.length);
          document.execCommand('insertText', false, 'b');
          await new Promise(done => setTimeout(done, 1200));
          return window.ouro.getValue();
        }
        return null;
        """, contentWorld: .page) as? String
        let text = try XCTUnwrap(edited)
        XCTAssertTrue(text.hasPrefix("---\n\n````text\n---\n````\n\nBoat xharbour here\n"), text)
        XCTAssertTrue(text.contains("[id]: https://example.com/ab"), text)
    }

    func testTwoRulesDoNotBecomeProperties() async throws {
        let edited = try await paste("x", in: "***\n\nBoat harbour here\n\n***\n\nAfter", at: "harbour")
        XCTAssertEqual(edited, "***\n\nBoat xharbour here\n\n---\n\nAfter")
    }

    func testPropertiesAtTheTopStayProperties() async throws {
        // Properties can hold a code block, or a name that starts like one.
        for more in ["", "~~~notes: Calm\n", "steps: |\n  ```js\n  go\n  ```\n"] {
            let edited = try await paste("x", in: "---\ntitle: Boat\n\(more)---\n\nHarbour here", at: "Harbour")
            XCTAssertEqual(edited, "---\ntitle: Boat\n\(more)---\nxHarbour here")
        }
    }

    private let table = "| Boat | Colour |\n| --- | --- |\n| Swift | Green |"

    private func cells(_ markdown: String) -> [String] {
        markdown.split(whereSeparator: { "|\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("-") }
    }

    func testMultilineTextStaysInTheTableCell() async throws {
        let two = try await paste("one\ntwo", in: table, at: "Green")
        XCTAssertEqual(cells(two), ["Boat", "Colour", "Swift", "one<br />twoGreen"])
        let three = try await paste("one\r\ntwo\r\nthree", in: table, at: "Green", selecting: 5)
        XCTAssertEqual(cells(three), ["Boat", "Colour", "Swift", "one<br />two<br />three"])
        let end = try await paste("one\ntwo", in: table, at: "Swift", after: 5)
        XCTAssertEqual(cells(end), ["Boat", "Colour", "Swiftone<br />two", "Green"])
        let copied = try await paste("one\ntwo\n", html: "<p>one</p><p>two</p>", in: table, at: "Green")
        XCTAssertEqual(cells(copied), ["Boat", "Colour", "Swift", "one<br />twoGreen"], "copied from a web page, with a line end after it")
    }

    func testLeadingTabsStayInBodyAndHeaderCells() async throws {
        for (text, inserted) in [("\tone", "one"), ("\tone\n\ttwo", "one<br />two")] {
            for (target, index) in [("Green", 3), ("Colour", 1)] {
                for (after, selecting) in [(0, 0), (target.count, 0), (0, target.count)] {
                    let pasted = try await paste(text, in: table, at: target, after: after, selecting: selecting)
                    var expected = ["Boat", "Colour", "Swift", "Green"]
                    expected[index] = selecting > 0 ? inserted : (after > 0 ? target + inserted : inserted + target)
                    XCTAssertEqual(cells(pasted), expected, "\(text.debugDescription) at \(target), after \(after), selecting \(selecting)")
                }
            }
        }
    }

    func testLeadingTabPasteCanBeUndoneAndRedone() async throws {
        model.bridge?.setMarkdown(table + "\n")
        try await Task.sleep(for: .milliseconds(300))
        _ = try await web.evaluateJavaScript("""
        const editor = window.__ouroEditor.vditor;
        editor.undo.clearStack(editor); editor.undo.addToUndoStack(editor); 1
        """)
        let pasted = try await paste("\tone\n\ttwo", in: table, at: "Green", replacingDocument: false)
        XCTAssertEqual(cells(pasted), ["Boat", "Colour", "Swift", "one<br />twoGreen"])
        try await Task.sleep(for: .seconds(1.2))
        _ = try await web.evaluateJavaScript("window.ouro.undo(); 1")
        try await Task.sleep(for: .milliseconds(300))
        let undone = try await web.evaluateJavaScript("window.ouro.getValue()") as? String
        XCTAssertEqual(cells(undone ?? ""), ["Boat", "Colour", "Swift", "Green"])
        _ = try await web.evaluateJavaScript("window.ouro.redo(); 1")
        try await Task.sleep(for: .milliseconds(300))
        let redone = try await web.evaluateJavaScript("window.ouro.getValue()") as? String
        XCTAssertEqual(cells(redone ?? ""), cells(pasted))
    }

    func testLeadingTabsWithHTMLKeepTextButNotListsInTheCell() async throws {
        let text = try await paste("\tone\n\ttwo", html: "<p><span>\t</span>one</p><p><span>\t</span>two</p>", in: table, at: "Green")
        XCTAssertEqual(cells(text), ["Boat", "Colour", "Swift", "one<br />twoGreen"])
        let list = try await paste("\tone\n\ttwo", html: "<ul><li>one</li><li>two</li></ul>", in: table, at: "Green")
        XCTAssertEqual(cells(list), ["Boat", "Colour", "Swift", "Green", "* one", "* two"])
    }

    func testLeadingTabOutsideATableStillPastesAsABlock() async throws {
        for text in ["\tone", "\tone\n\ttwo"] {
            let pasted = try await paste(text, in: "Before", at: "Before", after: 6)
            XCTAssertEqual(pasted, "Before\n\n" + text.replacingOccurrences(of: "\t", with: ""))
        }
    }

    func testLinesInATableCellKeepTheirFormattingAndBars() async throws {
        let rich = try await paste("one\n\ntwo", html: "<p><a href=\"https://e.com\">one</a></p><p><img src=\"https://e.com/a.png\" alt=\"cat\"></p><p><b>two</b></p>",
                                   in: table, at: "Green")
        XCTAssertEqual(cells(rich), ["Boat", "Colour", "Swift", "[one](https://e.com)<br />![cat](https://e.com/a.png)<br />**two**Green"])
        // Lute drops the space in front of an escaped bar.
        let bars = try await paste("a | b\nc", in: table, at: "Swift", after: 5)
        XCTAssertTrue(bars.contains("| Swifta\\| b<br />c | Green "), bars)
        let indented = try await paste("if x:\n    go", in: table, at: "Green")
        XCTAssertEqual(cells(indented), ["Boat", "Colour", "Swift", "if x:<br />goGreen"])
    }

    func testLinesPastedIntoFormattedTextStayInItsCell() async throws {
        let bold = table.replacingOccurrences(of: "Green", with: "**Green**")
        let paragraphs = try await paste("one\n\ntwo", html: "<p>one</p><p>two</p>", in: bold, at: "Green", after: 2)
        XCTAssertEqual(cells(paragraphs), ["Boat", "Colour", "Swift", "**Grone<br />twoeen**"])
        let link = try await paste("one\ntwo", in: table.replacingOccurrences(of: "Green", with: "[Green](https://e.com)"), at: "Green", after: 5)
        XCTAssertEqual(cells(link), ["Boat", "Colour", "Swift", "[Greenone<br />two](https://e.com)"])
        let spaced = try await paste("one\ntwo ", in: bold, at: "Green", after: 5)
        XCTAssertEqual(cells(spaced), ["Boat", "Colour", "Swift", "**Greenone<br />two**"], "a space there would show the stars")
        let code = try await paste("`foo\nbar`\nbaz", in: table, at: "Green")
        XCTAssertEqual(cells(code), ["Boat", "Colour", "Swift", "`foo bar`<br />bazGreen"])
    }

    func testBackticksInPastedLinesDoNotJoinThem() async throws {
        let commands = try await paste("a`b\n\nc`d", html: "<p><code>a`b</code></p><p><code>c`d</code></p>", in: table, at: "Green")
        XCTAssertEqual(cells(commands), ["Boat", "Colour", "Swift", "``a`b``<br />``c`d``Green"])
        let letters = try await paste("a ` b\n\nc ` d", in: table, at: "Green")
        XCTAssertTrue(letters.contains("a ` b\n\nc ` d"), letters)
        let stray = try await paste("the ` key\n\nrun `ls` now", in: table, at: "Green")
        XCTAssertTrue(stray.contains("the ` key\n\nrun `ls` now"), stray)
    }

    func testLinesInATableCellKeepTheirOuterSpacesAndLinkAddresses() async throws {
        let behind = try await paste("one\ntwo ", html: "<p>one</p><p>two </p>", in: table, at: "Green")
        XCTAssertEqual(cells(behind), ["Boat", "Colour", "Swift", "one<br />two Green"])
        let ahead = try await paste(" one\ntwo", in: table, at: "Swift", after: 5)
        XCTAssertEqual(cells(ahead), ["Boat", "Colour", "Swift one<br />two", "Green"])
        let link = try await paste("one\ntwo", html: "<p><a title=\"t\" href=\"https://e.com/?q=(a|b)\">one</a></p><p>two</p>", in: table, at: "Green")
        XCTAssertEqual(cells(link), ["Boat", "Colour", "Swift", "[one](https://e.com/?q=(a%7Cb) \"t\")<br />twoGreen"])
    }

    func testWhatACellCannotHoldGoesBelowTheTable() async throws {
        let kept = ["Boat", "Colour", "Swift", "Green"]
        let grid = try await paste("| a | b |\n| --- | --- |\n| 1 | 2 |", in: table, at: "Green")
        XCTAssertEqual(cells(grid), kept + ["a", "b", "1", "2"])
        let code = try await paste("```\nlet a = 1\nlet b = 2\n```", in: table, at: "Green")
        XCTAssertEqual(cells(code), kept + ["```", "let a = 1", "let b = 2", "```"])
        let list = try await paste("one\ntwo", html: "<ul><li>one</li><li><b>two</b></li></ul>", in: table, at: "Green")
        XCTAssertEqual(cells(list), kept + ["* one", "* **two**"])
    }

    /// ourostack/ouro-md#418
    func testABarInATableCellKeepsItsSpaceAfterSwitchingModes() async throws {
        let firstRow = #"| a \| b | c |"#
        let markdown = "\(firstRow)\n| --- | --- |\n| d | e |"
        model.bridge?.setMarkdown(markdown + "\n")

        for _ in 0..<100 {
            let value = try await web.evaluateJavaScript("window.ouro.getValue()") as? String ?? ""
            if value.contains(firstRow) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let opened = try await web.evaluateJavaScript("window.ouro.getValue()") as? String ?? ""
        XCTAssertTrue(opened.contains(firstRow), opened)

        for mode in ["sv", "ir"] {
            model.setMode(mode)
            var value: String?
            for _ in 0..<100 {
                value = try await web.evaluateJavaScript("""
                window.__ouroEditor && window.__ouroEditor.vditor.currentMode === "\(mode)" ? window.ouro.getValue() : null
                """) as? String
                if value != nil { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let switched = try XCTUnwrap(value, "never got to \(mode)")
            XCTAssertTrue(switched.contains(firstRow), mode)
        }
    }

    /// ourostack/ouro-md#371
    func testABarStaysInItsTableCell() async throws {
        let grid = "| a | b |\n| --- | --- |\n| Green | last |"
        for (plain, html, cell) in [("p | q", nil, #"p \| q"#), ("`p | q`", nil, #"`p \| q`"#),
                                    ("p | q", "<p><code>p | q</code></p>", #"`p \| q`"#),
                                    ("one x|y\ntwo", "<p>one <code>x|y</code></p><p>two</p>", #"one `x\|y`<br />two"#)] as [(String, String?, String)] {
            let pasted = try await paste(plain, html: html, in: grid, at: "Green")
            XCTAssertTrue(pasted.contains("| \(cell)Green | last |"), pasted)
        }
        let coded = "| a | b | c |\n| --- | --- | --- |\n| `x \\| y` | m \\| n | last |\n\nBelow."
        for (target, after) in [("last", "!last |"), ("Below", "| last |\n\n!Below.")] {
            let typed = try await paste("!", in: coded, at: target)
            XCTAssertTrue(typed.contains(#"| `x \| y` | m \| n | "#) && typed.contains(after), typed)
        }
        let web = try await paste("d | e", html: "<table><tr><th>a</th></tr><tr><td><span>d | e</span></td></tr></table>", in: "First.", at: "First.", after: 6)
        XCTAssertTrue(web.contains(#"| d \| e |"#), web)
        for (cell, kept) in [("<a href=\"https://e.com/?a|b\">x</a>", #"[x](https://e.com/?a\|b)"#),
                             ("<a href=\"https://e.com\" title=\"p | q\">x</a>", #"[x](https://e.com "p \| q")"#),
                             ("<img src=\"https://e.com/a.png\" alt=\"p | q\">", #"![p \| q](https://e.com/a.png)"#),
                             (#"a \| b"#, #"a\\\| b"#), ("<b>k </b>v", "**k** v"),
                             ("see <a href=\"https://e.com\">x</a> or <code>y</code> now", "see [x](https://e.com) or `y` now"),
                             ("<b>a&nbsp;</b>v <ins>w</ins> x", "**a** v w x")] {
            let page = "<table><tr><th>a</th><th>b</th></tr><tr><td>\(cell)</td><td>last</td></tr></table>"
            let copied = try await paste("x", html: page, in: "First.", at: "First.", after: 6)
            XCTAssertTrue(copied.contains("| \(kept) | last |"), copied)
        }
        let numbered = "<table><tr><td><pre>1\n2</pre></td><td><pre><span>def</span> <span>f</span>(a|b):\n    <span>return</span> 1\n</pre></td></tr></table>"
        let listing = try await paste("x", html: numbered, in: "First.", at: "First.", after: 6)
        XCTAssertTrue(listing.contains("def f(a|b):\n    return 1\n"), listing)
        let comment = "<!--[if mso]><table><tr><td><![endif]-->\n\n```\nls | wc\n```\n\nBelow."
        let kept = try await paste("!", in: comment, at: "Below")
        XCTAssertEqual(kept, comment.replacingOccurrences(of: "Below", with: "!Below"), "only a table's own cells count")
    }

    /// ourostack/ouro-md#372
    func testAGoogleDocsPasteIsOnlyBoldWhereTheDocumentIs() async throws {
        let html = """
        <b style="font-weight:normal;" id="docs-internal-guid-1"><p><span style="font-weight:400">one </span>\
        <span style="font-weight:700">two</span></p><p><span style="font-weight:400;font-style:italic">three</span></p></b>
        """
        let pasted = try await paste("one two\nthree", html: html, in: "First.", at: "First.", after: 6)
        XCTAssertEqual(pasted, "First.\n\none **two**\n\n*three*")
        let pieces = "<b id=\"docs-internal-guid-1\"><span style=\"font-weight:700\">Note</span><span style=\"font-weight:700;color:red\">worthy</span></b>"
        let joined = try await paste("Noteworthy", html: pieces, in: "First.", at: "First.", after: 6)
        XCTAssertEqual(joined, "First.**Noteworthy**")
        let beside = "<b id=\"docs-internal-guid-1\"><p><span style=\"font-weight:700\">Note: </span><span>text</span></p><table><tr><td>a</td></tr></table></b>"
        let spaced = try await paste("Note: text", html: beside, in: "First.", at: "First.", after: 6)
        XCTAssertTrue(spaced.contains("**Note:** text"), spaced)
    }

    /// ourostack/ouro-md#372
    func testNormalWeightBoldWrappersPasteAsPlainText() async throws {
        for tag in ["b", "strong"] {
            for weight in ["normal", "400"] {
                for marker in ["", " id=\"docs-internal-guid-1\""] {
                    let html = "<\(tag)\(marker) style=\"font-weight:\(weight)\"><p>one <b>bold</b></p><p>two <span style=\"font-weight:700\">bright</span></p></\(tag)>"
                    let label = "\(tag) \(weight) \(marker)"
                    let page = try await paste("one bold\ntwo bright", html: html, in: "First.", at: "First.", after: 6)
                    XCTAssertEqual(page, "First.\n\none **bold**\n\ntwo **bright**", label)
                    let cell = try await paste("one bold\ntwo bright", html: html, in: table, at: "Green", selecting: 5)
                    XCTAssertEqual(cells(cell), ["Boat", "Colour", "Swift", "one **bold**<br />two **bright**"], label)
                }
            }
        }
    }

    func testSafariStyleNormalWeightWrapperPastesAsPlainText() async throws {
        let html = """
        <html><body><b style="font-weight: normal;"><p>one <span style="font-weight: bold;">bold</span></p>\
        <p>two</p></b></body></html>
        """
        let page = try await paste("one bold\ntwo", html: html, in: "First.", at: "First.", after: 6)
        XCTAssertEqual(page, "First.\n\none **bold**\n\ntwo")
        let cell = try await paste("one bold\ntwo", html: html, in: table, at: "Green", selecting: 5)
        XCTAssertEqual(cells(cell), ["Boat", "Colour", "Swift", "one **bold**<br />two"])
    }

    func testNormalWeightWrapperInsideBoldTextStaysPlain() async throws {
        let html = "<p><b>before <strong style=\"font-weight:normal\">plain</strong> after</b></p><p>two</p>"
        let page = try await paste("before plain after\ntwo", html: html, in: "First.", at: "First.", after: 6)
        XCTAssertEqual(page, "First.\n\n**before** plain **after**\n\ntwo")
        let cell = try await paste("before plain after\ntwo", html: html, in: table, at: "Green", selecting: 5)
        XCTAssertEqual(cells(cell), ["Boat", "Colour", "Swift", "**before** plain **after**<br />two"])
        let multiple = "<b>one <b style=\"font-weight:normal\">two</b> three <strong style=\"font-weight:400\">four</strong> five</b>"
        let separated = try await paste("one two three four five", html: multiple, in: "First.", at: "First.", after: 6)
        XCTAssertEqual(separated, "First.**one** two **three** four **five**")
        let italic = "<b><i>one <strong style=\"font-weight:normal\">two</strong> three</i></b>"
        let keptItalic = try await paste("one two three", html: italic, in: "First.", at: "First.", after: 6)
        XCTAssertEqual(keptItalic, "First.***one** two **three***")
        let link = "<p><b>go <a href=\"https://e.com\">to <b style=\"font-weight:normal\">the</b> place</a> now</b></p>"
        let splitLink = try await paste("go to the place now", html: link, in: "First.", at: "First.", after: 6)
        XCTAssertEqual(splitLink, "First.**go** [**to** the **place**](https://e.com) **now**")
        let styled = "<p><span style=\"font-weight:700\">before <strong style=\"font-weight:normal\">plain</strong> after</span></p><p>two</p>"
        let styledPage = try await paste("before plain after\ntwo", html: styled, in: "First.", at: "First.", after: 6)
        XCTAssertEqual(styledPage, "First.\n\n**before** plain **after**\n\ntwo")
        let styledCell = try await paste("before plain after\ntwo", html: styled, in: table, at: "Green", selecting: 5)
        XCTAssertEqual(cells(styledCell), ["Boat", "Colour", "Swift", "**before** plain **after**<br />two"])
        let styledRuns = "<span style=\"font-weight:700\">one <b style=\"font-weight:normal\">two</b> three <strong style=\"font-weight:400\">four</strong> five</span>"
        let separatedStyled = try await paste("one two three four five", html: styledRuns, in: "First.", at: "First.", after: 6)
        XCTAssertEqual(separatedStyled, "First.**one** two **three** four **five**")
    }

    func testBoldStaysOnItsOwnWordsWithoutBreakingWhatHoldsThem() async throws {
        let plain = { (words: String) in "<b style=\"font-weight:normal\">\(words)</b>" }
        for (html, saved) in [
            ("<b><table><tr><td>H</td><td>K</td></tr><tr><td>a \(plain("x")) z</td><td>c</td></tr></table></b>",
             "First.\n\n\n| **H**         | **K** |\n| ------------- | ----- |\n| **a** x **z** | **c** |"),
            ("<b><ol><li>one</li><li>\(plain("two"))</li><li>three</li></ol></b>", "First.\n\n1. **one**\n2. two\n3. **three**"),
            ("<b><h2>a \(plain("x")) z</h2></b>", "First.\n\n## a x z"),
            ("<b><p>one</p><p>two</p></b>", "First.\n\n**one**\n\n**two**"),
            ("<span style=\"font-weight:700\"><p>one \(plain("two")) three</p><p>four</p></span>",
             "First.\n\n**one** two **three**\n\n**four**"),
            ("<p><b>go <del>\(plain("old"))</del> now</b></p>", "First.**go** ~~old~~ **now**"),
            ("<p><b><span style=\"font-weight:400\">a \(plain("b")) c</span> d</b></p>", "First.a b c **d**"),
            ("<p><b><i>one\(plain(", two"))</i></b></p>", "First.***one**, two*"),
            ("<p>a <b style=\"font-weight:normal;font-style:italic\">b</b> c</p>", "First.a *b* c")
        ] {
            let page = try await paste("one two\nthree", html: html, in: "First.", at: "First.", after: 6)
            XCTAssertEqual(page, saved, html)
        }
        let cell = try await paste("one\ntwo", html: "<b><p>one</p><p>two</p></b>", in: table, at: "Green", selecting: 5)
        XCTAssertEqual(cells(cell), ["Boat", "Colour", "Swift", "**one**<br />**two**"])
    }

    func testMarksSitWhereBoldMeetsOtherFormatting() async throws {
        let plain = { (words: String) in "<b style=\"font-weight:normal\">\(words)</b>" }
        for (html, saved) in [
            ("<p>Press <strong style=\"font-weight:500\">Save</strong> now</p>", "First.Press **Save** now"),
            ("<p><b><span>one \(plain("two")) three</span>, four</b></p>", "First.**one** two **three, four**"),
            ("<p><b><i>one \(plain("two")) three</i>, four</b></p>", "First.***one** two* ***three*, four**"),
            ("<p><b>Note:\(plain("text"))</b></p>", "First.**Note**:text"),
            ("<strong><a href=\"https://e.com\"><div>Title</div><div>Sub</div></a></strong>", "First.[**Title Sub**](https://e.com)"),
            ("<h2>a <strong><span style=\"font-weight:700\">x</span></strong></h2><p>\(plain("q"))</p>", "First.\n\n## a **x**\n\nq"),
            ("<p>run <code>\(plain("ls -l"))</code> now</p>", "First.run `ls -l` now"),
            ("<p><i><span style=\"font-style:normal\">plain</span> it</i></p>", "First.plain *it*"),
            ("<p>\(plain("<b><i>one</i></b><i>two</i><b><i>three</i></b>"))</p>", "First.**one**two**three**"),
            ("<p>\(plain("<b><i>one</i></b><i> two</i><b><i>three</i></b>"))</p>", "First.***one*** two**three**"),
            ("<p>\(plain("<b>one</b><i>two</i>"))</p>", "First.**one***two*"),
            ("<strong><a href=\"https://e.com\"><h3>Title</h3><p>Sub</p></a></strong>", "First.[**Title Sub**](https://e.com)"),
            ("<p>\(plain("<a name=\"top\">one</a>"))</p>", "First.one"),
            ("<p>one <a name=\"top\">two</a> three</p>", "First.one two three"),
            ("<a href=\"https://e.com\"><h3>One</h3></a><p>\(plain("q"))</p>", "First.\n\n[One](https://e.com)\n\nq"),
            ("<strong><a href=\"https://e.com\"><h3 style=\"font-weight:400\">One</h3></a></strong>", "First.[One](https://e.com)"),
            ("<p>\(plain("<i><b>one</b> <a href=\"https://e.com\">two</a> three<b>four</b></i>"))</p>", "First.***one** [two](https://e.com)* three**four**"),
            ("<p>\(plain("<i>これは<b>重要</b>な本で<b>注意</b>してください。</i>"))</p>", "First.*これ*は**重要**な*本*で**注意**し*てください。*"),
            ("<p>\(plain("<i>これは<b>重要</b>な「本」で<b>注意</b>して</i>"))</p>", "First.*これ*は**重要**な「本」で**注意**し*て*"),
            ("<p>\(plain("<i><b>東京</b>は「首都」で、<b>大阪</b>は違う。</i>"))</p>", "First.**東京**は「首都」で、**大阪**は*違う。*"),
            ("<p>\(plain("<i>我们<b>必须</b>在《合同》中<b>注明</b>日期。</i>"))</p>", "First.*我*们**必须**在《合同》中**注明**日*期。*"),
            ("<p>\(plain("<i>มากครับ<b>ระวัง</b>ด้วย<b>ระวัง</b></i>"))</p>", "First.*มากครั*บ**ระวัง**ด้*ว*ย**ระวัง**"),
            ("<p>\(plain("<i>น้ำ<b>ดื่ม</b>ได้ เก่า<b>น้ำ</b>ำมาก</i>"))</p>", "First.น้ำ**ดื่ม**ไ*ด้ เก่*า**น้ำ**ำ*มาก*"),
            ("<p>Type <b><code>git</code></b><code>status</code> \(plain("q"))</p>", "First.Type **`git`**`status` q"),
            ("<h3>Usage</h3><b><code>npm i</code></b> \(plain("works"))", "First.\n\n### Usage\n\n**`npm i`** works"),
            ("<p>\(plain("Look<b>!</b><a href=\"https://e.com\">here</a>"))</p>", "First.Look\\![here](https://e.com)"),
            ("<p><span style=\"font-weight:600\">By <a href=\"https://e.com\">One</a></span><small>3h</small> \(plain("q"))</p>",
             "First.**By** [**One**](https://e.com)3h q"),
            ("<p>\(plain("use <b>&lt;</b>div<b>&gt;</b>."))</p>", "First.use \\<div>."),
            ("<a href=\"https://e.com\"><h3><b>One</b></h3></a><a href=\"https://e.com\"><h3><b>Two</b></h3></a><p>text \(plain("q"))</p>",
             "First.\n\n[**One**](https://e.com)\n\n[**Two**](https://e.com)\n\ntext q")
        ] {
            let page = try await paste("one two\nthree", html: html, in: "First.", at: "First.", after: 6)
            XCTAssertEqual(page, saved, html)
        }
        let cell = try await paste("one two three, four", html: "<p><b><span>one \(plain("two")) three</span>, four</b></p>",
                                   in: table, at: "Green", selecting: 5)
        XCTAssertEqual(cells(cell), ["Boat", "Colour", "Swift", "**one** two **three, four**"])
    }

    /// ourostack/ouro-md#521: every copied word and sign is still there, with no marks showing.
    func testBoldThatEndsInASignPastesBesideALetter() async throws {
        let plain = { (words: String) in "<b style=\"font-weight:normal\">\(words)</b>" }
        let link = { (words: String) in "<a href=\"https://e.com\">\(words)</a>" }
        for (html, text, onPage, inCell) in [
            ("<p><b>注意：</b>文字</p>", "注意：文字", "The**注意**：文字first.", "**注意**：文字Green"),
            ("<p><b>Note:</b>text</p>", "Note:text", "The**Note**:textfirst.", "**Note**:textGreen"),
            ("<p><b>Note:</b> </p>", "Note: ", "The**Note:** first.", "**Note:** Green"),
            ("<p>one<b>:two</b></p>", "one:two", "Theone:**two**first.", "one:**two**Green"),
            ("<p>\(plain("<b>&gt;</b>quote"))</p>", ">quote", "The\\>quotefirst.", "\\>quoteGreen"),
            ("<p>use <b>&lt;</b>div<b>&gt;</b>.</p>", "use <div>.", "Theuse \\<div>.first.", "use \\<div>.Green"),
            ("<p>~<b>\(link("One"))</b><del>:</del><b>two</b></p>", "~One:two", "The\\~[**One**](https://e.com):**two**first.",
             "\\~[**One**](https://e.com):**two**Green"),
            ("<p><b>By \(link("One"))</b><del>old</del> x</p>", "By One old x", "The**By** [**One**](https://e.com)~~old~~ xfirst.",
             "**By** [**One**](https://e.com)~~old~~ xGreen"),
            ("<p><b>By \(link("One"))</b><!-- x -->text</p>", "By Onetext", "The**By** [**One**](https://e.com)textfirst.",
             "**By** [**One**](https://e.com)textGreen"),
            ("<p><code>a</code><code>b</code> [b](c) &lt;:x&gt;</p>", "ab [b](c) <:x>", "The`ab` [b\\](c) \\<:x>first.",
             "`ab` [b\\](c) \\<:x>Green"),
            ("<p><b>-</b></p>", "-", "The\\-first.", "\\-Green"),
            ("<p><b>-</b> none</p>", "- none", "The\\- nonefirst.", "**\\-** noneGreen"),
            ("<p><b>Price:</b> $5</p>", "Price: $5", "The**Price:** \\$5first.", "**Price:** \\$5Green")
        ] {
            let page = try await paste(text, html: html, in: "Thefirst.", at: "first")
            XCTAssertEqual(page, onPage, html)
            let cell = try await paste(text, html: html, in: table, at: "Green")
            XCTAssertEqual(cells(cell), ["Boat", "Colour", "Swift", inCell], html)
        }
        for (html, saved) in [
            ("<b>\(link("One"))</b><b>\(link("Two"))</b><p>text</p>", "First.\n\n**[One](https://e.com)[Two](https://e.com)**\n\ntext"),
            ("<p>&gt; quote</p><p># one</p>", "First.\n\n\\> quote\n\n\\# one"),
            ("<ul><li>x<b>1. y:</b>z</li></ul>", "First.\n\n* x**1\\. y**:z"),
            ("<ul><li>2019. Year</li></ul>", "First.\n\n* 2019\\. Year"),
            ("<ul><li>2019<!-- -->. Year</li></ul>", "First.\n\n* 2019\\. Year"),
            ("<ul><li><a href=\"https://e.com\">2019<!-- -->. Next</a></li></ul>", "First.\n\n* [2019\\. Next](https://e.com)"),
            ("<ol><li><a href=\"https://e.com\">1. a</a></li></ol>", "First.\n\n1. [a](https://e.com)"),
            ("<p>a <b>x</b>\nthree\n<i>four</i></p><p>five</p>", "First.\n\na **x** three *four*\n\nfive"),
            ("<p>see\n<a href=\"https://e.com\">\n Text\n</a>\n<b>\n x\n</b> ok</p>", "First.\n\nsee [Text](https://e.com) **x** ok"),
            ("<ul><li>2019.<b> Year</b></li></ul>", "First.\n\n* 2019\\. **Year**"),
            ("<p>--- Original message ---</p><p>one</p>", "First.\n\n\\--- Original message ---\n\none")
        ] {
            let page = try await paste("one\n\ntwo", html: html, in: "First.", at: "First.", after: 6)
            XCTAssertEqual(page, saved, html)
        }
        // A cell that was saved with a space and a backslash after its bold still opens as bold.
        let row = "**Price:** \\$5"
        let opened = try await paste("x", in: table.replacingOccurrences(of: "Swift", with: row), at: "Green")
        XCTAssertEqual(cells(opened), ["Boat", "Colour", row, "xGreen"])
        let bold = try await web.evaluateJavaScript("document.querySelector('.vditor-ir td strong')?.textContent ?? ''") as? String
        XCTAssertEqual(bold, "Price:")
    }

    /// ourostack/ouro-md#373
    func testAnUnderlinedHeadingIsPastedOnce() async throws {
        for (plain, heading) in [("Title\n===", "# Title"), ("Two\n**Title**\n---", "## Two **Title**"), ("C #\n===", "# C \\#")] {
            let pasted = try await paste(plain, in: "First.", at: "First.", after: 6)
            XCTAssertEqual(pasted, "First.\n\n\(heading)")
        }
        let code = try await paste("```\nTitle\n===\n```", in: "First.", at: "First.", after: 6)
        XCTAssertTrue(code.contains("```\nTitle\n===\n```"), code)
        let inside = try await paste("Title\n===\n", in: "```\nlast\n```", at: "last")
        XCTAssertTrue(inside.contains("```\nTitle\n===\n"), inside)
    }

    func testCopiedCodeWithABoldWordStaysCode() async throws {
        let code = try await paste("let x = 1\nlet y = 2", html: "<html><body>\n<p class=\"p1\"><b>let </b>x = 1</p>\n<p class=\"p1\"><b>let </b>y = 2</p></body></html>",
                                   in: "Thefirst line.", at: "first")
        XCTAssertTrue(code.contains("```\nlet x = 1\nlet y = 2\n```"), code)
        let plain = try await paste("let x = 1\n    y = b_c * d", html: "<html><body>\n<p class=\"p1\">let x = 1</p>\n<p class=\"p1\">    y = b_c * d</p></body></html>",
                                    in: "Thefirst line.", at: "first")
        XCTAssertTrue(plain.contains("```\nlet x = 1\n    y = b_c * d\n```"), plain)
    }

    /// This used to expect the split row that ourostack/ouro-md#359 reports.
    func testLinesWithTabsStayInTheTableCell() async throws {
        let kept = ["Boat", "Colour", "Swift", "one two<br />three fourGreen"]
        let plain = try await paste("one\ttwo\nthree\tfour", in: table, at: "Green")
        XCTAssertEqual(cells(plain), kept)
        let tab = "<span class=\"Apple-tab-span\">\t</span>"
        let web = try await paste("one\ttwo\nthree\tfour", html: "<p>one\(tab)two</p><p>three\(tab)four</p>", in: table, at: "Green")
        XCTAssertEqual(cells(web), kept)
        let textEdit = try await paste("one two\u{2028}three four", in: table, at: "Green")
        XCTAssertEqual(cells(textEdit), kept)
    }

    func testSpreadsheetCellsPasteAsATable() async throws {
        let html = "<table><tr><td>one</td><td>two</td></tr><tr><td>three</td><td>four</td></tr></table>"
        let rich = try await paste("one\ttwo\nthree\tfour", html: html, in: table, at: "Green")
        XCTAssertEqual(cells(rich), ["Boat", "Colour", "Swift", "Green", "one", "two", "three", "four"])
    }

    /// ourostack/ouro-md#361: WebKit types a non-breaking space beside formatted text in a table cell.
    func testASpaceBesideBoldTextInATableCellIsAPlainOne() async throws {
        let pasted = try await paste("mine ", html: "<b>mine </b>", in: table, at: "Green")
        XCTAssertEqual(cells(pasted), ["Boat", "Colour", "Swift", "**mine** Green"])
        try await type("x")
        let next = try await saved()
        XCTAssertEqual(cells(next), ["Boat", "Colour", "Swift", "**mine** xGreen"])
        _ = try await paste("mine ", html: "<b>mine </b>", in: table, at: "Swift", after: 5)
        try await type("x")
        let end = try await saved()
        XCTAssertEqual(cells(end), ["Boat", "Colour", "Swift **mine** x", "Green"])
    }

    private func type(_ text: String) async throws {
        _ = try await web.callAsyncJavaScript("document.execCommand('insertText', false, text)", arguments: ["text": text], contentWorld: .page)
    }

    private func saved() async throws -> String {
        try await Task.sleep(for: .milliseconds(200))
        return try await web.evaluateJavaScript("window.ouro.getValue()") as? String ?? ""
    }

    /// ourostack/ouro-md#361
    func testPastedBoldTextInSourceModeKeepsSpacesOutsideItsMarkers() async throws {
        model.setMode("sv")
        for _ in 0..<200 {
            let ready = try await web.evaluateJavaScript("window.__ouroEditor?.vditor?.currentMode === 'sv' && !!document.querySelector('.vditor-sv')?.textContent.includes('Ready.')") as? Bool
            if ready == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        for (plain, html, line) in [("mine ", "<b>mine </b>", "The**mine** first line."), (" mine", "<i> mine</i>", "The *mine*first line."),
                                    ("mine words", "<b>mine </b>words", "The**mine** wordsfirst line.")] {
            let pasted = try await paste(plain, html: html, in: "Thefirst line.", at: "first")
            XCTAssertEqual(pasted, line)
        }
    }

    func testPastedEmphasisKeepsSpacesOutsideItsMarkers() async throws {
        let trailing = try await paste("mine ", html: "<b>mine </b>", in: "Thefirst line.", at: "first")
        XCTAssertEqual(trailing, "The**mine** first line.")
        let leading = try await paste(" mine", html: "<b> mine</b>", in: "Thefirst line.", at: "first")
        XCTAssertEqual(leading, "The **mine**first line.")
        let both = try await paste(" mine ", html: "<b> mine </b>", in: "Thefirst line.", at: "first")
        XCTAssertEqual(both, "The **mine** first line.")
        let italic = try await paste(" mine ", html: "<i> mine </i>", in: "Thefirst line.", at: "first")
        XCTAssertEqual(italic, "The *mine* first line.")
        let struck = try await paste("mine ", html: "<s>mine </s>", in: "Thefirst line.", at: "first")
        XCTAssertEqual(struck, "The~~mine~~ first line.")
        let unbroken = try await paste("mine ", html: "<b>mine&nbsp;</b>", in: "Thefirst line.", at: "first")
        XCTAssertEqual(unbroken, "The**mine** first line.")
        let nested = try await paste(" mine ", html: "<b><i> mine </i></b>", in: "Thefirst line.", at: "first")
        XCTAssertEqual(nested, "The ***mine*** first line.")
        let wrapped = try await paste(" mine ", html: "<b><span> mine </span></b>", in: "Thefirst line.", at: "first")
        XCTAssertEqual(wrapped, "The **mine** first line.")
        let inside = try await paste("before mine after", html: "before<b> mine </b>after",
                                     in: "Thefirst line.", at: "first")
        XCTAssertEqual(inside, "Thebefore **mine** afterfirst line.")
    }

    func testPastedLinksKeepTheirValidLabels() async throws {
        let link = try await paste(" mine ", html: "<a href=\"https://example.com\"> mine </a>",
                                   in: "Thefirst line.", at: "first")
        XCTAssertEqual(link, "The [ mine ](https://example.com) first line.")
    }
}
