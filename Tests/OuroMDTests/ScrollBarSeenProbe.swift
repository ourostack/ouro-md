import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import OuroMD

@MainActor
final class ScrollBarSeenProbe: XCTestCase {
    private func settle(_ seconds: Double) async {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < end {
            if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.005), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            NSApp.updateWindows()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Rows whose right-hand gutter differs from the page's own background.
    private func thumb(_ bitmap: NSBitmapImageRep, _ scale: Double) -> String {
        func rgb(_ x: Int, _ y: Int) -> [Double] {
            guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [0, 0, 0] }
            return [c.redComponent * 255, c.greenComponent * 255, c.blueComponent * 255]
        }
        let ground = rgb(bitmap.pixelsWide - Int(30 * scale), bitmap.pixelsHigh / 2)
        var rows: [Int] = []
        for y in 0..<bitmap.pixelsHigh where zip(rgb(bitmap.pixelsWide - Int(6 * scale), y), ground).contains(where: { abs($0 - $1) > 24 }) { rows.append(y) }
        guard let first = rows.first, let last = rows.last else { return "none" }
        return "\(Int(Double(first) / scale))-\(Int(Double(last) / scale))"
    }

    func testSeen() async throws {
        setvbuf(stdout, nil, _IONBF, 0)
        let env = ProcessInfo.processInfo.environment
        let variant = env["PROBE_VARIANT"] ?? "now", out = env["PROBE_OUT"] ?? NSTemporaryDirectory()
        NSApplication.shared.setActivationPolicy(.regular); NSApp.finishLaunching(); NSApp.activate()
        for (theme, mode) in [("graphite", "sv"), ("quartz", "sv"), ("quartz", "ir")] {
            for round in 0..<2 {
                let model = AppModel(); model.setMode(mode); model.setTheme(id: theme)
                let host = NSHostingView(rootView: EditorWebView(model: model, headerInset: 52))
                let window = NSWindow(contentRect: NSRect(x: 10, y: 80, width: 1000, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host; window.makeKeyAndOrderFront(nil)
                func editor(in view: NSView) -> WKWebView? { (view as? WKWebView) ?? view.subviews.lazy.compactMap { editor(in: $0) }.first }
                for _ in 0..<100 { if model.isReady { break }; await settle(0.1) }
                let web = try XCTUnwrap(editor(in: host))
                model.bridge?.setMarkdown((1...120).map { "Paragraph \($0) of the fixture." }.joined(separator: "\n\n"))
                await settle(2)
                let e = mode == "sv" ? "document.querySelector('.vditor-preview')" : "document.scrollingElement"
                func shot(_ name: String) -> String {
                    let file = "\(out)/\(variant)-\(theme)-\(mode)-\(round)-\(name).png"
                    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    p.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", file]
                    try? p.run(); p.waitUntilExit()
                    guard let data = FileManager.default.contents(atPath: file), let rep = NSBitmapImageRep(data: data) else { return "no picture" }
                    return thumb(rep, Double(rep.pixelsWide) / 1000)
                }
                var line = ["rest=\(shot("rest"))"]
                for step in 1...4 {
                    _ = try await web.evaluateJavaScript("\(e).scrollTo(0, \(400 * step)); 1")
                    await settle(0.3)
                    line.append("scroll\(step)=\(shot("scroll\(step)"))")
                    if step == 2 {
                        _ = try await web.evaluateJavaScript("\(e).scrollTo(0, 2500); 1")
                        await settle(0.3)
                        line.append("moving=\(shot("moving"))")
                    }
                    await settle(1.8)
                    line.append("faded\(step)=\(shot("faded\(step)"))")
                }
                let state = try await web.evaluateJavaScript("document.visibilityState + ' at ' + \(e).scrollTop") as? String ?? "?"
                print("PROBE \(variant) \(theme) \(mode) \(round): \(line.joined(separator: " ")) [\(state)]")
                window.close(); model.teardown()
            }
        }
    }
}
