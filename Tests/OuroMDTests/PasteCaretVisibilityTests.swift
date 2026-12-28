import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

@MainActor
final class PasteCaretVisibilityTests: XCTestCase {
    func testLongPasteAndRedoInSourceMode() async throws {
        try await checkPasteAndRedo(mode: "sv", table: false)
    }

    func testPastedTableAndRedoInSourceMode() async throws {
        try await checkPasteAndRedo(mode: "sv", table: true)
    }

    func testLongPasteAndRedoInNormalMode() async throws {
        try await checkPasteAndRedo(mode: "ir", table: false)
    }

    private func checkPasteAndRedo(mode: String, table: Bool) async throws {
        let model = AppModel()
        model.setMode(mode)
        let host = NSHostingView(rootView: EditorWebView(model: model, headerInset: 52))
        let window = NonActivatingHeadlessHostWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                                                    styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        defer { model.teardown(); window.close() }
        func editor(in view: NSView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        for _ in 0..<200 where !model.isReady { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(model.isReady)
        let web = try XCTUnwrap(editor(in: host))
        web.configuration.preferences.inactiveSchedulingPolicy = .none
        let text = (1...40).map { "Paragraph \($0)." }.joined(separator: "\n\n") + "\n"
        model.bridge?.setMarkdown(text)
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("window.__ouroEditor.getValue().includes('Paragraph 40.')") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(window.makeFirstResponder(web))
        _ = try await web.evaluateJavaScript("""
        (() => {
          const inner = window.__ouroEditor.vditor, root = inner[inner.currentMode].element;
          root.focus(); getSelection().selectAllChildren(root); getSelection().collapseToEnd();
          return 1;
        })()
        """)
        try await Task.sleep(for: .milliseconds(400))
        let paste = table
            ? "\n\n| Boat | Place |\n| --- | --- |\n" + (1...30).map { "| Boat \($0) | Harbour \($0) |" }.joined(separator: "\n")
            : "\n\n" + (1...30).map { "Harbour \($0)" }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        XCTAssertTrue(NSPasteboard.general.setString(paste, forType: .string))
        XCTAssertTrue(NSApp.sendAction(#selector(NSText.paste(_:)), to: web, from: nil))
        try await waitForText(web, present: true)
        try await Task.sleep(for: .seconds(1.6))
        try await assertVisible(web, mode: mode, action: "paste")

        _ = try await web.evaluateJavaScript("window.ouro.undo(); 1")
        try await waitForText(web, present: false)
        _ = try await web.evaluateJavaScript("window.ouro.redo(); 1")
        try await waitForText(web, present: true)
        try await Task.sleep(for: .seconds(1.6))
        try await assertVisible(web, mode: mode, action: "redo")
    }

    private func waitForText(_ web: WKWebView, present: Bool) async throws {
        var found = !present
        for _ in 0..<100 {
            found = try await web.evaluateJavaScript("window.__ouroEditor.getValue().includes('Harbour 30')") as? Bool ?? false
            if found == present { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(found, present)
    }

    private func assertVisible(_ web: WKWebView, mode: String, action: String) async throws {
        let script = """
        (() => {
          const inner = window.__ouroEditor.vditor, root = inner[inner.currentMode].element;
          const sel = getSelection(), caret = sel.rangeCount && sel.getRangeAt(0).getBoundingClientRect();
          const side = inner.currentMode === 'sv' ? root : document.scrollingElement;
          const bounds = inner.currentMode === 'sv' ? side.getBoundingClientRect() : { top: 0, bottom: innerHeight };
          const header = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--ouro-header-inset')) || 0;
          const rest = document.createRange();
          if (sel.focusNode && root.contains(sel.focusNode)) {
            rest.selectNodeContents(root); rest.setStart(sel.focusNode, sel.focusOffset);
          }
          const preview = document.querySelector('.vditor-preview');
          const walk = preview && document.createTreeWalker(preview, NodeFilter.SHOW_TEXT);
          let last;
          if (walk) while (walk.nextNode()) if (walk.currentNode.data.includes('Harbour 30')) last = walk.currentNode;
          const line = document.createRange();
          if (last) line.selectNodeContents(last);
          const rect = last && line.getBoundingClientRect(), shown = preview && preview.getBoundingClientRect();
          return {
            caret: !!caret && caret.height > 0 && sel.isCollapsed && root.contains(sel.focusNode) &&
              caret.top >= Math.max(header, bounds.top) - 1 && caret.bottom <= Math.min(innerHeight, bounds.bottom) + 1,
            atEnd: !!sel.focusNode && root.contains(sel.focusNode) && !/[^\\s\\u200b]/.test(rest.toString()),
            preview: !!rect && rect.height > 0 && rect.top >= shown.top && rect.bottom <= shown.bottom + 1
          };
        })()
        """
        var result: [String: Bool] = [:]
        for _ in 0..<40 {
            result = try await web.evaluateJavaScript(script) as? [String: Bool] ?? [:]
            if result["caret"] == true && result["atEnd"] == true && (mode != "sv" || result["preview"] == true) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(result["caret"], true, "\(action): caret is visible: \(result)")
        XCTAssertEqual(result["atEnd"], true, "\(action): caret follows the pasted text: \(result)")
        if mode == "sv" { XCTAssertEqual(result["preview"], true, "\(action): preview shows the end: \(result)") }
    }
}
