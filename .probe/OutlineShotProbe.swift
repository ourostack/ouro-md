import AppKit
import SwiftUI
import XCTest
@testable import OuroMD

final class OutlineShotProbe: XCTestCase {
    @MainActor func testShot() async throws {
        let model = AppModel()
        model.setSidebarMode(.outline)
        let headings = [(1, "Lantern Night: opening week"), (2, "What we need"), (3, "Lanterns"), (3, "Volunteers"), (4, "Gate"),
                        (2, "Friday"), (3, "Set up"), (3, "Doors open"), (2, "Afterwards")]
        model.updateOutline(headings.enumerated().map { OutlineItem(index: $0.offset, level: $0.element.0, text: $0.element.1) })
        let size = NSSize(width: 260, height: 420)
        let host = NSHostingView(rootView: SidebarView(model: model).frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        try await Task.sleep(for: .seconds(2))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            return view.subviews.lazy.compactMap { table(in: $0) }.first
        }
        let label = ProcessInfo.processInfo.environment["PROBE_LABEL"] ?? "x"
        print("PROBE outline \(label) rows \(table(in: host)?.numberOfRows ?? -1)")
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROBE_OUT"] ?? "/tmp")
        try bitmap.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("outline-\(label).png"))
        window.close()
    }
}
