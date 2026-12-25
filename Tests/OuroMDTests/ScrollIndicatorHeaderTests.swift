import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

/// The document paints under the glass header, so the page's own scroll
/// indicator must start at the header's lower edge instead of under it.
///
/// The pixel check reads the web view with `cacheDisplay`, the only capture that
/// includes the page's own scrollbar (`takeSnapshot` leaves it out). GitHub's
/// macOS 27 runner never composites WebKit content into a window: `cacheDisplay`
/// and ScreenCaptureKit both come back blank there, text included, while the same
/// capture shows the indicator on a real macOS 27 Mac (ourostack/ouro-md#159).
/// So the styles that draw the indicator are checked on every host, and the
/// pixels wherever the host can capture WebKit at all.
@MainActor
final class ScrollIndicatorHeaderTests: XCTestCase {
    private let headerInset = 52.0
    private var blankCaptures: [String] = []
    private var captureCount = 0
    private var drewOnce = false
    private var neverVisible = false
    private var lastState = ""

    // One case per theme and mode: each has its own time budget, and a loaded runner
    // that slows the five checks together no longer fails one test over its limit.
    func testQuartzIRIndicatorStartsBelowTheHeaderAtTopAndMidScroll() async throws { try await check("quartz", "ir") }
    func testGraphiteIRIndicatorStartsBelowTheHeaderAtTopAndMidScroll() async throws { try await check("graphite", "ir") }
    func testManuscriptIRIndicatorStartsBelowTheHeaderAtTopAndMidScroll() async throws { try await check("manuscript", "ir") }
    func testQuartzSVIndicatorStartsBelowTheHeaderAtTopAndMidScroll() async throws { try await check("quartz", "sv") }
    func testGraphiteSVIndicatorStartsBelowTheHeaderAtTopAndMidScroll() async throws { try await check("graphite", "sv") }

    private func check(_ theme: String, _ mode: String) async throws {
        try XCTSkipUnless(SystemDesign.usesGlass)
        guard #available(macOS 26, *) else { return }
        let app = NSApplication.shared
        let previousPolicy = app.activationPolicy()
        app.setActivationPolicy(.prohibited)
        defer { app.setActivationPolicy(previousPolicy) }
        try await verifyIndicator(theme: theme, mode: mode)
        if !blankCaptures.isEmpty {
            if neverVisible {
                throw XCTSkip("""
                The indicator's styles were checked, but this host's window server kept the page hidden \
                so its pixels could not be read: \(blankCaptures)
                """)
            }
            // Only a host that captures nothing at all, on macOS 27, may skip the pixels.
            // A blank capture anywhere else is a broken check and fails.
            XCTAssertEqual(blankCaptures.count, captureCount, "some captures were blank: \(blankCaptures)")
            XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.operatingSystemVersion.majorVersion, 27,
                                        "the capture came back blank: \(blankCaptures)")
            throw XCTSkip("""
            The indicator's styles were checked, but this macOS 27 host composites no WebKit content, \
            so its pixels could not be read (ourostack/ouro-md#159)
            """)
        }
    }

    /// A fresh host per theme keeps each capture independent of an earlier repaint.
    @available(macOS 26, *)
    private func verifyIndicator(theme: String, mode: String) async throws {
        let model = AppModel()
        model.setMode(mode)
        model.setTheme(id: theme)
        let host = NSHostingView(rootView: EditorWebView(model: model, headerInset: headerInset))
        let window = NonActivatingHeadlessHostWindow(
            contentRect: NSRect(x: -30_000, y: -30_000, width: 1000, height: 700),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        // A window outside every screen is occluded, so WebKit calls the page hidden, runs no
        // rendering updates and leaves `cacheDisplay` an empty layer tree after a scroll. On a
        // screen, still transparent and inert, the page is visible and paints (ourostack/ouro-md#169).
        if let screen = NSScreen.main {
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 10, y: screen.visibleFrame.minY + 10))
        }
        defer { window.close() }
        window.orderFront(nil)
        func editor(in view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        for _ in 0..<200 {
            if model.isReady { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(model.isReady)
        let web = try XCTUnwrap(editor(in: host))
        try await waitUntilVisible(web, in: window)
        // Occlusion detection would still call an off-screen window hidden and have WebKit
        // drop what it painted a few hundred milliseconds later; keep it painting.
        let keepPainting = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if web.responds(to: keepPainting) { web.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
        XCTAssertEqual(web.obscuredContentInsets.top, 0, "the native inset would make the header glass opaque")
        model.bridge?.setMarkdown((1...120).map { "Paragraph \($0) of the scroll indicator fixture." }.joined(separator: "\n\n"))
        // Source mode scrolls its preview pane; the page itself does not scroll.
        let scroller = mode == "sv" ? "document.querySelector('.vditor-preview')" : "window"
        let scrollHeight = mode == "sv" ? "document.querySelector('.vditor-preview').scrollHeight" : "document.documentElement.scrollHeight"
        for _ in 0..<100 {
            let height = try await web.evaluateJavaScript("(\(scrollHeight)) || 0")
            if (height as? Double ?? 0) > 3000 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        for scrollTo in [0.0, 1200.0] {
            // Nudge first so the page reports a scroll even when it is already at the target.
            // The nudge has to land before the move back, or WebKit sees no change and fires no scroll.
            func scroll() async throws {
                _ = try await web.callAsyncJavaScript("""
                const s = \(scroller);
                s.scrollTo(0, 10);
                await new Promise(resolve => setTimeout(resolve, 50));
                s.scrollTo(0, \(scrollTo));
                return true;
                """, contentWorld: .page)
            }
            try await scroll()
            try await verifyIndicatorStyles(in: web, mode: mode, label: "\(theme)-\(mode) at \(scrollTo)")
            let bitmap = try await drawnSnapshot(of: web, scrolling: scroll)
            let scale = Double(bitmap.pixelsWide) / Double(web.bounds.width)
            captureCount += 1
            guard try await captured(bitmap, of: web) else {
                blankCaptures.append("\(theme)-\(mode) at \(scrollTo) [\(lastState)]")
                continue
            }
            let drawnTop = indicatorTop(in: bitmap, scale: scale)
            if drawnTop == nil { lastState = try await pageState(web) }
            if drawnTop == nil, !neverVisible { try await probe(web, bitmap, "\(theme)-\(mode)-\(Int(scrollTo))", scroll) }
            if neverVisible, drawnTop == nil {
                // A page the host keeps hidden gets no rendering updates, so no indicator is no verdict.
                blankCaptures.append("\(theme)-\(mode) at \(scrollTo) [\(lastState)]")
                continue
            }
            let top = try XCTUnwrap(drawnTop, "\(theme)-\(mode) at \(scrollTo): no scroll indicator was drawn [\(lastState)]")
            XCTAssertGreaterThanOrEqual(top, headerInset - 1,
                                        "\(theme)-\(mode) at \(scrollTo): the scroll indicator starts under the header")
        }
    }

    /// While the page scrolls, the scroller has the styled 12-point indicator, its thumb
    /// is visible, and its track starts at the header's lower edge.
    private func verifyIndicatorStyles(in web: WKWebView, mode: String, label: String) async throws {
        let element = mode == "sv" ? "document.querySelector('.vditor-preview')" : "document.documentElement"
        // The page marks itself from its scroll event, late on a slow or hidden host, and for a second.
        // Scroll until it has, and read the styles in the same turn, before the mark can lapse.
        let json = try await web.callAsyncJavaScript("""
          const e = \(element);
          const at = e.scrollTop;
          for (let i = 0; i < 40 && !document.documentElement.classList.contains('ouro-scrolling'); i++) {
            e.scrollTo(0, at + (i % 2 ? 0 : 10));
            await new Promise(resolve => setTimeout(resolve, 100));
          }
          const style = (pseudo, name) => getComputedStyle(e, pseudo).getPropertyValue(name);
          const borders = parseFloat(getComputedStyle(e).borderLeftWidth) + parseFloat(getComputedStyle(e).borderRightWidth);
          const gutter = e === document.documentElement ? window.innerWidth - e.clientWidth : e.offsetWidth - e.clientWidth - borders;
          return JSON.stringify({ scrolling: document.documentElement.classList.contains('ouro-scrolling'), gutter,
            width: style('::-webkit-scrollbar', 'width'), trackTop: style('::-webkit-scrollbar-track', 'margin-top'),
            thumb: style('::-webkit-scrollbar-thumb', 'background-color') });
        """, contentWorld: .page) as? String
        let styles = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(XCTUnwrap(json).utf8)) as? [String: Any])
        XCTAssertEqual(styles["scrolling"] as? Bool, true, "\(label): the page did not mark itself as scrolling")
        // The preview pane's width can be fractional, so its rounded gutter may be off by one.
        XCTAssertEqual(try XCTUnwrap(styles["gutter"] as? Double), 12, accuracy: 1,
                       "\(label): the styled indicator is not in use (\(styles))")
        XCTAssertEqual(styles["width"] as? String, "12px", "\(label): \(styles)")
        XCTAssertEqual(styles["trackTop"] as? String, "\(Int(headerInset))px", "\(label): the track does not start below the header")
        let thumb = try XCTUnwrap(styles["thumb"] as? String)
        XCTAssertFalse(thumb == "rgba(0, 0, 0, 0)" || thumb.hasSuffix("/ 0)"), "\(label): the thumb is transparent while scrolling (\(thumb))")
    }

    /// Whether the capture holds the page at all. `takeSnapshot` paints the page in the
    /// web process, so its text proves there was something to capture; a capture with
    /// none of it means the host composites no WebKit content, not that the page is blank.
    private func captured(_ bitmap: NSBitmapImageRep, of web: WKWebView) async throws -> Bool {
        if contentSamples(in: bitmap) > 0 { return true }
        let image = try await web.takeSnapshot(configuration: WKSnapshotConfiguration())
        let painted = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        XCTAssertGreaterThan(contentSamples(in: painted), 0, "the page painted nothing")
        return false
    }

    /// Sampled pixels left of the indicator's gutter that differ from the page background.
    private func contentSamples(in bitmap: NSBitmapImageRep) -> Int {
        let background = rgb(bitmap, x: 2, y: bitmap.pixelsHigh / 2)
        let gutter = Int(24 * Double(bitmap.pixelsWide) / 1000)
        var count = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: bitmap.pixelsWide - gutter, by: 4)
            where zip(rgb(bitmap, x: x, y: y), background).contains(where: { abs($0 - $1) > 24 }) { count += 1 }
        }
        return count
    }

    /// The page shows its indicator for one second after the last scroll, and `cacheDisplay`
    /// reads whatever the window has composited so far. Under coverage instrumentation a
    /// capture can land after the indicator faded or before the frame was composited
    /// (ourostack/ouro-md#169). Scroll again and capture again until a frame holds both the
    /// page and its indicator, instead of trusting one fixed sleep. A host that has drawn
    /// nothing yet gets a short budget, so one that never composites WebKit (macOS 27) is
    /// not slowed ten times over.
    private func drawnSnapshot(of web: WKWebView, scrolling scroll: () async throws -> Void) async throws -> NSBitmapImageRep {
        let budget: Duration = neverVisible ? .milliseconds(300) : drewOnce || captureCount == 0 ? .seconds(5) : .milliseconds(500)
        let deadline = ContinuousClock.now + budget
        while true {
            try await scroll()
            try await Task.sleep(for: .milliseconds(150))
            let bitmap = try await snapshot(of: web)
            let scale = Double(bitmap.pixelsWide) / Double(web.bounds.width)
            let hasContent = contentSamples(in: bitmap) > 0
            if hasContent { drewOnce = true }
            if ContinuousClock.now >= deadline || (hasContent && indicatorTop(in: bitmap, scale: scale) != nil) {
                if !hasContent { lastState = try await pageState(web) }
                return bitmap
            }
            if let window = web.window {
                // A page the window server hides after the test began would keep its text and draw no
                // new indicator, so bring it back before judging another capture.
                try await waitUntilVisible(web, in: window)
                if neverVisible { return bitmap }
                window.orderFrontRegardless()
                web.setNeedsDisplay(web.bounds)
                window.displayIfNeeded()
            }
        }
    }

    private func save(_ bitmap: NSBitmapImageRep, _ name: String) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROBE_OUT"] ?? "/tmp")
        try bitmap.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
    }

    private func probe(_ web: WKWebView, _ failed: NSBitmapImageRep, _ name: String, _ scroll: () async throws -> Void) async throws {
        let run = ProcessInfo.processInfo.environment["PROBE_RUN"] ?? "0"
        let scale = Double(failed.pixelsWide) / Double(web.bounds.width)
        try save(failed, "\(run)-\(name)-a-failed")
        func state(_ step: String, _ top: Double?) async throws {
            let json = try await web.callAsyncJavaScript("""
              const e = document.querySelector('.vditor-preview');
              const t0 = performance.now(); let frames = 0;
              const until = t0 + 500;
              await new Promise(done => { const f = () => { frames++; performance.now() < until ? requestAnimationFrame(f) : done(); }; requestAnimationFrame(f); setTimeout(done, 1500); });
              return JSON.stringify({ top: e.scrollTop, cls: document.documentElement.classList.contains('ouro-scrolling'), frames,
                thumb: getComputedStyle(e, '::-webkit-scrollbar-thumb').backgroundColor, v: document.visibilityState });
            """, contentWorld: .page) as? String
            print("PROBE \(run) \(name) \(step) indicator=\(top.map { String($0) } ?? "none") \(json ?? "?")")
        }
        try await state("at failure", nil)
        for (step, script) in [
            ("b-scroll-again", "return 1"),
            ("c-hide-show-bar", "const e = document.querySelector('.vditor-preview'); e.style.overflow = 'hidden'; e.offsetHeight; e.style.overflow = ''; return 1"),
            ("d-far-scroll", "document.querySelector('.vditor-preview').scrollTo(0, 2400); await new Promise(r => setTimeout(r, 100)); return 1"),
        ] {
            _ = try await web.callAsyncJavaScript(script, contentWorld: .page)
            try await scroll()
            for wait in [150, 400] {
                try await Task.sleep(for: .milliseconds(wait))
                let shot = try await snapshot(of: web)
                let top = indicatorTop(in: shot, scale: scale)
                print("PROBE \(run) \(name) \(step) +\(wait) indicator=\(top.map { String($0) } ?? "none")")
                if wait == 400 { try save(shot, "\(run)-\(name)-\(step)") ; try await state(step, top) }
            }
        }
    }

    /// What a person sees (screencapture of an ordinary window) beside what the test reads (cacheDisplay).
    func testProbeVariants() async throws {
        setvbuf(stdout, nil, _IONBF, 0)
        let run = ProcessInfo.processInfo.environment["PROBE_RUN"] ?? "0"
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROBE_OUT"] ?? "/tmp")
        NSApplication.shared.setActivationPolicy(.regular); NSApplication.shared.finishLaunching()
        for visible in [true, false] {
          for round in 0..<3 {
            let model = AppModel(); model.setMode("sv"); model.setTheme(id: "graphite")
            let host = NSHostingView(rootView: EditorWebView(model: model, headerInset: headerInset))
            let window: NSWindow = visible
                ? NSWindow(contentRect: NSRect(x: 10, y: 80, width: 1000, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
                : NonActivatingHeadlessHostWindow(contentRect: NSRect(x: 10, y: 80, width: 1000, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            if !visible { window.alphaValue = 0 }
            window.orderFrontRegardless()
            func editor(in view: NSView) -> WKWebView? { (view as? WKWebView) ?? view.subviews.lazy.compactMap { editor(in: $0) }.first }
            host.layoutSubtreeIfNeeded()
            for _ in 0..<200 { if model.isReady { break }; try await Task.sleep(for: .milliseconds(50)) }
            let web = try XCTUnwrap(editor(in: host))
            if !visible { try await waitUntilVisible(web, in: window); web.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
            model.bridge?.setMarkdown((1...120).map { "Paragraph \($0) of the scroll indicator fixture." }.joined(separator: "\n\n"))
            for _ in 0..<100 {
                if (try await web.evaluateJavaScript("(document.querySelector('.vditor-preview')||{}).scrollHeight || 0") as? Double ?? 0) > 3000 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            for step in ["first", "lapsed", "kept on", "redrawn", "redrawn, lapsed"] {
                let y = 1200 + Int.random(in: 0..<200)
                if step == "redrawn" {
                    model.bridge?.setMarkdown((1...120).map { "Paragraph \($0) of the changed fixture." }.joined(separator: "\n\n"))
                    try await Task.sleep(for: .milliseconds(1500))
                }
                let state = try await web.callAsyncJavaScript("""
                  const e = document.querySelector('.vditor-preview'); const wait = ms => new Promise(r => setTimeout(r, ms));
                  if (step.includes('lapsed')) await wait(1500);
                  e.scrollTo(0, 10); await wait(50); e.scrollTo(0, y); await wait(20);
                  return JSON.stringify({ cls: document.documentElement.classList.contains('ouro-scrolling'), at: e.scrollTop, v: document.visibilityState });
                """, arguments: ["step": step, "y": y], contentWorld: .page) as? String ?? "?"
                var seen: [String] = []
                for ms in [100, 250, 250] {
                    try await Task.sleep(for: .milliseconds(ms))
                    let cached = try await snapshot(of: web)
                    let scale = Double(cached.pixelsWide) / Double(web.bounds.width)
                    var line = "cache=\(indicatorTop(in: cached, scale: scale).map { String(Int($0)) } ?? "none")/\(contentSamples(in: cached))"
                    let name = "\(run)-\(visible ? "seen" : "hidden")-\(round)-\(step.replacingOccurrences(of: ", ", with: "-").replacingOccurrences(of: " ", with: "-"))-\(ms)-\(seen.count)"
                    if visible {
                        let file = dir.appendingPathComponent(name + "-screen.png")
                        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                        p.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", file.path]
                        try p.run(); p.waitUntilExit()
                        if let shot = (try? Data(contentsOf: file)).flatMap(NSBitmapImageRep.init(data:)) {
                            line += " screen=\(indicatorTop(in: shot, scale: Double(shot.pixelsWide) / Double(web.bounds.width)).map { String(Int($0)) } ?? "none")/\(contentSamples(in: shot))"
                        }
                    }
                    if round == 0 { try save(cached, name + "-cache") }
                    seen.append(line)
                }
                print("PROBE \(visible ? "seen" : "hidden") \(round) \(step): \(seen.joined(separator: " | ")) \(state)")
            }
            window.close(); model.teardown()
          }
        }
    }

    private func pageState(_ web: WKWebView) async throws -> String {
        let visibility = try await web.evaluateJavaScript("document.visibilityState") as? String ?? "?"
        let occlusion = web.window?.occlusionState.rawValue ?? 0
        return "page \(visibility), occlusion \(occlusion), frame \(web.window?.frame ?? .zero), never visible \(neverVisible)"
    }

    /// The window server reports a new window's occlusion a moment late, and until it says
    /// "visible" the page is hidden: no rendering updates run and a capture can come back
    /// empty. Order the window in again until the page itself reports visible. A host that
    /// never gets there (macOS 27 composites no WebKit) is not waited on again.
    private func waitUntilVisible(_ web: WKWebView, in window: NSWindow) async throws {
        guard !neverVisible else { return }
        let deadline = ContinuousClock.now + .seconds(2)
        var attempt = 0
        while ContinuousClock.now < deadline {
            let state = try await web.evaluateJavaScript("document.visibilityState") as? String
            if state == "visible" { return }
            if let screen = NSScreen.main {
                window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 10, y: screen.visibleFrame.minY + 10))
            }
            // Escalate: above other windows on every Space, then barely opaque.
            if attempt >= 3 {
                window.level = .screenSaver
                window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            }
            if attempt >= 8 { window.alphaValue = 0.01 }
            window.orderFrontRegardless()
            attempt += 1
            try await Task.sleep(for: .milliseconds(100))
        }
        neverVisible = true
    }

    private func snapshot(of web: WKWebView) async throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(web.bitmapImageRepForCachingDisplay(in: web.bounds))
        web.cacheDisplay(in: web.bounds, to: bitmap)
        return bitmap
    }

    /// Top edge, in points, of the first indicator pixels in the right gutter. The
    /// header band is the page's own backdrop, so anything that differs from the
    /// page background there is the indicator.
    private func indicatorTop(in bitmap: NSBitmapImageRep, scale: Double) -> Double? {
        let background = rgb(bitmap, x: 2, y: Int(Double(bitmap.pixelsHigh) / 2))
        let firstColumn = bitmap.pixelsWide - Int(12 * scale)
        for y in 0..<bitmap.pixelsHigh {
            for x in firstColumn..<bitmap.pixelsWide {
                let pixel = rgb(bitmap, x: x, y: y)
                if zip(pixel, background).contains(where: { abs($0 - $1) > 24 }) { return Double(y) / scale }
            }
        }
        return nil
    }

    private func rgb(_ bitmap: NSBitmapImageRep, x: Int, y: Int) -> [Double] {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [0, 0, 0] }
        return [color.redComponent * 255, color.greenComponent * 255, color.blueComponent * 255]
    }
}
