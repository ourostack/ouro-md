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

    /// Rebuilds the editor just after words are typed in it. The old one reports them three seconds after they were typed.
    private func typeThenRebuild(_ rebuild: () -> Void) async throws {
        _ = try await web.evaluateJavaScript("""
        window.oldEditor = window.__ouroEditor;
        const options = oldEditor.vditor.options, input = options.input;
        options.undoDelay = 3000;
        options.input = value => { input(value); window.lastReport = value; };
        1
        """)
        try await type(" New words.")
        rebuild()
        try await waitInPage("the new editor", "window.__ouroEditor !== window.oldEditor")
        _ = try await web.evaluateJavaScript("window.lastReport = null; 1")
    }

    private func waitInPage(_ what: String, _ condition: String) async throws {
        for _ in 0..<200 {
            if try await web.evaluateJavaScript(condition) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out waiting for \(what)")
    }

    private func saveThenLetTheOldEditorReport(_ words: String) async throws {
        model.save()
        try await wait("the save") { !self.model.isDirty && !self.model.hasPendingFileWrites }
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains(words))
        try await waitInPage("the old editor's report", "window.lastReport !== null")
        try await Task.sleep(for: .seconds(1.2))
        XCTAssertFalse(model.isDirty, "every word is saved, so the document isn't edited")
    }

    func testAnEditorThatIsGoneDoesNotMarkASavedDocumentEdited() async throws {
        try await typeThenRebuild { model.toggleOutline() }
        try await type(" More.")
        try await saveThenLetTheOldEditorReport("New words. More.")
    }

    func testSwitchingToSourceModeWhileTypingDoesNotMarkASavedDocumentEdited() async throws {
        try await typeThenRebuild { model.setMode("sv") }
        _ = try await web.evaluateJavaScript("""
        const side = document.querySelector('.vditor-sv'), walk = document.createTreeWalker(side, NodeFilter.SHOW_TEXT);
        while (walk.nextNode() && !walk.currentNode.data.includes('New words.')) {}
        const words = walk.currentNode, end = words.data.indexOf('New words.') + 10;
        side.focus();
        getSelection().collapse(words, end);
        document.execCommand('insertText', false, ' More.');
        1
        """)
        try await saveThenLetTheOldEditorReport("New words. More.")
    }

    func testWordsTypedJustBeforeTheEditorIsRebuiltAreAutosaved() async throws {
        model.autoSaveEnabled = true
        try await typeThenRebuild { model.toggleOutline() }
        try await wait("autosave") { (try? String(contentsOf: self.file, encoding: .utf8))?.contains("New words.") == true }
        try await wait("the edit to be settled") { !self.model.isDirty }
    }
}
