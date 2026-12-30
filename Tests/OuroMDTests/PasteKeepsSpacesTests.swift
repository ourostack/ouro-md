import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// Vditor reads pasted text as a paragraph of its own, and Markdown drops the spaces at a paragraph's ends, so two words
/// ran together (ourostack/ouro-md#314). It also threw while pasting into inline code, so the words never reached the
/// file (ourostack/ouro-md#330).
@MainActor
final class PasteKeepsSpacesTests: XCTestCase {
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

    private func waitForRenderedText(_ expected: String, selector: String = ".vditor-ir .vditor-reset") async throws {
        var found = false
        for _ in 0..<100 {
            found = try await web.evaluateJavaScript("document.querySelector('\(selector)')?.textContent.includes('\(expected)') === true") as? Bool ?? false
            if found { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(found, "Timed out waiting for rendered text: \(expected)")
    }

    private func text() async throws -> String {
        try await web.evaluateJavaScript("document.querySelector('.vditor-ir .vditor-reset')?.textContent ?? ''") as? String ?? ""
    }

    /// Pastes with the caret after `after` (and everything up to `through` selected), then reads the saved text.
    private func paste(_ plain: String, html: String? = nil, after: String, through: String = "",
                       in markdown: String = "The first line.", at word: String? = nil, typing: String = "|") async throws -> String {
        model.bridge?.setMarkdown(markdown + "\n")
        let result = try await web.callAsyncJavaScript("""
        const page = document.querySelector(window.__ouroEditor.vditor.currentMode === 'sv' ? '.vditor-sv' : '.vditor-ir .vditor-reset');
        const pause = ms => new Promise(done => setTimeout(done, ms));
        let node = null;
        for (let i = 0; i < 100 && !node; i++) {
          const walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
          while (walk.nextNode()) if (walk.currentNode.data.includes(word ?? (after + through))) { node = walk.currentNode; break; }
          if (!node) await pause(20);
        }
        page.focus();
        const at = node.data.indexOf(word ?? (after + through)) + after.length;
        getSelection().setBaseAndExtent(node, at, node, at + through.length);
        const before = window.__ouroEditor.getValue();
        const data = new DataTransfer();
        data.setData('text/plain', plain);
        if (html) data.setData('text/html', html);
        node.parentElement.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
        await pause(300);
        // What is typed next lands after the paste.
        if (typing) document.execCommand('insertText', false, typing);
        await pause(50);
        return window.__ouroEditor.getValue();
        """, arguments: ["plain": plain, "html": html ?? NSNull(), "after": after, "through": through, "word": word ?? NSNull(), "typing": typing], contentWorld: .page)
        return (result as? String ?? "").trimmingCharacters(in: .newlines)
    }

    func testASpaceInFrontKeepsTheWordsApart() async throws {
        let end = try await paste(" pasted", after: "first line.")
        XCTAssertEqual(end, "The first line. pasted|")
        let middle = try await paste(" pasted", after: "The first")
        XCTAssertEqual(middle, "The first pasted| line.")
        let bold = try await paste(" **pasted** words", after: "The first")
        XCTAssertEqual(bold, "The first **pasted** words| line.")
    }

    func testASpaceBehindKeepsTheWordsApart() async throws {
        let middle = try await paste("pasted ", after: "The ")
        XCTAssertEqual(middle, "The pasted |first line.")
        let both = try await paste("  pasted  ", after: "The")
        XCTAssertEqual(both, "The  pasted  | first line.")
    }

    func testFormattedTextKeepsItsSpacesOnce() async throws {
        let front = try await paste(" pasted", html: "<span> <b>pasted</b></span>", after: "The first")
        XCTAssertEqual(front, "The first **pasted**| line.")
        let behind = try await paste("pasted ", html: "<b>pasted</b><span> </span>", after: "The ")
        XCTAssertEqual(behind, "The **pasted** |first line.")
    }

    func testPastingOverWordsReplacesThem() async throws {
        let replaced = try await paste(" second ", after: "The", through: " first ")
        XCTAssertEqual(replaced, "The second |line.")
    }

    func testOneUndoTakesTheWholePasteBack() async throws {
        _ = try await web.evaluateJavaScript("window.__ouroEditor.vditor.undo.clearStack(window.__ouroEditor.vditor); 1")
        let pasted = try await paste(" pasted", after: "The first")
        XCTAssertEqual(pasted, "The first pasted| line.")
        // Keep the paste outside the preceding undo group.
        try await Task.sleep(for: .seconds(1.2))
        let undone = try await web.evaluateJavaScript("""
        window.__ouroEditor.vditor.undo.undo(window.__ouroEditor.vditor); window.__ouroEditor.getValue()
        """) as? String
        XCTAssertEqual(undone?.trimmingCharacters(in: .newlines), "The first line.")
    }

    func testCodeIsPastedAsItIs() async throws {
        let code = try await paste(" pasted ", after: "one", in: "Say `one two` now.")
        XCTAssertEqual(code.replacingOccurrences(of: "\u{200b}", with: ""), "Say `one pasted | two` now.")
    }

    func testPlacesWhereTheSpacesMeanNothingAreLeftAlone() async throws {
        let start = try await paste(" pasted ", after: "")
        XCTAssertEqual(start, "pasted |The first line.")
        let item = try await paste(" pasted", after: "One", in: "- One\n- Two")
        XCTAssertEqual(item.replacingOccurrences(of: "* ", with: "- "), "- One pasted|\n- Two")
    }

    private let table = "| Boat | Colour |\n| --- | --- |\n| Swift | Green |"

    private func cells(_ markdown: String) -> [String] {
        XCTAssertFalse(markdown.contains("\u{a0}"), "a non-breaking space in the file")
        return markdown.split(whereSeparator: { "|\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("-") }
    }

    func testATableKeepsThePasteInItsOwnCell() async throws {
        // `|` divides cells, so type a letter after the paste.
        let start = try await paste("mine ", after: "", in: table, at: "Green", typing: "x")
        XCTAssertEqual(cells(start), ["Boat", "Colour", "Swift", "mine xGreen"])
        let end = try await paste(" mine", after: "Swift", in: table, typing: "x")
        XCTAssertEqual(cells(end), ["Boat", "Colour", "Swift minex", "Green"])
        let behind = try await paste("mine ", after: "Swift", in: table, typing: "x")
        XCTAssertEqual(cells(behind), ["Boat", "Colour", "Swiftmine x", "Green"])
    }

    func testWhatYouTypeNextKeepsItsDistance() async throws {
        let end = try await paste(" pasted ", after: "first line.")
        XCTAssertEqual(end, "The first line. pasted |")
        let only = try await paste(" ", after: "The", in: "Thefirst line.")
        XCTAssertEqual(only, "The |first line.")
    }

    func testParagraphsOfTheirOwnLeaveYourWordAlone() async throws {
        let two = try await paste(" one\n\ntwo ", after: "The fi")
        XCTAssertTrue(two.hasPrefix("The first line."), two)
    }

    func testAPasteIntoInlineCodeIsAnEditAndIsSaved() async throws {
        let before = "Say `one two`."
        let code = try await paste("mine", after: "one", in: before, typing: "")
        XCTAssertEqual(code.replacingOccurrences(of: "\u{200b}", with: ""), "Say `onemine two`.")
        try await wait("the edit") { self.model.isDirty }
        let lines = try await paste("a\nb", after: "one", in: before, typing: "")
        XCTAssertEqual(lines.replacingOccurrences(of: "\u{200b}", with: ""), "Say `onea b two`.")
    }

    func testASpaceBehindSeveralBlocksIsKept() async throws {
        for (text, html) in [("one\n\ntwo ", nil), ("- one\n- two ", nil), ("one\n\ntwo ", "<p>one</p><p>two </p>")] as [(String, String?)] {
            let pasted = try await paste(text, html: html, after: "The first line.", typing: "next")
            XCTAssertTrue(pasted.contains("two next"), pasted)
        }
        let code = try await paste("one\n\n```\ntwo\n``` ", after: "The first line.", typing: "")
        XCTAssertTrue(code.contains("```\ntwo\n```"), code)
        for html in ["<div style=\"font-family: Menlo, monospace; white-space: pre;\"><div>let a = 1</div><div>let b = </div></div>",
                     "<html><body>\n<p class=\"p1\">let a = 1</p>\n<p class=\"p1\">let b = </p></body></html>"] {
            let copied = try await paste("let a = 1\nlet b = ", html: html, after: "The first line.", typing: "2")
            XCTAssertTrue(copied.contains("```\nlet a = 1\nlet b = 2\n```"), copied)
        }
    }

    /// Double-clicking the word didn't show this; Shift-Option-Left selects from the hidden backtick in front of it.
    func testAPasteOverTheFirstWordOfInlineCodeIsSaved() async throws {
        try await pasteUpToOne(from: "`")
    }

    func testAPasteOverWordsThatEndInInlineCodeIsSaved() async throws {
        try await pasteUpToOne(from: "Say ")
    }

    private func pasteUpToOne(from: String) async throws {
        model.bridge?.setMarkdown("Say `one two`.\n")
        try await waitForRenderedText("Say one two.")
        XCTAssertFalse(model.isDirty)
        _ = try await web.callAsyncJavaScript("""
        const walk = document.createTreeWalker(document.querySelector('.vditor-ir .vditor-reset p'), NodeFilter.SHOW_TEXT);
        let start, end;
        while (walk.nextNode()) {
          if (!start && walk.currentNode.data === from) { start = walk.currentNode; }
          if (walk.currentNode.data.startsWith('one')) { end = walk.currentNode; }
        }
        start.parentElement.closest('.vditor-reset').focus();
        getSelection().setBaseAndExtent(start, start.data.length, end, 3);
        const data = new DataTransfer();
        data.setData('text/plain', 'mine');
        start.parentElement.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
        """, arguments: ["from": from], contentWorld: .page)
        try await wait("the edit") { self.model.isDirty }
        let now = try await web.evaluateJavaScript("window.ouro.getValue()") as? String ?? ""
        XCTAssertTrue(now.contains("mine") && !now.contains("one"), now)
    }

    func testACodeBlockInAListKeepsItsLines() async throws {
        let code = try await paste("a\nb", after: "one", in: "- Item\n\n  ```\n  one two\n  ```", typing: "")
        let lines = code.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertTrue(lines.contains("onea") && lines.contains("b two"), code)
    }

    func testFormattedTextKeepsItsSpacesInSourceMode() async throws {
        model.setMode("sv")
        try await waitForRenderedText("Thefirst line.", selector: ".vditor-sv")
        let both = try await paste(" pasted ", html: "<span> pasted </span>", after: "The", in: "Thefirst line.")
        XCTAssertEqual(both, "The pasted |first line.")
        let plain = try await paste(" pasted ", after: "The", in: "Thefirst line.")
        XCTAssertEqual(plain, "The pasted |first line.")
    }

    /// Copying lost the same spaces, so moving words about inside Ouro MD ran them together too.
    func testCopyAndCutKeepTheSpacesAtTheEnds() async throws {
        let copied = try await web.callAsyncJavaScript("""
        const text = document.createTreeWalker(document.querySelector('.vditor-ir .vditor-reset p'), NodeFilter.SHOW_TEXT).nextNode();
        text.parentElement.closest('.vditor-reset').focus();
        const send = (type, from, to) => {
          getSelection().setBaseAndExtent(text, from, text, to);
          const data = new DataTransfer();
          text.parentElement.dispatchEvent(new ClipboardEvent(type, { clipboardData: data, bubbles: true, cancelable: true }));
          return [data.getData('text/plain'), data.getData('text/html')];
        };
        const out = [...send('copy', 9, 14), ...send('copy', 3, 10), send('copy', 3, 4)[0], send('copy', 4, 9)[0], send('cut', 3, 9)[0]];
        return [...out, window.__ouroEditor.getValue().trim()];
        """, arguments: [:], contentWorld: .page) as? [String]
        XCTAssertEqual(copied, [" line", "<span style=\"white-space: pre-wrap\"> line</span>",
                                " first ", "<span style=\"white-space: pre-wrap\"> first </span>",
                                " ", "first", " first", "The line."])
    }

    func testCopyCompletesSelectedFormattingMarkers() async throws {
        model.bridge?.setMarkdown("Some **loud words** here.\n\nSome *soft words* here.\n\nSome ~~lost words~~ here.\n")
        try await waitForRenderedText("lost words")
        let copied = try await web.callAsyncJavaScript("""
        const page = document.querySelector('.vditor-ir .vditor-reset');
        page.focus();
        const copy = (type, start, end, reverse) => {
          const node = page.querySelector(`[data-type="${type}"]`);
          const opening = node.firstElementChild.firstChild;
          const closing = node.lastElementChild.firstChild;
          if (reverse) getSelection().setBaseAndExtent(closing, end, opening, start);
          else getSelection().setBaseAndExtent(opening, start, closing, end);
          const data = new DataTransfer();
          node.dispatchEvent(new ClipboardEvent('copy', { clipboardData: data, bubbles: true, cancelable: true }));
          return [data.getData('text/plain'), data.getData('text/html')];
        };
        return [
          copy('strong', 0, 1, false), copy('strong', 1, 2, true),
          copy('strong', 0, 2, false), copy('em', 0, 1, false),
          copy('s', 0, 1, false), copy('s', 1, 2, true)
        ];
        """, arguments: [:], contentWorld: .page) as? [[String]]
        let rows = try XCTUnwrap(copied)
        XCTAssertEqual(rows.map { $0[0] }, ["**loud words**", "**loud words**", "**loud words**",
                                             "*soft words*", "~~lost words~~", "~~lost words~~"])
        for (row, tag) in zip(rows, ["strong", "strong", "strong", "em", "del", "del"]) {
            XCTAssertTrue(row[1].contains("<\(tag)>"), row[1])
        }
    }

    func testCopyAcrossFormattedTextKeepsItsFormatting() async throws {
        model.bridge?.setMarkdown("Some **loud words** here.\n\nSome *soft words* here.\n\nSome ~~lost words~~ here.\n")
        try await waitForRenderedText("lost words")
        let copied = try await web.callAsyncJavaScript("""
        const page = document.querySelector('.vditor-ir .vditor-reset');
        page.focus();
        return ['strong', 'em', 's'].map(type => {
          const node = page.querySelector(`[data-type="${type}"]`);
          const text = node.children[1].firstChild;
          const before = node.parentElement.firstChild;
          const after = node.nextSibling;
          const copy = (start, from, end, to) => {
            getSelection().setBaseAndExtent(start, from, end, to);
            const data = new DataTransfer();
            node.dispatchEvent(new ClipboardEvent('copy', { clipboardData: data, bubbles: true, cancelable: true }));
            return data.getData('text/plain');
          };
          return [copy(text, 2, after, 6), copy(before, 0, text, 4),
                  copy(text, 1, text, 4), copy(text, 4, text, 5)];
        });
        """, arguments: [:], contentWorld: .page) as? [[String]]
        XCTAssertEqual(copied, [["**ud words** here.", "Some **loud**", "oud", " "],
                                ["*ft words* here.", "Some *soft*", "oft", " "],
                                ["~~st words~~ here.", "Some ~~lost~~", "ost", " "]])
    }

    func testCopyAndCutUseOriginalMarkersAtSelectionEdges() async throws {
        let rows = try await web.callAsyncJavaScript("""
        const editor = window.__ouroEditor, page = document.querySelector('.vditor-ir .vditor-reset');
        const cases = [
          ['**loud words**', 'strong', 'inside', 'loud'],
          ['**loud words**', 'strong', 'opening', 'loud'],
          ['**loud words**', 'strong', 'closing', 'words'],
          ['__loud words__', 'strong', 'opening', 'loud'],
          ['**loud words**', 'strong', 'both', '**loud words**'],
          ['**very loud words**', 'strong', 'opening', 'very'],
          ['**one loud words**', 'strong', 'closing', 'words'],
          ['*loud words*', 'em', 'inside', 'loud'],
          ['*loud words*', 'em', 'opening', 'loud'],
          ['*loud words*', 'em', 'closing', 'words'],
          ['**loud**', 'strong', 'inside', '**loud**'],
          ['**loud**', 'strong', 'opening', '**loud**'],
          ['***loud words***', 'strong', 'outermost', 'loud'],
          ['~~loud words~~', 's', 'inside', 'loud'],
          ['~~loud words~~', 's', 'opening', 'loud'],
          ['~~loud words~~', 's', 'closing', 'words'],
          ['~~loud words~~', 's', 'both', '~~loud words~~'],
          ['~loud words~', 's', 'opening', 'loud'],
          ['``loud ` words``', 'code', 'opening', 'loud'],
          ['``loud ` words``', 'code', 'inside', 'loud'],
          ['~loud words~', 's', 'both', '~loud words~'],
          ['``loud ` words``', 'code', 'both', 'loud ` words'],
          ['````loud ``` words````', 'code', 'both', 'loud ``` words']
        ];
        const result = [];
        for (const [source, type, part, expected] of cases) {
          for (const action of ['copy', 'cut']) for (const reverse of [false, true]) {
            editor.setValue('Some ' + source + ' here.\\n');
            const node = page.querySelector(`[data-type="${type}"]`);
            const open = node.firstElementChild.firstChild;
            const text = [...node.querySelectorAll('strong,em,s,code')].pop();
            const letters = document.createTreeWalker(text, NodeFilter.SHOW_TEXT, x => /[a-z]/.test(x.data) ? 1 : 3).nextNode();
            const close = node.lastElementChild.firstChild;
            const start = part === 'inside' || part === 'closing' ? letters : open;
            const from = part === 'closing' ? letters.data.lastIndexOf('words') : part === 'inside' ? 0 : 1;
            const end = part === 'closing' || part === 'both' ? close : letters;
            const to = part === 'closing' || part === 'both' ? 1 : 4;
            page.focus();
            if (reverse) getSelection().setBaseAndExtent(end, to, start, from);
            else getSelection().setBaseAndExtent(start, from, end, to);
            const data = new DataTransfer();
            node.dispatchEvent(new ClipboardEvent(action, { clipboardData: data, bubbles: true, cancelable: true }));
            result.push([source, part, action, String(reverse), data.getData('text/plain'), expected]);
          }
        }
        return result;
        """, arguments: [:], contentWorld: .page) as? [[String]]
        for row in try XCTUnwrap(rows) {
            XCTAssertEqual(row[4], row[5], "\(row[0]) \(row[1]) \(row[2]) reversed=\(row[3])")
        }
    }

    func testCopyAndCutMarkerOnlyAndCodeWithBackticks() async throws {
        let rows = try await web.callAsyncJavaScript("""
        const editor = window.__ouroEditor, page = document.querySelector('.vditor-ir .vditor-reset');
        const result = [];
        for (const action of ['copy', 'cut']) for (const reverse of [false, true]) {
          for (const part of ['opening', 'closing', 'closingFromWords', 'code', 'partialCode']) {
            editor.setValue(part.includes('Code') || part === 'code'
              ? 'Some `` `x` `` here.\\n' : 'Some ~~lost words~~ here.\\n');
            const node = page.querySelector(part.includes('Code') || part === 'code' ? '[data-type="code"]' : '[data-type="s"]');
            const open = node.firstElementChild.firstChild, text = node.children[1].firstChild;
            const close = node.lastElementChild.firstChild;
            const start = part === 'closing' ? close : part === 'partialCode' || part === 'closingFromWords' ? text : open;
            const from = part === 'closingFromWords' ? text.length : part === 'code' ? 1 : 0;
            const end = part === 'opening' ? open : close;
            const to = part === 'opening' || part.startsWith('closing') ? 2 : 1;
            page.focus();
            if (reverse) getSelection().setBaseAndExtent(end, to, start, from);
            else getSelection().setBaseAndExtent(start, from, end, to);
            const data = new DataTransfer();
            node.dispatchEvent(new ClipboardEvent(action, { clipboardData: data, bubbles: true, cancelable: true }));
            result.push([part, action, String(reverse), data.getData('text/plain')]);
          }
        }
        return result;
        """, arguments: [:], contentWorld: .page) as? [[String]]
        for row in try XCTUnwrap(rows) {
            XCTAssertEqual(row[3], row[0].contains("Code") || row[0] == "code" ? "`x`" : "~~",
                           "\(row[0]) \(row[1]) reversed=\(row[2])")
        }
    }

    func testCopyAcrossDifferentStrikeMarkersKeepsEachDelimiter() async throws {
        model.bridge?.setMarkdown("A ~~loud words~~ and ~soft words~ end.\n")
        try await waitForRenderedText("soft words")
        let copied = try await web.callAsyncJavaScript("""
        const page = document.querySelector('.vditor-ir .vditor-reset');
        const [first, second] = page.querySelectorAll('[data-type="s"]');
        page.focus();
        getSelection().setBaseAndExtent(first.firstElementChild.firstChild, 1, second.lastElementChild.firstChild, 1);
        const data = new DataTransfer();
        page.dispatchEvent(new ClipboardEvent('copy', { clipboardData: data, bubbles: true, cancelable: true }));
        return data.getData('text/plain');
        """, arguments: [:], contentWorld: .page) as? String
        XCTAssertEqual(copied, "~~loud words~~ and ~soft words~")
    }

    /// Selects the words from one text to another, counting only the letters people see, and copies them.
    private func copy(_ from: String, to: String, in markdown: String) async throws -> [String] {
        let copied = try await web.callAsyncJavaScript("""
        const editor = window.__ouroEditor, page = document.querySelector('.vditor-ir .vditor-reset');
        editor.setValue(markdown);
        const find = words => {
          const walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
          while (walk.nextNode()) if (!walk.currentNode.parentElement.closest('.vditor-ir__marker') && walk.currentNode.data.includes(words)) return walk.currentNode;
        };
        const start = find(from), end = find(to);
        page.focus();
        const box = start.parentElement.closest('li')?.querySelector('input');
        if (box) getSelection().setBaseAndExtent(box.parentElement, 0, end, end.data.indexOf(to) + to.length);
        else getSelection().setBaseAndExtent(start, start.data.indexOf(from), end, end.data.indexOf(to) + to.length);
        const data = new DataTransfer();
        page.dispatchEvent(new ClipboardEvent('copy', { clipboardData: data, bubbles: true, cancelable: true }));
        const drawn = document.createElement('div');
        drawn.innerHTML = data.getData('text/html');
        return [data.getData('text/plain'), data.getData('text/html'), drawn.textContent.trim()];
        """, arguments: ["from": from, "to": to, "markdown": markdown + "\n"], contentWorld: .page) as? [String]
        return try XCTUnwrap(copied)
    }

    func testCopyingFromCodeKeepsItsCharacters() async throws {
        for (code, part) in [("<div> tag", "<div>"), ("*x* y", "*x*"), ("&amp; b", "&amp;"), ("[a](b) c", "[a](b)"), ("ls -la", "ls")] {
            let some = try await copy(part, to: part, in: "Run `\(code)` now.")
            XCTAssertEqual([some[0], some[2]], [part, part], code)
            XCTAssertFalse(some[1].contains("<code>"), some[1])
            let all = try await copy(code, to: code, in: "Run `\(code)` now.")
            XCTAssertEqual([all[0], all[2]], [code, code])
            XCTAssertTrue(all[1].contains("<code>"), all[1])
        }
        // A whole command is plain in a terminal or in other code, and still code in a sentence.
        let command = try await copy("ls -la", to: "ls -la", in: "Run `ls -la` now.")
        let sentence = try await paste(command[0], html: command[1], after: "Use ", in: "Use  now.", at: "Use", typing: "")
        XCTAssertTrue(sentence.contains("`ls -la`"), sentence)
        let code = try await paste(command[0], html: command[1], after: "one ", in: "Say `one two` now.", typing: "")
        XCTAssertEqual(code.replacingOccurrences(of: "\u{200b}", with: "").trimmingCharacters(in: .newlines), "Say `one ls -latwo` now.")
    }

    func testCopyingToDoItemsKeepsTheirBoxes() async throws {
        let list = "- [ ] one\n- [x] **two** words\n- [ ] three"
        let some = try await copy("two", to: "three", in: list)[0]
        XCTAssertTrue(some.lowercased().contains("[x]") && some.contains("[ ]") && some.contains("**two**"), some)
        let all = try await copy("one", to: "three", in: list)[0]
        XCTAssertEqual(all.components(separatedBy: "[ ]").count, 3, all)
    }

    /// Two tildes in front of two more would start a code block.
    func testAWordMovedWithinStruckTextLeavesOneStruckPhrase() async throws {
        let word = try await copy("three", to: "three", in: "~~one two three~~ x")
        XCTAssertEqual(word[0], "three")
        let moved = try await paste(word[0], html: word[1], after: "", through: "one", in: "~~one two~~ x", typing: "")
        XCTAssertEqual(moved.trimmingCharacters(in: .newlines), "~~three two~~ x")
    }

    /// The hidden stars around bold text can be half inside a selection made with the keys.
    func testCopyingPartOfBoldTextKeepsItsStarsInPairs() async throws {
        model.bridge?.setMarkdown("Some **loud words** here.\n")
        let copied = try await web.callAsyncJavaScript("""
        let strong;
        for (let i = 0; i < 100 && !(strong = document.querySelector('.vditor-ir strong')); i++) await new Promise(done => setTimeout(done, 20));
        const words = strong.firstChild, open = strong.previousSibling.firstChild, close = strong.nextSibling.firstChild;
        const before = strong.parentElement.previousSibling, after = strong.parentElement.nextSibling;
        strong.closest('.vditor-reset').focus();
        const copy = (from, at, to, end) => {
          getSelection().setBaseAndExtent(from, at, to, end);
          const data = new DataTransfer();
          strong.dispatchEvent(new ClipboardEvent('copy', { clipboardData: data, bubbles: true, cancelable: true }));
          return data.getData('text/plain');
        };
        return [copy(open, 0, close, 1), copy(open, 1, close, 2), copy(before, 0, words, 5), copy(words, 4, after, 5),
                copy(before, 0, open, 1), copy(before, 0, after, 6), copy(words, 0, words, 4)];
        """, arguments: [:], contentWorld: .page) as? [String]
        XCTAssertEqual(copied, ["**loud words**", "**loud words**", "Some **loud** ", " **words** here", "Some ",
                                "Some **loud words** here.", "loud"])
    }
}
