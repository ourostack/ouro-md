import AppKit
import WebKit
import XCTest
@testable import OuroMD

/// Throwaway: photographs the three bars in the real document window, each brought up by the real cause.
@MainActor
final class NoticeBarShotProbe: XCTestCase {
    private func settle(_ seconds: Double) async {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < end {
            if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.005), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            NSApp.updateWindows()
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testBars() async throws {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.finishLaunching()
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROBE_OUT"] ?? "/tmp")
        let folder = out.appendingPathComponent("work"), plan = folder.appendingPathComponent("Plan.md")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = "# Lantern Night\n\n" + (1...30).map { "Lantern \($0) hangs by the harbour wall." }.joined(separator: "\n\n")
        for (shot, theme) in [("changed", "quartz"), ("save", "quartz"), ("open", "quartz"), ("changed", "graphite"), ("save", "graphite"), ("open", "graphite")] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try text.write(to: plan, atomically: true, encoding: .utf8)
            let path = shot == "open" ? folder.appendingPathComponent("Moved away.md").path : plan.path
            let controller = DocumentWindowController(filePath: path, selfTest: false, useAutosave: false)
            controller.model.setTheme(id: theme); controller.syncChrome()
            controller.show(cascadeFrom: nil)
            await settle(4)
            func find(_ v: NSView) -> WKWebView? { (v as? WKWebView) ?? v.subviews.lazy.compactMap { find($0) }.first }
            let web = try XCTUnwrap(find(try XCTUnwrap(controller.window.contentView)))
            if shot != "open" {
                if shot == "save" { try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path) }
                _ = try? await web.evaluateJavaScript("""
                (() => { const e = document.querySelector('.vditor-ir .vditor-reset'); e.focus();
                  const p = e.querySelector('p'); getSelection().setBaseAndExtent(p.firstChild, 0, p.firstChild, 0);
                  document.execCommand('insertText', false, 'New words. '); return true; })()
                """)
                if shot == "changed" { try (text + "\n\nAdded by another program.").write(to: plan, atomically: true, encoding: .utf8) }
            }
            await settle(5)
            print("PROBE bar \(shot) \(theme): notice \(String(describing: controller.model.notice)) dirty \(controller.model.isDirty)")
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", "\(controller.window.windowNumber)", out.appendingPathComponent("bar-\(shot)-\(theme).png").path]
            try p.run(); p.waitUntilExit()
            controller.model.teardown(); controller.window.delegate = nil; controller.window.close()
        }
    }
}
