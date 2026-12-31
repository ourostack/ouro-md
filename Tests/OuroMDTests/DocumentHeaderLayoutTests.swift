import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

@MainActor
final class DocumentHeaderLayoutTests: XCTestCase {
    func testEditorUsesFullNativeViewportWithoutReplicatingItsTopEdge() async throws {
        try XCTSkipUnless(SystemDesign.usesGlass)
        guard #available(macOS 26, *) else { return }
        let app = NSApplication.shared
        let previousPolicy = app.activationPolicy()
        app.setActivationPolicy(.prohibited)
        XCTAssertEqual(app.activationPolicy(), .prohibited)
        defer { app.setActivationPolicy(previousPolicy) }
        let model = AppModel()
        let host = NSHostingView(rootView: EditorWebView(model: model, headerInset: 52))
        let window = NonActivatingHeadlessHostWindow(
            contentRect: NSRect(x: -30_000, y: -30_000, width: 1000, height: 700),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        defer { window.close() }
        func editor(in view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        for (size, inset) in [(NSSize(width: 1000, height: 700), 52.0),
                              (NSSize(width: 600, height: 420), 0.0),
                              (NSSize(width: 1000, height: 700), 52.0)] {
            host.rootView = EditorWebView(model: model, headerInset: inset)
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            let web = try XCTUnwrap(editor(in: host))
            let painted = web.convert(web.bounds, to: host)
            XCTAssertEqual(painted.minY, host.bounds.minY, accuracy: 1)
            XCTAssertEqual(painted.maxY, host.bounds.maxY, accuracy: 1,
                           "WebKit must own the full viewport and native header band, not synthesize it from text below")
            XCTAssertEqual(painted.width, host.bounds.width, accuracy: 1)
            let clicks = try XCTUnwrap((web as? EditorDropWebView)?.titleBarClicks)
            XCTAssertEqual(clicks.frame, NSRect(x: 0, y: 0, width: web.bounds.width, height: inset))
            XCTAssertEqual(clicks.isHidden, inset == 0)
            XCTAssertEqual(web.obscuredContentInsets.top, 0,
                           "an obscured native scroll pocket would make document glass opaque")
            XCTAssertFalse(window.isVisible)
            XCTAssertFalse(window.canBecomeKey)
            XCTAssertFalse(window.canBecomeMain)
            XCTAssertEqual(app.activationPolicy(), .prohibited)
        }
        let web = try XCTUnwrap(editor(in: host))
        for _ in 0..<200 {
            if model.isReady { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(model.isReady, "wait for the production editor before inserting synthetic viewport cues")
        model.bridge?.setMarkdown("# SYNTHETIC VIEWPORT FIXTURE\n\n" + (1...80).map { "Viewport paragraph \($0)." }.joined(separator: "\n\n"))
        for _ in 0..<100 {
            let ready = try await web.evaluateJavaScript("document.querySelector('.vditor-ir .vditor-reset')?.textContent.includes('SYNTHETIC VIEWPORT FIXTURE') === true")
            if ready as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = try await web.evaluateJavaScript("""
        (() => {
          const fixed = document.createElement("div");
          fixed.id = "fixed"; fixed.style.cssText = "position:fixed;top:var(--ouro-header-inset,0px)"; fixed.textContent = "FIXED CUE";
          document.body.append(fixed);
          window.scrollTo(0, 0);
        })()
        """)
        for zoom in [0.75, 1.0, 2.0] {
            model.setTextScale(zoom)
            let expectedHeight = Double(web.bounds.height) / zoom
            let expectedInset = 52 / zoom
            var coordinates: [String: Double]?
            for _ in 0..<100 {
                coordinates = try await web.evaluateJavaScript("""
                (() => {
                  const flow = document.querySelector(".vditor-ir .vditor-reset")?.firstElementChild, fixed = document.getElementById("fixed");
                  if (!flow || !fixed) { return null; }
                  return {height:innerHeight, flow:flow.getBoundingClientRect().top,
                    fixed:fixed.getBoundingClientRect().top, scroll:scrollY};
                })()
                """) as? [String: Double]
                if abs((coordinates?["height"] ?? 0) - expectedHeight) <= 1
                    && abs((coordinates?["fixed"] ?? -1) - expectedInset) <= 1 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let fixtureState = try await web.evaluateJavaScript("""
            ({url:location.href, ready:document.readyState, fixture:!!document.querySelector(".vditor-ir .vditor-reset")?.firstElementChild})
            """)
            let values = try XCTUnwrap(coordinates, "fixture did not become ready: \(fixtureState)")
            print("HEADER_VIEWPORT zoom=\(zoom) \(values)")
            XCTAssertEqual(try XCTUnwrap(values["height"]), expectedHeight, accuracy: 1)
            // Built-in themes use 30 CSS pixels of content padding and zero first-heading margin.
            XCTAssertEqual(try XCTUnwrap(values["flow"]), 30 + expectedInset, accuracy: 1)
            XCTAssertEqual(try XCTUnwrap(values["fixed"]), expectedInset, accuracy: 1,
                           "fixed editing cues must clear the real header exactly once")
            XCTAssertEqual(try XCTUnwrap(values["scroll"]), 0, accuracy: 1)
            XCTAssertFalse(window.isVisible)
            XCTAssertFalse(window.isKeyWindow)
            XCTAssertFalse(window.isMainWindow)
            XCTAssertEqual(app.activationPolicy(), .prohibited)
        }
        model.setTextScale(1)
        model.bridge?.applyTheme(uiMode: "classic", css: model.theme.editorCSS + "\n.vditor-reset{padding-top:47px!important;}",
                                codeTheme: "github", background: "#ffffff")
        var padding = 0.0
        for _ in 0..<100 {
            let value = try await web.evaluateJavaScript("parseFloat(getComputedStyle(document.querySelector('.vditor-ir .vditor-reset')).paddingTop)")
            padding = try XCTUnwrap(value as? Double)
            if abs(padding - 99) <= 1 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(padding, 99, accuracy: 1, "custom theme spacing must be preserved in addition to the 52px header")
        web.mediaType = "print"
        defer { web.mediaType = nil }
        var printPadding = 0.0
        for _ in 0..<100 {
            let value = try await web.evaluateJavaScript("parseFloat(getComputedStyle(document.querySelector('.vditor-ir .vditor-reset')).paddingTop)")
            printPadding = try XCTUnwrap(value as? Double)
            if abs(printPadding - 47) <= 1 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(printPadding, 47, accuracy: 1, "native UI chrome must not add print spacing")
        let exported = try await web.evaluateJavaScript("window.ouro.getHTML()")
        let html = try XCTUnwrap(exported as? String)
        XCTAssertTrue(html.contains("SYNTHETIC VIEWPORT FIXTURE"))
        XCTAssertFalse(html.contains("data-ouro-header-padding"))
        XCTAssertFalse(html.contains("--ouro-header-inset"))
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(app.activationPolicy(), .prohibited)
    }

    /// ourostack/ouro-md#395: a click on an empty part of the title bar went to the text behind it.
    func testTitleBarTakesClicksAndLeavesScrollingToThePage() throws {
        final class Window: NSWindow {
            var did: [String] = []
            override func performDrag(with event: NSEvent) { did.append("drag") }
            override func performZoom(_ sender: Any?) { did.append("zoom") }
            override func performMiniaturize(_ sender: Any?) { did.append("minimize") }
        }
        let window = Window(contentRect: NSRect(x: -30_000, y: -30_000, width: 800, height: 600),
                            styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let web = EditorDropWebView(frame: content.bounds, configuration: WKWebViewConfiguration())
        content.addSubview(web)
        let area = web.titleBarClicks
        var type = NSEvent.EventType.leftMouseDown
        area.eventType = { type }
        func takes(_ fromTop: CGFloat) -> Bool { web.hitTest(NSPoint(x: 400, y: content.bounds.height - fromTop)) === area }

        XCTAssertFalse(takes(12), "a window with a notice bar has no page behind its title bar")
        area.setHeight(52)
        for depth in [1.0, 12, 24, 36, 51] { XCTAssertTrue(takes(depth), "\(depth) points down") }
        XCTAssertFalse(takes(60), "the text below the title bar")
        web.setFrameSize(NSSize(width: 800, height: 400))
        XCTAssertEqual(area.frame, NSRect(x: 0, y: 0, width: 800, height: 52))
        web.setFrameSize(content.bounds.size)
        type = .scrollWheel
        XCTAssertFalse(takes(12), "scrolling over the title bar still scrolls the page")

        func press(_ clicks: Int, setting: String?) throws {
            area.doubleClickAction = { setting }
            area.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: 400, y: 588), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)))
        }
        try press(1, setting: nil)
        try press(2, setting: nil)
        try press(2, setting: "Minimize")
        try press(2, setting: "None")
        XCTAssertEqual(window.did, ["drag", "zoom", "minimize"])
    }
}
