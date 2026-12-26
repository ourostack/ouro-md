import AppKit
import WebKit
import XCTest
@testable import OuroMD

/// AppKit writes "Edited" under the file name by itself, so this reads the title of a real window while typing and
/// saving (ourostack/ouro-md#300). It runs only on GitHub's Macs, where nobody is using the screen.
@MainActor
final class TitleEditedOnScreenTests: XCTestCase {
    func testEditedLeavesTheTitleWhenTheWordsAreSaved() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true", "opens a visible window")
        let policy = NSApplication.shared.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        defer { NSApp.setActivationPolicy(policy) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("title-\(UUID().uuidString).md")
        try "Lanterns.\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let controller = DocumentWindowController(filePath: file.path, selfTest: false, useAutosave: false)
        let model = controller.model, window = controller.window
        model.autoSaveEnabled = false
        controller.show(cascadeFrom: nil)
        defer { model.teardown(); window.delegate = nil; window.close() }

        func editor(in view: NSView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        let content = try XCTUnwrap(window.contentView)
        try await wait("the editor") { model.isReady && editor(in: content) != nil }
        let web = try XCTUnwrap(editor(in: content))
        let line = "document.querySelector('.vditor-ir .vditor-reset p')?.lastChild"
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("(\(line)?.textContent ?? '').includes('Lanterns')") as? Bool == true { break }
            await settle(0.1)
        }
        XCTAssertFalse(titleSaysEdited(window), "nothing has been typed yet")

        for words in [" One.", " Two."] {
            _ = try await web.callAsyncJavaScript("""
            const line = \(line);
            line.parentElement.closest('.vditor-reset').focus();
            getSelection().setBaseAndExtent(line, line.length, line, line.length);
            document.execCommand('insertText', false, words);
            """, arguments: ["words": words], contentWorld: .page)
            try await wait("the title to say Edited after typing\(words)") { self.titleSaysEdited(window) }
            XCTAssertTrue(window.isDocumentEdited, "the close button's unsaved dot")

            model.save()
            try await wait("the save") { !model.isDirty && !model.hasPendingFileWrites }
            XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains(words))
            // Long enough for anything AppKit or the page still does about the edit.
            await settle(1.5)
            XCTAssertFalse(titleSaysEdited(window), "\(words) is saved, and the title still says Edited")
            XCTAssertFalse(window.isDocumentEdited)
        }
    }

    private func titleSaysEdited(_ window: NSWindow) -> Bool {
        func says(_ view: NSView) -> Bool {
            if view === window.contentView || view.isHidden { return false }
            return (view as? NSTextField)?.stringValue.contains("Edited") == true || view.subviews.contains(where: says)
        }
        return window.contentView?.superview.map(says) ?? false
    }

    private func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { await settle(0.1) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
    }

    /// Hands events round as the app would, or WebKit takes the page for hidden.
    private func settle(_ seconds: Double) async {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < end {
            if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.005),
                                           inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            NSApp.updateWindows()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
