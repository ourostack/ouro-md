import AppKit
import SwiftUI
import XCTest
@testable import OuroMD

final class OutlineTreeTests: XCTestCase {
    private func items(_ levels: [(Int, String)]) -> [OutlineItem] {
        levels.enumerated().map { OutlineItem(index: $0.offset, level: $0.element.0, text: $0.element.1) }
    }

    func testNestsByLevel() {
        // h1 / h2 / h3 / h2 / h1
        let tree = OutlineNode.build(from: items([(1, "A"), (2, "A1"), (3, "A1a"), (2, "A2"), (1, "B")]))
        XCTAssertEqual(tree.map(\.item.text), ["A", "B"])
        XCTAssertEqual(tree[0].children?.map(\.item.text), ["A1", "A2"])
        XCTAssertEqual(tree[0].children?[0].children?.map(\.item.text), ["A1a"])
        XCTAssertNil(tree[1].children)
    }

    func testHandlesLeadingDeepHeading() {
        // starts at h3 — should still produce roots without crashing
        let tree = OutlineNode.build(from: items([(3, "deep"), (1, "top")]))
        XCTAssertEqual(tree.map(\.item.text), ["deep", "top"])
    }

    func testTheTopTwoLevelsStartOpen() {
        let tree = OutlineNode.build(from: items([(1, "Title"), (2, "Plan"), (3, "Friday"), (4, "Dusk")]))
        let plan = tree[0].children![0], friday = plan.children![0]
        XCTAssertTrue(tree[0].startsOpen)
        XCTAssertTrue(plan.startsOpen)
        XCTAssertFalse(friday.startsOpen)
    }

    /// The outline is rebuilt on every edit; a heading keeps its id so what the reader closed stays closed.
    func testAHeadingKeepsItsIdWhenOthersChange() {
        let before = OutlineNode.build(from: items([(1, "Title"), (2, "Plan"), (2, "Notes"), (2, "Notes")]))
        let after = OutlineNode.build(from: items([(1, "Title"), (2, "New"), (2, "Plan"), (2, "Notes"), (2, "Notes")]))
        XCTAssertEqual(before[0].id, after[0].id)
        XCTAssertEqual(before[0].children![0].id, after[0].children![1].id)
        let notes = after[0].children!.suffix(2).map(\.id)
        XCTAssertEqual(before[0].children!.suffix(2).map(\.id), notes)
        XCTAssertNotEqual(notes[0], notes[1], "headings with the same name stay apart")
    }

    /// A document under one title used to open as a single closed row (#166).
    @MainActor
    func testTheSidebarShowsTheSectionsUnderALoneTitle() async throws {
        let model = AppModel()
        let mode = model.sidebarMode
        defer { model.setSidebarMode(mode) }
        model.setSidebarMode(.outline)
        model.updateOutline(items([(1, "Lantern Night"), (2, "Plan"), (3, "Friday"), (4, "Dusk"), (2, "Stalls")]))
        let host = NSHostingView(rootView: SidebarView(model: model).frame(width: 240, height: 400))
        let window = HeadlessHarness.nonPresentingHost(host, size: NSSize(width: 240, height: 400))
        defer { window.close() }
        func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            return view.subviews.lazy.compactMap { table(in: $0) }.first
        }
        var rows = 0
        for _ in 0..<100 where rows != 4 {
            host.layoutSubtreeIfNeeded()
            rows = table(in: host)?.numberOfRows ?? 0
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(rows, 4, "the title, its two sections and Friday; Dusk waits under Friday")
    }
}
