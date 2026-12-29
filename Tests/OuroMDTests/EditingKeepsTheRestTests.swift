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
    func testHiddenTextStaysOnOtherLinesAndOnTheEditedOne() async throws {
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
            ("```a<br>b\ncode\n```", "code")
        ]
        for (part, word) in cases {
            let text = "First line.\n\n\(part)\n\nLast words\n"
            for target in ["First line.", word] {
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
                // Vditor draws the lines around the edit again, from what it wrote.
                try await Task.sleep(for: .milliseconds(1000))
                let once = try await saved()
                XCTAssertEqual(once, text.replacingCharacters(in: place, with: target + "X"))
                try await type("Y", after: target + "X")
                try await Task.sleep(for: .milliseconds(1000))
                let twice = try await saved()
                XCTAssertEqual(twice, text.replacingCharacters(in: place, with: target + "XY"))
            }
        }
    }
}
