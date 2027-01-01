import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// Typing in the normal view changed text elsewhere in the file, or added to what was typed (ourostack/ouro-md#428, #429, #431).
@MainActor
final class NormalViewKeepsTextTests: XCTestCase {
    private var model: AppModel!
    private var window: NSWindow!
    private var web: WKWebView!

    override func setUp() async throws {
        model = AppModel()
        model.setMode("ir")
        let host = NSHostingView(rootView: EditorWebView(model: model, headerInset: 52))
        window = NonActivatingHeadlessHostWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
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
    }

    override func tearDown() async throws {
        model?.teardown()
        window?.close()
        // XCTest keeps every test case until the run ends, and with it what it holds: an editor page is a process of its own.
        web = nil
        model = nil
        window = nil
    }

    /// Types after `words`, with `⌫` for Backspace, and gives the whole file back.
    private func typing(_ keys: String, after words: String, in text: String) async throws -> String {
        let result = try await web.callAsyncJavaScript("""
        const editor = window.__ouroEditor, tick = () => new Promise(done => {
          // A hidden page's timers are slowed, and a message isn't.
          const { port1, port2 } = new MessageChannel();
          port1.onmessage = done;
          port2.postMessage(0);
        });
        editor.setValue(text, true);
        const page = document.querySelector('.vditor-ir .vditor-reset'), walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
        let node;
        while (!node && walk.nextNode()) if (walk.currentNode.data.includes(words)) node = walk.currentNode;
        if (!node) return 'not found: ' + words;
        node.parentElement.closest('.vditor-ir__node')?.classList.add('vditor-ir__node--expand');
        page.focus();
        getSelection().collapse(node, node.data.indexOf(words) + words.length);
        for (const typed of keys) {
          const key = typed === '⌫' ? 'Backspace' : typed;
          const at = getSelection().anchorNode, target = at.nodeType === 1 ? at : at.parentElement;
          if (target.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))) {
            if (key === 'Backspace') { document.execCommand('delete'); } else { document.execCommand('insertText', false, key); }
          }
          await tick();
          window.ouro.refreshDecorations();   // as the app does once typing pauses
        }
        return editor.getValue();
        """, arguments: ["text": text, "words": words, "keys": keys], contentWorld: .page) as? String
        return try XCTUnwrap(result)
    }

    func testCodeAndHTMLBlocksKeepTheirText() async throws {
        let text = """
        First.

            code four
              code &lt;five&gt; <i>

            after a gap

        Middle.

        \tcode tab
        \t\tdeeper
        \t  \t
            spaces \t

        > Quoted.
        >
        >     quoted code

        - item

              list code
        - next

        ```html
        <p>&nbsp;fenced</p>
        \tsame
        ```

            same

        <p>&copy; words</p>

        $$
        a &lt; b
        $$

        Last.

        """
        for words in ["First.", "code four", "code tab", "quoted code", "list code"] {
            let result = try await typing("X", after: words, in: text)
            XCTAssertEqual(result, text.replacingOccurrences(of: words, with: words + "X"))
        }
    }

    func testAnOpeningRuleStaysARuleAboveIndentedCode() async throws {
        let text = "***\n\nFirst.\n\n    code\n\n---\n\nLast.\n"
        let result = try await typing("X", after: "First.", in: text)
        XCTAssertEqual(result, text.replacingOccurrences(of: "First.", with: "First.X"))
    }

    func testTablesKeepTheSpaceBeforeAnEscapedBar() async throws {
        for table in ["a \\| b | c\n--- | ---\nd | e", "- | a \\| b | c |\n  | --- | --- |\n  | d | e |", "| a \\| b |\n:---:\n| c |"] {
            let result = try await typing("X", after: "First.", in: "First.\n\n\(table)\n")
            XCTAssertTrue(result.contains("| a \\| b |"), result)
        }
        // A quote's last row can leave its mark out, and a row can start with a number.
        for rows in ["> | a | b |\n> | --- | --- |\n| c \\| d | e |", "a | b\n--- | ---\n2. c \\| d | e"] {
            let result = try await typing("X", after: "First.", in: "First.\n\n\(rows)\n")
            XCTAssertTrue(result.contains("c \\| d |"), result)
        }
    }

    func testTypingAClosingBracketStepsOverTheAddedOne() async throws {
        for typed in [" (a) b", " [a](b) c", " \"a\" b", " [a (b)] c", " (**a**) b", " \"`a`\" b", " (`a`) b", " ([a](b.c)) d"] {
            let result = try await typing(typed, after: "First.", in: "First.\n\nLast.\n")
            XCTAssertEqual(result, "First.\(typed)\n\nLast.\n")
        }
        // Brackets around code stay on one line with it once the cursor has left them.
        _ = try await typing(" (`a`)", after: "First.", in: "First.\n\nLast.\n")
        let kept = try await web.callAsyncJavaScript("""
        const page = document.querySelector('.vditor-ir .vditor-reset');
        const together = () => [...page.querySelectorAll('.ouro-nowrap')].map(run => run.textContent).join();
        const typed = together(), moved = new Promise(done => document.addEventListener('selectionchange', done, { once: true }));
        getSelection().collapse(page.lastElementChild.firstChild, 0);
        await moved;
        return [typed, together()];
        """, contentWorld: .page) as? [String]
        XCTAssertEqual(kept, ["", "(`a`)"])
        let emptied = try await typing(" (a⌫⌫x", after: "First.", in: "First.\n\nLast.\n")
        XCTAssertEqual(emptied, "First. x\n\nLast.\n")
        // The bracket on the next line belongs to something else.
        let nextLine = try await typing(")", after: "First.", in: "First.\n) next\n")
        XCTAssertEqual(nextLine, "First.)\n) next\n")
    }
}
