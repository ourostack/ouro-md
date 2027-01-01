import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// ourostack/ouro-md#439 and #442: an edit changes its own lines in the file, and leaves every other line as it was.
@MainActor
final class EditingKeepsTheRestTests: XCTestCase {
    private var file: URL!
    private var model: AppModel!
    private var window: NSWindow!
    private var web: WKWebView!

    private let one = "First line.\n\n| a \\| b | c |\n| --- | --- |\n| d | e |\n"
    private lazy var two = one + "\nMiddle words\n\n| f | g |\n| :-- | --: |\n| see the **long** cell | k |\n"
    private let quote = "First line.\n\n> Quoted words.\n>\n> | a \\| b | c |\n> | --- | --- |\n> | dd | e |\n\nLast words\n"
    /// What else the normal view writes its own way, and tables it reads differently (ourostack/ouro-md#429).
    private let rest = "First line.\n\n\n1. one\n1. two\n    - deeper\n\nTitle\n===\n***\nhard  \nbreak\n\n```swift\nlet a = 1\n```\n\n" +
        "a \\| b | c\n--- | ---\ndd | e\n\n- item\n\n  | a | b |\n  |---|---|\n  | dd | e |\n\nSee [one][1].\n\n[1]: https://e.com \"Title\"\n\nLast words"

    override func setUp() async throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("keeps-\(UUID().uuidString).md")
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
        web.configuration.preferences.inactiveSchedulingPolicy = .none
    }

    override func tearDown() async throws {
        model.teardown()
        window.close()
        try? FileManager.default.removeItem(at: file)
    }

    private func open(_ text: String) async throws {
        try text.write(to: file, atomically: true, encoding: .utf8)
        model.loadInitialFile(file.path)
        try await waitForPage(text)
    }

    private func waitForPage(_ text: String) async throws {
        for _ in 0..<200 {
            if try await web.evaluateJavaScript("window.ouro.getValue()") as? String == text { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        let now = try await web.evaluateJavaScript("window.ouro.getValue()") as? String
        XCTAssertEqual(now, text, "an opened document nobody has edited is the file's own text")
    }

    private func type(_ words: String, after target: String) async throws {
        _ = try await web.callAsyncJavaScript("""
        const page = document.querySelector('.vditor-ir .vditor-reset'), walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
        while (walk.nextNode() && !walk.currentNode.data.includes(target)) {}
        if (!walk.currentNode?.data.includes(target)) { throw new Error('not on the page: ' + target); }
        // A click opens a block of code or a link, whose own text is hidden until then.
        walk.currentNode.parentElement.closest('.vditor-ir__node')?.classList.add('vditor-ir__node--expand');
        page.focus();
        getSelection().collapse(walk.currentNode, walk.currentNode.data.indexOf(target) + target.length);
        document.execCommand('insertText', false, words);
        await new Promise(done => setTimeout(done, 100));
        """, arguments: ["words": words, "target": target], contentWorld: .page)
    }

    private func saved() async throws -> String {
        let ok = await withCheckedContinuation { done in model.performSave { done.resume(returning: $0) } }
        XCTAssertTrue(ok)
        return try String(contentsOf: file, encoding: .utf8)
    }

    func testTypingInAParagraphChangesOnlyItsLine() async throws {
        for text in [one, two, quote, rest] {
            try await open(text)
            try await type("X", after: "First line.")
            let first = try await saved()
            XCTAssertEqual(first, text.replacingOccurrences(of: "First line.", with: "First line.X"))
            // Vditor reports the edit a little later, and draws the paragraph again.
            try await Task.sleep(for: .milliseconds(1000))
            try await type("Y", after: "First line.X")
            let second = try await saved()
            XCTAssertEqual(second, text.replacingOccurrences(of: "First line.", with: "First line.XY"))
        }
    }

    func testRuleAboveCodeDoesNotAddABlankLine() async throws {
        for rule in ["---", "***", "___", ""] {
            for fence in ["```", "~~~"] {
                for code in ["---", "ordinary words"] {
                    let text = (rule.isEmpty ? "" : rule + "\n\n") +
                        "Boat harbour here\n\n\(fence)\n\(code)\n\(fence)\n\nAfter\n"
                    try await open(text)
                    try await type("X", after: "here")
                    let result = try await saved()
                    XCTAssertEqual(result, text.replacingOccurrences(of: "here", with: "hereX"),
                                   "rule: \(rule), fence: \(fence), code: \(code)")
                }
            }
        }
    }

    func testTypingBesideATableInItsQuoteLeavesTheTable() async throws {
        try await open(quote)
        try await type("X", after: "Quoted words.")
        let text = try await saved()
        XCTAssertEqual(text, quote.replacingOccurrences(of: "words.", with: "words.X"))
    }

    func testTypingInACellChangesOnlyItsRow() async throws {
        try await open(two)
        try await type("X", after: "d")
        let text = try await saved()
        XCTAssertEqual(text, two.replacingOccurrences(of: "| d |", with: "| dX |"))
    }

    func testUndoWithNothingTypedLeavesTheFile() async throws {
        for text in [one, two, quote, rest] {
            try await open(text)
            // Vditor notes the first key as a step of its own, so there's something to go back to.
            _ = try await web.evaluateJavaScript("""
            (() => { const editor = window.__ouroEditor.vditor; editor.undo.addToUndoStack(editor); editor.undo.addToUndoStack(editor);
              window.ouro.undo(); return 1; })()
            """)
            model.setDirty(true)
            let undone = try await saved()
            XCTAssertEqual(undone, text)
            try await type("X", after: "First line.")
            try await Task.sleep(for: .milliseconds(1000))
            _ = try await web.evaluateJavaScript("window.ouro.undo()")
            let typed = try await saved()
            XCTAssertEqual(typed, text, "typed, then undone")
        }
    }

    func testSourceModeAndBackLeavesTheRest() async throws {
        for text in [two, quote] {
            try await open(text)
            try await type("X", after: "First line.")
            let expected = text.replacingOccurrences(of: "First line.", with: "First line.X")
            for mode in ["sv", "ir"] {
                model.setMode(mode)
                for _ in 0..<100 {
                    if try await web.evaluateJavaScript("window.__ouroEditor.vditor.currentMode") as? String == mode { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                try await waitForPage(expected)
            }
            let text = try await saved()
            XCTAssertEqual(text, expected)
        }
    }

    /// ourostack/ouro-md#442: titles, ids and addresses that Lute draws as HTML, or doesn't draw.
    func testHiddenTextStaysOnOtherLines() async throws { try await checkHiddenText { _ in "First line." } }

    func testHiddenTextStaysOnTheEditedLine() async throws { try await checkHiddenText { $0 } }

    private func checkHiddenText(at target: (String) -> String) async throws {
        let cases: [(text: String, word: String)] = [
            ("See [one][1].\n\n[1]: https://example.com \"Title <b>x</b> &amp; y\"", "See "),
            ("See [one][1].\n\n[1]: https://example.com \"Title\"", "Title"),
            ("See [one][1].\n\n[1]: <u v>", "See "),
            ("- item\n\n  [1]: a \"T\"\n\nSee [one][1].", "item"),
            ("See [a](u \"one <i>two</i>\") here.", "here"),
            ("See [a](u \"one <i>two</i>\") here.", "two"),
            ("See ![pic](p.png \"<b>t</b>\") and ![q](<x y.png> \"t\") here.", "here"),
            ("| a | b |\n| --- | --- |\n| [a](u \"<b>t</b>\") | word |", "word"),
            ("## Harbour {#<b>x</b>}", "Harbour"),
            ("Harbour {#<b>x</b>}\n---", "Harbour"),
            ("```a<br>b\ncode\n```", "code")
        ]
        for (part, word) in cases {
            let text = "First line.\n\n\(part)\n\nLast words\n"
            let target = target(word)
            try await open(text)
            _ = try await web.evaluateJavaScript("""
            (() => { const editor = window.__ouroEditor.vditor; editor.undo.addToUndoStack(editor); editor.undo.addToUndoStack(editor);
              window.ouro.undo(); return 1; })()
            """)
            model.setDirty(true)
            let undone = try await saved()
            XCTAssertEqual(undone, text, "undo with nothing typed")
            let place = try XCTUnwrap(text.range(of: target))
            try await type("X", after: target)
            let once = try await saved()
            XCTAssertEqual(once, text.replacingCharacters(in: place, with: target + "X"))
            // Vditor drew the lines around that edit again, from what it wrote.
            try await type("Y", after: target + "X")
            let twice = try await saved()
            XCTAssertEqual(twice, text.replacingCharacters(in: place, with: target + "XY"))
        }
    }

    /// Vditor moves every link address and footnote to the end of the document, and writes a list its own way.
    func testAddressesListsAndLineBreaksStayAsWritten() async throws {
        let address = "See [a][1].\n\n[1]: https://e.com\n\n"
        let cases: [(text: String, word: String)] = [
            (address + "first line\nsecond line\n\nend\n", "first line"),
            (address + "- one\n- two\n\nend\n", "one"),
            (address + "first\n\n\"Hello there\"\n\nend\n", "first"),
            (address + "mid\n\n[2]: https://f.com\n\nlast\n", "last"),
            ("See[^1].\n\n[^1]: note words\n\n> one\n> two\n", "one"),
            ("> See [a][1]\n>\n> [1]: https://e.com \"T\"\n\nother\n\nlast\n", "other"),
            ("See [a][1].\n\n<pre>\n[1]: https://e.com\n</pre>\n\nLast\n\n[1]: https://e.com\n", "Last"),
            ("- [ ] one\n- [x] two\n", "one"),
            ("1. aa\n1. bb\n1. cc\n", "bb"),
            ("- a1\n    - b1\n        - c1\n- d1\n", "b1"),
            ("alpha  \nbeta\n\nend\n", "alpha"),
            ("alpha\\\nbeta\n\n> q\n>> r\n", "alpha"),
            ("See [a][l]\n\n> quo\n>\n> [l]: https://e.com \"T\"\n", "quo"),
            ("W[^n]\n\n> quo\n>\n> [^n]: note\n\nend\n", "note"),
            ("[1]: u\nbody\n\nend\n", "body"),
            ("Words[^1] and [a][2].\n\n## Notes\n[^1]: one\n[2]: https://e.com \"T\"\n\n## More\n\nend\n", "Notes"),
            ("See [a][1] and [b][2].\n\n## Links\n[1]: https://e.com\n[2]: https://f.com\n", "See"),
            ("Words[^1] and[^2].\n\n## Notes\n[^1]: one\n[^2]: two\n", "two")
        ]
        for (text, word) in cases {
            try await open(text)
            var place = try XCTUnwrap(text.range(of: word)), typed = text
            for (letter, target) in [("X", word), ("Y", word + "X")] {
                try await type(letter, after: target)
                let now = try await saved()
                typed.replaceSubrange(place, with: target + letter)
                XCTAssertEqual(now, typed)
                place = try XCTUnwrap(typed.range(of: target + letter))
            }
        }
    }

    func testReplaceAllAndAnAssistantsEditChangeOnlyTheirWords() async throws {
        let text = "[l]: https://e.com \"T\"\n\nalpha\\\nbeta\n\n- [ ] q\n\n|a|b|\n|-|-|\n|c|end|\n"
        try await open(text)
        for words in ["beta", "end"] {
            let edited = text.replacingOccurrences(of: words, with: words + "X")
            _ = try await web.callAsyncJavaScript("window.ouro.replaceAll(words, words + 'X', {})", arguments: ["words": words], contentWorld: .page)
            let replaced = try await saved()
            XCTAssertEqual(replaced, edited)
            _ = try await web.callAsyncJavaScript("window.ouro.replaceAll(words + 'X', words, {})", arguments: ["words": words], contentWorld: .page)
        }
        let edited = text.replacingOccurrences(of: "beta", with: "gamma")
        _ = try await web.callAsyncJavaScript("window.ouro.applyEdit(text)", arguments: ["text": edited], contentWorld: .page)
        let assisted = try await saved()
        XCTAssertEqual(assisted, edited)
        _ = try await web.evaluateJavaScript("window.ouro.undo()")
        let undone = try await saved()
        XCTAssertEqual(undone, text)

        // The editor shows both of these alike.
        let spaced = text.replacingOccurrences(of: "|c|end|", with: "| c | end |")
        _ = try await web.callAsyncJavaScript("window.ouro.applyEdit(text)", arguments: ["text": spaced], contentWorld: .page)
        let respaced = try await saved()
        XCTAssertEqual(respaced, spaced)
        _ = try await web.evaluateJavaScript("window.ouro.undo()")
        let back = try await saved()
        XCTAssertEqual(back, text)
    }

    /// An assistant's edits that change only spacing can look alike in the editor, and each is still a step to undo.
    func testUndoTakesBackAnAssistantsSpacingOneEditAtATime() async throws {
        let texts = ["* aa\n  * bb\n\nend\n", "* aa\n    * bb\n\nend\n", "* aa\n   * bb\n\nend\n", "* aa\n  * bb\n\nend\n"]
        try await open(texts[0])
        for text in texts.dropFirst() {
            _ = try await web.callAsyncJavaScript("window.ouro.applyEdit(text)", arguments: ["text": text], contentWorld: .page)
            let edited = try await saved()
            XCTAssertEqual(edited, text)
        }
        for (step, back) in [("undo", [2, 1, 0]), ("redo", [1, 2, 3])] {
            for index in back {
                _ = try await web.evaluateJavaScript("window.ouro.\(step)()")
                let now = try await saved()
                XCTAssertEqual(now, texts[index], "\(step) to \(index)")
            }
        }

        // Typing before such an edit is the next step back.
        try await open("aa\n\n|a|b|\n|-|-|\n")
        try await type("X", after: "aa")
        let spaced = "aaX\n\n| a | b |\n|-|-|\n"
        _ = try await web.callAsyncJavaScript("window.ouro.applyEdit(text)", arguments: ["text": spaced], contentWorld: .page)
        for text in ["aaX\n\n|a|b|\n|-|-|\n", "aa\n\n|a|b|\n|-|-|\n"] {
            _ = try await web.evaluateJavaScript("window.ouro.undo()")
            let now = try await saved()
            XCTAssertEqual(now, text)
        }
    }

    func testUndoTakesBackASpaceBeforeAQuoteOnItsOwn() async throws {
        try await open("He said\"hi\" there\n\nend\n")
        try await type("Q", after: "end")
        try await Task.sleep(for: .milliseconds(1200))
        let texts = ["He said \"hi\" there\n\nendQ\n", "He said\"hi\" there\n\nendQ\n", "He said\"hi\" there\n\nend\n"]
        _ = try await web.callAsyncJavaScript("window.ouro.applyEdit(text)", arguments: ["text": texts[0]], contentWorld: .page)
        for (step, index) in [("undo", 1), ("undo", 2), ("redo", 1), ("redo", 0)] {
            _ = try await web.evaluateJavaScript("window.ouro.\(step)()")
            let now = try await saved()
            XCTAssertEqual(now, texts[index], "\(step) to \(index)")
        }
    }

    func testTheInvisibleMarkAWindowsAppPutsFirstStays() async throws {
        let text = "# Head\r\n\r\nbody\r\n\r\n|a|b|\r\n|-|-|\r\n|c|d|\r\n", mark = Data([0xEF, 0xBB, 0xBF])
        try (mark + Data(text.utf8)).write(to: file)
        model.loadInitialFile(file.path)
        try await waitForPage(text)
        try await type("X", after: "body")
        _ = try await saved()
        XCTAssertEqual(try Data(contentsOf: file), mark + Data(text.replacingOccurrences(of: "body", with: "bodyX").utf8))
        // It's the document's, so it's there when the file is gone.
        try FileManager.default.removeItem(at: file)
        try await type("Y", after: "bodyX")
        _ = try await saved()
        XCTAssertEqual(try Data(contentsOf: file), mark + Data(text.replacingOccurrences(of: "body", with: "bodyXY").utf8))
        try DocumentIntentsFileText.write("closed\n", to: file)
        XCTAssertEqual(try Data(contentsOf: file), mark + Data("closed\r\n".utf8))
        try Data("plain\n".utf8).write(to: file)
        try DocumentIntentsFileText.write("closed\n", to: file)
        XCTAssertEqual(try Data(contentsOf: file), Data("closed\n".utf8))
    }

    /// Source mode puts a blank line of its own above some lines, and shows two blank lines as one.
    func testSourceModeSavesAnEditedLineOnce() async throws {
        model.setMode("sv")
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("window.__ouroEditor.vditor.currentMode") as? String == "sv" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        for text in ["# Head\nbody\n\n\nend\n", "Buy:\r\n- body\r\n\r\n\r\n- milk\r\n"] {
            try await open(text)
            _ = try await web.callAsyncJavaScript("""
            const side = document.querySelector('.vditor-sv'), walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
            while (walk.nextNode() && !walk.currentNode.data.includes('body')) {}
            side.focus();
            getSelection().collapse(walk.currentNode, walk.currentNode.data.indexOf('body') + 4);
            document.execCommand('insertText', false, 'X');
            await new Promise(done => setTimeout(done, 100));
            """, contentWorld: .page)
            let now = try await saved()
            XCTAssertEqual(now, text.replacingOccurrences(of: "body", with: "bodyX"))
        }
    }
}
