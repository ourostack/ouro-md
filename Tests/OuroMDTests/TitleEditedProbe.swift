import AppKit
import XCTest
import WebKit
@testable import OuroMD

@MainActor
final class TitleEditedProbe: XCTestCase {
    private func settle(_ seconds: Double) async {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < end {
            if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.005), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            NSApp.updateWindows()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func testTitle() async throws {
        setvbuf(stdout, nil, _IONBF, 0)
        let env = ProcessInfo.processInfo.environment
        let out = URL(fileURLWithPath: env["PROBE_OUT"] ?? NSTemporaryDirectory()), way = env["PROBE_WAY"] ?? "now"
        NSApplication.shared.setActivationPolicy(.regular); NSApp.finishLaunching(); NSApp.activate()
        let file = out.appendingPathComponent("Plan \(way).md")
        try "# Lantern Night\n\nLanterns.\n".write(to: file, atomically: true, encoding: .utf8)
        NativeDocumentMetadata.probeWay = way
        let controller = DocumentWindowController(filePath: file.path, selfTest: false, useAutosave: false)
        let model = controller.model, window = controller.window
        model.autoSaveEnabled = false
        controller.show(cascadeFrom: nil)
        await settle(5)
        func find(_ v: NSView) -> WKWebView? { (v as? WKWebView) ?? v.subviews.lazy.compactMap { find($0) }.first }
        let web = try XCTUnwrap(find(try XCTUnwrap(window.contentView)))

        func edited() -> Bool {
            var found = false
            func walk(_ v: NSView) {
                if v === window.contentView { return }
                if let t = v as? NSTextField, !t.isHiddenOrHasHiddenAncestor, t.stringValue.contains("Edited") { found = true }
                v.subviews.forEach(walk)
            }
            if let frame = window.contentView?.superview { walk(frame) }
            return found
        }
        func type(_ words: String) async {
            _ = try? await web.callAsyncJavaScript("""
            const page = document.querySelector('.vditor-ir .vditor-reset'); page.focus();
            const line = page.querySelector('p').lastChild;
            getSelection().setBaseAndExtent(line, line.length, line, line.length);
            document.execCommand('insertText', false, words);
            """, arguments: ["words": words], contentWorld: .page)
        }
        func look(_ name: String) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", out.appendingPathComponent("\(way)-\(name).png").path]
            try? p.run(); p.waitUntilExit()
            print("PROBE \(way) \(name): title says Edited=\(edited()) dot=\(window.isDocumentEdited) dirty=\(model.isDirty)")
        }
        look("1-open")
        await type(" One."); await settle(2); look("2-typed")
        model.save(); await settle(3); look("3-saved")
        await type(" Two."); await settle(2); look("4-typed-again")
        await type(" Three."); model.save(); await settle(3); look("5-saved-straight-after-typing")
        window.undoManager?.undo(); await settle(2); look("6-undone")
        model.save(); await settle(3); look("7-saved-the-undo")
        model.autoSaveEnabled = true
        await type(" Four."); await settle(8); look("8-autosaved")
        print("PROBE \(way) file: \((try? String(contentsOf: file, encoding: .utf8))?.debugDescription ?? "none")")
        model.teardown(); window.delegate = nil; window.close()
    }
}
