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

    /// The saved file after `letters` are typed one by one after `words`, with the formulas then drawn.
    private func typing(_ letters: [String], after words: String, in markdown: String) async throws -> (saved: String, formulas: [String]) {
        let found = try await web.callAsyncJavaScript("""
        const pause = ms => new Promise(done => setTimeout(done, ms));
        window.ouro.setValue(markdown);
        await pause(300);
        const page = document.querySelector('.vditor-ir .vditor-reset');
        const walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
        let node;
        while (!node && walk.nextNode()) { if (walk.currentNode.data.includes(words)) node = walk.currentNode; }
        // A formula's source is hidden until the cursor is in it, and a cursor can't be put in hidden text.
        node.parentElement.closest('.vditor-ir__node')?.classList.add('vditor-ir__node--expand');
        page.focus();
        getSelection().collapse(node, node.data.indexOf(words) + words.length);
        for (const letter of letters) { document.execCommand('insertText', false, letter); await pause(20); }
        await pause(300);
        return {
          saved: window.ouro.getValue(),
          formulas: Array.from(page.querySelectorAll('code[data-type="math-inline"]')).map(code => code.textContent)
        };
        """, arguments: ["markdown": markdown, "words": words, "letters": letters], contentWorld: .page) as? [String: Any]
        let result = try XCTUnwrap(found)
        return (try XCTUnwrap(result["saved"] as? String), try XCTUnwrap(result["formulas"] as? [String]))
    }

    func testTypingFormulasInASentenceKeepsItOnOneLine() async throws {
        for (markdown, words) in [("Z\n", "Z"), ("- Z here.\n", "Z"), ("> Z\n", "Z")] {
            let typed = try await typing(" $$x$$ and $$y$$ work".map(String.init), after: words, in: markdown)
            XCTAssertEqual(typed.saved, markdown.replacingOccurrences(of: "Z", with: "Z $$x$$ and $$y$$ work"))
            XCTAssertEqual(typed.formulas, ["x", "y"], markdown)
        }
    }

    func testAFormulaWithSignsOrALineBreakInsideStaysInItsSentence() async throws {
        for line in [
            "The area is $$\\$5 + x^2$$ here.",
            "The area is $$x^2 \\text{ if $x$ is}$$ here.",
            "The area is $$x^2 +\ny$$ here.",
            "> The area is $$x^2 +\n> y$$ here."
        ] {
            for words in ["First", "The", "x^2"] {
                let original = "First\n\n" + line + "\n"
                let typed = try await typing(["1"], after: words, in: original)
                XCTAssertEqual(typed.saved, original.replacingOccurrences(of: words, with: words + "1"))
                XCTAssertEqual(typed.formulas.count, 1, "\(line), \(words)")
            }
        }
    }

    func testATableWithFormulasStaysLinedUp() async throws {
        let table = """
        | A                       | B       |
        | ----------------------- | ------- |
        | The area is $$x$$ here. | $$y$$ d |
        | b                       | c       |

        """
        let elsewhere = try await typing(["!"], after: "First", in: "First\n\n" + table)
        XCTAssertTrue(elsewhere.saved.hasSuffix(table), elsewhere.saved)
        let beside = try await typing(["!"], after: "The area", in: table)
        XCTAssertEqual(Set(beside.saved.split(separator: "\n").map(\.count)).count, 1, beside.saved)
    }

    func testOtherDollarSignsOnTheLineStayOutOfTheFormula() async throws {
        for (line, formulas) in [
            ("The $5 and $$x$$ here.", ["x"]),
            ("The `$$` around $$x$$ and $$y$$ here.", ["x", "y"]),
            ("The https://e.com/$$a$$b and $$x$$ here.", ["x"]),
            ("The $a$ and $$x$$ here.", ["a", "x"]),
            ("The $$ here.", [])
        ] {
            for words in ["First", "The"] {
                let original = "First\n\n" + line + "\n"
                let typed = try await typing(["!"], after: words, in: original)
                XCTAssertEqual(typed.saved, original.replacingOccurrences(of: words, with: words + "!"))
                XCTAssertEqual(typed.formulas, formulas, "\(line), \(words)")
            }
        }
    }

    func testBlocksWithTwoSignsAreKeptAsTheyAre() async throws {
        for block in [
            "- run:\n\n  ```sh\n  echo one\n\n  kill $$\n  echo $$\n  ```",
            "> ~~~\n> a $$x\n> y$$ b\n> ~~~",
            "    kill $$\n    echo $$",
            "> <div>\n> a $$x\n> y$$ b\n> </div>",
            "$$\na $$x$$ b\n$$"
        ] {
            let original = "First\n\n" + block + "\n\nThe area is $$x$$ here.\n"
            let once = try await typing(["1"], after: "First", in: original)
            XCTAssertEqual(once.saved, original.replacingOccurrences(of: "First", with: "First1"))
            let twice = try await typing(["2"], after: "First1", in: once.saved)
            XCTAssertEqual(twice.saved, original.replacingOccurrences(of: "First", with: "First12"))
            XCTAssertEqual(twice.formulas, ["x"], block)
        }
    }

    func testAFormulaIsDrawnWhateverComesBeforeIt() async throws {
        for (text, formulas) in [
            ("~~~\n$$\n~~~\n\nThe $$x$$ and $$y$$ here.\n", ["x", "y"]),
            ("When a <b, $$x$$ holds for c> d.\n", ["x"]),
            ("- a ` b\n- The $$x$$ and ` c\n", ["x"]),
            ("\n| A  | B       |\n| -- | ------- |\n| $$ | $$x$$ d |\n", ["x"]),
            ("The area is $$x +\r\ny$$ here.\n", ["x +\ny"])
        ] {
            let typed = try await typing(["1"], after: "First", in: "First\n\n" + text)
            XCTAssertEqual(typed.saved, "First1\n\n" + text.replacingOccurrences(of: "\r\n", with: "\n"))
            XCTAssertEqual(typed.formulas, formulas, text)
        }
    }

    func testAFormulaIsKeptInAndAfterNestedBlocks() async throws {
        for (text, formulas) in [
            ("The sum is $$x +\n$$ here.\n", ["x +\n"]),
            ("1. a\n    - b\n\n    The $$x$$ and $$y$$ here.\n", ["x", "y"]),
            ("> - a\n>   - b\n>\n>     The $$x$$ and $$y$$ here.\n", ["x", "y"]),
            ("A[^1]\n\n[^1]: One.\n\n    The $$x$$ and $$y$$ here.\n", ["x", "y"]),
            ("~~~\n> ~~~\n~~~\n\nThe $$x$$ and $$y$$ here.\n", ["x", "y"]),
            ("~~~\n    ~~~\n~~~\n\nThe $$x$$ and $$y$$ here.\n", ["x", "y"]),
            ("> <my-box>\n> a $$x\n> y$$ b\n> </my-box>\n\nThe $$p +\nq$$ here.\n", ["p +\nq"]),
            ("A[^1]\n\n[^1]: the $$y +\n    z$$ here\n", ["y +\nz"]),
            ("Words\n| A | B |\n| --- | --- |\n| $$ | $$x$$ d |\n", ["x"])
        ] {
            let typed = try await typing(["1"], after: "First", in: "First\n\n" + text)
            XCTAssertEqual(typed.formulas, formulas, text)
            // Lute puts an empty line between words and the table under them, and lines the table up.
            if text.hasPrefix("Words") { XCTAssertTrue(typed.saved.contains("$$x$$ d |"), typed.saved); continue }
            // It also spaces out a list with an empty line in it, and indents the empty line in a footnote, formula or not.
            let written = text
                .replacingOccurrences(of: "1. a\n    - b\n\n    The", with: "1. a\n\n   - b\n\n   The")
                .replacingOccurrences(of: "One.\n\n", with: "One.\n    \n")
            XCTAssertEqual(typed.saved, "First1\n\n" + written)
        }
    }

    func testASignOnItsOwnLeavesTheFormulaBlockUnderItAlone() async throws {
        for (words, block, formulas) in [
            ("The price is $$ high", "$$\nx\n$$", []),
            ("The shell writes $$ for its number, and\nthe sum is", "$$\nx\n$$", []),
            ("The $$x$$ and $$ high:", "$$\ny\n$$", ["x"]),
            ("It is $$ high:", "$$\nx\n\ny\n$$", []),
            ("The sum is $$\nx\n$$ and", "$$\ny\n$$", ["\nx\n"]),
            ("It is $$ high:", "$$\nx\n$$\n\nis $$ low.", []),
            ("It is $$ high:", "$$\nx\n$$\n\nso it is $$ low:\n\n$$\ny\n$$", []),
            ("It is $$ high:", "$$\nx\n$$\n\n<div>\n$$ a\n</div>", []),
            ("The sum is $$x +\ny\n$$ here.", "$$\ny\n\nz\n$$", ["x +\ny\n"]),
            ("The sum is $$x +\ny\n$$ here.", "$$\ny\n- z\n$$", ["x +\ny\n"])
        ] as [(String, String, [String])] {
            let typed = try await typing(["1"], after: "First", in: "First\n\n\(words)\n\(block)\n\nLast\n")
            XCTAssertEqual(typed.formulas, formulas, words)
            // Lute puts an empty line between words and the block under them.
            XCTAssertEqual(typed.saved, "First1\n\n\(words)\n\n\(block)\n\nLast\n")
        }
    }

    func testFormulasThatEndOnALineOfTheirOwnKeepTheTextBelow() async throws {
        for (text, saved, formulas) in [
            ("The sum is $$\nx\n$$ and $$\ny\n$$ here.", nil, ["\nx\n", "\ny\n"]),
            ("The sum is $$x$$ and $$y +\nz$$\n\nMore words.\n\n$$\na\n$$", nil, ["x", "y +\nz"]),
            ("The sum is $$x +\ny$$ and $$z +\n$$\n\nMore words.", nil, ["x +\ny", "z +\n"]),
            ("The sum is $$\nx\n$$\n\n$$y\nz\n$$", "The sum is $$\nx\n$$\n\n$$\ny\nz\n$$", ["\nx\n"]),
            ("The sum is $$\nx\n$$\nMore words.\n$$y\nz\n$$", "The sum is $$\nx\n$$\nMore words.\n\n$$\ny\nz\n$$", ["\nx\n"]),
            ("The sum is $$\nx\n$$\nwhich is big.\n\n$$\na\n$$\n\nThis gives $$b$$", nil, ["\nx\n", "b"]),
            ("The sum is $$x +\n$$\nwhich is big.\n\n$$\na\n$$\n\n$$b$$",
             "The sum is $$x +\n$$\nwhich is big.\n\n$$\na\n$$\n\n$$\nb\n$$", ["x +\n"]),
            ("The sum is $$\nx\n$$\n| A | B |\n| --- | --- |\n| a | $$ |\n\n$$\ny\n$$",
             "The sum is $$\nx\n$$\n\n\n| A | B  |\n| - | -- |\n| a | $$ |\n\n$$\ny\n$$", ["\nx\n"])
        ] as [(String, String?, [String])] {
            let typed = try await typing(["1"], after: "First", in: "First\n\n\(text)\n\nLast\n")
            XCTAssertEqual(typed.formulas, formulas, text)
            XCTAssertEqual(typed.saved, "First1\n\n\(saved ?? text)\n\nLast\n")
        }
    }

    // A line in a list item or a quote may leave out its indent or its `>`.
    private let formulasWithUnmarkedLines = [
        ("- It is $$\nx\n$$ here.", ["\nx\n"]),
        ("> It is $$x +\n$$ here.", ["x +\n"]),
        ("> It is $$\nx\n$$ here.", ["\nx\n"]),
        ("1. It is $$x +\ny$$ here.", ["x +\ny"]),
        ("- It is $$\nx\n$$", ["\nx\n"]),
        ("- a\n  - It is $$\nx\n  $$ here.", ["\nx\n"]),
        ("- > It is $$\n  > x\n$$ here.", ["\nx\n"]),
        ("> It is $$x +\ny$$ and $$\n> x\n$$ here.", ["x +\ny", "\nx\n"]),
        ("- It is $$\nx\n  $$ and $$\ny\n$$ here.\n- $$z$$ too", ["\nx\n", "\ny\n", "z"]),
        ("- It is $$\nx\n$$ here.\n\n  $$\n  y\n  $$", ["\nx\n"]),
        ("> - It is $$\nx\n$$ here.", ["\nx\n"]),
        ("- a\n  > It is $$\nx\n$$ here.", ["\nx\n"]),
        ("- It is $$\n  x\n  $$ here.", ["\nx\n"]),
        ("> It is $$x +\n> $$ here.", ["x +\n"])
    ]

    func testAFormulaWithUnmarkedLinesKeepsTheTextBelow() async throws {
        for (text, formulas) in formulasWithUnmarkedLines {
            let original = "First\n\n\(text)\n\nLast\n"
            for words in ["First", "It is", "Last"] {
                let typed = try await typing(["1", "2"], after: words, in: original)
                XCTAssertEqual(typed.saved.replacingOccurrences(of: "\n  >\n", with: "\n"),
                               original.replacingOccurrences(of: words, with: words + "12"), "\(text), \(words)")
                XCTAssertEqual(typed.formulas, formulas, "\(text), \(words)")
            }
        }
    }

    func testSavingAFileWhoseFormulaHasUnmarkedLines() async throws {
        for text in ["- It is $$\nx\n$$ here.\n\nLast\n", "> It is $$x +\n$$ here.\n\nLast\n"] {
            try await checkSaving(after: "First", in: "First\n\n" + text)
            try await checkSaving(after: "Last", in: "First\n\n" + text)
        }
    }

    // The marks a formula's lines had are right only in the item and quote they were read in.
    func testIndentingAnItemMovesAllOfItsFormula() async throws {
        let moved = "- a\n  - It is $$\n    x\n    $$ here.\n\nLast\n"
        for (original, item, saved) in [
            ("- a\n- It is $$\n  x\n  $$ here.\n\nLast\n", "It is", moved),
            ("- a\n- It is $$\nx\n$$ here.\n\nLast\n", "It is", moved),
            ("- a\n- b\n  > It is $$\n  > x\n  > $$ here.\n\nLast\n", "b", "- a\n  - b\n    > It is $$\n    > x\n    > $$ here.\n\nLast\n")
        ] {
            let found = try await web.callAsyncJavaScript("""
            const pause = ms => new Promise(done => setTimeout(done, ms));
            window.ouro.setValue(markdown);
            await pause(300);
            const page = document.querySelector('.vditor-ir .vditor-reset');
            const walk = document.createTreeWalker(page.querySelectorAll('li')[1], NodeFilter.SHOW_TEXT);
            while (walk.nextNode() && !walk.currentNode.data.startsWith(item)) {}
            page.focus();
            getSelection().collapse(walk.currentNode, 0);
            page.dispatchEvent(new KeyboardEvent('keydown', { key: 'Tab', code: 'Tab', bubbles: true, cancelable: true }));
            await pause(300);
            return window.ouro.getValue();
            """, arguments: ["markdown": original, "item": item], contentWorld: .page) as? String
            XCTAssertEqual(try XCTUnwrap(found).replacingOccurrences(of: "* ", with: "- ").replacingOccurrences(of: "\n    >\n", with: "\n"), saved)
        }
    }

    func testAFormulaStaysInItsItemWhenTheItemsNumberGetsLonger() async throws {
        for (quote, line) in [("   > ", "   > "), ("   - > ", "  \t > ")] {
            let typed = try await typing(["1"], after: "Last", in: "9. b\n9. a\n\n\(quote)It is $$\n\(line)x\n\(line)$$ here.\n\nLast\n")
            XCTAssertTrue(typed.saved.contains("\n10. a\n"), typed.saved)
            let reopened = try await typing(["2"], after: "Last1", in: typed.saved)
            XCTAssertEqual(reopened.formulas, ["\nx\n"], typed.saved)
        }
    }

    func testTheSpaceBetweenAFormulaLinesQuoteSignsIsKept() async throws {
        for signs in [">    > ", ">\t> "] {
            let typed = try await typing(["1"], after: "Last", in: ">> It is $$\n\(signs)x\n$$ here.\n\nLast\n")
            XCTAssertTrue(typed.saved.hasPrefix(">> It is $$\n\(signs)x\n$$ here.\n"), typed.saved)
        }
    }

    func testAnUnclosedTagAboveAFormulaDoesNotStopTheFileFromOpening() async throws {
        let shown = try await web.callAsyncJavaScript("""
        window.ouro.setValue(markdown);
        await new Promise(done => setTimeout(done, 300));
        return document.querySelector('.vditor-ir .vditor-reset').textContent.includes('about:blank');
        """, arguments: ["markdown": "<iframe src=\"about:blank\" />\n\nIt is $$\nx\n$$ here.\n"], contentWorld: .page) as? Bool
        XCTAssertEqual(shown, true)
    }

    func testABlockUnderASentenceInAListOrAQuoteIsStillABlock() async throws {
        for mark in ["- ", "> "] {
            let typed = try await typing(["1"], after: "First", in: "First\n\n\(mark)It is $$ high:\n$$\nx\n$$\n\nLast\n")
            XCTAssertEqual(typed.saved, "First1\n\n\(mark)It is $$ high:\n\n$$\nx\n$$\n\nLast\n")
            XCTAssertEqual(typed.formulas, [])
        }
    }

    func testAFormulaBlockStraightAfterATableIsKept() async throws {
        let typed = try await typing(["1"], after: "First", in: "First\n\n| A | B |\n| --- | --- |\n| $$ | $$x$$ |\n$$\na\n- b\n$$\n\nLast\n")
        XCTAssertEqual(typed.formulas, ["x"])
        XCTAssertTrue(typed.saved.hasSuffix("| $$ | $$x$$ |\n\n$$\na\n- b\n$$\n\nLast\n"), typed.saved)
    }

    // Lute leaves out an empty line at the start of a block's formula, and puts one between a block and the words around it.
    func testBlocksThatStartWithAnEmptyLineLeaveTheSentencesAroundThemAlone() async throws {
        let blocks = "$$\n\na\n$$\nso\n\n$$\n\nc\n$$\nThis gives $$b$$\n\nLast\n"
        let written = "$$\na\n$$\n\nso\n\n$$\nc\n$$\n\nThis gives $$b$$\n\nLast\n"
        for (words, formulas) in [
            ("The sum is $$\nx\n$$\nwhich is big.\n\n", ["\nx\n", "b"]),
            ("It costs $$ now.\n\nThe sum is $$\nx\n$$\nwhich is big.\n\n", ["\nx\n", "b"]),
            ("It is $$ high:\n", ["b"])
        ] {
            let typed = try await typing(["1"], after: "First", in: "First\n\n" + words + blocks)
            XCTAssertEqual(typed.formulas, formulas, words)
            XCTAssertEqual(typed.saved, "First1\n\n" + words + (words.hasSuffix(":\n") ? "\n" : "") + written)
        }
    }

    func testASignOnItsOwnLeavesABlockThatStartsWithAnEmptyLineAlone() async throws {
        let typed = try await typing(["1"], after: "First", in: "First\n\nIt is $$ high:\n$$\n\nx\n$$\n\n$$b$$\n")
        XCTAssertEqual(typed.formulas, [])
        XCTAssertEqual(typed.saved, "First1\n\nIt is $$ high:\n\n$$\nx\n$$\n\n$$\nb\n$$\n")
    }

    // Lute takes a line straight under a table for a row, and leaves out what doesn't fit in the table's columns.
    func testAFormulaWithBarsStraightUnderATableKeepsItsSentence() async throws {
        let table = "K | L\n--- | ---\nc | d\n", drawn = "| K | L |\n| - | - |\n| c | d |\n"
        let long = String(repeating: "x +\n", count: 24)
        for (text, formula) in [
            ("It is $$|x| +\n$$ here.", "|x| +\n"),
            ("It is $$\n|x| +\n$$ here.", "\n|x| +\n"),
            ("It is $$|x| +\ny$$ here.", "|x| +\ny"),
            ("It is $$|x|$$ here.", "|x|"),
            ("It is $$\n\(long)$$ here.", "\n\(long)")
        ] {
            let typed = try await typing(["1"], after: "First", in: "First\n\n\(table)\(text)\n\nLast\n")
            XCTAssertEqual(typed.formulas, [formula], text)
            XCTAssertEqual(typed.saved, "First1\n\n\n\(drawn)\n\(text)\n\nLast\n")
        }
        let quoted = try await typing(["1"], after: "First", in: "First\n\n> K | L\n> --- | ---\n> c | d\n> It is $$|x| +\n> $$ here.\n\nLast\n")
        XCTAssertEqual(quoted.formulas, ["|x| +\n"])
        XCTAssertTrue(quoted.saved.hasSuffix("> | c | d |\n>\n> It is $$|x| +\n> $$ here.\n\nLast\n"), quoted.saved)
    }

    func testARowWithASignOfItsOwnStaysInItsTable() async throws {
        let typed = try await typing(["1"], after: "First", in: "First\n\nRun | Does\n--- | ---\necho $$ | prints it\n$$ | the number\n\nLast\n")
        XCTAssertEqual(typed.formulas, [])
        XCTAssertTrue(typed.saved.hasSuffix("| echo $$ | prints it  |\n| $$      | the number |\n\nLast\n"), typed.saved)
    }

    func testRowsThatOnlyLookLikeASentenceStayInTheirTable() async throws {
        for (table, last) in [
            ("K | L\n--- | ---\necho $$\nkill $$\nc | d", "| c       | d |"),
            ("K | L\n--- | ---\necho $$ a\n$$ b\nc | d", "| c         | d |"),
            ("A | B | C\n--- | --- | ---\nnorm $$|x|$$\n1 | 2 | 3", "| 1       | 2 | 3  |")
        ] {
            let typed = try await typing(["1"], after: "First", in: "First\n\n\(table)\n\nLast\n")
            XCTAssertEqual(typed.formulas, [], table)
            XCTAssertTrue(typed.saved.hasSuffix(" |\n\(last)\n\nLast\n"), typed.saved)
        }
    }

    func testASignThatEndsALineOfCodeLeavesTheFormulaAboveItAlone() async throws {
        for (text, formula) in [
            ("The sum is $$\nx\n$$\n\nPID=$$\nprints the number.", "\nx\n"),
            ("The speed is $$\nspeed of light\n$$\n\nTotal = 5 $$", "\nspeed of light\n")
        ] {
            let typed = try await typing(["1"], after: "First", in: "First\n\n\(text)\n\nLast\n")
            XCTAssertEqual(typed.formulas, [formula])
            XCTAssertEqual(typed.saved, "First1\n\n\(text)\n\nLast\n")
        }
    }

    func testAFormulaWithWordsInItEndsWhereItsSignIs() async throws {
        for last in ["Last", "Last $$"] {
            let original = "First\n\nIt is $$\nlargest of a,\nsmallest of b\n$$\nif a = b.\n\nThe size is $$x + 1\n$$\n\n\(last)\n"
            let typed = try await typing(["1"], after: "First", in: original)
            XCTAssertEqual(typed.formulas, ["\nlargest of a,\nsmallest of b\n", "x + 1\n"])
            XCTAssertEqual(typed.saved, original.replacingOccurrences(of: "First", with: "First1"))
        }
    }

    func testAFormulaLineThatStartsWithABarIsNotATable() async throws {
        let original = "First\n\nIt is $$\n|x| +\n$$ here.\n\nLast\n"
        let typed = try await typing(["1"], after: "First", in: original)
        XCTAssertEqual(typed.formulas, ["\n|x| +\n"])
        XCTAssertEqual(typed.saved, original.replacingOccurrences(of: "First", with: "First1"))
    }

    func testSignsInAFilesPropertiesLeaveItsFormulasAlone() async throws {
        let typed = try await typing(["1"], after: "First", in: "---\nk: |\n  a\n\n  $$\nq: 1\n---\n\nThe $$x$$ and $$y$$ here.\n\nFirst\n")
        XCTAssertEqual(typed.formulas, ["x", "y"])
        XCTAssertTrue(typed.saved.hasPrefix("---\nk: |\n  a\n\n  $$\nq: 1\n---\n"), typed.saved)
        XCTAssertTrue(typed.saved.hasSuffix("The $$x$$ and $$y$$ here.\n\nFirst1\n"), typed.saved)
    }

    func testAFormulaOverTwoLinesPrintsAsAFormula() async throws {
        for text in ["The area is $$x + % note\n% more\ny$$ here.\n", "The area is $$x +\ny$$ here.\n", "- The area is $$x + % note\n  y$$ here.\n"] {
            let html = try await web.callAsyncJavaScript("""
            window.ouro.setValue(markdown);
            await new Promise(done => setTimeout(done, 300));
            return window.ouro.getHTML();
            """, arguments: ["markdown": text], contentWorld: .page) as? String
            let formula = try XCTUnwrap(html).range(of: #"The area is <span class="language-math">x \+\s+y</span> here\."#, options: .regularExpression)
            XCTAssertNotNil(formula, html ?? "")
        }
    }

    func testANoteAfterACommandLeavesASpaceInPrint() async throws {
        let html = try await web.callAsyncJavaScript("""
        window.ouro.setValue(markdown);
        await new Promise(done => setTimeout(done, 300));
        return window.ouro.getHTML();
        """, arguments: ["markdown": "The area is $$\\alpha% note\nx$$ here.\n"], contentWorld: .page) as? String
        let printed = try XCTUnwrap(html)
        XCTAssertTrue(printed.contains(#"<span class="language-math">\alpha x</span>"#), printed)
    }

    private func checkSaving(after words: String, in text: String? = nil) async throws {
        // The same formula with one sign, one straight under other words, one in a list and one in code.
        let original = text ?? "First\n\n$x$ is one\n\nabove\n$$x$$ is two\n\n- $$y$$ is three\n\nThe area is $$x^2$$ here.\n\n```\n$$x$$ is code\n```\n\nend\n"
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

    func testAnEditReportedWhileTheFileIsWrittenCountsOnlyIfTheFileLacksIt() async throws {
        for undone in [false, true] {
            try "First\n".write(to: file, atomically: true, encoding: .utf8)
            XCTAssertTrue(model.loadInitialFile(file.path))
            let read = try await web.callAsyncJavaScript("""
            const pause = ms => new Promise(done => setTimeout(done, ms));
            const page = () => document.querySelector('.vditor-ir .vditor-reset');
            for (let i = 0; i < 100 && page().textContent.trim() !== 'First'; i++) { await pause(20); }
            page().focus();
            getSelection().selectAllChildren(page().querySelector('p'));
            getSelection().collapseToEnd();
            document.execCommand('insertText', false, '1');
            if (undone) { await pause(1500); }
            const text = window.ouro.getValue();
            if (undone) { window.ouro.undo(); } else { await pause(1500); }
            return text;
            """, arguments: ["undone": undone], contentWorld: .page) as? String
            XCTAssertEqual(read, "First1\n")
            for _ in 0..<100 where !model.isDirty { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(model.isDirty)
            if undone { model.setDirty(false) }
            _ = try await web.callAsyncJavaScript("window.ouro.markSaved()", arguments: [:], contentWorld: .page)
            for _ in 0..<100 where model.isDirty != undone { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(model.isDirty, undone)
        }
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
