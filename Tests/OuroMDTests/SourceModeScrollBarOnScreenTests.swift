import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// WebKit can keep an old scroll bar on screen after its style has changed (ourostack/ouro-md#169), and `cacheDisplay`
/// draws it afresh, so this photographs a real window. It runs only on GitHub's Macs, where nobody is using the screen;
/// to run it on another Mac, set GITHUB_ACTIONS=true.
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
        let visibilityWait = try await waitUntilVisible(web, in: window)
        guard visibilityWait.visible else {
            let visibility = try await web.evaluateJavaScript("document.visibilityState") as? String ?? "unknown"
            XCTFail("""
            the page stayed \(visibility), so its pictures prove nothing; \
            first observed \(visibilityWait.frontmostWhenHidden ?? frontmostWindowDescription()); \
            at timeout \(frontmostWindowDescription())
            """)
            return
        }
        var written = false
        for _ in 0..<10 where !written {
            await settle(0.3)
            written = try textIsOnScreen(window)
        }
        if !written {
            // GitHub's macOS 27 host draws no web content (ourostack/ouro-md#159). Anywhere else that is a fault.
            XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.operatingSystemVersion.majorVersion, 27,
                                        "the window's picture has no text in it")
            throw XCTSkip("this host draws no web content, so its pictures show neither text nor a scroll bar")
        }

        for target in [800, 1600] {
            _ = try await web.evaluateJavaScript("\(pane).scrollTo(0, \(target)); 1")
            var shown = false
            for _ in 0..<4 where !shown {
                await settle(0.15)
                shown = try barIsOnScreen(window)
            }
            XCTAssertTrue(shown, "the text is drawn, but no scroll bar while scrolling to \(target)")
            var gone = false
            for _ in 0..<8 where !gone {
                await settle(0.5)
                gone = try !barIsOnScreen(window)
            }
            XCTAssertTrue(gone, "the scroll bar is still there 4 seconds after scrolling to \(target)")
        }
    }

    private func waitUntilVisible(_ web: WKWebView, in window: NSWindow) async throws -> (visible: Bool, frontmostWhenHidden: String?) {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var frontmostWhenHidden: String?
        while ProcessInfo.processInfo.systemUptime < deadline {
            if try await web.evaluateJavaScript("document.visibilityState") as? String == "visible" {
                return (true, frontmostWhenHidden)
            }
            if frontmostWhenHidden == nil { frontmostWhenHidden = frontmostWindowDescription() }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            await settle(0.1)
        }
        return (try await web.evaluateJavaScript("document.visibilityState") as? String == "visible", frontmostWhenHidden)
    }

    private func frontmostWindowDescription() -> String {
        let frontmost = NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown application"
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        let window = windows?.first
        let owner = window?[kCGWindowOwnerName as String] as? String ?? frontmost
        let title = window?[kCGWindowName as String] as? String ?? "untitled"
        return "frontmost window: \(owner) — \(title); frontmost app: \(frontmost); app active: \(NSApp.isActive)"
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
        let (picture, scale) = try photograph(window)
        let right = Double(picture.pixelsWide) / scale
        return stride(from: 100, to: Double(picture.pixelsHigh) / scale - 20, by: 1 / scale).contains { y in
            differ(color(picture, scale, right - 6, y), color(picture, scale, right - 16, y), by: 0.1)
        }
    }

    /// Whether anything is written on the page. Each column is compared with its own top, so the line between the two
    /// panes, which is the same all the way down, doesn't count.
    private func textIsOnScreen(_ window: NSWindow) throws -> Bool {
        let (picture, scale) = try photograph(window)
        let columns = Array(stride(from: 40, to: Double(picture.pixelsWide) / scale - 40, by: 5))
        let top = columns.map { color(picture, scale, $0, 100) }
        let written = stride(from: 102, to: Double(picture.pixelsHigh) / scale - 20, by: 2).filter { y in
            zip(columns, top).contains { x, first in differ(color(picture, scale, x, y), first, by: 0.3) }
        }
        return written.count >= 10
    }

    private func photograph(_ window: NSWindow) throws -> (NSBitmapImageRep, Double) {
        // The window server's own picture of this app's window. An app needs no permission to see its own windows, and
        // `screencapture` needs the screen recording one. Apple's replacement needs it too, so this is looked up by name.
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let symbol = try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"))
        let capture = unsafeBitCast(symbol, to: Capture.self)
        // This window only (8), without its shadow (1).
        let image = try XCTUnwrap(capture(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue())
        let picture = NSBitmapImageRep(cgImage: image)
        return (picture, Double(picture.pixelsWide) / Double(window.frame.width))
    }

    private func color(_ picture: NSBitmapImageRep, _ scale: Double, _ x: Double, _ y: Double) -> [Double] {
        let c = picture.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
        return c.map { [$0.redComponent, $0.greenComponent, $0.blueComponent] } ?? []
    }

    private func differ(_ a: [Double], _ b: [Double], by least: Double) -> Bool {
        zip(a, b).contains { abs($0 - $1) > least }
    }
}
