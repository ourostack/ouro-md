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

    func testUnprotectedLutePreviewShowsWhyIframeSwallowsParagraphs() async throws {
        let result = try await web.callAsyncJavaScript("""
        const markdown = 'Top line\\n\\n<iframe src="about:blank" />\\n\\nMiddle words\\n\\nLast\\n';
        const lute = window.Lute.New(), html = lute.Md2VditorIRDOM(markdown);
        const page = document.createElement('template');
        page.innerHTML = html;
        return { generatedParagraph: html.includes('<p data-block="0">Middle words</p>'),
                 parsedParagraph: [...page.content.children].some(node => node.tagName === 'P' && node.textContent === 'Middle words'),
                 written: lute.VditorIRDOM2Md(page.innerHTML) };
        """, arguments: [:], contentWorld: .page) as? [String: Any]
        let state = try XCTUnwrap(result)
        XCTAssertEqual(state["generatedParagraph"] as? Bool, true)
        XCTAssertEqual(state["parsedParagraph"] as? Bool, false)
        XCTAssertEqual(state["written"] as? String, "Top line\n\n<iframe src=\"about:blank\" />\n")
    }

    func testOpeningAndSavingFileWithSelfClosedIframeKeepsAllParagraphs() async throws {
        let original = "Top line\n\n<iframe src=\"about:blank\" />\n\nMiddle words\n\nLast\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(model.loadInitialFile(file.path))
        for _ in 0..<200 where try await text().contains("Middle words") == false {
            try await Task.sleep(for: .milliseconds(50))
        }
        let page = try await text()
        XCTAssertTrue(page.contains("Middle words"), page)
        XCTAssertTrue(page.contains("Last"), page)
        try await type(" edited")
        model.save()
        try await wait("the save") { !self.model.isDirty && !self.model.hasPendingFileWrites }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8),
                       original.replacingOccurrences(of: "Top line", with: "Top line edited"))
    }

    func testUnclosedRawHTMLKeepsFollowingParagraphsWhenEditedAndSaved() async throws {
        let tags = ["iframe", "textarea", "title", "script", "style", "xmp", "noscript",
                    "noembed", "noframes", "plaintext"]
        for tag in tags {
            for ending in [">", " />"] {
                for inline in [false, true] {
                    let element = "<\(tag) data-example=\"&amp;\"\(ending)"
                    let line = inline ? "Before \(element) after" : element
                    let original = "Top line\n\n\(line)\n\nMiddle words\n\nLast\n"
                    model.bridge?.setMarkdown(original)
                    let result = try await web.callAsyncJavaScript("""
                    const page = document.querySelector('.vditor-ir .vditor-reset');
                    const paragraphs = [...page.querySelectorAll(':scope > p')];
                    const middle = paragraphs.find(p => p.textContent === 'Middle words');
                    const last = paragraphs.find(p => p.textContent === 'Last');
                    if (!middle || !last) return false;
                    page.focus();
                    const node = middle.firstChild;
                    getSelection().collapse(node, node.length);
                    document.execCommand('insertText', false, ' edited');
                    return true;
                    """, arguments: [:], contentWorld: .page) as? Bool ?? false
                    XCTAssertTrue(result, "\(tag) \(ending), inline: \(inline)")
                    guard result else { continue }
                    model.save()
                    try await wait("the save") { !self.model.isDirty && !self.model.hasPendingFileWrites }
                    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8),
                                   original.replacingOccurrences(of: "Middle words", with: "Middle words edited"),
                                   "\(tag) \(ending), inline: \(inline)")
                }
            }
        }
    }

    func testRawHTMLProtectionDoesNotExecuteScriptsOrChangeCode() async throws {
        let examples = [
            "```html\n<iframe />\n```\n\nLast\n",
            "`<textarea />` and text\n\nLast\n",
            "<iframe>\n\nMiddle words\n\nLast\n\n`</iframe>`\n",
            "<iframe title=Don't>\n\nMiddle words\n\nLast\n",
            "<iframe data-example=\"a > b\" />\n\nMiddle words\n\nLast\n",
            "<script><!--<script></script>\n\nMiddle words\n\nLast\n",
            "<script>window.__rawHTMLRan = true</script>\n\nLast\n",
            "<script />\n\nwindow.__rawHTMLRan = true\n\nLast\n"
        ]
        for original in examples {
            let result = try await web.callAsyncJavaScript("""
            window.__rawHTMLRan = false;
            window.ouro.setValue(original);
            await new Promise(resolve => setTimeout(resolve, 100));
            const page = document.querySelector('.vditor-ir .vditor-reset');
            return { markdown: window.__ouroEditor.getValue(), text: page.textContent,
                     ran: window.__rawHTMLRan };
            """, arguments: ["original": original], contentWorld: .page) as? [String: Any]
            let state = try XCTUnwrap(result)
            XCTAssertEqual(state["markdown"] as? String, original)
            XCTAssertTrue((state["text"] as? String ?? "").contains("Last"))
            XCTAssertEqual(state["ran"] as? Bool, false)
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
