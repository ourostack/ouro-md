import AppKit
import XCTest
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
        NativeDocumentMetadata.probeTruth = way.hasPrefix("truth")
        let controller = DocumentWindowController(filePath: file.path, selfTest: false, useAutosave: false)
        let model = controller.model, window = controller.window
        model.autoSaveEnabled = false
        controller.show(cascadeFrom: nil)
        await settle(3)
        let document = try XCTUnwrap(controller.nativeDocument)

        func texts() -> String {
            var found: [String] = []
            func walk(_ v: NSView) {
                if v === window.contentView { return }
                if let t = v as? NSTextField, !t.isHiddenOrHasHiddenAncestor, !t.stringValue.isEmpty { found.append("\(t.stringValue)@\(t.alphaValue)") }
                v.subviews.forEach(walk)
            }
            if let frame = window.contentView?.superview { walk(frame) }
            return found.joined(separator: "|")
        }
        func set(_ dirty: Bool) async {
            if way == "subtitle first", !dirty { window.subtitle = " " }
            if way == "count", dirty { document.updateChangeCount(.changeDone) }
            if way == "truth count", dirty { model.setDirty(true, typing: true); document.updateChangeCount(.changeDone) }
            model.setDirty(dirty, typing: true)
            controller.syncChrome()
            switch way {
            case "sync title": document.windowControllers.forEach { $0.synchronizeWindowTitleWithDocumentName() }
            case "cleared", "count", "truth count", "truth cleared": if !dirty { document.updateChangeCount(.changeCleared) }
            case "controller flag": document.windowControllers.forEach { $0.setDocumentEdited(dirty) }
            case "subtitle after": window.subtitle = " "; window.subtitle = ""
            case "url again": if !dirty { document.fileURL = nil; document.fileURL = model.currentURL }
            case "own subtitle": window.subtitle = dirty ? "Edited" : ""
            default: break
            }
            await settle(1.5)
        }
        func shot(_ name: String) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", out.appendingPathComponent("\(way)-\(name).png").path]
            try? p.run(); p.waitUntilExit()
        }
        var line = ["open=\(texts())"]
        for (name, dirty) in [("edited", true), ("saved", false), ("edited again", true), ("saved again", false)] {
            await set(dirty); shot(name)
            line.append("\(name)=\(texts()) dot=\(window.isDocumentEdited)")
        }
        let same = try String(contentsOf: file, encoding: .utf8) == "# Lantern Night\n\nLanterns.\n"
        print("PROBE \(way): \(line.joined(separator: " ; ")) ; subtitle='\(window.subtitle)' file untouched=\(same)")
        model.teardown(); window.delegate = nil; window.close()
    }
}
