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
        guard try await becomesVisible(web, in: window) else { return }
        var written = false
        for _ in 0..<10 where !written {
            await settle(0.3)
            written = try textIsOnScreen(window)
        }
        if !written {
            guard try await isStillVisible(web, in: window) else { return }
            // GitHub's macOS 27 host draws no web content (ourostack/ouro-md#159). Anywhere else that is a fault.
            XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.operatingSystemVersion.majorVersion, 27,
                                        "the window's picture has no text in it")
            throw XCTSkip("this host draws no web content, so its pictures show neither text nor a scroll bar")
        }

        for target in [800, 1600] {
            guard try await becomesVisible(web, in: window) else { return }
            _ = try await web.evaluateJavaScript(Self.recordTheBar)
            let scrolled = Date()
            _ = try await web.evaluateJavaScript("\(pane).scrollTo(0, \(target)); 1")
            var shown = false
            var pictures: [String] = []
            for _ in 0..<4 where !shown {
                await settle(0.15)
                let started = Date()
                shown = try barIsOnScreen(window)
                pictures.append(Self.seconds(started, since: scrolled))
            }
            if !shown, try await !isStillVisible(web, in: window) { return }
            if !shown {
                let page = try await web.evaluateJavaScript(Self.whatTheBarDid(since: scrolled)) as? String ?? "nothing"
                XCTFail("""
                the text is drawn, but no scroll bar while scrolling to \(target). Seconds after the scroll: \
                pictures at \(pictures.joined(separator: ", ")); in the page, \(page).
                """)
            }
            var gone = false
            for _ in 0..<8 where !gone {
                await settle(0.5)
                gone = try !barIsOnScreen(window)
            }
            if !gone, try await !isStillVisible(web, in: window) { return }
            XCTAssertTrue(gone, "the scroll bar is still there 4 seconds after scrolling to \(target)")
        }
    }

    /// Notes when the page asks for the bar and stops asking, so a failure can tell a bar that was never drawn from one
    /// that came and went between two pictures (ourostack/ouro-md#468). It only listens: a page made to draw could bring
    /// back a bar that a reader would never have seen.
    private static let recordTheBar = """
    (() => {
      const page = document.documentElement, bar = { events: [] };
      window.barWatch?.stop();
      const watch = new MutationObserver(() => {
        const on = page.classList.contains("ouro-scrolling");
        if (on !== bar.on) { bar.on = on; bar.events.push([on ? "bar on" : "bar off", Date.now()]); }
      });
      bar.on = bar.first = page.classList.contains("ouro-scrolling");
      watch.observe(page, { attributes: true, attributeFilter: ["class"] });
      bar.stop = () => watch.disconnect();
      window.barWatch = bar;
      return 1;
    })()
    """

    private static func whatTheBarDid(since start: Date) -> String {
        """
        (() => {
          const at = (time) => ((time - \(start.timeIntervalSince1970 * 1000)) / 1000).toFixed(2), bar = window.barWatch;
          const changes = bar.events.map(([what, time]) => what + " at " + at(time));
          if (bar.first) changes.unshift("bar already on when watching began");
          return changes.join(", ") || "the bar was never asked for";
        })()
        """
    }

    private static func seconds(_ time: Date, since start: Date) -> String {
        String(format: "%.2f", time.timeIntervalSince(start))
    }

    /// A window that something covers has a hidden page, so this brings the window back to the front, above other apps'
    /// panels too, for up to five seconds. A page that stays hidden is recorded here and not thrown: with a thrown
    /// error, XCTest printed "InvalidTransition" in place of what this says.
    private func becomesVisible(_ web: WKWebView, in window: NSWindow) async throws -> Bool {
        if try await isVisible(web) { return true }
        let atFirst = surroundings(of: window)
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while ProcessInfo.processInfo.systemUptime < deadline {
            NSApp.activate(ignoringOtherApps: true)
            window.level = .screenSaver
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            await settle(0.1)
            if try await isVisible(web) { return true }
        }
        XCTFail("""
        the page stayed hidden for 5 seconds, so its pictures prove nothing. \
        At first: \(atFirst). At the end: \(surroundings(of: window)).
        """)
        return false
    }

    /// For a picture that shows no text, no bar or an old bar: a page hidden since it was last checked explains that.
    private func isStillVisible(_ web: WKWebView, in window: NSWindow) async throws -> Bool {
        if try await isVisible(web) { return true }
        XCTFail("""
        the page was hidden while its pictures were taken, so they prove nothing: \(surroundings(of: window)).
        """)
        return false
    }

    private func isVisible(_ web: WKWebView) async throws -> Bool {
        try await web.evaluateJavaScript("document.visibilityState") as? String == "visible"
    }

    /// What is in front of the window, and whether this app is active.
    private func surroundings(of window: NSWindow) -> String {
        func windows(_ option: CGWindowListOption) -> [[String: Any]] {
            CGWindowListCopyWindowInfo(option, CGWindowID(window.windowNumber)) as? [[String: Any]] ?? []
        }
        func frame(_ info: [String: Any]) -> CGRect {
            (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) } ?? .null
        }
        let own = windows(.optionIncludingWindow).first.map(frame) ?? .null
        // The menu bar, the pointer and the Dock are always above an ordinary window.
        let covers = windows(.optionOnScreenAboveWindow).filter { info in
            !["Window Server", "Dock"].contains(info[kCGWindowOwnerName as String] as? String ?? "")
                && (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
                && frame(info).intersects(own)
        }.map { info in
            let owner = info[kCGWindowOwnerName as String] as? String ?? "an unnamed app"
            let title = info[kCGWindowName as String] as? String ?? ""
            return "\(owner)\(title.isEmpty ? "" : " “\(title)”") at level \(info[kCGWindowLayer as String] ?? "?")"
        }
        let active = NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"
        return "in front of the window: \(covers.isEmpty ? "nothing" : covers.joined(separator: ", ")); "
            + "window on screen: \(window.isVisible); this app active: \(NSApp.isActive); active app: \(active)"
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
