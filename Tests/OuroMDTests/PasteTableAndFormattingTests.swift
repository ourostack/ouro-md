import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// ourostack/ouro-md#359 and #361
@MainActor
final class PasteTableAndFormattingTests: XCTestCase {
    private var folder: URL!
    private var file: URL!
    private var model: AppModel!
    private var window: NSWindow!
    private var web: WKWebView!

    override func setUp() async throws {
        // In a folder of its own: the app lists the file's whole folder, and again each time anything in it changes.
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("paste-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("paste.md")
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
        web = try XCTUnwrap(editor(in: host))
        // Before the page loads: WebKit slows a hidden page, its loading included.
        web.configuration.preferences.inactiveSchedulingPolicy = .none
        for _ in 0..<200 where !model.isReady { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(model.isReady)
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
        try? FileManager.default.removeItem(at: folder)
    }

    private func paste(_ plain: String, html: String? = nil, in markdown: String,
                       at target: String, after: Int = 0, selecting: Int = 0, through last: String? = nil,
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
        if (last) {
          const walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
          walk.currentNode = node;
          while (walk.nextNode() && !walk.currentNode.data.includes(last));
          const end = walk.currentNode;
          if (!end.data.includes(last)) throw new Error('Selection end not found: ' + last);
          getSelection().extend(end, end.data.indexOf(last) + last.length);
        }
        const data = new DataTransfer();
        data.setData('text/plain', plain);
        if (html) data.setData('text/html', html);
        node.parentElement.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
        await pause(300);
        return window.ouro.getValue();
        """, arguments: ["plain": plain, "html": html ?? NSNull(), "target": target,
                           "after": after, "selecting": selecting, "last": last ?? NSNull()], contentWorld: .page)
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
            (#"`C:\`"#, #"C:\"#, 3, "| q\nr", #"`C:\\| q r`"#),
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
        for page in ["lute.Md2HTML(text)", "lute.VditorIRDOM2HTML(lute.Md2VditorIRDOM(text))"] {
            for tag in all {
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

    func testLeadingTabOutsideATablePastesAsIndentedCode() async throws {
        for text in ["\tone", "\tone\n\ttwo"] {
            let pasted = try await paste(text, in: "Before", at: "Before", after: 6)
            XCTAssertEqual(pasted, "Before\n\n" + text)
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
                             (#"a \| b"#, #"a \\\| b"#), ("<b>k </b>v", "**k** v"),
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
            ("<a href=\"https://e.com\"><h3>One</h3></a><p>\(plain("q"))</p>", "First.[One](https://e.com)q"),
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
            ("<p>\(plain("Look<b>!</b><a href=\"https://e.com\">here</a>"))</p>", "First.Look**!**[here](https://e.com)"),
            // Lute reads text such as <div> as a tag, so these signs keep the marks beside them.
            ("<p><span style=\"font-weight:600\">By <a href=\"https://e.com\">One</a></span><small>3h</small> \(plain("q"))</p>",
             "First.**By** [**One**](https://e.com)3h q"),
            ("<p>\(plain("use <b>&lt;</b>div<b>&gt;</b>."))</p>", "First.use **<**div**>**."),
            ("<a href=\"https://e.com\"><h3><b>One</b></h3></a><a href=\"https://e.com\"><h3><b>Two</b></h3></a><p>text \(plain("q"))</p>",
             "First.[**One**](https://e.com)[**Two**](https://e.com)text q")
        ] {
            let page = try await paste("one two\nthree", html: html, in: "First.", at: "First.", after: 6)
            XCTAssertEqual(page, saved, html)
        }
        let cell = try await paste("one two three, four", html: "<p><b><span>one \(plain("two")) three</span>, four</b></p>",
                                   in: table, at: "Green", selecting: 5)
        XCTAssertEqual(cells(cell), ["Boat", "Colour", "Swift", "**one** two **three, four**"])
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
        let next = try await saved()
        XCTAssertEqual(cells(next), ["Boat", "Colour", "Swift", "**mine** xGreen"])
        _ = try await paste("mine ", html: "<b>mine </b>", in: table, at: "Swift", after: 5)
        try await type("x")
        let end = try await saved()
        XCTAssertEqual(cells(end), ["Boat", "Colour", "Swift**mine** x", "Green"])
    }

    private func inCell(_ cell: String) -> String { "First\n\n| Boat | Colour |\n| --- | --- |\n| Swift | \(cell) |" }

    /// The cell's words and formatting on the page and in what is printed or exported, without the marks Vditor folds away.
    private func shown(_ markdown: String) async throws -> [String: String] {
        model.bridge?.setMarkdown(markdown + "\n")
        let found = try await web.callAsyncJavaScript("""
        const last = root => Array.from(root.querySelectorAll('td')).pop();
        const page = document.querySelector('.vditor-ir .vditor-reset');
        for (let i = 0; i < 100 && window.ouro.getValue().trim() !== '' && !last(page); i++) await new Promise(done => setTimeout(done, 20));
        const read = cell => {
          cell = cell.cloneNode(true);
          cell.querySelectorAll('br').forEach(line => line.replaceWith('<br>'));
          cell.querySelectorAll('.vditor-ir__marker, .vditor-ir__preview').forEach(mark => mark.remove());
          const bold = Array.from(cell.querySelectorAll('strong,em,code')).map(word => word.localName + ':' + word.textContent);
          return cell.textContent.replace(/[\\u200b\\n]/g, '').replace(/\\u00a0/g, ' ').trim() + (bold.length ? ' <' + bold.join(',') + '>' : '');
        };
        const printed = document.createElement('template');
        printed.innerHTML = window.ouro.getHTML();
        return { page: read(last(page)), printed: read(last(printed.content)), html: last(printed.content).innerHTML };
        """, contentWorld: .page) as? [String: String]
        return try XCTUnwrap(found)
    }

    /// ourostack/ouro-md#514
    func testASpaceBesideAnythingInlineInATableCellIsSaved() async throws {
        for cell in ["k <b>y</b>", "k <i>y</i> z", "H <sub>2</sub> O", "k **y** z", "k `y` z", "k [y](https://e.com) z", "k $y$ z", "k $$y$$ z", #"k \* y"#, "k ~~y~~ z", "k\u{a0} <b>y</b>", "20\u{202f}<em>kg</em>", "k\u{3000}**y**",
                     "k [y](u \"t\") z", "k ![y](u \"t\") z", "k %EF%B7%95 [y](https://e.com/%EF%B7%95z) z",
                     #"literal ](u "a <b>y</b>")"#, #"k [y](u "t *q") <b>z</b>"#] {
            let elsewhere = try await paste("x", in: inCell(cell), at: "First", after: 5)
            XCTAssertTrue(elsewhere.hasPrefix("Firstx\n") && elsewhere.hasSuffix("| Swift | \(cell) |"), elsewhere)
            let inside = try await paste("Q", in: inCell(cell), at: String(cell.prefix(2)))
            XCTAssertTrue(inside.hasSuffix("| Swift | Q\(cell) |"), inside)
        }
    }

    /// The columns stay as wide as their words.
    func testSavedTableColumnsLineUp() async throws {
        let grid = """
        | Name             |  Middle  | B      |
        | ---------------- | :------: | ------ |
        | see the **y** z  | k `y` ab | a \\| b |
        | longer than that |  漢 *y*  |        |
        """
        let edited = try await paste("x", in: "First\n\n" + grid, at: "First", after: 5)
        XCTAssertEqual(edited.replacingOccurrences(of: "\n\n\n", with: "\n\n"), "Firstx\n\n" + grid)
    }

    /// ourostack/ouro-md#515
    func testTypingBeforeAFormulaInATableCellKeepsTheSpace() async throws {
        for (cell, result) in [("k $x$ z", "k Q$x$ z"), ("k $x$", "k Q$x$"), ("k $$x$$ z", "k Q$$x$$ z"), ("a **b** k $x$", "a **b** k Q$x$")] {
            model.bridge?.setMarkdown(inCell(cell) + "\n")
            _ = try await web.callAsyncJavaScript("""
            for (let i = 0; i < 100; i++) {
              const math = document.querySelector('.vditor-ir td [data-type="math-inline"], .vditor-ir td [data-type="inline-math"], .vditor-ir td .vditor-ir__node .language-math');
              const node = math && math.closest('.vditor-ir__node');
              if (node) {
                document.querySelector('.vditor-ir .vditor-reset').focus();
                const range = document.createRange();
                range.setStartBefore(node);
                range.collapse(true);
                getSelection().removeAllRanges();
                getSelection().addRange(range);
                document.execCommand('insertText', false, 'Q');
                return true;
              }
              await new Promise(done => setTimeout(done, 20));
            }
            throw new Error('No formula: ' + document.querySelector('.vditor-ir td:last-child')?.outerHTML);
            """, contentWorld: .page)
            let kept = try await saved().trimmingCharacters(in: .newlines)
            XCTAssertTrue(kept.hasSuffix("| Swift | \(result) |"), kept)
        }
    }

    func testTypingBesideASpaceInATableCellKeepsThatSpacePlain() async throws {
        for other in ["$x$", "$$x$$", "**x**", "*x*", "~~x~~", "`x`", "[x](u)", "<b>x</b>", "<kbd>x</kbd>"] {
            try await assertEdit("k \(other) z", at: "k ", after: 1, types: ["Q"], saves: "kQ \(other) z")
            try await assertEdit("k \(other) z", at: " z", after: 1, types: ["Q"], saves: "k \(other) Qz")
            try await assertEdit("k \(other)", at: "k ", after: 1, types: ["Q", "R"], saves: "kQR \(other)")
        }
        try await assertEdit("k z", at: "k z", after: 1, types: ["Q"], saves: "kQ z")
        try await assertEdit("k z", at: "k z", after: 2, types: ["Q"], saves: "k Qz")
        try await assertEdit("k $x$ z", at: "k ", after: 1, types: [" ", "Q"], saves: "k Q $x$ z")
        try await assertEdit("k $x$ z", at: "k ", after: 2, types: [" ", "Q"], saves: "k  Q$x$ z")
        try await assertEdit("k  $x$ z", at: "k ", after: 1, types: ["Q", "R"], saves: "kQR  $x$ z")
        try await assertEdit("k z", at: "k z", after: 1, types: [" ", "delete"], saves: "k z")
    }

    /// Input methods and dead keys (Option-E, then E) don't go through `insertText`.
    func testComposingBesideASpaceInATableCellKeepsThatSpacePlain() async throws {
        try await assertEdit("k $x$ z", at: "k ", after: 1, composes: "\u{e9}", saves: "k\u{e9} $x$ z")
        try await assertEdit("k $x$ z", at: " z", after: 1, composes: "\u{e9}", saves: "k $x$ \u{e9}z")
    }

    func testDeletingBesideASpaceInATableCellKeepsThatSpacePlain() async throws {
        try await assertEdit("ka $x$ z", at: "ka ", after: 2, types: ["delete"], saves: "k $x$ z")
        try await assertEdit("k $x$ az", at: " az", after: 2, types: ["delete"], saves: "k $x$ z")
        try await assertEdit("k a$x$", at: "k a", after: 3, types: ["delete"], saves: "k $x$")
        try await assertEdit("see the cat", at: "see the cat", after: 7, types: ["delete", "delete", "delete", "delete"], saves: "see cat")
        // Where plain spaces wouldn't show, they're kept for the word that comes next.
        try await assertEdit("see the cat", at: "see the cat", after: 7, types: ["delete", "delete", "delete", "a"], saves: "see a cat")
        try await assertEdit("k a z", at: "k a z", after: 2, types: ["forwardDelete", "b"], saves: "k b z")
        try await assertEdit("k a", at: "k a", after: 2, types: ["forwardDelete", "b"], saves: "k b")
        try await assertEdit("k a", at: "k a", after: 3, types: ["delete", "b"], saves: "k b")
        try await assertEdit("a z", at: "a z", after: 1, types: ["delete", "b"], saves: "b z")
        try await assertEdit("k **x** a", at: " a", after: 2, types: ["delete", "b"], saves: "k **x** b")
    }

    func testTypingBesideANonBreakingSpaceInATableCellKeepsIt() async throws {
        try await assertEdit("k\u{a0}$x$ z", at: "k\u{a0}", after: 1, types: ["Q"], saves: "kQ\u{a0}$x$ z")
        try await assertEdit("k $x$\u{a0}z", at: "\u{a0}z", after: 1, types: ["Q"], saves: "k $x$\u{a0}Qz")
        try await assertEdit("k\u{a0} $x$", at: "k\u{a0} ", after: 1, types: ["Q"], saves: "kQ\u{a0} $x$")
        try await assertEdit("k\u{a0}a", at: "k\u{a0}a", after: 3, types: ["delete", "b"], saves: "k\u{a0}b")
        try await assertEdit("k \u{a0}a", at: "k \u{a0}a", after: 4, types: ["delete", "b"], saves: "k \u{a0}b")
        try await assertEdit("ka", at: "ka", after: 1, types: ["\u{a0}"], saves: "k\u{a0}a")
        try await assertEdit("ka $x$", at: "ka ", after: 1, types: ["\u{a0}", "b"], saves: "k\u{a0}ba $x$")
    }

    /// Puts the caret in the text that starts at `place`, types or deletes there, and reads what would be saved.
    private func assertEdit(_ text: String, at place: String, after: Int, types steps: [String] = [], composes composed: String? = nil, saves expected: String,
                            line: UInt = #line) async throws {
        model.bridge?.setMarkdown(inCell(text) + "\n")
        _ = try await web.callAsyncJavaScript("""
        const page = document.querySelector('.vditor-ir .vditor-reset');
        for (let i = 0; i < 100; i++) {
          const root = Array.from(page.querySelectorAll('td')).pop();
          const walk = root && document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
          while (walk && walk.nextNode()) {
            if (!walk.currentNode.data.startsWith(place)) { continue; }
            page.focus();
            getSelection().collapse(walk.currentNode, after);
            for (const step of steps) {
              if (/elete$/.test(step)) { document.execCommand(step); } else { document.execCommand('insertText', false, step); }
            }
            return;
          }
          await new Promise(done => setTimeout(done, 20));
        }
        throw new Error('Not found: ' + place + ' in ' + page.innerHTML);
        """, arguments: ["place": place, "after": after, "steps": steps], contentWorld: .page)
        if let composed {
            window.makeFirstResponder(web)
            let input = try XCTUnwrap(web as AnyObject as? NSTextInputClient)
            let anywhere = NSRange(location: NSNotFound, length: 0)
            input.setMarkedText("\u{b4}", selectedRange: NSRange(location: 1, length: 0), replacementRange: anywhere)
            _ = try await saved()
            input.insertText(composed, replacementRange: anywhere)
        }
        let kept = try await saved().trimmingCharacters(in: .newlines)
        // A short cell is filled up with spaces to the width of its column.
        let row = try XCTUnwrap(kept.components(separatedBy: "\n").last).replacingOccurrences(of: " +\\|$", with: "", options: .regularExpression)
        XCTAssertEqual(row.replacingOccurrences(of: "\u{a0}", with: "⍽"), "| Swift | " + expected.replacingOccurrences(of: "\u{a0}", with: "⍽"),
                       "\(text), \(steps) at \(place.debugDescription) \(after)", line: line)
    }

    /// ourostack/ouro-md#516
    func testFormattingTouchingABarInATableCellIsRead() async throws {
        for (cell, words) in [(#"_b_\| c"#, "b| c <em:b>"), (#"\|**"b"**"#, "|\"b\" <strong:\"b\">"), (#"a \|_b_\| c"#, "a |b| c <em:b>")] {
            let seen = try await shown(inCell(cell))
            XCTAssertEqual(seen["page"], words)
            XCTAssertEqual(seen["printed"], words)
            let edited = try await paste("x", in: inCell(cell), at: "First", after: 5)
            let row = cell.replacingOccurrences(of: "_b_", with: "*b*")
            XCTAssertTrue(edited.hasSuffix("| Swift | \(cell) |") || edited.hasSuffix("| Swift | \(row) |"), edited)
        }
    }

    /// ourostack/ouro-md#517
    func testEveryEscapedCharacterKeepsItsSpaceInPrint() async throws {
        for sign in ##"!"#$%&'()*+,-./:;<=>?@[\]^_`{|}~"## {
            let seen = try await shown(inCell("a \\\(sign) b"))
            XCTAssertEqual(seen["page"], "a \(sign) b")
            XCTAssertEqual(seen["printed"], "a \(sign) b")
            XCTAssertNil(seen["html"]?.rangeOfCharacter(from: CharacterSet(charactersIn: "\u{203b}\u{2003}")), "\(seen)")
        }
        for cell in ["see <b>x</b> y", "see `x` y", "see &amp; y"] {
            let seen = try await shown(inCell(cell))
            let words = ["see &amp; y": "see & y", "see `x` y": "see x y <code:x>"][cell] ?? "see x y"
            // The page shows a character written by name in a preview, which `shown` leaves out.
            if !cell.contains("&") { XCTAssertEqual(seen["page"]?.replacingOccurrences(of: " <strong:x>", with: ""), words) }
            XCTAssertEqual(seen["printed"], words)
        }
        let pasted = try await paste("x", html: #"<table><tr><th>a</th></tr><tr><td>a \* b</td></tr></table>"#, in: "First.", at: "First.", after: 6)
        XCTAssertTrue(pasted.contains(#"| a \\\* b |"#), pasted)
        for (spaces, kept) in [("&nbsp;", "\u{a0}"), ("&nbsp;&nbsp;", "\u{a0}\u{a0}"), (" &nbsp;", " \u{a0}"), ("&nbsp; ", "\u{a0} "), ("  ", "  ")] {
            let hard = try await paste("x", html: "<table><tr><th>a</th></tr><tr><td>a\(spaces)\\* b</td></tr></table>", in: "First.", at: "First.", after: 6)
            XCTAssertTrue(hard.contains("| a\(kept)\\\\\\* b |"), hard)
        }
        for (html, kept) in [("20\u{202f}<em>kg</em>", "20\u{202f}*kg*"), ("20&#8239;<em>kg</em>", "20\u{202f}*kg*"), ("<b>20</b>\u{3000}kg", "**20**\u{3000}kg"), ("20 \u{202f}<em>kg</em>", "20 \u{202f}*kg*"), ("20<em>\u{202f}kg</em>", "20\u{202f}*kg*"), ("a&#x1202f;b", "a\u{1202f}b"), ("a&#160;<b>b</b>", "a **b**")] {
            // A paste that starts with a rule reaches Lute as it was copied; WebKit reads the others first.
            for rule in ["", "<hr>"] {
                let other = try await paste("x", html: rule + "<table><tr><th>a</th><th>b</th></tr><tr><td>\(html)</td><td>z</td></tr></table>", in: "First.", at: "First.", after: 6)
                let row = other.components(separatedBy: "\n").last { $0.hasPrefix("|") } ?? ""
                XCTAssertEqual(row.components(separatedBy: "|").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ")) }, ["", kept, "z", ""], other)
            }
        }
    }

    func testTheMarksForSpacesStayWhereSomeoneWroteThem() async throws {
        // Swift takes neither of them as an escape.
        let held = String(UnicodeScalar(UInt32(0xFDD5))!), hard = String(UnicodeScalar(UInt32(0xFDD6))!)
        let text = "First\n\nk `data\(held)\u{2003}tail`"
        let edited = try await paste("x", in: text, at: "First", after: 5)
        XCTAssertEqual(edited, "Firstx" + text.dropFirst(5))
        let title = try await paste("x", in: "First\n\n[x](u \"a &#xFDD5; b\")", at: "First", after: 5)
        XCTAssertTrue(title.contains(held) || title.contains("&#xFDD5;"), title)
        for own in ["`&#xFDD5;`", "[x](u \"a &#xFDD5; b\")", "[x](u \"a &#64981B b\")", held, "`\(String(String.UnicodeScalarView((0xFDD5...0xFDDF as ClosedRange<UInt32>).compactMap(UnicodeScalar.init))))`"] {
            let text = own + "\n\n" + inCell(#"_b_\| <b>c</b>"#), seen = try await shown(text)
            XCTAssertEqual(seen["html"], "<em>b</em>| <b>c</b>", own)
            let edited = try await paste("x", in: text, at: "First", after: 5)
            XCTAssertTrue(edited.contains(" <b>c</b> |"), edited)
            XCTAssertTrue(edited.contains(own) || own.contains("&#") && edited.contains(held), edited)
        }
        let every = String(String.UnicodeScalarView((Array(0xFDD5...0xFDDF) + Array(0xE000..<0xF8FF)).compactMap { UnicodeScalar(UInt32($0)) }))
        let full = "First undefined\n\n`\(every)`\n\n" + inCell("k **y**")
        let kept = try await paste("x", in: full, at: "First", after: 5)
        XCTAssertTrue(kept.hasPrefix("Firstx undefined\n\n`\(every)`\n"))
        let pasted = try await paste("x", html: "<p>A&#xFDD6;B</p>", in: "First.", at: "First.", after: 6)
        XCTAssertTrue(pasted.contains("A\(hard)B"), pasted)
    }

    func testATitledLinkOrPictureInATableCellIsPrintedAsOne() async throws {
        let seen = try await shown(inCell(#"see [x](u "a *b") and ![y](v "c")"#))
        XCTAssertEqual(seen["html"], #"see <a href="u" title="a *b">x</a> and <img src="v" alt="y" title="c">"#)
    }

    /// ourostack/ouro-md#518
    func testABarPastedAfterABackslashKeepsBothAndTheirSpace() async throws {
        try await recordEditsSoon()
        for (cell, text, words, code) in [(#"C:\"#, "| q `a  b` ", #"C:\| q a  b w"#, " <code:a  b>"), (#"C:\"#, "| q `a b` ", #"C:\| q a b w"#, " <code:a b>"),
                                          (#"C:\"#, " | q\nr", #"C:\ | q<br>rw"#, ""), (#"C:\"#, "| q", #"C:\| qw"#, "")] {
            _ = try await paste(text, in: inCell(cell), at: #"C:\"#, after: 3)
            try await type("w")
            try await assertSavedCell(shows: words + code)
        }
    }

    func testMoreWordsPastedWithABarAfterABackslashStay() async throws {
        try await recordEditsSoon()
        for (cell, text, words, code) in [(#"C:\"#, "| q/r", #"C:\| q/rw"#, ""), (#"C:\"#, " | q", #"C:\ | qw"#, ""), (#"`C:\`"#, "| q\nr", #"C:\| q rw"#, #" <code:C:\| q rw>"#), (#"`C:\`"#, "| q", #"C:\| qw"#, #" <code:C:\| qw>"#)] {
            _ = try await paste(text, in: inCell(cell), at: #"C:\"#, after: 3)
            try await type("w")
            try await assertSavedCell(shows: words + code)
        }
    }

    func testABackslashPastedBeforeABarKeepsBoth() async throws {
        try await recordEditsSoon()
        for (text, html, words, code) in [(#"C:\"#, nil, #"a C:\| z"#, ""), (#"`q  r` C:\"#, nil, #"a q  r C:\| z"#, " <code:q  r>"), (#"`q r` C:\"#, nil, #"a q r C:\| z"#, " <code:q r>"),
                                          (#"C:\"#, #"<span>C:\</span>"#, #"a C:\| z"#, "")] as [(String, String?, String, String)] {
            _ = try await paste(text, html: html, in: inCell(#"a \| z"#), at: "| z")
            try await assertSavedCell(shows: words + code)
        }
    }

    func testSpacesPastedBeforeABackslashAndABarStay() async throws {
        try await recordEditsSoon()
        for (count, kept, rich) in [(1, 1, false), (1, 1, true), (2, 2, true), (3, 3, true), (4, 3, true)] {
            let text = String(repeating: " ", count: count) + #"C:\"#
            _ = try await paste(text, html: rich ? "<span>\(text)</span>" : nil, in: inCell(#"a\| z"#), at: "| z")
            try await assertSavedCell(shows: "a" + String(repeating: " ", count: kept) + #"C:\| z"#)
            let end = try await saved()
            XCTAssertTrue(end.contains("| a" + String(repeating: " ", count: kept) + #"C:\"#), end.debugDescription)
        }
    }

    func testPastedSpacesLeaveTheOnesAlreadyInTheCellAlone() async throws {
        try await assertPastedSpacesLeaveTheCellAlone(rich: false)
    }

    func testPastedSpacesFromAWebPageLeaveTheOnesAlreadyInTheCellAlone() async throws {
        try await assertPastedSpacesLeaveTheCellAlone(rich: true)
    }

    private func assertPastedSpacesLeaveTheCellAlone(rich: Bool) async throws {
        for (front, back) in [("10", "\u{a0}kg"), ("10\u{a0}", "kg"), ("a", " b"), ("a", "\u{a0}b"), ("a", "b"), ("a ", " b"), ("10\u{a0} ", " kg")] {
            for count in 1...3 {
                let text = String(repeating: " ", count: count) + "x"
                let saved = try await paste(text, html: rich ? "<span>\(text)</span>" : nil, in: inCell(front + back), at: front + back, after: front.count)
                XCTAssertTrue(saved.contains("| Swift | \(front)\(text)\(back) "), "\(front)|\(back), \(count): " + saved.debugDescription)
            }
        }
    }

    func testPastedSpacesLeaveTheOnesBesideFormattingAlone() async throws {
        for rich in [false, true] {
            let html = rich ? "<span> x</span>" : nil
            let bold = try await paste(" x", html: html, in: inCell("**10**\u{a0}kg"), at: "\u{a0}kg")
            XCTAssertTrue(bold.contains("| Swift | **10** x\u{a0}kg |"), bold.debugDescription)
            let first = try await paste(" x", html: html, in: "| 10\u{a0}kg | Green |\n| --- | --- |\n| a | b |", at: "10\u{a0}kg", after: 3)
            XCTAssertTrue(first.contains("| 10\u{a0} xkg | Green |"), first.debugDescription)
            let lines = try await paste("one\ntwo", html: rich ? "<p>one</p><p>two</p>" : nil, in: inCell("10\u{a0}kg"), at: "10\u{a0}kg", after: 3)
            XCTAssertTrue(lines.range(of: "| Swift | 10\u{a0}one(<br />)+twokg |", options: .regularExpression) != nil, lines.debugDescription)
            let part = try await paste(" x", html: html, in: inCell("10\u{a0}kg **net**"), at: "10\u{a0}kg", after: 3, selecting: 2)
            XCTAssertTrue(part.contains("| Swift | 10\u{a0} x **net** |"), part.debugDescription)
            for (cell, last, kept) in [("10\u{a0}kg **net**", "net", ""), ("10\u{a0}kg **net**", "ne", "**t**"), ("10\u{a0}kg [net](u)", "ne", "[t](u)")] {
                let across = try await paste(" x", html: html, in: inCell(cell), at: "10\u{a0}kg", after: 3, through: last)
                XCTAssertTrue(across.contains("| Swift | 10\u{a0} x\(kept) "), "\(cell), \(last): " + across.debugDescription)
            }
        }
    }

    func testPastingOverADoubleClickedWordInACellKeepsTheSpacesAroundIt() async throws {
        for (cell, text, expected) in [("10\u{a0}kg z", " x", "10\u{a0} x z"), ("a kg z", " x", "a  x z"), ("a kg z", "x", "a x z"),
                                       ("a kg z", " one\ntwo ", "a  one<br />two  z")] {
            model.bridge?.setMarkdown(inCell(cell) + "\n")
            try await Task.sleep(for: .milliseconds(300))
            let place = try await web.callAsyncJavaScript("""
            const walk = document.createTreeWalker(document.querySelector('.vditor-ir td:last-child'), NodeFilter.SHOW_TEXT);
            while (walk.nextNode() && !walk.currentNode.data.includes('kg'));
            const word = document.createRange(), at = walk.currentNode.data.indexOf('kg');
            word.setStart(walk.currentNode, at); word.setEnd(walk.currentNode, at + 2);
            const box = word.getBoundingClientRect();
            window.clickedTwice = new Promise(done => document.addEventListener('click', event => { if (event.detail === 2) setTimeout(done); }));
            return [box.left + box.width / 2, box.top + box.height / 2];
            """, contentWorld: .page) as? [Double]
            let middle = try XCTUnwrap(place)
            let point = web.convert(NSPoint(x: middle[0], y: web.isFlipped ? middle[1] : web.bounds.height - middle[1]), to: nil)
            for clicks in 1...2 {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                 windowNumber: window.windowNumber, context: nil, eventNumber: clicks, clickCount: clicks, pressure: 1))
                    if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
                }
            }
            // WebKit gives the page one press at a time, so on a busy Mac the second can come well after the first.
            let selected = try await web.callAsyncJavaScript("""
            await Promise.race([window.clickedTwice, new Promise(done => setTimeout(done, 5000))]);
            return getSelection().toString();
            """, contentWorld: .page) as? String
            XCTAssertEqual(selected, "kg", "The double-click has to select the word")
            let saved = try await pasteAtCaret(text)
            XCTAssertTrue(saved.range(of: "\\| Swift \\| \(expected) +\\|", options: .regularExpression) != nil, "\(cell), \(text): " + saved.debugDescription)
        }
    }

    func testPastingOverWordsInACellKeepsNonBreakingSpaces() async throws {
        for (text, expected) in [(" \u{a0}x", "a \u{a0}x z"), ("x\u{a0} ", "a x\u{a0} z"), ("x\u{a0}\t ", "a x\u{a0} z")] {
            let saved = try await paste(text, in: inCell("a kg z"), at: "kg", selecting: 2)
            XCTAssertTrue(saved.contains("| Swift | \(expected) |"), saved.debugDescription)
        }
        // The caret can be in another cell before the paste is done.
        model.bridge?.setMarkdown("| 5 kg | 6\u{a0}kg |\n| --- | --- |\n")
        try await Task.sleep(for: .milliseconds(300))
        let saved = try await web.callAsyncJavaScript("""
        const [first, second] = Array.from(document.querySelectorAll('.vditor-ir th'), cell => cell.firstChild);
        document.querySelector('.vditor-ir .vditor-reset').focus();
        getSelection().setBaseAndExtent(first, 0, first, 1);
        const data = new DataTransfer();
        data.setData('text/plain', '7');
        first.parentElement.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
        getSelection().collapse(second, 1);
        await new Promise(done => setTimeout(done, 300));
        return window.ouro.getValue();
        """, contentWorld: .page) as? String
        XCTAssertTrue(try XCTUnwrap(saved).contains("| 7 kg | 6\u{a0}kg |"), saved.debugDescription)
    }

    func testWordsPastedInACellTakeTheFormattingTheyReplace() async throws {
        for (open, close) in [("**", "**"), ("*", "*"), ("~~", "~~"), ("[", "](https://e.com)")] {
            let saved = try await paste("one\ntwo", in: inCell("a \(open)net\(close) z"), at: "net", selecting: 3)
            XCTAssertTrue(saved.contains("| Swift | a \(open)one<br />two\(close) z |"), saved.debugDescription)
        }
        for mark in ["**", "*", "~~"] {
            let saved = try await paste("one\ntwo", in: inCell("\(mark)a\(mark) mid \(mark)b\(mark)"), at: " mid ", selecting: 5)
            XCTAssertTrue(saved.contains("| Swift | \(mark)a\(mark)one<br />two\(mark)b\(mark) |"), saved.debugDescription)
        }
        for cell in ["a [net](https://e.com) z", "[net](https://e.com)"] {
            let saved = try await paste(" x", in: inCell(cell), at: "net", selecting: 3)
            XCTAssertTrue(saved.contains("x](https://e.com)"), saved.debugDescription)
        }
        for mark in ["**", "*", "~~"] {
            let saved = try await paste(" x", in: inCell("\(mark)a\(mark) mid \(mark)b\(mark)"), at: " mid ", selecting: 5)
            XCTAssertTrue(saved.contains("| Swift | \(mark)a\(mark) x\(mark)b\(mark) |"), saved.debugDescription)
        }
        for back in ["\u{a0}kg", "\u{a0}\u{a0}kg", "kg", " kg", " **kg**"] {
            let saved = try await paste("one\ntwo ", in: inCell("10" + back), at: "10", after: 2)
            XCTAssertTrue(saved.contains("| Swift | 10one<br />two \(back) |"), saved.debugDescription)
        }
    }

    func testASpaceBesideAWrittenNonBreakingOneStaysInACell() async throws {
        for cell in ["**Total: &nbsp;**", "*a &nbsp;*", "~~a &nbsp;~~", "k &nbsp;**b**"] {
            let saved = try await paste("x", in: inCell(cell), at: "First", after: 5)
            XCTAssertTrue(saved.contains("| Swift | \(cell) |"), saved.debugDescription)
            let printed = try await shown(inCell(cell))["html"]
            XCTAssertTrue(printed?.contains(" &nbsp;") == true, "\(cell): \(printed.debugDescription)")
        }
    }

    func testASpaceTypedBeforeAPasteInACellIsAPlainOne() async throws {
        for (text, expected) in [("x", "10 x"), (" x", "10  x"), ("one\ntwo", "10 one<br />two"), (" one\ntwo", "10  one<br />two")] {
            _ = try await paste("0", in: inCell("1"), at: "1", after: 1)
            try await type(" ")
            let saved = try await pasteAtCaret(text)
            XCTAssertTrue(saved.contains("| Swift | \(expected) "), text + ": " + saved.debugDescription)
        }
        _ = try await paste("a ", in: inCell("1"), at: "1", after: 1)
        let lines = try await pasteAtCaret("one\ntwo")
        XCTAssertTrue(lines.contains("| Swift | 1a one<br />two "), lines.debugDescription)
        _ = try await paste("a ", in: inCell("1"), at: "1", after: 1)
        let twice = try await pasteAtCaret(" b")
        XCTAssertTrue(twice.contains("| Swift | 1a  b "), twice.debugDescription)
        for undone in [false, true] {
            _ = try await paste("x ", in: inCell("10\u{a0}kg"), at: "10\u{a0}kg", after: 3)
            if undone {
                // Vditor adds an undo step some time after an edit.
                try await Task.sleep(for: .seconds(1))
                let before = try await web.evaluateJavaScript("window.ouro.undo(); window.ouro.getValue()") as? String
                XCTAssertTrue(before?.contains("| 10\u{a0}kg |") == true, before.debugDescription)
            }
            let saved = try await pasteAtCaret("y")
            XCTAssertTrue(saved.contains("| Swift | 10\u{a0}\(undone ? "" : "x ")ykg |"), saved.debugDescription)
        }
    }

    func testATypedSpaceInACellIsAPlainOneAfterUndoAndRedo() async throws {
        try await assertTypedAfterSteps("1", [" ", "undo", "redo"], "1**net** y")
    }

    func testATypedSpaceInACellIsAPlainOneAfterTheNextOneIsUndone() async throws {
        try await assertTypedAfterSteps("1", [" ", " ", "undo"], "1**net** y")
    }

    func testUndoingAPasteInACellLeavesTheCaretBehindTheSpaceTypedBeforeIt() async throws {
        try await assertTypedAfterSteps("1", html: nil, [" ", "paste", "undo"], "1net y")
        try await assertTypedAfterSteps("1", [" ", "paste", "undo"], "1**net** y")
    }

    func testATypedSpaceInACellWithAFormulaIsAPlainOneAfterUndo() async throws {
        try await assertTypedAfterSteps("$x^2$ 1", [" ", "paste", "undo"], "$x^2$ 1**net** y")
    }

    func testATypedSpaceInACellWithAFormulaIsAPlainOneAfterUndoAndRedo() async throws {
        // The formula isn't drawn yet when the space comes back.
        try await assertTypedAfterSteps("$x^2$ 1", [" ", "undo", "redo"], "$x^2$ 1**net** y")
    }

    func testANonBreakingSpaceTypedInACellComesBackWithUndo() async throws {
        try await assertTypedAfterSteps("1", ["\u{a0}", "delete", " ", "undo", "undo"], "1**net**\u{a0}y", ways: [true])
    }

    /// Pastes "net" behind the 1, takes the steps, then types or pastes a y.
    private func assertTypedAfterSteps(_ cell: String, html: String? = "<b>net</b>", _ steps: [String], _ expected: String,
                                       ways: [Bool] = [false, true], line: UInt = #line) async throws {
        try await recordEditsSoon()
        let undoSteps = "window.__ouroEditor.vditor.undo.ir.undoStack.length"
        for pastes in ways {
            let place = cell == "1" ? "1" : " 1"
            _ = try await paste("net", html: html, in: inCell(cell), at: place, after: place.count)
            try await Task.sleep(for: .milliseconds(500))
            for step in steps {
                if step == "undo" || step == "redo" {
                    _ = try await web.evaluateJavaScript("window.ouro.\(step)()")
                } else {
                    let before = try await web.evaluateJavaScript(undoSteps) as? Int
                    switch step {
                    case "delete": _ = try await web.evaluateJavaScript("document.execCommand('delete')")
                    case "paste": _ = try await pasteAtCaret("x ")
                    default: try await type(step)
                    }
                    // Until this edit is an undo step of its own, the next one would join it.
                    var now = before
                    for _ in 0..<50 where now == before {
                        try await Task.sleep(for: .milliseconds(100))
                        now = try await web.evaluateJavaScript(undoSteps) as? Int
                    }
                    XCTAssertNotEqual(now, before, "\(step.debugDescription) in \(steps) never became an undo step", line: line)
                }
                try await Task.sleep(for: .milliseconds(300))
            }
            if pastes { _ = try await pasteAtCaret("y") } else { try await type("y") }
            let after = try await saved()
            XCTAssertTrue(after.contains("| Swift | \(expected) |"), "\(cell) \(steps), pasted: \(pastes): \(after.debugDescription)", line: line)
        }
    }

    /// Vditor waits 800 ms after an edit before it makes an undo step and draws the cell again.
    private func recordEditsSoon() async throws {
        _ = try await web.evaluateJavaScript("window.__ouroEditor.vditor.options.undoDelay = 100")
    }

    func testUndoGoesToItsOwnEditAfterAPasteThatWasDeletedAgain() async throws {
        _ = try await paste("net", html: "<b>net</b>", in: inCell("1"), at: "1", after: 1)
        try await Task.sleep(for: .seconds(1))
        try await type(" ")
        try await Task.sleep(for: .seconds(1))
        let steps = "window.__ouroEditor.vditor.undo.ir.undoStack.length"
        let before = try await web.evaluateJavaScript(steps) as? Int
        _ = try await pasteAtCaret("y")
        _ = try await web.evaluateJavaScript("document.execCommand('delete')")
        try await Task.sleep(for: .seconds(1))
        let after = try await web.evaluateJavaScript(steps) as? Int
        XCTAssertEqual(after, before, "the paste and its deletion made an undo step, so this shows nothing")
        _ = try await paste("y", in: "", at: "Swift", after: 5, replacingDocument: false)
        try await Task.sleep(for: .seconds(1))
        _ = try await web.evaluateJavaScript("window.ouro.undo()")
        try await type("y")
        let saved = try await saved()
        XCTAssertTrue(saved.contains("| Swifty | 1**net**"), saved.debugDescription)
    }

    private func pasteAtCaret(_ text: String) async throws -> String {
        let result = try await web.callAsyncJavaScript("""
        const data = new DataTransfer();
        data.setData('text/plain', text);
        getSelection().anchorNode.parentElement.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
        await new Promise(done => setTimeout(done, 300));
        return window.ouro.getValue();
        """, arguments: ["text": text], contentWorld: .page)
        return result as? String ?? ""
    }

    /// Saves, opens what was saved, and saves that again after an edit elsewhere.
    private func assertSavedCell(shows words: String, line: UInt = #line) async throws {
        // Vditor draws the cell again after typing.
        try await Task.sleep(for: .milliseconds(400))
        let first = try await saved().trimmingCharacters(in: .newlines)
        // Vditor writes one or two empty lines between a paragraph and a table.
        XCTAssertEqual(first.replacingOccurrences(of: "\n\n\n", with: "\n\n").components(separatedBy: "\n").count, 5, first, line: line)
        let columns = first.replacingOccurrences(of: "`[^`]*`", with: "", options: .regularExpression).replacingOccurrences(of: #"\\"#, with: "").replacingOccurrences(of: #"\|"#, with: "").components(separatedBy: "\n").suffix(3).map { $0.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) } }
        XCTAssertEqual(columns.map(\.count), [4, 4, 4], first, line: line)
        XCTAssertEqual(columns.first.map { Array($0.dropFirst().prefix(2)) }, ["Boat", "Colour"], first, line: line)
        XCTAssertEqual(columns.last?.dropFirst().first, "Swift", first, line: line)
        let seen = try await shown(first)
        XCTAssertEqual(seen["page"], words, first, line: line)
        XCTAssertEqual(seen["printed"], words, first, line: line)
        let again = try await paste("x", in: first, at: "First", after: 5)
        XCTAssertEqual(again, "Firstx" + first.dropFirst(5), line: line)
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
