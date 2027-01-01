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
        // XCTest keeps every test case until the run ends, and with it what it holds: an editor page is a process of its own.
        web = nil
        model = nil
        window = nil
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

    /// Opens `markdown` as a file and checks the rules and properties each view draws, before and after an
    /// edit in front of `target`.
    private func openAndEdit(_ markdown: String, at target: String, rules: Int, properties: Int,
                             saves edited: String) async throws {
        try (markdown + "\n").write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(model.loadInitialFile(file.path))
        var expected = edited.replacingOccurrences(of: "x" + target, with: target)
        for mode in ["ir", "sv", "ir"] {
            model.setMode(mode)
            let drawn = try await web.callAsyncJavaScript("""
            for (let i = 0; i < 200; i++) {
              const page = document.querySelector(mode === 'sv' ? '.vditor-preview .vditor-reset' : '.vditor-ir .vditor-reset');
              if (window.__ouroEditor.vditor.currentMode === mode && page && page.textContent.includes(target)) {
                return [page.querySelectorAll('hr').length,
                        page.querySelector('.vditor-yml-front-matter,[data-type="yaml-front-matter"]') ? 1 : 0];
              }
              await new Promise(done => setTimeout(done, 20));
            }
            return null;
            """, arguments: ["mode": mode, "target": target], contentWorld: .page) as? [Int]
            XCTAssertEqual(drawn, [rules, properties], "\(mode): \(markdown)")
            if expected != edited {
                XCTAssertFalse(model.isDirty, markdown)
                XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), markdown + "\n")
                let text = try await paste("x", in: markdown, at: target, replacingDocument: false)
                XCTAssertEqual(text, edited)
                expected = edited
            } else {
                let kept = try await web.evaluateJavaScript("window.ouro.getValue()") as? String
                // Blank lines are left out: Vditor tidies those.
                let lines: (String) -> [Substring]? = { $0.split(separator: "\n") }
                XCTAssertEqual(kept.flatMap(lines), lines(edited), "\(mode): \(markdown)")
            }
        }
    }

    /// ourostack/ouro-md#456
    func testWordsBetweenTwoRulesAreShown() async throws {
        try await openAndEdit("---\n\nBoat harbour here\n\n---\n\nAfter", at: "harbour", rules: 2, properties: 0,
                              saves: "---\n\nBoat xharbour here\n\n---\n\nAfter")
    }

    /// A colon in a heading or a list item names no property.
    func testHeadingsAndListsBetweenTwoRulesAreShown() async throws {
        let markdown = "---\n\n# Plan: harbour\n\n- item: one\n\n---\n\nAfter"
        try await openAndEdit(markdown, at: "harbour", rules: 2, properties: 0,
                              saves: markdown.replacingOccurrences(of: "harbour", with: "xharbour"))
    }

    func testTwoRulesWithNothingBetweenThemAreShown() async throws {
        try await openAndEdit("---\n\n---\n\nAfter", at: "After", rules: 2, properties: 0, saves: "---\n\n---\n\nxAfter")
    }

    func testAFileWithPropertiesKeepsThem() async throws {
        try await openAndEdit("---\ntitle: Boats\ntags:\n  - harbour\n---\n\nAfter", at: "After", rules: 0, properties: 1,
                              saves: "---\ntitle: Boats\ntags:\n  - harbour\n---\nxAfter")
    }

    func testPropertiesMixedWithWordsStayProperties() async throws {
        try await openAndEdit("---\ntitle: Boats\nharbour words\n---\n\nAfter", at: "After", rules: 0, properties: 1,
                              saves: "---\ntitle: Boats\nharbour words\n---\nxAfter")
    }

    /// The editor draws the whole page again when a link's address is edited.
    func testAnOpeningRuleStaysOneWhenALinksAddressIsEdited() async throws {
        let markdown = "---\n\n````text\n---\n````\n\nBoat harbour here\n\n[id]: https://example.com/a"
        _ = try await paste("x", in: markdown, at: "harbour")
        let edited = try await web.callAsyncJavaScript("""
        const page = document.querySelector('.vditor-ir .vditor-reset');
        const first = page.firstElementChild;
        let redrawn = false;
        const observer = new MutationObserver(records => {
          if (records.some(record => record.target === page && Array.from(record.removedNodes).includes(first))) redrawn = true;
        });
        observer.observe(page, {childList: true});
        const walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
        while (walk.nextNode()) {
          const at = walk.currentNode.data.indexOf('example.com/a');
          if (at < 0) continue;
          getSelection().collapse(walk.currentNode, at + 'example.com/a'.length);
          document.execCommand('insertText', false, 'b');
          for (let i = 0; i < 100 && !redrawn; i++) await new Promise(done => setTimeout(done, 20));
          observer.disconnect();
          if (!redrawn) throw new Error('Timed out waiting for the link edit to redraw the page');
          return window.ouro.getValue();
        }
        observer.disconnect();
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

    /// ourostack/ouro-md#491
    func testMultilineBarsKeepTheirSpacesInATableCell() async throws {
        for (text, cell) in [
            ("p | q\nr | s", #"p \| q<br />r \| sGreen"#),
            ("a | b | c\n|start\nend|", #"a \| b \| c<br />\|start<br />end\|Green"#)
        ] {
            let pasted = try await paste(text, in: table, at: "Green")
            XCTAssertTrue(pasted.contains("| Swift | \(cell) |"), pasted)
        }
        // Nothing redraws the cell after a bar at its end, so the page shows what was pasted.
        let last = try await paste("| q\nr |", in: table, at: "Green", after: 5)
        XCTAssertTrue(last.contains(#"| Swift | Green\| q<br />r \| |"#), last)
        let shown = try await web.evaluateJavaScript("document.querySelector('.vditor-ir .vditor-reset td:last-child').textContent") as? String
        XCTAssertEqual(shown, "Green| q<br />r |")
    }

    func testABackslashPastedInFrontOfABarStaysInTheCell() async throws {
        for (text, html, cell) in [
            (#"foo\|bar"#, "<p>foo\\|bar</p><p>d</p>", #"Greenfoo\\\|bar<br />d"#),
            (#"C:\\| x"#, nil, #"GreenC:\\\| x<br />d"#),
            (#"p \| q"#, nil, #"Greenp \| q<br />d"#)
        ] as [(String, String?, String)] {
            let pasted = try await paste(text + "\nd", html: html, in: table, at: "Green", after: 5)
            XCTAssertTrue(pasted.contains("| Swift | \(cell) |"), pasted)
        }
    }

    func testABackslashAlreadyInTheCellStaysBesideAPastedBar() async throws {
        let head = "| Boat | Colour |\n| --- | --- |\n| Swift | "
        for (cell, target, after, text, result) in [
            (#"C:\"#, #"C:\"#, 3, "| q\nr", #"C:\\\| q<br />r"#),
            (#"`C:\`"#, #"C:\"#, 3, "| q\nr", #"`C:\| q r`"#),
            (#"a \| z"#, "| z", 0, "x\nC:\\", #"a x<br />C:\\\| z"#)
        ] {
            let pasted = try await paste(text, in: head + cell + " |", at: target, after: after)
            XCTAssertTrue(pasted.hasSuffix("| Swift | \(result) |"), pasted)
        }
    }

    func testTypingABackslashInFrontOfABarKeepsTheRestOfTheCell() async throws {
        for row in [#"| Swift | a \| z end |"#, #"| a \| z end | Swift |"#] {
            // Pasting one letter puts the caret in front of the bar.
            _ = try await paste("w", in: "| Boat | Hue |\n| --- | --- |\n" + row, at: "| z")
            try await type("\\")
            let kept = try await saved().trimmingCharacters(in: .newlines)
            XCTAssertTrue(kept.hasSuffix(row.replacingOccurrences(of: #"\|"#, with: #"w\|"#)), kept)
        }
    }

    func testEveryWordBesideABarIsPrintedAndCopied() async throws {
        let opened = "| Boat | Colour |\n| --- | --- |\n| p \\| q<br />r \\| s | Green |"
        for (text, markdown, row) in [
            ("p | q\nr | s", table, ["Swift", "Greenp | qr | s"]),
            ("!", opened, ["p | qr | s", "Green!"])
        ] {
            _ = try await paste(text, in: markdown, at: "Green", after: 5)
            let found = try await web.callAsyncJavaScript("""
            const printed = document.createElement('template');
            printed.innerHTML = window.ouro.getHTML();
            const page = document.querySelector('.vditor-ir .vditor-reset');
            const cell = Array.from(page.querySelectorAll('td')).find(cell => cell.textContent.includes('|'));
            getSelection().selectAllChildren(cell);
            const data = new DataTransfer(), run = document.execCommand;
            document.execCommand = () => page.dispatchEvent(new ClipboardEvent('copy', { clipboardData: data, bubbles: true, cancelable: true }));
            window.ouro.copyAs('markdown');
            document.execCommand = run;
            return { printed: Array.from(printed.content.querySelectorAll('td')).map(cell => cell.textContent), copied: data.getData('text/plain') };
            """, contentWorld: .page) as? [String: Any]
            let result = try XCTUnwrap(found)
            XCTAssertEqual(result["printed"] as? [String], row)
            XCTAssertTrue((result["copied"] as? String ?? "").hasSuffix(#"p \| q<br />r \| s"#), "\(result)")
        }
    }

    /// ourostack/ouro-md#560
    func testTextBelowASelfClosedTagIsPrinted() async throws {
        let all = ["<iframe src=\"about:blank\" />", "<title />", "<textarea />", "<script />", "<style />"]
        // Rich text drops what's below the first two when it opens the file (ourostack/ouro-md#541).
        for (page, tags) in [("lute.Md2HTML(text)", all), ("lute.VditorIRDOM2HTML(lute.Md2VditorIRDOM(text))", Array(all.dropFirst(2)))] {
            for tag in tags {
                let found = try await web.callAsyncJavaScript("""
                const lute = window.__ouroEditor.vditor.lute;
                const printed = new DOMParser().parseFromString('<article>' + \(page) + '</article>', 'text/html');
                return [...printed.querySelectorAll('p')].map(p => p.textContent);
                """, arguments: ["text": "Top\n\n\(tag)\n\n**Middle** words\n\nLast\n"], contentWorld: .page) as? [String]
                XCTAssertEqual(found, ["Top", "Middle words", "Last"], "\(tag) \(page)")
            }
        }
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

    func testIndentedParagraphsStayInTheirCell() async throws {
        for (text, inserted) in [("    one", "one"), ("    one\n    two", "one<br />two"), ("  \tone", "one"),
                                 ("one\n\n    two", "one<br />two"), ("one\n\n \n\ttwo", "one<br />two"),
                                 ("\t\n\tone", "one"), ("  \n    one", "one"),
                                 ("    if x:\n        # go", "if x:<br /># go"), ("  if x:\n    # go", "if x:<br /># go"),
                                 ("\tif x:\n        # go", "if x:<br /># go")] {
            for (target, index) in [("Green", 3), ("Colour", 1)] {
                let pasted = try await paste(text, in: table, at: target)
                var expected = ["Boat", "Colour", "Swift", "Green"]
                expected[index] = inserted + target
                XCTAssertEqual(cells(pasted), expected, "\(text.debugDescription) at \(target)")
            }
        }
        let behind = try await paste("    one", in: table, at: "Swift", after: 5)
        XCTAssertEqual(cells(behind), ["Boat", "Colour", "Swift one", "Green"])
        let blankFirst = try await paste(" \none", in: table, at: "Swift", after: 5)
        XCTAssertEqual(cells(blankFirst), ["Boat", "Colour", "Swift one", "Green"])
        let page = try await paste("    one\n    two", html: "<p>&nbsp;&nbsp;&nbsp; one</p><p>&nbsp;&nbsp;&nbsp; two</p>", in: table, at: "Green")
        XCTAssertEqual(cells(page).count, 4, page)
        for text in ["one\n\n    - two\n\n- three", "\tNotes:\n\t- a\n\t- b", "    Notes:\n    - a", "\tNotes:\n\t\t- a", "    Notes:\n        - a", "\tRun:\n\t\t```\n\t\tgo\n\t\t```", "    Run:\n    ```\n    go\n    ```"] {
            let below = try await paste(text, in: table, at: "Green")
            XCTAssertEqual(Array(cells(below).prefix(4)), ["Boat", "Colour", "Swift", "Green"], "a list or code still goes below the table: \(text.debugDescription)")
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
        // Keep paste and undo in separate Vditor undo groups.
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
        let bars = try await paste("a | b\nc", in: table, at: "Swift", after: 5)
        XCTAssertTrue(bars.contains("| Swifta \\| b<br />c | Green "), bars)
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
        let next = try await saved(containing: "**mine** xGreen")
        XCTAssertEqual(cells(next), ["Boat", "Colour", "Swift", "**mine** xGreen"])
        _ = try await paste("mine ", html: "<b>mine </b>", in: table, at: "Swift", after: 5)
        try await type("x")
        let end = try await saved(containing: "Swift **mine** x")
        XCTAssertEqual(cells(end), ["Boat", "Colour", "Swift **mine** x", "Green"])
    }

    private func type(_ text: String) async throws {
        _ = try await web.callAsyncJavaScript("document.execCommand('insertText', false, text)", arguments: ["text": text], contentWorld: .page)
    }

    private func saved(containing expected: String) async throws -> String {
        var found = ""
        for _ in 0..<40 {
            found = try await web.evaluateJavaScript("window.ouro.getValue()") as? String ?? ""
            if found.contains(expected) { return found }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out waiting for editor value containing \(expected)")
        return found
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
