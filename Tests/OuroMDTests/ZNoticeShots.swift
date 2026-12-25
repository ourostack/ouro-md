import AppKit
import XCTest
@testable import OuroMD

/// Throwaway: pictures of the bar in a real window.
@MainActor
final class ZNoticeShots: XCTestCase {
    func testShots() throws {
        let out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/shots")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for theme in ["quartz", "graphite"] {
            for kind in ["none", "changed", "failed"] {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appendingPathComponent("Plan.md")
                try "# Plan\n\nThe first line of the page.\n\n## Next\n\nMore words here.\n".write(to: url, atomically: true, encoding: .utf8)
                let c = DocumentWindowController(filePath: url.path, selfTest: false, useAutosave: false)
                c.model.setTheme(id: theme)
                c.window.setContentSize(NSSize(width: 760, height: 420))
                c.show(cascadeFrom: nil)
                spin(4)
                if kind != "none" { c.model.setDirty(true) }
                if kind == "changed" {
                    try "# Plan\n\nAnother program wrote this.\n".write(to: url, atomically: true, encoding: .utf8)
                    c.model.reconcileExternalChangeForTesting()
                }
                if kind == "failed" { try FileManager.default.removeItem(at: folder) }
                spin(4)
                print("SHOT", theme, kind, String(describing: c.model.notice), "dirty", c.model.isDirty)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l\(c.window.windowNumber)", out.appendingPathComponent("\(theme)-\(kind).png").path]
                try p.run(); p.waitUntilExit()
                c.model.teardown()
                c.window.orderOut(nil)
            }
        }
    }
    private func spin(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
}
