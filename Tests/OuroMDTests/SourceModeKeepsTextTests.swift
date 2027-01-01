import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// Source mode saves its own text, and Lute left parts of the document out of it (ourostack/ouro-md#357, #358, #360).
@MainActor
final class SourceModeKeepsTextTests: XCTestCase {
    private let text = """
    ---
    title: Boats
    ---

    # Boats #

    Harbour
    ---

      ## Reef ##

     A line with a space before it.
    **Two** spaces end this line,\u{20}\u{20}
    and a backslash this one.\\
    See [this](https://example.com "a <b>bold</b> &amp; title") and [that][1].

    | A<br>B | C &amp; D |
    | --- | --- |
    | <!-- note --> x | <img src="x.png" width="20"> <wbr> <kbd>K</kbd> |

    [1]: https://example.com "Title"

    > | Quote |
    > | --- |
    > | cell |

    - Item
      - Nested item
        its second line

      | List |
      | --- |
      | a<br>b |

    ```js title="a.js" {1,3}
    let a = "$&"
    ```

        indented code
          deeper

    End.

    """

    /// Blank lines are left out: Vditor tidies those.
    private func written(_ text: String) -> [String] {
        text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private var model: AppModel!
    private var window: NSWindow!

    override func tearDown() async throws {
        model?.teardown()
        window?.close()
        // XCTest keeps every test case until the run ends, and with it what it holds: an editor page is a process of its own.
        model = nil
        window = nil
    }

    private func sourceEditor() async throws -> WKWebView {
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
        for _ in 0..<200 where !model.isReady { try await Task.sleep(for: .milliseconds(50)) }
        let web = try XCTUnwrap(editor(in: host))
        web.configuration.preferences.inactiveSchedulingPolicy = .none
        return web
    }

    /// Types after `words`, or at the start of the line `down` lines below, with a Return for each line end. Gives the
    /// whole file back, blank lines too.
    private func typing(_ keys: String, after words: String, down: Int = 0, in text: String, _ web: WKWebView) async throws -> String {
        let result = try await web.callAsyncJavaScript("""
        const editor = window.__ouroEditor, pause = ms => new Promise(done => setTimeout(done, ms));
        editor.setValue(text, true);
        const side = document.querySelector('.vditor-sv'), walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
        let node;
        while (!node && walk.nextNode()) if (walk.currentNode.data.includes(words)) node = walk.currentNode;
        if (!node) return 'not found: ' + words;
        side.focus();
        getSelection().collapse(node, node.data.indexOf(words) + words.length);
        for (let left = down; left > 0 && walk.nextNode();) {
          if (walk.currentNode.data === '\\n' && --left === 0) getSelection().collapse(walk.currentNode, 1);
        }
        for (const key of keys) {
          if (key === '\\n') {
            getSelection().anchorNode.parentElement.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', bubbles: true, cancelable: true }));
          } else { document.execCommand('insertText', false, key); }
          await pause(10);
        }
        return editor.getValue().trimEnd();
        """, arguments: ["text": text, "words": words, "down": down, "keys": keys], contentWorld: .page) as? String
        return try XCTUnwrap(result)
    }

    func testTypingAndReturnKeepTheLinesAround() async throws {
        let web = try await sourceEditor()
        func check(_ text: String, after words: String, type keys: String, gives expected: String, line: UInt = #line) async throws {
            let now = try await typing(keys, after: words, in: text, web)
            XCTAssertEqual(now, expected, line: line)
        }
        // Lute numbers a list's items and spaces their markers its own way, and Return reads the markers.
        try await check("1. one\n1. two\n1. three\n\nend", after: "two", type: "\nz", gives: "1. one\n2. two\n3. z\n4. three\n\nend")
        try await check("8. a\n9. b\n   - c\n\nend", after: "a", type: "\nz", gives: "8. a\n9. z\n10. b\n    - c\n\nend")
        try await check("-   a\n-   b\n\nend", after: "b", type: "\nz", gives: "-   a\n-   b\n-   z\n\nend")
        try await check("- a\n\t- [X] b\n\nend", after: "b", type: "z", gives: "- a\n\t- [X] bz\n\nend")
        let quotes = "> | A |\n> | --- |\n> | a |\n\n> | A |\n> | --- |\n> | bb |\n\nend"
        try await check(quotes, after: "bb", type: "z", gives: quotes.replacingOccurrences(of: "bb", with: "bbz"))
        try await check("a\r\nb\r\n\r\nend\r\n", after: "a", type: "z", gives: "az\nb\n\nend")
        try await check("see [a][1]\n\n[1]: http://x\n\nend", after: "http://x", type: "/abc", gives: "see [a][1]\n\n[1]: http://x/abc\n\nend")
        try await check("a[^1]\n\n[^1]: one\n\n    two\n\nend", after: "two", type: "\nz", gives: "a[^1]\n\n[^1]: one\n\n    two\n    z\n\nend")
        // Lute closes code and maths that aren't closed yet.
        try await check("a\n\n# after", after: "a", type: "\n\n```\nx", gives: "a\n\n```\nx\n```\n\n# after")
        try await check("a\n\n# after", after: "a", type: "\n\n$$\nx", gives: "a\n\n$$\nx\n$$\n\n# after")
        try await check("one\n\n    code\n      more\n\nend", after: "more", type: "z", gives: "one\n\n    code\n      morez\n\nend")
        try await check("one\n\n***\n\nTitle\n---\n\nend", after: "end", type: "z", gives: "one\n\n***\n\nTitle\n---\n\nendz")
    }

    private func waitForEditorCondition(_ what: String, _ script: String) async throws {
        let web = try XCTUnwrap(window.contentView.flatMap { view in
            func find(_ view: NSView) -> WKWebView? {
                (view as? WKWebView) ?? view.subviews.lazy.compactMap { find($0) }.first
            }
            return find(view)
        })
        for _ in 0..<100 {
            if try await web.evaluateJavaScript(script) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out waiting for \(what)")
    }

    func testTypingKeepsBlankLinesInLists() async throws {
        let web = try await sourceEditor()
        let cases = [
            "- item\n\n  line one",
            "- one\n\n  ```\n  code\n  ```",
            "- one\n\n      code",
            "1. one\n\n   under",
            "- one\n\n- two",
            "- top\n\n  - one\n\n  - two",
            "- one\n \t\n\n  under",
            "- one\n\n  ```\n  before\n  \n  after\n  ```",
            "> one\n>\n> two"
        ]
        for list in cases {
            let text = list + "\n\nend"
            let outside = try await typing("z", after: "end", in: text, web)
            XCTAssertEqual(outside, text + "z", "typing outside: \(list)")
            let inside = try await typing("z", after: "one", in: text, web)
            XCTAssertEqual(inside, text.replacingOccurrences(of: "one", with: "onez", options: [], range: text.range(of: "one")),
                           "typing inside: \(list)")
        }
        // Lines of spaces at the end of the file stay too. `typing` trims the end, so look at the whole file.
        for tail in ["\n   \n", "\n\n\t\n"] {
            _ = try await typing("z", after: "one", in: "one" + tail, web)
            let saved = try await web.evaluateJavaScript("window.__ouroEditor.getValue()") as? String
            XCTAssertEqual(saved, "onez" + tail)
        }
        // Lute draws lines of spaces here that the file doesn't have.
        let table = "- one\n\n  | A |\n  | --- |\n  | cell |"
        _ = try await typing("z", after: "one", in: table, web)
        let saved = try await web.evaluateJavaScript("window.__ouroEditor.getValue()") as? String ?? ""
        XCTAssertEqual(saved.trimmingCharacters(in: .newlines), table.replacingOccurrences(of: "one", with: "onez"))
        let under = try await typing("z", after: "one", in: "- one\n  ~~~\n  code\n  ~~~\n  under\n\nend", web)
        XCTAssertEqual(under, "- onez\n  ~~~\n  code\n  ~~~\n  under\n\nend")
        // And an empty line under a rule.
        let ruled = try await typing("zyx", after: "data", in: "pre\n\n---\nitem: data\n---\n\nend", web)
        XCTAssertEqual(ruled, "pre\n\n---\nitem: datazyx\n---\n\nend")
    }

    /// After the first letter the editor redraws one block at a time, so splitting a list in half would add fences or spaces.
    func testTypingSeveralLettersKeepsListsWhole() async throws {
        let web = try await sourceEditor()
        let cases: [(text: String, places: [String])] = [
            ("- one\n\n  ```\n  aa\n\n  bb\n\n  cc\n  ```\n\nend", ["one", "aa", "bb", "cc", "end"]),
            ("- a\n\n  - bb\n\n    - cc\n\n    - dd\n\nend", ["bb", "cc", "dd", "end"]),
            ("- one\n\n  | A | B |\n  | --- | --- |\n  | aa | bb |\n\nend", ["one", "aa", "end"])
        ]
        for (text, places) in cases {
            for place in places {
                let expected = text.replacingOccurrences(of: place, with: place + "zyx")
                let now = try await typing("zyx", after: place, in: text, web)
                XCTAssertEqual(now, expected, "typing after \(place)")
            }
        }
        let numbered = try await typing("\nzyx", after: "aa", in: "1. aa\n\n2. bb\n\n3. cc\n\nend", web)
        XCTAssertEqual(numbered, "1. aa\n2. zyx\n\n3. bb\n\n4. cc\n\nend")
    }

    /// The cursor starts at the far left of an empty line, where Lute would take what's typed as the end of the list.
    func testTypingOnAnEmptyLineInAListsCodeKeepsTheCodeWhole() async throws {
        let web = try await sourceEditor()
        for (open, close) in [("```", "```"), ("~~~js", "~~~"), ("$$", "$$")] {
            let text = "- one\n\n  \(open)\n  aa\n\n\n  bb\n  \(close)\n\nend"
            for down in [1, 2] {
                let typed = try await typing("zyx", after: "aa", down: down, in: text, web)
                let lines = down == 1 ? "  zyx\n\n" : "\n  zyx\n"
                XCTAssertEqual(typed, text.replacingOccurrences(of: "aa\n\n\n", with: "aa\n" + lines), "\(open), \(down) down")
                let returned = try await typing("\nz", after: "aa", down: down, in: text, web)
                XCTAssertEqual(written(returned).filter { !$0.isEmpty }, ["- one", "  \(open)", "  aa", "  z", "  bb", "  \(close)", "end"],
                               "Return, \(open), \(down) down")
            }
        }
        let nested = "1. a\n   - b\n\n     ```\n     aa\n\n     ```\n\nend"
        let inner = try await typing("z", after: "aa", down: 1, in: nested, web)
        XCTAssertEqual(inner, nested.replacingOccurrences(of: "aa\n\n", with: "aa\n     z\n"))
        // Several letters at once, pasted words and an input method's words go in the same way.
        let code = "- one\n\n  ~~~\n  aa\n\n  bb\n  ~~~\n\nend", filled = code.replacingOccurrences(of: "aa\n\n", with: "aa\n  \u{6f22}\u{5b57}\n")
        func edit(_ script: String) async throws -> String {
            _ = try await typing("", after: "aa", down: 1, in: code, web)
            _ = try await web.evaluateJavaScript(script + "; 1")
            try await Task.sleep(for: .milliseconds(100))
            let now = try await web.evaluateJavaScript("window.__ouroEditor.getValue().trimEnd()") as? String
            return try XCTUnwrap(now)
        }
        let together = try await edit("document.execCommand('insertText', false, '\u{6f22}\u{5b57}')")
        XCTAssertEqual(together, filled)
        for (words, expected) in [("\u{6f22}\u{5b57}", filled), (" ", code.replacingOccurrences(of: "aa\n\n", with: "aa\n   \n"))] {
            let pasted = try await edit("""
            (() => {
              const data = new DataTransfer();
              data.setData('text/plain', '\(words)');
              getSelection().anchorNode.parentElement.dispatchEvent(new ClipboardEvent('paste', { bubbles: true, cancelable: true, clipboardData: data }));
            })()
            """)
            XCTAssertEqual(pasted, expected, "pasted “\(words)”")
        }
        _ = try await edit("")
        window.makeFirstResponder(web)
        let input = try XCTUnwrap(web as AnyObject as? NSTextInputClient)
        let anywhere = NSRange(location: NSNotFound, length: 0)
        input.setMarkedText("\u{304b}\u{3093}", selectedRange: NSRange(location: 2, length: 0), replacementRange: anywhere)
        try await Task.sleep(for: .milliseconds(100))
        input.insertText("\u{6f22}\u{5b57}", replacementRange: anywhere)
        try await Task.sleep(for: .milliseconds(200))
        let composed = try await web.evaluateJavaScript("window.__ouroEditor.getValue().trimEnd()") as? String
        XCTAssertEqual(composed, filled, "composed")
        // In an HTML block a fence is only text, so nothing is added.
        let html = "<pre>\n- item\n  ~~~\n  aa\n\n  bb\n  ~~~\n</pre>"
        let raw = try await typing("z", after: "aa", down: 1, in: html, web)
        XCTAssertEqual(raw, html.replacingOccurrences(of: "aa\n\n", with: "aa\nz\n"))
        let afterHTML = "<pre>\n- item\n</pre>\n\n  ~~~\n  aa\n\n  bb\n  ~~~\n\nend"
        let apart = try await typing("z", after: "aa", down: 1, in: afterHTML, web)
        XCTAssertEqual(apart, afterHTML.replacingOccurrences(of: "aa\n\n", with: "aa\nz\n"))
        // Outside a list the letter stays where it was typed.
        let plain = try await typing("z", after: "aa", down: 1, in: "  ```\n  aa\n\n  ```\n\nend", web)
        XCTAssertEqual(plain, "  ```\n  aa\nz\n  ```\n\nend")
    }

    func testTypingKeepsNonbreakingSpacesInSourceMode() async throws {
        let web = try await sourceEditor()
        let text = "10\u{00a0}km\n\n- a\u{00a0}b\n\n| c\u{00a0}d |\n\nother"
        let edited = try await typing("X", after: "other", in: text, web)
        XCTAssertEqual(edited.filter { $0 == "\u{00a0}" }.count, 3, edited)
        XCTAssertTrue(edited.contains("10\u{00a0}km"), edited)
        XCTAssertTrue(edited.contains("- a\u{00a0}b"), edited)
        XCTAssertTrue(edited.contains("| c\u{00a0}d |"), edited)
        XCTAssertTrue(edited.hasSuffix("otherX"), edited)
    }

    /// The normal view writes the text its own way, so Source mode has to get the file's own.
    func testSwitchingToSourceModeKeepsTheFilesOwnText() async throws {
        let web = try await sourceEditor()
        func show(_ mode: String) async throws {
            model.setMode(mode)
            for _ in 0..<100 {
                let now = try? await web.evaluateJavaScript("window.__ouroEditor.vditor.currentMode") as? String
                if now == mode { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let actualMode = try? await web.evaluateJavaScript("window.__ouroEditor.vditor.currentMode") as? String
            XCTAssertEqual(actualMode, mode, "timed out waiting for Vditor mode \(mode)")
            // Keep the short settling interval after the mode predicate: Vditor's redraw can still be in flight.
            try await Task.sleep(for: .milliseconds(300))
        }
        func value() async throws -> String {
            try await web.evaluateJavaScript("window.ouro.getValue()") as? String ?? ""
        }
        try await show("ir")
        model.bridge?.setMarkdown(text)
        // Allow the normal-mode redraw to settle before checking its serialization.
        try await waitForEditorCondition("normal-mode document rendered", "document.querySelector('.vditor-ir .vditor-reset')?.textContent.includes('End.') === true")
        let normal = try await value()
        XCTAssertFalse(normal.contains("\n A line"), "the normal view no longer drops this space, so this test shows nothing")
        try await show("sv")
        let source = try await value()
        XCTAssertEqual(written(source), written(text))

        // Words typed in the normal view come along, also straight after typing.
        try await show("ir")
        _ = try await web.evaluateJavaScript("""
        (() => {
          const page = document.querySelector('.vditor-ir .vditor-reset'), walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
          while (walk.nextNode() && !walk.currentNode.data.includes('End.')) {}
          page.focus();
          getSelection().collapse(walk.currentNode, walk.currentNode.data.indexOf('End.') + 4);
          document.execCommand('insertText', false, 'X');
          return 1;
        })()
        """)
        try await show("sv")
        let typed = try await value()
        XCTAssertTrue(typed.contains("End.X"), typed)

        // Each time Vditor draws a table it drops the space in front of bold text, and reports the text that way.
        try await show("ir")
        model.bridge?.setMarkdown("| A |\n| --- |\n| see the **bold** x |\n")
        // Allow the table redraw to settle before inserting and checking its reported Markdown.
        try await waitForEditorCondition("table cell rendered", "document.querySelector('.vditor-ir td')?.textContent.includes('bold') === true")
        _ = try await web.callAsyncJavaScript("""
        const cell = document.querySelector('.vditor-ir td').lastChild;
        document.querySelector('.vditor-ir .vditor-reset').focus();
        getSelection().collapse(cell, cell.data.length);
        document.execCommand('insertText', false, 'y');
        window.ouro.getValue();
        """, arguments: [:], contentWorld: .page)
        // Wait for the inserted text to reach IR serialization; exact spacing recovery is asserted after switching to Source.
        try await waitForEditorCondition("table edit serialized", "window.ouro.getValue().includes('xy')")
        try await show("sv")
        let cell = try await value()
        XCTAssertTrue(cell.contains("| see the **bold** xy |"), cell)
    }

    func testTypingKeepsEverythingElseInTheFile() async throws {
        let web = try await sourceEditor()
        func value() async throws -> String {
            try await web.evaluateJavaScript("window.__ouroEditor ? window.__ouroEditor.getValue() : ''") as? String ?? ""
        }
        func waitForMode(_ mode: String) async throws {
            for _ in 0..<100 {
                let now = try? await web.evaluateJavaScript("window.__ouroEditor.vditor.currentMode") as? String
                if now == mode { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTFail("never got to \(mode)")
        }

        model.bridge?.setMarkdown(text)
        for _ in 0..<100 where !(try await value()).contains("End.") { try await Task.sleep(for: .milliseconds(50)) }
        let opened = try await value()
        XCTAssertEqual(written(opened), written(text), "opened")

        // Changing the view makes the editor anew, with the text already in it. Mark the old object so
        // the same-mode predicate cannot succeed against it before the replacement editor is installed.
        _ = try await web.evaluateJavaScript("window.__ouroEditor.__ouroOldOutlineEditor = true")
        model.bridge?.setOutline(!model.showOutline)
        for _ in 0..<100 {
            let isReplacementReady = try await web.evaluateJavaScript("window.__ouroEditor && !window.__ouroEditor.__ouroOldOutlineEditor && window.__ouroEditor.vditor.currentMode === 'sv' && window.__ouroEditor.getValue().includes('End.')") as? Bool
            if isReplacementReady == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let isReplacementReady = try await web.evaluateJavaScript("window.__ouroEditor && !window.__ouroEditor.__ouroOldOutlineEditor && window.__ouroEditor.vditor.currentMode === 'sv' && window.__ouroEditor.getValue().includes('End.')") as? Bool
        XCTAssertEqual(isReplacementReady, true, "timed out waiting for the rebuilt source editor")
        let again = try await value()
        XCTAssertEqual(written(again), written(text), "made anew")

        XCTAssertTrue(window.makeFirstResponder(web))
        var expected = text
        for (words, typed) in [("End.", "Z"), ("cell |", "Y"), ("before it.", "X"), ("second line", "V"), ("deeper", "U"), ("B | C", "W")] {
            let found = try await web.evaluateJavaScript("""
            (() => {
              const side = document.querySelector('.vditor-sv'), walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
              while (walk.nextNode()) {
                const at = walk.currentNode.data.indexOf('\(words)');
                if (at >= 0) { side.focus(); getSelection().collapse(walk.currentNode, at); return true; }
              }
              return false;
            })()
            """) as? Bool
            XCTAssertEqual(found, true, words)
            NSApp.sendAction(#selector(NSResponder.insertText(_:)), to: web, from: typed)
            expected = expected.replacingOccurrences(of: words, with: typed + words)
            var now = ""
            for _ in 0..<40 where !now.contains(typed + words) {
                try await Task.sleep(for: .milliseconds(50))
                now = try await value()
            }
            XCTAssertEqual(written(now), written(expected), "typed \(typed)")
        }
        // Pasting puts text in another way.
        _ = try await web.evaluateJavaScript("""
        (() => {
          const side = document.querySelector('.vditor-sv'), walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
          while (walk.nextNode() && !walk.currentNode.data.includes('before it.')) {}
          getSelection().collapse(walk.currentNode, walk.currentNode.data.indexOf('before it.') + 10);
          const data = new DataTransfer();
          data.setData('text/plain', 'mine');
          side.dispatchEvent(new ClipboardEvent('paste', { bubbles: true, cancelable: true, clipboardData: data }));
          return 1;
        })()
        """)
        var pasted = ""
        for _ in 0..<40 where !pasted.contains("before it.mine") {
            try await Task.sleep(for: .milliseconds(50))
            pasted = try await value()
        }
        expected = expected.replacingOccurrences(of: "before it.", with: "before it.mine")
        XCTAssertEqual(written(pasted), written(expected), "pasted")

        // The outline finds a heading by its marker.
        let markers = try await web.evaluateJavaScript("[...document.querySelectorAll('.vditor-sv [data-type=heading-marker]')].map(m => m.textContent.trim())") as? [String] ?? []
        XCTAssertTrue(markers.contains("---") && markers.contains("##"), "\(markers)")

        let drawn = try await web.evaluateJavaScript("document.querySelectorAll('.vditor-sv img, .vditor-sv kbd').length") as? Int
        XCTAssertEqual(drawn, 0, "HTML is text on the typing side")
    }
}
