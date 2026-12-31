import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// Types into the real editor. Vditor reports an edit only after a pause, so these act before one (ourostack/ouro-md#295).
@MainActor
final class TypingCountsAtOnceTests: XCTestCase {
    private var file: URL!
    private var model: AppModel!
    private var window: NSWindow!
    private var web: WKWebView!

    override func setUp() async throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("typing-\(UUID().uuidString).md")
        try "The first line.\n".write(to: file, atomically: true, encoding: .utf8)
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
        try await wait("the editor") { self.model.isReady }
        web = try XCTUnwrap(editor(in: host))
        model.loadInitialFile(file.path)
        for _ in 0..<200 where try await text().contains("The first line") == false {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(model.isDirty)
    }

    override func tearDown() async throws {
        model.teardown()
        window.close()
        try? FileManager.default.removeItem(at: file)
    }

    private func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }

    private func text() async throws -> String {
        try await web.evaluateJavaScript("document.querySelector('.vditor-ir .vditor-reset')?.textContent ?? ''") as? String ?? ""
    }

    /// Types, and comes back in the same moment, before Vditor's pause can pass.
    private func type(_ words: String) async throws {
        _ = try await web.callAsyncJavaScript("""
        const page = document.querySelector('.vditor-ir .vditor-reset');
        page.focus();
        const line = page.querySelector('p').lastChild;
        getSelection().setBaseAndExtent(line, line.length, line, line.length);
        document.execCommand('insertText', false, words);
        """, arguments: ["words": words], contentWorld: .page)
    }

    func testAnotherProgramsWriteKeepsWordsStillBeingTyped() async throws {
        try await type(" New words.")
        XCTAssertTrue(model.isDirty, "typing is an edit from the first key")
        try "Another program's version.\n".write(to: file, atomically: true, encoding: .utf8)
        model.reconcileExternalChangeForTesting()

        XCTAssertEqual(model.notice, .changedOnDisk)
        let page = try await text()
        XCTAssertTrue(page.contains("New words."), page)
    }

    func testSavingStraightAfterTypingWritesTheWords() async throws {
        try await type(" New words.")
        model.save()
        try await wait("the save") { !self.model.isDirty && !self.model.hasPendingFileWrites }

        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("New words."))
        // Vditor reports the same words after its pause.
        try await Task.sleep(for: .seconds(1.2))
        XCTAssertFalse(model.isDirty, "the words are saved, so the document isn't edited")
        try await type(" More.")
        XCTAssertTrue(model.isDirty, "typing after a save is a new edit")
        // Pause, type again and save before the next pause.
        try await Task.sleep(for: .seconds(1.2))
        try await type(" Last.")
        model.save()
        try await wait("the second save") { !self.model.isDirty && !self.model.hasPendingFileWrites }
        try await Task.sleep(for: .seconds(1.2))
        XCTAssertFalse(model.isDirty, "the last words are saved too")
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("Last."))
    }

    /// The example in ourostack/ouro-md#541: open it, type a word, save, and compare the file.
    func testSavingAFileWithASelfClosedTagKeepsEverythingBelowIt() async throws {
        for tag in ["<iframe src=\"about:blank\" />", "<textarea />", "<title />"] {
            let original = "Top line\n\n\(tag)\n\nMiddle words\n\nLast\n"
            try original.write(to: file, atomically: true, encoding: .utf8)
            XCTAssertTrue(model.loadInitialFile(file.path))
            for _ in 0..<200 {
                let page = try await text()
                if page.contains("Top line"), page.contains(tag) { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let shown = try await web.callAsyncJavaScript(
                "return [...document.querySelectorAll('.vditor-ir .vditor-reset > p')].map(p => p.innerText.trim())",
                arguments: [:], contentWorld: .page) as? [String]
            XCTAssertEqual(shown, ["Top line", "Middle words", "Last"], tag)
            try await type(" edited")
            model.save()
            try await wait("the save") { !self.model.isDirty && !self.model.hasPendingFileWrites }
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8),
                           original.replacingOccurrences(of: "Top line", with: "Top line edited"), tag)
        }
    }

    /// `original` in the page, with " edited" typed after `words`: the Markdown that comes back, the words that show,
    /// and whether a script in it ran.
    private func edit(_ original: String, after words: String) async throws -> (markdown: String, shown: String, ran: Bool) {
        let result = try await web.callAsyncJavaScript("""
        window.rawHTMLRan = false;
        window.ouro.setValue(original);
        const page = document.querySelector('.vditor-ir .vditor-reset');
        const shown = page.innerText;
        const walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
        while (walk.nextNode() && !walk.currentNode.data.includes(words)) {}
        const line = walk.currentNode, end = line.data.indexOf(words) + words.length;
        if (!line.data.includes(words)) return { markdown: 'not on the page: ' + words, shown, ran: window.rawHTMLRan };
        page.focus();
        getSelection().collapse(line, end);
        document.execCommand('insertText', false, ' edited');
        await new Promise(resolve => setTimeout(resolve, 20));
        return { markdown: window.__ouroEditor.getValue(), shown, ran: window.rawHTMLRan };
        """, arguments: ["original": original, "words": words], contentWorld: .page) as? [String: Any]
        let state = try XCTUnwrap(result)
        return (state["markdown"] as? String ?? "", state["shown"] as? String ?? "", state["ran"] as? Bool ?? true)
    }

    func testHTMLLeftOpenKeepsTheTextBelowIt() async throws {
        let tags = ["iframe", "textarea", "title", "script", "style", "xmp", "noscript", "noembed", "noframes", "plaintext",
                    "select", "template", "table", "small", "a"]
        for tag in tags {
            for element in ["<\(tag) data-example=\"&amp;\">", "<\(tag) data-example=\"&amp;\" />"] {
                for line in [element, "Before \(element) after", "> \(element)\n>\n> Quoted", "<div>\n\(element)\n</div>"] {
                    let original = "Top line\n\n\(line)\n\nMiddle words\n\nLast\n"
                    let result = try await edit(original, after: "Middle words")
                    XCTAssertEqual(result.markdown, original.replacingOccurrences(of: "Middle words", with: "Middle words edited"))
                    XCTAssertTrue(result.shown.contains("Middle words") && result.shown.contains("Last"), "\(line): \(result.shown)")
                }
            }
        }
    }

    func testTypingInATagLeftOpenKeepsTheTextBelowIt() async throws {
        for tag in ["<iframe data-example", "<textarea data-example", "<title data-example", "<select data-example"] {
            let original = "Top line\n\n\(tag) />\n\nMiddle words\n\nLast\n"
            let result = try await edit(original, after: "data-example")
            XCTAssertEqual(result.markdown, original.replacingOccurrences(of: "data-example", with: "data-example edited"))
        }
    }

    func testTypingInATagInAListKeepsTheRestOfTheListOnThePage() async throws {
        for tag in ["textarea", "script", "style"] {
            _ = try await edit("- First\n\n  <\(tag) data-example />\n\n  Middle words\n\nLast\n", after: "data-example")
            let paragraphs = try await web.callAsyncJavaScript(
                "return [...document.querySelectorAll('.vditor-ir .vditor-reset p')].map(p => p.innerText.trim())",
                arguments: [:], contentWorld: .page) as? [String]
            XCTAssertEqual(paragraphs, ["First", "Middle words", "Last"], tag)
        }
    }

    func testATagOverSeveralLinesKeepsItsSpaces() async throws {
        for tag in ["textarea", "script", "style"] {
            for lines in ["<\(tag)\n  rows=\"3\"\n    cols=\"2\"\n/>", "<\(tag) /> <b>x</b>  \n   y"] {
                let original = "Top line\n\n\(lines)\n\nMiddle words\n\nLast\n"
                let result = try await edit(original, after: "Middle words")
                XCTAssertEqual(result.markdown, original.replacingOccurrences(of: "Middle words", with: "Middle words edited"))
            }
        }
    }

    func testBracesInAHeadingLeaveTheTextBelowItAlone() async throws {
        for heading in ["## The {name} option", "## The {#if} block", "The {name} option\n===", "## The {#<title>} option"] {
            for below in ["See [docs](y).", "```js\ncode\n```", "## Next {#next} heading"] {
                let original = "\(heading)\n\nMiddle words\n\n\(below)\n\nLast\n"
                let result = try await edit(original, after: "Middle words")
                XCTAssertEqual(result.markdown, original.replacingOccurrences(of: "Middle words", with: "Middle words edited"))
                XCTAssertFalse(result.shown.contains("data-block"), result.shown)
            }
        }
    }

    func testOtherPlacesATagIsWrittenKeepTheTextBelowIt() async throws {
        let examples = [
            "[a](b \"<title>\")\n\nMiddle words\n\nLast\n",
            "```<iframe>\ncode\n```\n\nMiddle words\n\nLast\n",
            "# Heading {#<iframe>}\n\nMiddle words\n\nLast\n",
            "```{title=\"<iframe>\"}\ncode\n```\n\nMiddle words\n\nLast\n",
            "[a](b \"</span> <title>\")\n\nMiddle words\n\nLast\n",
            "```html\n<iframe />\n<textarea />\n```\n\nMiddle words `<textarea />`\n\nLast\n",
            "> <!-- never closed\n\nMiddle words\n\nLast\n",
            "<table>\n<tr><td>\n\nMiddle words\n\n</td></tr>\n</table>\n\nLast\n",
            "<style>\n  a {\n    b: c;\n  }\n\n  * { d: e }\n</style>\n\nMiddle words\n\nLast\n",
            "Middle words\n\nLast\n\n<style>\n  a {\n    b: c;\n  }\n\n  * { d: e }\n",
            "<div>&lt;b&gt; &nbsp; &amp;amp;</div>\n\nMiddle words\n\nLast\n",
            "<script><!--<script></script>\n\nMiddle words\n\nLast\n",
            "<script>window.rawHTMLRan = true</script>\n\nMiddle words\n\nLast\n",
            "<script />\n\nwindow.rawHTMLRan = true\n\nMiddle words\n\nLast\n"
        ]
        for original in examples {
            let result = try await edit(original, after: "Middle words")
            XCTAssertEqual(result.markdown, original.replacingOccurrences(of: "Middle words", with: "Middle words edited"))
            XCTAssertTrue(result.shown.contains("Middle words") && result.shown.contains("Last"), "\(original): \(result.shown)")
            XCTAssertFalse(result.ran, original)
        }
    }

    func testTypingWhileASaveIsWritingIsStillAnEdit() async throws {
        try await type(" New words.")
        model.save()
        // The page has handed over its text; this key comes before it hears that the save is done.
        try await type(" Late words.")
        try await wait("the save") { (try? String(contentsOf: self.file, encoding: .utf8))?.contains("New words.") == true }
        _ = try await text()
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("Late words."))
        XCTAssertTrue(model.isDirty, "the late words are not saved")
    }

    /// Pastes, and comes back in the same moment. Vditor puts pasted text in the page itself, with no input event.
    private func paste(_ words: String) async throws {
        _ = try await web.callAsyncJavaScript("""
        const page = document.querySelector('.vditor-ir .vditor-reset');
        page.focus();
        const line = page.querySelector('p').lastChild;
        getSelection().setBaseAndExtent(line, line.length, line, line.length);
        const data = new DataTransfer();
        data.setData('text/plain', words);
        line.parentElement.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
        """, arguments: ["words": words], contentWorld: .page)
        let page = try await text()
        XCTAssertTrue(page.contains(words), "the paste isn't in the page: \(page)")
    }

    func testSavingStraightAfterAPasteWritesIt() async throws {
        try await paste("Pasted words.")
        XCTAssertTrue(model.isDirty, "a paste is an edit at once")
        model.save()
        try await wait("the save") { !self.model.isDirty && !self.model.hasPendingFileWrites }
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("Pasted words."))
        try await Task.sleep(for: .seconds(1.2))
        XCTAssertFalse(model.isDirty, "the paste is saved, so the document isn't edited")
    }

    func testAnotherProgramsWriteKeepsAPasteJustMade() async throws {
        try await paste("Pasted words.")
        try "Another program's version.\n".write(to: file, atomically: true, encoding: .utf8)
        model.reconcileExternalChangeForTesting()

        XCTAssertEqual(model.notice, .changedOnDisk)
        let page = try await text()
        XCTAssertTrue(page.contains("Pasted words."), page)
    }

    func testAPasteIsAutosaved() async throws {
        model.autoSaveEnabled = true
        try await paste("Pasted words.")
        try await wait("autosave") { (try? String(contentsOf: self.file, encoding: .utf8))?.contains("Pasted words.") == true }
        try await wait("the edit to be settled") { !self.model.isDirty }
    }

    func testLoadingAnotherVersionIsNotAnEdit() async throws {
        try "Another program's version.\n".write(to: file, atomically: true, encoding: .utf8)
        model.reconcileExternalChangeForTesting()
        for _ in 0..<100 where try await text().contains("Another program") == false {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .seconds(1.2))
        XCTAssertFalse(model.isDirty)
    }

    func testChangingAReloadedPageBackToTheLastSaveIsAnEdit() async throws {
        try await type(" New words.")
        model.save()
        try await wait("the save") { !self.model.isDirty && !self.model.hasPendingFileWrites }
        try await Task.sleep(for: .seconds(1.2))
        try "The first line.\n".write(to: file, atomically: true, encoding: .utf8)
        model.reconcileExternalChangeForTesting()
        for _ in 0..<100 where try await text().contains("New words") {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await type(" New words.")
        try await Task.sleep(for: .seconds(1.2))
        XCTAssertTrue(model.isDirty, "the file doesn't have these words now")
    }

    func testAutosaveStillFollowsAPauseInTyping() async throws {
        model.autoSaveEnabled = true
        try await type(" New words.")
        try await wait("autosave") { (try? String(contentsOf: self.file, encoding: .utf8))?.contains("New words.") == true }
        try await wait("the edit to be settled") { !self.model.isDirty }
    }
}
