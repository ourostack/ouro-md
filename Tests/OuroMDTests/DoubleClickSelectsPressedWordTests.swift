import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// The first click of a double-click shows the stars around bold text and slides the words along, so the second click
/// selected a star or the word before (ourostack/ouro-md#415).
@MainActor
final class DoubleClickSelectsPressedWordTests: XCTestCase {
    private var folder: URL!
    private var file: URL!
    private var model: AppModel!
    private var window: NSWindow!
    private var web: WKWebView!

    override func setUp() async throws {
        // In a folder of its own: the app lists the file's whole folder, and again each time anything in it changes.
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("double-click-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("double-click.md")
        let filler = (1...60).map { "Further \($0).\n" }.joined(separator: "\n")
        try "Some ~~loud words~~ here, then **one two three** and plain ends.\n\nThen **mmmmmmmm i** too.\n\nAnd _soft hush_ now.\n\nThen _calm_ too.\n\n\(filler)".write(to: file, atomically: true, encoding: .utf8)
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
        for _ in 0..<200 where !model.isReady { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(model.isReady)
        model.loadInitialFile(file.path)
        for _ in 0..<200 {
            let text = try await web.evaluateJavaScript("document.querySelector('.vditor-ir .vditor-reset')?.textContent ?? ''") as? String
            if text?.contains("mmmm i") == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("the document never showed")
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

    /// Presses twice on the middle of `letter` in `word`, with the cursor first in `from`, and drags on to `through`.
    /// `hold` leaves the button down. Returns what the page selected, or nil when it left the second press to WebKit.
    private func doubleClick(_ word: String, letter: Int, from: String, through: String? = nil, throughMarkAfter: Bool = false, hold: Bool = false) async throws -> String? {
        let result = try await web.callAsyncJavaScript("""
        const page = document.querySelector('.vditor-ir .vditor-reset');
        const find = text => {
          const walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
          while (walk.nextNode()) if (walk.currentNode.data.includes(text)) return [walk.currentNode, walk.currentNode.data.indexOf(text)];
        };
        const middle = (text, at) => {
          const [node, start] = find(text), range = document.createRange();
          range.setStart(node, start + at); range.setEnd(node, start + at + 1);
          const box = range.getBoundingClientRect();
          return [box.left + box.width / 2, box.top + box.height / 2];
        };
        const send = (type, [clientX, clientY], detail, buttons = 0) => document.elementFromPoint(clientX, clientY)
          .dispatchEvent(new MouseEvent(type, { bubbles: true, cancelable: true, view: window, clientX, clientY, detail, buttons }));
        const click = (node, offset, point, detail) => { getSelection().collapse(node, offset); send('click', point, detail); };
        page.focus();
        click(...find(from), middle(from, 0), 1);
        const point = middle(word, letter), [node, start] = find(word);
        send('mousedown', point, 1, 1);
        send('mouseup', point, 1);
        click(node, start + letter, point, 1);
        const left = send('mousedown', point, 2, 1);
        if (left) return null;
        send('mousemove', point, 0, 1);
        const once = getSelection().toString();
        if (hold) return once;
        if (through) send('mousemove', middle(through, 1), 0, 1);
        if (markAfter) {
          const mark = [...node.parentElement.closest('.vditor-ir__node').querySelectorAll('.vditor-ir__marker')].pop().getBoundingClientRect();
          send('mousemove', [mark.left + mark.width / 2, mark.top + mark.height / 2], 0, 1);
        }
        send('mouseup', point, 2);
        send('click', point, 2);
        return through || markAfter ? once + ' > ' + getSelection().toString() : getSelection().toString();
        """, arguments: ["word": word, "letter": letter, "from": from, "through": through ?? NSNull(), "markAfter": throughMarkAfter, "hold": hold], contentWorld: .page)
        return result as? String
    }

    func testStarsThatAppearDontChangeTheWord() async throws {
        let struck = try await doubleClick("loud", letter: 1, from: "plain")
        XCTAssertEqual(struck, "loud")
        let firstLetter = try await doubleClick("two", letter: 0, from: "plain")
        XCTAssertEqual(firstLetter, "two")
        let lastLetter = try await doubleClick("one", letter: 2, from: "plain")
        XCTAssertEqual(lastLetter, "one")
    }

    func testUnderscoresThatAppearArentSelected() async throws {
        let first = try await doubleClick("soft", letter: 1, from: "plain")
        XCTAssertEqual(first, "soft")
        let last = try await doubleClick("hush", letter: 2, from: "plain")
        XCTAssertEqual(last, "hush")
        let ontoTheMark = try await doubleClick("calm", letter: 1, from: "plain", throughMarkAfter: true)
        XCTAssertEqual(ontoTheMark, "calm > calm_")
    }

    func testDraggingToTheBottomEdgeScrollsWhileThePointerMoves() async throws {
        let one = try await doubleClick("one", letter: 1, from: "plain", hold: true)
        XCTAssertEqual(one, "one")
        let result = try await web.callAsyncJavaScript("""
        const line = document.querySelector('.vditor-ir .vditor-reset > *'), top = line.getBoundingClientRect().top;
        const send = (type, x, buttons) => document.elementFromPoint(x, innerHeight - 1)
          .dispatchEvent(new MouseEvent(type, { bubbles: true, cancelable: true, view: window, clientX: x, clientY: innerHeight - 1, buttons }));
        const started = Date.now();
        let x = 200;
        while (Date.now() - started < 8000 && line.getBoundingClientRect().top > top - 100) {
          send('mousemove', x = x === 200 ? 201 : 200, 1);
          await new Promise(done => setTimeout(done, 10));
        }
        const moved = top - line.getBoundingClientRect().top, text = getSelection().toString();
        send('mouseup', x, 0);
        return [moved >= 100, text.startsWith('one two three'), text.includes('Further')];
        """, arguments: [:], contentWorld: .page)
        XCTAssertEqual(result as? [Bool], [true, true, true])
    }

    func testStarsThatGoAwayDontChangeTheWord() async throws {
        let plain = try await doubleClick("plain", letter: 4, from: "two")
        XCTAssertEqual(plain, "plain")
    }

    func testDraggingOnSelectsWordByWord() async throws {
        let onward = try await doubleClick("one", letter: 1, from: "plain", through: "three")
        XCTAssertEqual(onward, "one > one two three")
        let back = try await doubleClick("three", letter: 1, from: "plain", through: "one")
        XCTAssertEqual(back, "three > one two three")
        // The long word is what slid under the pointer.
        let long = try await doubleClick("mmmmmmmm i", letter: 9, from: "plain", through: "mmmmmmmm")
        XCTAssertEqual(long, "i > mmmmmmmm i")
    }

    func testAWordSplitByTypingIsSelectedWhole() async throws {
        // Typing the "u" of "loud" leaves the word in two text nodes.
        _ = try await web.callAsyncJavaScript("""
        const walk = document.createTreeWalker(document.querySelector('.vditor-ir .vditor-reset'), NodeFilter.SHOW_TEXT);
        while (walk.nextNode()) if (walk.currentNode.data === 'loud words') { walk.currentNode.splitText(3); return; }
        throw new Error('no loud words');
        """, arguments: [:], contentWorld: .page)
        let loud = try await doubleClick("lou", letter: 1, from: "plain")
        XCTAssertEqual(loud, "loud")
    }

    func testWordsThatStayPutAreLeftToWebKit() async throws {
        let inside = try await doubleClick("two", letter: 1, from: "one")
        XCTAssertNil(inside)
        let before = try await doubleClick("Some", letter: 1, from: "plain")
        XCTAssertNil(before)
    }
}
