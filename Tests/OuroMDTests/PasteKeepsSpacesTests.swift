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
    private var folder: URL!
    private var file: URL!
    private var model: AppModel!
    private var window: NSWindow!
    private var web: WKWebView!

    override func setUp() async throws {
        // In a folder of its own: the app lists the file's whole folder, and again each time anything in it changes.
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("typing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("typing.md")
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
        web = try XCTUnwrap(editor(in: host))
        // Before the page loads: WebKit slows a hidden page, its loading included.
        web.configuration.preferences.inactiveSchedulingPolicy = .none
        try await wait("the editor") { self.model.isReady }
        model.loadInitialFile(file.path)
        for _ in 0..<200 where try await text().contains("The first line") == false {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(model.isDirty)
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

    private func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done(), "timed out waiting for \(what)")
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

    private func editFormatted(_ markdown: String, type: String, selected: String, action: String,
                               replacement: String = "") async throws -> String {
        model.bridge?.setMarkdown(markdown + "\n")
        let result = try await web.callAsyncJavaScript("""
        const pause = ms => new Promise(done => setTimeout(done, ms));
        let wrapper;
        for (let i = 0; i < 100 && !(wrapper = document.querySelector(`[data-type="${type}"]`)); i++) await pause(20);
        if (!wrapper) return 'formatted text not found';
        const words = wrapper.querySelector('strong,em,s,code,.vditor-ir__link'), text = words && words.firstChild;
        if (!text) return 'formatted text has no text node';
        const page = wrapper.closest('.vditor-reset');
        page.focus();
        if (selected === 'outside before') {
          const before = wrapper.previousSibling, at = before && before.data.indexOf('So ');
          if (!before || before.nodeType !== Node.TEXT_NODE || at < 0) return 'outside text not found';
          getSelection().setBaseAndExtent(before, at, before, at + 3);
        } else if (selected === 'between formatted runs') {
          const runs = [...page.querySelectorAll('[data-type="strong"]')];
          const first = runs.find(node => node.querySelector('strong')?.textContent === 'a')?.querySelector('strong');
          const second = runs.find(node => node.querySelector('strong')?.textContent === 'b c')?.querySelector('strong');
          if (!first || !second) return 'formatted runs not found';
          const textIn = (root, needle, last = false) => {
            const walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
            let found;
            while (walk.nextNode()) if (walk.currentNode.data.includes(needle)) { found = walk.currentNode; if (!last) break; }
            return found;
          };
          const end = textIn(first, 'a', true), start = textIn(second, 'b c');
          getSelection().setBaseAndExtent(end, end.length, start, 0);
        } else if (selected === 'between inline runs') {
          const walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
          let text;
          while (walk.nextNode()) if (walk.currentNode.data === 'Z') { text = walk.currentNode; break; }
          if (!text) return 'separator not found';
          getSelection().setBaseAndExtent(text, 0, text, 1);
        } else if (selected === 'closing marker') {
          const markers = wrapper.querySelectorAll('.vditor-ir__marker'), marker = markers[markers.length - 1].firstChild;
          getSelection().setBaseAndExtent(marker, 0, marker, marker.length);
        } else if (selected === 'closing edge') {
          const words = wrapper.querySelector('strong,em,s').lastChild;
          getSelection().setBaseAndExtent(words, words.length, wrapper.nextSibling, 0);
        } else if (selected === 'inside link address') {
          const address = wrapper.querySelector('.vditor-ir__marker--link').firstChild;
          getSelection().setBaseAndExtent(address, 2, address, 5);
        } else if (selected === 'visible opening marker') {
          wrapper.classList.add('vditor-ir__node--expand');
          const marker = wrapper.querySelector('.vditor-ir__marker').firstChild;
          getSelection().setBaseAndExtent(marker, 0, marker, marker.length);
        } else {
          const at = text.data.indexOf(selected);
          if (at < 0) return 'selection text not found';
          getSelection().setBaseAndExtent(text, at, text, at + selected.length);
        }
        if (action === 'cut') {
          wrapper.dispatchEvent(new ClipboardEvent('cut', { clipboardData: new DataTransfer(), bubbles: true, cancelable: true }));
        } else if (action === 'type') {
          document.execCommand('insertText', false, replacement);
        } else if (action === 'delete and type') {
          document.execCommand('delete');
          await pause(200);
          const page = document.querySelector('.vditor-ir .vditor-reset'), walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
          let text;
          while (walk.nextNode()) if (walk.currentNode.data.includes('b c')) { text = walk.currentNode; break; }
          if (!text) return 'text after deletion not found';
          getSelection().collapse(text, text.data.indexOf('b c'));
          document.execCommand('insertText', false, 'X');
        } else if (action === 'delete and type at caret') {
          document.execCommand('delete');
          document.execCommand('insertText', false, 'X');
        } else if (action === 'delete hidden marker') {
          const event = new InputEvent('beforeinput', { inputType: 'deleteContentForward', bubbles: true, cancelable: true });
          wrapper.dispatchEvent(event);
          if (!event.defaultPrevented) return 'hidden marker deletion was not prevented';
        } else {
          document.execCommand('delete');
        }
        await pause(100);
        return window.__ouroEditor.getValue().trim();
        """, arguments: ["markdown": markdown, "type": type, "selected": selected, "action": action, "replacement": replacement], contentWorld: .page)
        return try XCTUnwrap(result as? String)
    }

    /// Selects from the start of `from` (or its end) to the end of `to` (or its start) in the visible text.
    private func select(_ from: String, atItsEnd: Bool = false, to: String, atItsStart: Bool = false, in markdown: String) async throws {
        model.bridge?.setMarkdown(markdown + "\n")
        let found = try await web.callAsyncJavaScript("""
        const page = document.querySelector('.vditor-ir .vditor-reset');
        const find = words => {
          const walk = document.createTreeWalker(page, NodeFilter.SHOW_TEXT);
          while (walk.nextNode()) {
            const node = walk.currentNode;
            if (!node.parentElement.closest('.vditor-ir__marker') && node.data.includes(words)) return [node, node.data.indexOf(words)];
          }
        };
        let first, last;
        for (let i = 0; i < 100 && !(first && last); i++) {
          await new Promise(done => setTimeout(done, 20));
          first = find(from); last = find(to);
        }
        if (!first || !last) return false;
        page.focus();
        getSelection().setBaseAndExtent(first[0], first[1] + (atItsEnd ? from.length : 0), last[0], last[1] + (atItsStart ? 0 : to.length));
        return true;
        """, arguments: ["from": from, "to": to, "atItsEnd": atItsEnd, "atItsStart": atItsStart], contentWorld: .page)
        XCTAssertEqual(found as? Bool, true, "couldn't select \(from) to \(to)")
    }

    private func saved(after script: String = "1") async throws -> String {
        let result = try await web.callAsyncJavaScript("""
        eval(script);
        await new Promise(done => setTimeout(done, 200));
        return window.__ouroEditor.getValue().trim();
        """, arguments: ["script": script], contentWorld: .page)
        return try XCTUnwrap(result as? String)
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

    func testPastingOverWholeFormattedWordsKeepsTheirFormatting() async throws {
        for (markdown, expected) in [
            ("Some **loud words** here.", "Some **new** here."),
            ("Some *loud words* here.", "Some *new* here."),
            ("Some ~~loud words~~ here.", "Some ~~new~~ here.")
        ] {
            let edited = try await paste("new", after: "", through: "loud words", in: markdown, typing: "")
            XCTAssertEqual(edited, expected)
        }
        let partial = try await paste("new ", after: "", through: "loud ", in: "Some **loud words** here.", typing: "")
        XCTAssertEqual(partial, "Some **new words** here.")
        let blocks = try await paste("one\n\ntwo", after: "", through: "loud words",
                                     in: "Some **loud words** here.", typing: "")
        XCTAssertEqual(blocks, "Some \n\none\n\ntwo\n\n here.")
    }

    func testPastingFormattedTextOrEdgeSpacesOverBoldWordsKeepsValidMarkdown() async throws {
        let bold = try await paste("new", html: "<b>new</b>", after: "", through: "loud words",
                                   in: "Some **loud words** here.", typing: "")
        XCTAssertEqual(bold, "Some **new** here.")
        let markdown = try await paste("**new**", after: "", through: "loud words",
                                       in: "Some **loud words** here.", typing: "")
        XCTAssertEqual(markdown, "Some **new** here.")
        let spaced = try await paste(" new ", after: "", through: "loud words",
                                     in: "Some **loud words** here.", typing: "")
        XCTAssertEqual(spaced, "Some  new  here.")
    }

    func testPastingOverWholeWordsSelectedFromHiddenMarkersKeepsTheirFormatting() async throws {
        let rows = try await web.callAsyncJavaScript("""
        const editor = window.__ouroEditor, page = document.querySelector('.vditor-ir .vditor-reset');
        const pause = ms => new Promise(done => setTimeout(done, ms));
        const result = [];
        for (const [mark, type] of [['**', 'strong'], ['*', 'em'], ['~~', 's']]) {
          for (const endInMarker of [false, true]) for (const reverse of [false, true]) {
            editor.setValue(`Some ${mark}loud words${mark} here.\\n`);
            const node = page.querySelector(`[data-type="${type}"]`);
            const opening = node.firstElementChild.firstChild, closing = node.lastElementChild.firstChild;
            const words = node.querySelector('strong,em,s').firstChild;
            page.focus();
            const start = [opening, Math.floor(opening.length / 2)];
            const end = endInMarker ? [closing, Math.ceil(closing.length / 2)] : [words, words.length];
            if (reverse) getSelection().setBaseAndExtent(...end, ...start);
            else getSelection().setBaseAndExtent(...start, ...end);
            const data = new DataTransfer();
            data.setData('text/plain', 'new');
            node.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
            await pause(200);
            result.push([mark, editor.getValue().trim()]);
          }
        }
        return result;
        """, arguments: [:], contentWorld: .page) as? [[String]]
        for row in try XCTUnwrap(rows) {
            XCTAssertEqual(row[1], "Some \(row[0])new\(row[0]) here.")
        }
    }

    func testDeletingWholeFormattedSelectionsRemovesTheirMarkers() async throws {
        for (type, markdown, marker) in [
            ("strong", "Some **loud words** here.", "**"),
            ("em", "Some *loud words* here.", "*"),
            ("s", "Some ~~loud words~~ here.", "~~")
        ] {
            let edited = try await editFormatted(markdown, type: type, selected: "loud words", action: "delete")
            XCTAssertFalse(edited.contains(marker), "\(type): \(edited)")
            XCTAssertTrue(edited.contains("Some"), "\(type): \(edited)")
            XCTAssertTrue(edited.contains("here."), "\(type): \(edited)")
        }
    }

    func testDeletingPartOfFormattedSelectionKeepsTheRemainingWordsFormatted() async throws {
        let edited = try await editFormatted("Some **loud words** here.", type: "strong", selected: "loud", action: "delete")
        XCTAssertTrue(edited.contains("**words**"), edited)
        XCTAssertFalse(edited.contains("loud"), edited)
    }

    func testTypingOverTheFirstOrLastPartKeepsTheRemainingWordsFormatted() async throws {
        let first = try await editFormatted("Some **loud words** here.", type: "strong", selected: "loud", action: "type", replacement: "X")
        XCTAssertTrue(first.contains("**X words**"), first)
        let last = try await editFormatted("Some **loud words** here.", type: "strong", selected: "words", action: "type", replacement: "X")
        XCTAssertTrue(last.contains("**loud X**"), last)
    }

    func testTypingOverWholeFormattedSelectionKeepsTheReplacementFormatted() async throws {
        let edited = try await editFormatted("Some **loud words** here.", type: "strong", selected: "loud words",
                                             action: "type", replacement: "X")
        XCTAssertTrue(edited.contains("**X**"), edited)
        XCTAssertFalse(edited.contains("loud"), edited)
    }

    func testCuttingWholeFormattedSelectionRemovesItsMarkers() async throws {
        let edited = try await editFormatted("Some **loud words** here.", type: "strong", selected: "loud words", action: "cut")
        XCTAssertFalse(edited.contains("**"), edited)
        XCTAssertTrue(edited.contains("Some"), edited)
        XCTAssertTrue(edited.contains("here."), edited)
    }

    func testDeletingOnlyAHiddenFormattingMarkerLeavesThePairIntact() async throws {
        let original = "Some **loud *soft* words** here."
        let edited = try await editFormatted(original, type: "em", selected: "closing marker", action: "delete hidden marker")
        XCTAssertEqual(edited, original)
    }

    func testSelectionsHoldingOnlyHiddenTextLeaveTheFileAlone() async throws {
        let bold = "So **big one** x."
        let edge = try await editFormatted(bold, type: "strong", selected: "closing edge", action: "delete hidden marker")
        XCTAssertEqual(edge, bold)
        let link = "See [loud words](https://example.com) now."
        let address = try await editFormatted(link, type: "a", selected: "inside link address", action: "cut")
        XCTAssertEqual(address, link)
    }

    func testDeletingAVisibleFormattingMarkerRemainsAnOrdinaryEdit() async throws {
        let original = "Some **loud words** here."
        let edited = try await editFormatted(original, type: "strong", selected: "visible opening marker", action: "delete")
        XCTAssertNotEqual(edited, original)
        XCTAssertTrue(edited.contains("loud words"), edited)
    }

    func testDeletingTextImmediatelyBeforeFormattedWordsStillWorks() async throws {
        for (type, markdown, formatted) in [
            ("strong", "So **big one** x.", "**big one**"),
            ("em", "So *big one* x.", "*big one*"),
            ("s", "So ~~big one~~ x.", "~~big one~~")
        ] {
            let edited = try await editFormatted(markdown, type: type, selected: "outside before", action: "delete")
            XCTAssertTrue(edited.hasPrefix(formatted), "\(type): \(edited)")
            XCTAssertTrue(edited.hasSuffix("x."), "\(type): \(edited)")
        }
    }

    func testCuttingOrTypingOverTextImmediatelyBeforeFormattedWordsStillWorks() async throws {
        let cut = try await editFormatted("So **big one** x.", type: "strong", selected: "outside before", action: "cut")
        XCTAssertTrue(cut.hasPrefix("**big one**"), cut)
        let typed = try await editFormatted("So **big one** x.", type: "strong", selected: "outside before", action: "type", replacement: "X")
        XCTAssertTrue(typed.hasPrefix("X**big one**"), typed)
    }

    func testDeletingSelectionAtNestedFormattingBoundaryKeepsTheInnerFormatting() async throws {
        let edited = try await editFormatted("**two *six* b** e", type: "strong", selected: "two ", action: "delete")
        XCTAssertTrue(edited.contains("***six* b** e"), edited)
        XCTAssertFalse(edited.contains("two"), edited)
    }

    func testDeletingPartOfInlineCodeOrLinkKeepsItsRemainingMarkersPaired() async throws {
        let code = try await editFormatted("Say `loud words` now.", type: "code", selected: "loud", action: "delete")
        XCTAssertTrue(code.contains("` words`"), code)
        XCTAssertFalse(code.contains("loud"), code)
        let link = try await editFormatted("See [loud words](https://example.com) now.", type: "a", selected: "loud", action: "delete")
        XCTAssertTrue(link.contains("[ words](https://example.com)"), link)
        XCTAssertFalse(link.contains("loud"), link)
    }

    func testDeletingBetweenAdjacentFormattedRunsMergesTheirMarkers() async throws {
        let edited = try await editFormatted("**a**\n\n**b c**", type: "strong", selected: "between formatted runs", action: "delete and type")
        XCTAssertTrue(edited.contains("**aXb c**"), edited)
        XCTAssertFalse(edited.contains("****"), edited)
    }

    func testDeletingSeparatorBetweenInlineRunsJoinsOnlyThoseRuns() async throws {
        let edited = try await editFormatted("**a**Z**b c**", type: "strong", selected: "between inline runs", action: "delete")
        XCTAssertEqual(edited, "**ab c**")
        let typed = try await editFormatted("**a**Z**b c**", type: "strong", selected: "between inline runs",
                                            action: "delete and type at caret")
        XCTAssertEqual(typed, "**aXb c**")
    }

    /// A link with formatting in it is in several pieces, and the first was taken for all of its words.
    func testDeletingPartOfALinkThatHoldsFormattingKeepsTheLink() async throws {
        try await select("loud", to: "loud", in: "See [loud *words*](https://e.com) now.")
        let first = try await saved(after: "document.execCommand('delete')")
        XCTAssertTrue(first.contains("*words*](https://e.com) now."), first)
        XCTAssertFalse(first.contains("loud"), first)
        try await select("See", to: "code", in: "See [the `code` page](https://e.com) now.")
        let ahead = try await saved(after: "document.execCommand('delete')")
        XCTAssertTrue(ahead.contains("page](https://e.com) now."), ahead)
        XCTAssertFalse(ahead.contains("code"), ahead)
    }

    func testDeletingTheLineBreakAfterBoldWordsJoinsTheLines() async throws {
        try await select("one", atItsEnd: true, to: "next", atItsStart: true, in: "**one**  \nnext line")
        let joined = try await saved(after: "document.execCommand('delete')")
        XCTAssertEqual(joined, "**one**next line")
    }

    func testTypingASpaceOverBoldWordsLeavesNoStrayStars() async throws {
        try await select("loud words", to: "loud words", in: "Some **loud words** here.")
        let whole = try await saved(after: "document.execCommand('insertText', false, ' ')")
        XCTAssertFalse(whole.contains("*"), whole)
        try await select("loud", to: "loud", in: "Some **loud words** here.")
        let part = try await saved(after: "document.execCommand('insertText', false, ' ')")
        XCTAssertTrue(part.contains("**words** here."), part)
    }

    func testDeletingBoldWordsThatStartWithAnEscapedStarTakesTheirMarkers() async throws {
        try await select("*", to: "x y", in: "Some **\\*x y** here.")
        let edited = try await saved(after: "document.execCommand('delete')")
        XCTAssertFalse(edited.contains("*"), edited)
        XCTAssertFalse(edited.contains("\\"), edited)
    }

    func testDeletingFromAnEscapedStarOnTakesItsBackslash() async throws {
        try await select("*", to: "here", in: "Some **5 \\* 3** here.")
        let bold = try await saved(after: "document.execCommand('delete')")
        XCTAssertTrue(bold.hasPrefix("Some **5**"), bold)
        XCTAssertFalse(bold.contains("\\"), bold)
        try await select("*", to: " 3", in: "See [5 \\* 3](https://e.com) now.")
        let link = try await saved(after: "document.execCommand('delete')")
        XCTAssertTrue(link.contains("](https://e.com) now."), link)
        XCTAssertFalse(link.contains("\\"), link)
    }

    func testDeletingBetweenBoldItalicRunsJoinsBothFormats() async throws {
        try await select("Z", to: "Z", in: "***a***Z***b***")
        let joined = try await saved(after: "document.execCommand('delete')")
        XCTAssertEqual(joined, "***ab***")
    }

    /// Input methods and dead keys (Option-E, then E) don't go through `insertText`.
    func testComposingOverBoldWordsKeepsTheMarkersPaired() async throws {
        try await select("loud words", to: "loud words", in: "Some **loud words** here.")
        window.makeFirstResponder(web)
        let input = try XCTUnwrap(web as AnyObject as? NSTextInputClient)
        let anywhere = NSRange(location: NSNotFound, length: 0)
        input.setMarkedText("\u{b4}", selectedRange: NSRange(location: 1, length: 0), replacementRange: anywhere)
        _ = try await saved()
        input.insertText("\u{e9}", replacementRange: anywhere)
        let edited = try await saved()
        XCTAssertEqual(edited, "Some **\u{e9}** here.")
    }

    func testOneUndoTakesTheWholePasteBack() async throws {
        _ = try await web.evaluateJavaScript("window.__ouroEditor.vditor.undo.clearStack(window.__ouroEditor.vditor); 1")
        let pasted = try await paste(" pasted", after: "The first")
        XCTAssertEqual(pasted, "The first pasted| line.")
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

    func testParagraphsOfTheirOwnGoWhereTheCursorIs() async throws {
        let two = try await paste(" one\n\ntwo ", after: "The fi")
        XCTAssertEqual(two, "The fi\n\none\n\ntwo |\n\nrst line.")
        // Splitting at a space leaves no non-breaking one behind, and one typed on purpose stays.
        let spaced = try await paste("one\n\ntwo", after: "The ", typing: "")
        XCTAssertEqual(spaced, "The \n\none\n\ntwo\n\nfirst line.")
        let typed = try await paste("one\n\ntwo", after: "The\u{a0}", in: "The\u{a0}first line.", typing: "")
        XCTAssertEqual(typed, "The\u{a0}\n\none\n\ntwo\n\nfirst line.")
        let besideBold = try await paste("one\n\ntwo", after: " ", in: "**Boat** harbour", at: " harbour", typing: "")
        XCTAssertEqual(besideBold, "**Boat** \n\none\n\ntwo\n\nharbour")
    }

    func testParagraphsPastedBesideAPictureTagStayOnTheirSideOfIt() async throws {
        let before = try await paste("one\n\ntwo", after: "left", in: "left<img src=\"a.png\">", typing: "")
        XCTAssertEqual(before, "left\n\none\n\ntwo\n\n<img src=\"a.png\">")
        let after = try await paste("one\n\ntwo", after: "", in: "<img src=\"a.png\">right", at: "right", typing: "")
        XCTAssertEqual(after, "<img src=\"a.png\">\n\none\n\ntwo\n\nright")
    }

    func testParagraphsPastedBetweenTwoTagsLeaveThePairWhole() async throws {
        let line = "Press <kbd>Cmd</kbd> now"
        let after = try await paste("one\n\ntwo", after: "Cmd", in: line, typing: "")
        XCTAssertEqual(after, "Press <kbd>Cmd</kbd>\n\none\n\ntwo\n\n now")
        let before = try await paste("one\n\ntwo", after: "", in: line, at: "Cmd", typing: "")
        XCTAssertEqual(before, "Press \n\none\n\ntwo\n\n<kbd>Cmd</kbd> now")
        let end = try await paste("one\n\ntwo", after: "Cmd", in: "Press <kbd>Cmd</kbd>", typing: "")
        XCTAssertEqual(end, "Press <kbd>Cmd</kbd>\n\none\n\ntwo")
    }

    func testCopiedCodeStaysCodeAndLeavesTheWordsBehindItOut() async throws {
        func vsCode(_ code: String) -> String {
            "<div style=\"font-family: Menlo, monospace; white-space: pre;\">" +
                code.split(separator: "\n").map { "<div><span>\($0)</span></div>" }.joined() + "</div>"
        }
        func xcode(_ code: String) -> String {
            "<html><body>\n" + code.split(separator: "\n").map { "<p class=\"p1\">\($0)</p>" }.joined(separator: "\n") + "</body></html>"
        }
        let yaml = "---\ntitle: zebra\nnested:\n  deep: 1\n---"
        for copied in [vsCode, xcode] {
            let block = try await paste(yaml, html: copied(yaml), after: "The first", typing: "")
            XCTAssertEqual(block, "The first\n\n```\n\(yaml)\n```\n\n line.")
            let line = try await paste("one()\n", html: copied("one()"), after: "The first", typing: "")
            XCTAssertEqual(line, "The first\n\n```\none()\n\n```\n\n line.")
            let word = try await paste("one()", html: copied("one()"), after: "The first", typing: "")
            XCTAssertEqual(word, "The first`one()` line.")
        }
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
        for (text, html) in [("one\n\ntwo ", nil), ("- one\n- two ", nil), ("one\n\ntwo ", "<p>one</p><p>two </p>"),
                             ("---\n\ntwo ", "<hr><p>two </p>")] as [(String, String?)] {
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
        try await Task.sleep(for: .seconds(1))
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
        try await Task.sleep(for: .seconds(1))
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
        try await Task.sleep(for: .seconds(1))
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
        try await Task.sleep(for: .seconds(1))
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
            result.push([part, action, String(reverse), data.getData('text/plain'), page.textContent.includes('lost words') ? editor.getValue() : '']);
          }
        }
        return result;
        """, arguments: [:], contentWorld: .page) as? [[String]]
        for row in try XCTUnwrap(rows) {
            let name = "\(row[0]) \(row[1]) reversed=\(row[2])"
            if row[0].contains("Code") || row[0] == "code" {
                XCTAssertEqual(row[3], "`x`", name)
            } else {
                // Nothing people can see is selected, so Cut takes nothing and leaves the clipboard alone.
                XCTAssertEqual(row[3], row[1] == "cut" ? "" : "~~", name)
                XCTAssertEqual(row[4], "Some ~~lost words~~ here.\n", name)
            }
        }
    }

    func testCopyAcrossDifferentStrikeMarkersKeepsEachDelimiter() async throws {
        model.bridge?.setMarkdown("A ~~loud words~~ and ~soft words~ end.\n")
        try await Task.sleep(for: .seconds(1))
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

    /// Pasting deletes what was selected first, which on its own would move the space left at the edge out of the phrase.
    func testWordsPastedOverPartOfAPhraseStayInIt() async throws {
        for mark in ["~~", "**", "*"] {
            for (selected, wanted) in [("one", "new two three"), ("two", "one new three"), ("three", "one two new")] {
                let pasted = try await paste("new", after: "", through: selected, in: "So \(mark)one two three\(mark) x", typing: "")
                XCTAssertEqual(pasted, "So \(mark)\(wanted)\(mark) x")
            }
        }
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

    /// Text from another window or app lands where it's dropped, not over the selected words, and one undo takes it back (ourostack/ouro-md#502).
    func testADropFromElsewhereIsAPasteWhereItLands() async throws {
        for (plain, html, wanted) in [("**Two** boats", nil, "The first line,**Two** boats then more."),
                                      ("one two", "<b>one </b>two", "The first line,**one** two then more.")] {
            model.bridge?.setMarkdown("The first line, then more.\n")
            let states = try await web.callAsyncJavaScript("""
            const pause = ms => new Promise(done => setTimeout(done, ms)), read = () => window.__ouroEditor.getValue().trimEnd();
            const page = document.querySelector('.vditor-ir .vditor-reset');
            for (let i = 0; i < 100 && !page.textContent.includes('then more'); i++) await pause(20);
            await pause(900);
            const words = document.createTreeWalker(page, NodeFilter.SHOW_TEXT).nextNode(), spot = document.createRange();
            page.focus();
            getSelection().setBaseAndExtent(words, 4, words, 9);
            spot.setStart(words, 14); spot.setEnd(words, 15);
            const box = spot.getBoundingClientRect(), data = new DataTransfer();
            data.setData('text/plain', plain);
            if (html) data.setData('text/html', html);
            words.parentElement.dispatchEvent(new DragEvent('drop', { bubbles: true, cancelable: true, dataTransfer: data,
                                                                      clientX: box.right, clientY: box.top + box.height / 2 }));
            await pause(1200);
            const dropped = read();
            window.ouro.undo();
            return [dropped, read()];
            """, arguments: ["plain": plain, "html": html ?? NSNull()], contentWorld: .page) as? [String]
            XCTAssertEqual(states, [wanted, "The first line, then more."])
        }
    }

    /// A block's drawing isn't in the file, so words dropped into it were lost, along with the ones a drag had moved.
    func testADropOnADrawnBlockChangesNothing() async throws {
        let markdown = "The first line.\n\n```\nsome code\n```\n\nLast."
        model.bridge?.setMarkdown(markdown + "\n")
        let result = try await web.callAsyncJavaScript("""
        const pause = ms => new Promise(done => setTimeout(done, ms)), read = () => window.__ouroEditor.getValue().trimEnd();
        let drawn;
        for (let i = 0; i < 100 && !(drawn = document.querySelector('.vditor-ir__preview code')); i++) await pause(20);
        await pause(300);
        const box = drawn.getBoundingClientRect(), seen = [];
        for (const [html, own] of [['', false], ['<b>Boats</b>', false], ['', true]]) {
          const data = new DataTransfer();
          data.setData('text/plain', 'Boats');
          if (html) data.setData('text/html', html);
          if (own) data.setData('application/editor', '1');
          const drop = new DragEvent('drop', { bubbles: true, cancelable: true, dataTransfer: data, clientX: box.left + 20, clientY: box.top + box.height / 2 });
          drawn.dispatchEvent(drop);
          await pause(300);
          seen.push(drop.defaultPrevented ? read() : 'WebKit would drop it');
        }
        return seen;
        """, arguments: [:], contentWorld: .page) as? [String]
        XCTAssertEqual(result, [markdown, markdown, markdown])
    }
}
