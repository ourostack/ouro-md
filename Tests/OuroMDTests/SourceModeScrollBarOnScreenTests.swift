import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// WebKit can keep an old scroll bar on screen after its style has changed (ourostack/ouro-md#169), and `cacheDisplay`
/// draws it afresh, so this photographs a real window. It runs only on GitHub's Macs, where nobody is using the screen.
@MainActor
final class SourceModeScrollBarOnScreenTests: XCTestCase {
    func testTheScrollBarShowsOnEveryScrollAndFades() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true", "opens a visible window")
        let policy = NSApplication.shared.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        defer { NSApp.setActivationPolicy(policy) }
        let model = AppModel()
        model.setMode("sv")
        let host = NSHostingView(rootView: EditorWebView(model: model, headerInset: 52))
        let window = NSWindow(contentRect: NSRect(x: 10, y: 80, width: 1000, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close(); model.teardown() }
        func editor(in view: NSView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        for _ in 0..<100 where !model.isReady { await settle(0.1) }
        let web = try XCTUnwrap(editor(in: host))
        model.bridge?.setMarkdown((1...120).map { "Paragraph \($0)." }.joined(separator: "\n\n"))
        let pane = "document.querySelector('.vditor-preview')"
        for _ in 0..<50 {
            if (try await web.evaluateJavaScript("\(pane)?.scrollHeight ?? 0") as? Double ?? 0) > 3000 { break }
            await settle(0.1)
        }
        let visibility = try await web.evaluateJavaScript("document.visibilityState") as? String
        XCTAssertEqual(visibility, "visible", "the page is hidden, so its pictures prove nothing")

        for target in [800, 1600] {
            _ = try await web.evaluateJavaScript("\(pane).scrollTo(0, \(target)); 1")
            var shown = false
            for _ in 0..<4 where !shown {
                await settle(0.15)
                shown = try barIsOnScreen(window)
            }
            XCTAssertTrue(shown, "no scroll bar while scrolling to \(target)")
            var gone = false
            for _ in 0..<8 where !gone {
                await settle(0.5)
                gone = try !barIsOnScreen(window)
            }
            XCTAssertTrue(gone, "the scroll bar is still there 4 seconds after scrolling to \(target)")
        }
    }

    /// A page counts as visible, and is drawn, only while the app handles its events.
    private func settle(_ seconds: Double) async {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < end {
            if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.005), inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            NSApp.updateWindows()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Whether the bar's column differs from the page just left of it, clear of the title bar and the window's corners.
    private func barIsOnScreen(_ window: NSWindow) throws -> Bool {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("scroll-bar-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", file.path]
        try capture.run()
        capture.waitUntilExit()
        let picture = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: file)))
        let scale = Double(picture.pixelsWide) / Double(window.frame.width)
        func color(_ fromRight: Double, _ y: Int) -> [Double] {
            let c = picture.colorAt(x: picture.pixelsWide - Int(fromRight * scale), y: y)?.usingColorSpace(.sRGB)
            return c.map { [$0.redComponent, $0.greenComponent, $0.blueComponent] } ?? []
        }
        return (Int(100 * scale)..<(picture.pixelsHigh - Int(20 * scale))).contains { y in
            zip(color(6, y), color(16, y)).contains { abs($0 - $1) > 0.1 }
        }
    }
}
