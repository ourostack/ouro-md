import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

@MainActor
final class MathParagraphTests: XCTestCase {
    private var file: URL!
    private var model: AppModel!
    private var window: NSWindow!
    private var web: WKWebView!

    override func setUp() async throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("math-\(UUID().uuidString).md")
        try "First\n".write(to: file, atomically: true, encoding: .utf8)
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
        model?.teardown()
        window?.close()
        try? FileManager.default.removeItem(at: file)
    }

    func testMathAtTheStartOfAParagraphLeavesTheOtherParagraphsVisible() async throws {
        for lines in [
            ["$$x$$ is one", "mid", "end"],
            ["First", "$$x$$ is one", "mid", "end"],
            ["First", "mid", "$$x$$ is one"]
        ] {
            let found = try await web.callAsyncJavaScript("""
            window.ouro.setValue(markdown);
            await new Promise(done => setTimeout(done, 300));
            const page = document.querySelector('.vditor-ir .vditor-reset');
            return {
              paragraphs: Array.from(page.querySelectorAll('p')).map(p => p.textContent),
              formula: !!page.querySelector('p .vditor-ir__preview .katex'),
              errors: page.querySelectorAll('.vditor-reset--error').length
            };
            """, arguments: ["markdown": lines.joined(separator: "\n\n") + "\n"], contentWorld: .page) as? [String: Any]
            let result = try XCTUnwrap(found)
            let paragraphs = try XCTUnwrap(result["paragraphs"] as? [String])
            XCTAssertEqual(paragraphs.count, lines.count, "\(lines)")
            for (paragraph, line) in zip(paragraphs, lines) {
                XCTAssertTrue(paragraph.contains(line == "$$x$$ is one" ? " is one" : line), paragraph)
            }
            XCTAssertEqual(result["formula"] as? Bool, true, "\(lines)")
            XCTAssertEqual(result["errors"] as? Int, 0, "\(lines)")
        }
    }

    func testDisplayMathStillRenders() async throws {
        for markdown in ["$$x$$\n\nend\n", "$$\nx\n$$\n\nend\n"] {
            let result = try await web.callAsyncJavaScript("""
            window.ouro.setValue(markdown);
            await new Promise(done => setTimeout(done, 300));
            const page = document.querySelector('.vditor-ir .vditor-reset');
            return !!page.querySelector('[data-type="math-block"] .vditor-ir__preview .katex') &&
              !page.querySelector('.vditor-reset--error') && page.querySelector('p')?.textContent === 'end';
            """, arguments: ["markdown": markdown], contentWorld: .page) as? Bool
            XCTAssertEqual(result, true, markdown)
        }
    }

    func testParserKeepsDoubleDollarMathInSentences() async throws {
        for markdown in [
            "The area is $$x^2$$ here.\n",
            "- The area is $$x^2$$ here.\n",
            "> The area is $$x^2$$ here.\n",
            "| Value |\n| --- |\n| The area is $$x^2$$ here. |\n",
            "Both $$x$$ and $$y$$ work.\n",
            "Ends with $$x$$\n"
        ] {
            let result = try await web.callAsyncJavaScript("""
            const lute = window.__ouroEditor.vditor.lute;
            const html = lute.Md2VditorIRDOM(markdown);
            return { html, saved: lute.VditorIRDOM2Md(html) };
            """, arguments: ["markdown": markdown], contentWorld: .page) as? [String: String]
            let parsed = try XCTUnwrap(result)
            XCTAssertFalse(try XCTUnwrap(parsed["html"]).contains("math-block"), markdown)
            if markdown.hasPrefix("|") {
                // The editor restores Lute's dropped cell-boundary space before saving.
                XCTAssertTrue(try XCTUnwrap(parsed["saved"]).contains("The area is$$x^2$$ here."), markdown)
            } else {
                XCTAssertEqual(parsed["saved"], markdown, markdown)
            }
        }
    }

    func testOtherMathAndCodeStillRoundTrip() async throws {
        for markdown in [
            "The area is $x^2$ here.\n",
            "$$x$$ is one\n",
            "See `the $$x$$ example` here.\n",
            "See [this](https://e.com/$$a$$b) here.\n",
            "```\nThe area is $$x$$ here.\n```\n"
        ] {
            let result = try await web.callAsyncJavaScript("""
            const lute = window.__ouroEditor.vditor.lute;
            return lute.VditorIRDOM2Md(lute.Md2VditorIRDOM(markdown));
            """, arguments: ["markdown": markdown], contentWorld: .page) as? String
            XCTAssertEqual(result, markdown)
        }
    }

    func testAnAddressWithDoubleDollarsKeepsThem() async throws {
        let saved = try await web.callAsyncJavaScript("""
        const lute = window.__ouroEditor.vditor.lute;
        return lute.VditorIRDOM2Md(lute.Md2VditorIRDOM("See <https://e.com/$$a$$b> here.\\n"));
        """, contentWorld: .page) as? String
        XCTAssertEqual(saved, "See [https://e.com/$$a$$b](https://e.com/$$a$$b) here.\n")
    }

    func testEditingInlineDoubleDollarMathKeepsTheSentence() async throws {
        for line in [
            "The area is $$x^2$$ here.",
            "- The area is $$x^2$$ here.",
            "> The area is $$x^2$$ here.",
            "| Value |\n| --- |\n| The area is $$x^2$$ here. |",
            "The area is $$x^2$$ and $$y$$ here."
        ] {
            for (find, insertion) in [("First", "!"), ("The", " large"), ("x^2", "+1"), (" here.", "!")] {
                let original = "First\n\n" + line + "\n"
                let saved = try await web.callAsyncJavaScript("""
                window.ouro.setValue(markdown);
                await new Promise(done => setTimeout(done, 300));
                const page = document.querySelector('.vditor-ir .vditor-reset');
                const formula = page.querySelector('[data-type="inline-node"] .vditor-ir__preview .katex');
                const paragraph = formula?.closest('p, li, td');
                if (!paragraph || !paragraph.textContent.includes('The area is ') || !paragraph.textContent.includes(' here.')) return null;
                const walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
                let node;
                while (walk.nextNode()) {
                  if (walk.currentNode.data.includes(find) && !walk.currentNode.parentElement.closest('.vditor-ir__preview')) {
                    node = walk.currentNode; break;
                  }
                }
                if (!node) return null;
                node.parentElement.closest('.vditor-ir__node')?.classList.add('vditor-ir__node--expand');
                page.focus();
                getSelection().collapse(node, node.data.indexOf(find) + find.length);
                document.execCommand('insertText', false, insertion);
                await new Promise(done => setTimeout(done, 300));
                return window.ouro.getValue();
                """, arguments: ["markdown": original, "find": find, "insertion": insertion], contentWorld: .page) as? String
                let expected = line.replacingOccurrences(of: find, with: find + insertion)
                if line.hasPrefix("|") {
                    let row = try XCTUnwrap(expected.components(separatedBy: "\n").last)
                    XCTAssertTrue(try XCTUnwrap(saved).contains(row), "\(line), \(find)")
                } else {
                    XCTAssertEqual(saved, original.replacingOccurrences(of: find, with: find + insertion), "\(line), \(find)")
                }
            }
        }
    }

    private func checkSaving(after words: String) async throws {
        // The same formula with one sign, one straight under other words, one in a list and one in code.
        let original = "First\n\n$x$ is one\n\nabove\n$$x$$ is two\n\n- $$y$$ is three\n\nThe area is $$x^2$$ here.\n\n```\n$$x$$ is code\n```\n\nend\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(model.loadInitialFile(file.path))
        let typed = try await web.callAsyncJavaScript("""
        const pause = ms => new Promise(done => setTimeout(done, ms));
        let node;
        for (let i = 0; i < 100 && !node; i++) {
          const page = document.querySelector('.vditor-ir .vditor-reset');
          const walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
          while (walk.nextNode()) {
            if (walk.currentNode.parentElement.closest('p') && walk.currentNode.data.includes(words)) {
              node = walk.currentNode; break;
            }
          }
          if (!node) await pause(20);
        }
        if (!node) return false;
        node.parentElement.closest('.vditor-ir__node')?.classList.add('vditor-ir__node--expand');
        document.querySelector('.vditor-ir .vditor-reset').focus();
        getSelection().collapse(node, node.data.indexOf(words) + words.length);
        document.execCommand('insertText', false, '!');
        return true;
        """, arguments: ["words": words], contentWorld: .page) as? Bool
        XCTAssertEqual(typed, true, words)
        guard typed == true else { return }
        model.save()
        for _ in 0..<200 where model.isDirty || model.hasPendingFileWrites {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(model.isDirty)
        XCTAssertFalse(model.hasPendingFileWrites)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8),
                       original.replacingOccurrences(of: words, with: words + "!"))
    }

    func testSavingAnEditOnTheMathParagraph() async throws {
        try await checkSaving(after: " is two")
    }

    func testSavingAnEditOnAnotherParagraph() async throws {
        try await checkSaving(after: "First")
    }

    func testSavingAnEditBesideInlineMath() async throws {
        try await checkSaving(after: "The area is ")
    }

    func testSavingAnEditInsideInlineMath() async throws {
        try await checkSaving(after: "x^2")
    }

    func testTypingInFrontOfTheMathKeepsAllItsSigns() async throws {
        for typed in ["\\", "$", "a"] {
            let saved = try await web.callAsyncJavaScript("""
            window.ouro.setValue('First\\n\\n$$x$$ is one\\n');
            await new Promise(done => setTimeout(done, 300));
            const page = document.querySelector('.vditor-ir .vditor-reset');
            page.focus();
            getSelection().collapse(page.querySelectorAll('p')[1], 0);
            document.execCommand('insertText', false, typed);
            await new Promise(done => setTimeout(done, 300));
            return window.ouro.getValue();
            """, arguments: ["typed": typed], contentWorld: .page) as? String
            XCTAssertEqual(saved, "First\n\n" + typed + "$$x$$ is one\n")
        }
    }
}
