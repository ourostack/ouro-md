import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// ourostack/ouro-md#359 and #361
@MainActor
final class PasteTableAndFormattingTests: XCTestCase {
    private var file: URL!
    private var model: AppModel!
    private var window: NSWindow!
    private var web: WKWebView!

    override func setUp() async throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("paste-\(UUID().uuidString).md")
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
        try? FileManager.default.removeItem(at: file)
    }

    private func paste(_ plain: String, html: String? = nil, in markdown: String,
                       at target: String, after: Int = 0, selecting: Int = 0) async throws -> String {
        model.bridge?.setMarkdown(markdown + "\n")
        let result = try await web.callAsyncJavaScript("""
        const page = document.querySelector('.vditor-ir .vditor-reset');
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
        const data = new DataTransfer();
        data.setData('text/plain', plain);
        if (html) data.setData('text/html', html);
        node.parentElement.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
        await pause(300);
        return window.__ouroEditor.getValue();
        """, arguments: ["plain": plain, "html": html ?? NSNull(), "target": target,
                           "after": after, "selecting": selecting], contentWorld: .page)
        return (result as? String ?? "").trimmingCharacters(in: .newlines)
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

    func testSpreadsheetPastesKeepTheirExistingBehavior() async throws {
        let tsv = try await paste("one\ttwo\nthree\tfour", in: table, at: "Green")
        XCTAssertEqual(cells(tsv), ["Boat", "Colour", "Swift", "one\ttwo", "three\tfourGreen"])
        let html = "<table><tr><td>one</td><td>two</td></tr><tr><td>three</td><td>four</td></tr></table>"
        let rich = try await paste("one\ttwo\nthree\tfour", html: html, in: table, at: "Green")
        XCTAssertEqual(cells(rich), ["Boat", "Colour", "Swift", "Green", "one", "two", "three", "four"])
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
