import AppKit
import WebKit
import XCTest
@testable import OuroMD

/// Autosave kept running while Ouro MD asked whether to save, so Don't Save could still save (ourostack/ouro-md#305).
/// These put up the real questions and answer them after 3 seconds, long past autosave's turn. They run only on
/// GitHub's Macs, where nobody is using the screen.
@MainActor
final class UnsavedWorkQuestionTests: XCTestCase {
    private let before = "The first line.\n"
    private var file: URL!
    private var delegate: AppDelegate!
    private var controller: DocumentWindowController!

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true", "opens visible windows")
        _ = NSApplication.shared
        file = FileManager.default.temporaryDirectory.appendingPathComponent("question-\(UUID().uuidString).md")
        try before.write(to: file, atomically: true, encoding: .utf8)
        delegate = AppDelegate()
        delegate.openInNewWindow(file)
        controller = try XCTUnwrap(delegate.frontController)
        controller.model.autoSaveEnabled = true
        try await typeWords()
    }

    override func tearDown() async throws {
        guard let controller else { return }
        controller.model.teardown()
        controller.window.delegate = nil
        controller.window.close()
        // XCTest keeps every test case until the run ends, and with it what it holds: an editor page is a process of its own.
        self.delegate = nil
        self.controller = nil
        try? FileManager.default.removeItem(at: file)
    }

    func testDontSaveWhenClosingTheWindow() async throws {
        let controller = controller!
        let closes = await answering(.alertSecondButtonReturn) { controller.windowShouldClose(controller.window) }
        XCTAssertTrue(closes)
        try await expectTheFileUntouched()
    }

    func testDiscardWhenQuitting() async throws {
        let delegate = delegate!
        let reply = await answering(.alertSecondButtonReturn) { delegate.applicationShouldTerminate(NSApp) }
        XCTAssertEqual(reply, .terminateNow)
        try await expectTheFileUntouched()
    }

    func testDontSaveWhenOpeningSomethingElse() async throws {
        let model = controller.model
        let proceeds = await answering(.alertSecondButtonReturn) {
            var proceeds = false
            model.confirmDiscard { proceeds = true }
            return proceeds
        }
        XCTAssertTrue(proceeds)
        try await expectTheFileUntouched()
    }

    func testCancelLetsAutosaveCarryOn() async throws {
        let controller = controller!
        let closes = await answering(.alertThirdButtonReturn) { controller.windowShouldClose(controller.window) }
        XCTAssertFalse(closes)
        XCTAssertEqual(try text(), before)
        for _ in 0..<200 where try text() == before { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(try text().contains("New words."), "autosave carries on after Cancel")
    }

    private func text() throws -> String { try String(contentsOf: file, encoding: .utf8) }

    private func expectTheFileUntouched() async throws {
        XCTAssertEqual(try text(), before, "written while the question was up")
        // Observe beyond the answer for any delayed autosave write.
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(try text(), before, "written after the answer")
    }

    /// Asks from the run loop, as a key press does. Asked from the main queue, autosave's own block could never run.
    private func answering<Answer: Sendable>(_ button: NSApplication.ModalResponse,
                                             ask: @escaping @MainActor @Sendable () -> Answer) async -> Answer {
        await withCheckedContinuation { done in
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    // Keep the question open across an autosave turn; this is the regression's observation window.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        NSApp.stopModal(withCode: button)
                        NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                                           timestamp: 0, windowNumber: 0, context: nil, subtype: 0,
                                                           data1: 0, data2: 0)!, atStart: false)
                    }
                    done.resume(returning: ask())
                }
            }
        }
    }

    private func typeWords() async throws {
        func editor(in view: NSView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        let content = try XCTUnwrap(controller.window.contentView)
        for _ in 0..<200 where !controller.model.isReady || editor(in: content) == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let web = try XCTUnwrap(editor(in: content))
        let typed = """
        const page = document.querySelector('.vditor-ir .vditor-reset');
        const line = page && page.querySelector('p') && page.querySelector('p').lastChild;
        if (!line || !line.textContent.includes('The first line')) { return false; }
        page.focus();
        getSelection().setBaseAndExtent(line, line.length, line, line.length);
        return document.execCommand('insertText', false, ' New words.');
        """
        for _ in 0..<200 {
            if try await web.callAsyncJavaScript(typed, contentWorld: .page) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(controller.model.isDirty, "the words are typed and not saved")
    }
}
