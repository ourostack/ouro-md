import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// Types into the real editor. Vditor reports an edit only after a pause, so these act before one (ourostack/ouro-md#295).
@MainActor
final class TypingCountsAtOnceTests: XCTestCase {
    private var folder: URL!
    private var file: URL!
    private var model: AppModel!
    private var window: NSWindow!
    private var web: WKWebView!

    override func setUp() async throws {
        // In a folder of its own: the app lists the file's whole folder, and again each time anything in it changes.
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("typing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("typing.md")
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
        web = try XCTUnwrap(editor(in: host))
        // Before the page loads: WebKit slows a hidden page, its loading included.
        web.configuration.preferences.inactiveSchedulingPolicy = .none
        try await wait("the editor") { self.model.isReady }
        model.loadInitialFile(file.path)
        for _ in 0..<200 where try await text().contains("The first line") == false {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(model.isDirty)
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
        line.parentElement.closest('.vditor-ir__node')?.classList.add('vditor-ir__node--expand');   // as a click does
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
        for heading in ["## The {name} option", "## The {#if} block", "The {name} option\n=================", "## The {#<title>} option"] {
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
            "```<script/>\ncode\n```\n\nMiddle words\n\nLast\n",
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

    /// Vditor's report of the words can come after the save has read them and before the page hears it is done.
    func testAReportDuringASaveDoesNotLeaveTheDocumentEdited() async throws {
        try await holdBackTheEndOfTheSave()
        try await report()
        try await wait("the late report") { self.model.isDirty }
        _ = try await web.evaluateJavaScript("window.endSave(); 1")
        try await wait("the edited mark to go") { !self.model.isDirty }
    }

    /// The page can be read again, for Siri or a web page, before it hears that the save is done.
    func testReplacingWordsDuringASaveIsStillAnEdit() async throws {
        try await holdBackTheEndOfTheSave(reportFirst: true)
        _ = try await web.evaluateJavaScript("window.ouro.replaceAll('New', 'Other', {}); window.ouro.getValue(); window.endSave(); 1")
        try await wait("the replaced words to count as an edit") { self.model.isDirty }
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("Other words."))

        model.save()
        try await wait("the second save") { (try? String(contentsOf: self.file, encoding: .utf8))?.contains("Other words.") == true }
        _ = try await web.evaluateJavaScript("window.endSave(); 1")
        try await wait("the edited mark to go") { !self.model.isDirty }
    }

    func testWordsTypedAndReportedDuringASaveAreSavedByThemselves() async throws {
        try await holdBackTheEndOfTheSave(reportFirst: true)
        try await type(" More.")
        try await report()
        model.autoSaveEnabled = true
        _ = try await web.evaluateJavaScript("window.endSave(); 1")
        try await wait("autosave") { (try? String(contentsOf: self.file, encoding: .utf8))?.contains("More.") == true }
    }

    func testReplacingWordsRightAfterSaveAsCopiesTheFileIsStillAnEdit() async throws {
        let copy = file.deletingPathExtension().appendingPathExtension("copy.md")
        defer { try? FileManager.default.removeItem(at: copy) }
        try await holdReportsAndSaves()
        model.performSaveAs(to: copy) { XCTAssertTrue($0) }
        _ = try await web.evaluateJavaScript("""
        window.ouro.replaceAll('first', 'other', {}); window.ouro.getValue(); window.endSave && window.endSave(); 1
        """)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "The first line.\n")
        XCTAssertTrue(model.isDirty, "the replaced words are not in the copy")
    }

    /// Vditor's report comes only from `report`, and the page hears that a save is done only from `endSave`.
    private func holdReportsAndSaves() async throws {
        _ = try await web.evaluateJavaScript("""
        window.__ouroEditor.vditor.options.undoDelay = 600000;
        const saved = window.ouro.markSaved;
        window.ouro.markSaved = text => { window.endSave = () => saved(text); };
        1
        """)
    }

    private func report() async throws {
        _ = try await web.evaluateJavaScript("window.__ouroEditor.vditor.options.input(window.__ouroEditor.getValue()); 1")
    }

    private func holdBackTheEndOfTheSave(reportFirst: Bool = false) async throws {
        try await holdReportsAndSaves()
        try await type(" New words.")
        if reportFirst { try await report() }
        model.save()
        try await wait("the save") { !self.model.isDirty && !self.model.hasPendingFileWrites }
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("New words."))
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

    /// Has the editor on the page now take three seconds to report an edit, so that a test can act before it does.
    private func reportSlowly() async throws {
        _ = try await web.evaluateJavaScript("(window.oldEditor = window.__ouroEditor).vditor.options.undoDelay = 3000; 1")
    }

    private func waitForTheNewEditor() async throws {
        for _ in 0..<200 {
            if try await web.evaluateJavaScript("window.__ouroEditor !== window.oldEditor") as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out waiting for the new editor")
    }

    private func letEveryReportArrive() async throws { try await Task.sleep(for: .seconds(4)) }

    private func saved() throws -> String { try String(contentsOf: file, encoding: .utf8) }

    /// Runs `script` once, after the app has read the page's text to save it and before it has written the file.
    private func duringTheNextSave(_ script: String) async throws {
        _ = try await web.evaluateJavaScript("""
        const read = window.ouro.getValue;
        window.ouro.getValue = () => { const text = read(); window.ouro.getValue = read; \(script); return text; };
        1
        """)
    }

    private func reload(_ markdown: String, showing words: String) async throws {
        try markdown.write(to: file, atomically: true, encoding: .utf8)
        model.reconcileExternalChangeForTesting()
        for _ in 0..<200 where try await text().contains(words) == false {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func saveAndCheckItStaysSaved(_ words: String) async throws {
        model.save()
        try await wait("the save") { !self.model.isDirty && !self.model.hasPendingFileWrites }
        let file = try saved()
        XCTAssertTrue(file.contains(words), file)
        try await letEveryReportArrive()
        XCTAssertFalse(model.isDirty, "every word is saved, so the document isn't edited")
    }

    func testAnEditorThatIsGoneDoesNotMarkASavedDocumentEdited() async throws {
        try await reportSlowly()
        try await type(" New words.")
        model.toggleOutline()
        try await waitForTheNewEditor()
        try await type(" More.")
        try await saveAndCheckItStaysSaved("New words. More.")
    }

    func testSwitchingToSourceModeWhileTypingDoesNotMarkASavedDocumentEdited() async throws {
        try await reportSlowly()
        try await type(" New words.")
        model.setMode("sv")
        try await waitForTheNewEditor()
        _ = try await web.evaluateJavaScript("""
        const side = document.querySelector('.vditor-sv'), walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
        while (walk.nextNode() && !walk.currentNode.data.includes('New words.')) {}
        const words = walk.currentNode, end = words.data.indexOf('New words.') + 10;
        side.focus();
        getSelection().collapse(words, end);
        document.execCommand('insertText', false, ' More.');
        1
        """)
        try await saveAndCheckItStaysSaved("New words. More.")
    }

    func testRebuildingTheEditorDuringASaveDoesNotMarkTheDocumentEdited() async throws {
        try await reportSlowly()
        try await type(" New words.")
        try await duringTheNextSave("window.ouro.setTypewriter(true)")
        try await saveAndCheckItStaysSaved("New words.")
    }

    /// A new editor drops the space at a line's end, so what it says of the page isn't quite what was saved.
    func testRebuildingTheEditorAfterASaveWithASpaceAtALinesEndDoesNotMarkTheDocumentEdited() async throws {
        try await reload("The first line.\n\nThe last line.\n", showing: "The last line.")
        try await reportSlowly()
        try await type(" New words. ")
        model.save()
        try await wait("the save") { !self.model.isDirty && !self.model.hasPendingFileWrites }
        for _ in 1...2 {
            _ = try await web.evaluateJavaScript("window.oldEditor = window.__ouroEditor; 1")
            model.toggleOutline()
            try await waitForTheNewEditor()
            try await letEveryReportArrive()
            XCTAssertFalse(model.isDirty, "every word is saved, so the document isn't edited")
        }
    }

    /// A diagram is drawn again in the new colours, which loads the page's text afresh.
    func testChangingBetweenLightAndDarkKeepsWordsJustTyped() async throws {
        try await reload("The first line.\n\n```mermaid\ngraph TD; A-->B;\n```\n", showing: "graph TD")
        model.autoSaveEnabled = true
        try await reportSlowly()
        try await type(" New words.")
        _ = try await web.evaluateJavaScript("""
        for (const theme of ['classic', 'dark']) { window.ouro.setTheme(theme, '', 'github', '#808080'); }
        1
        """)
        let page = try await text()
        XCTAssertTrue(page.contains("New words."), page)
        try await wait("autosave") { (try? self.saved())?.contains("New words.") == true }
        try await wait("the edit to be settled") { !self.model.isDirty }
    }

    func testWordsTypedJustBeforeTheEditorIsRebuiltAreAutosaved() async throws {
        model.autoSaveEnabled = true
        try await reportSlowly()
        try await type(" New words.")
        model.toggleOutline()
        try await wait("autosave") { (try? self.saved())?.contains("New words.") == true }
        try await wait("the edit to be settled") { !self.model.isDirty }
    }

    func testWordsTypedDuringASaveJustBeforeTheEditorIsRebuiltAreAutosaved() async throws {
        model.autoSaveEnabled = true
        try await reportSlowly()
        try await type(" New words.")
        try await duringTheNextSave("""
        document.execCommand('insertText', false, ' Late.'); window.ouro.setTypewriter(true)
        """)
        model.save()
        try await wait("autosave") { (try? self.saved())?.contains("New words. Late.") == true }
        try await wait("the edit to be settled") { !self.model.isDirty }
    }

    /// The normal view writes the document without the spaces in front of a line. Source mode shows them again.
    func testSpacesASaveLeftOutAreWrittenAgainAfterAQuickSwitchToSourceMode() async throws {
        let original = "The first line.\n\n  A line with spaces in front.\n"
        try await reload(original, showing: "spaces in front")
        try await reportSlowly()
        try await type("x")
        _ = try await web.evaluateJavaScript("document.execCommand('delete'); 1")
        model.save()
        try await wait("the save") { !self.model.isDirty && !self.model.hasPendingFileWrites }
        XCTAssertNotEqual(try saved(), original, "the case this test is about needs the save to leave the spaces out")
        model.setMode("sv")
        try await wait("the missing spaces to count as an edit") { self.model.isDirty }
        model.save()
        try await wait("the second save") { !self.model.isDirty && !self.model.hasPendingFileWrites }
        XCTAssertEqual(try saved(), original)
    }
}
