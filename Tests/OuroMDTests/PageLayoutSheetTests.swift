import AppKit
import OuroMDCore
import PDFKit
import WebKit
import XCTest
@testable import OuroMD

/// The page layout sheet fits the screen, leaves the window where it was, and closes on Escape (#466).
@MainActor
final class PageLayoutSheetTests: XCTestCase {
    private var completions: [Bool] = []

    /// A document window on the real screen, `drop` points below the top of it.
    private func openSheet(drop: CGFloat, height: CGFloat = 400) throws -> (parent: NSWindow, sheet: NSWindow, before: NSRect, screen: NSRect) {
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let parent = NSWindow(contentRect: NSRect(x: screen.minX, y: screen.maxY - drop - height, width: 900, height: height),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.toolbar = NSToolbar(identifier: "page-layout-sheet")
        parent.toolbarStyle = .unified
        parent.alphaValue = 0
        parent.orderFront(nil)
        addTeardownBlock { @MainActor in parent.close() }
        let before = parent.frame
        let unused = FileManager.default.temporaryDirectory.appendingPathComponent("unused.pdf")
        let session = PrintLayoutSession(settings: .default, printInfo: NSPrintInfo(), documentLoader: { _, _, _ in throw PrintLayoutSession.SessionError.missingPreview },
                                         parentWindow: parent, action: .export(unused, { self.completions.append((try? $0.get()) ?? true) }),
                                         settingsStore: PrintLayoutSettingsStore(preferences: InMemoryPrintLayoutPreferenceStore()), reportError: { _, _ in }, telemetry: { _, _ in })
        session.begin()
        return (parent, try XCTUnwrap(parent.attachedSheet), before, screen)
    }

    private func pressEscape(in sheet: NSWindow) throws {
        sheet.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: sheet.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
    }

    private func views<View: NSView>(_ type: View.Type, in root: NSView) -> [View] {
        ((root as? View).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
    }

    /// Waits until macOS has stopped moving the windows, however busy the Mac is.
    private func settle(_ windows: NSWindow...) async throws {
        var still = 0, last: [NSRect] = []
        for _ in 0..<100 where still < 6 {
            try await Task.sleep(for: .milliseconds(50))
            let now = windows.map(\.frame)
            still = now == last ? still + 1 : 0
            last = now
        }
    }

    func testTheWholeSheetIsOnTheScreenAndTheWindowGoesBackToItsPlace() async throws {
        let room = try XCTUnwrap(NSScreen.main).visibleFrame.height
        for drop in [0, 60, room - 420] {
            let (parent, sheet, before, screen) = try openSheet(drop: drop)
            try await settle(parent, sheet)
            XCTAssertGreaterThanOrEqual(sheet.frame.minY, screen.minY, "window \(drop) below the top of \(screen)")
            let root = try XCTUnwrap(sheet.contentView)
            for title in ["Cancel", "Export PDF", "Previous", "Fit page"] {
                let button = try XCTUnwrap(views(NSButton.self, in: root).first { $0.title == title })
                XCTAssertTrue(root.bounds.contains(button.convert(button.bounds, to: root)), "\(title) is out of the sheet")
            }
            try pressEscape(in: sheet)
            try await settle(parent, sheet)
            XCTAssertEqual(parent.frame, before, "window \(drop) below the top of \(screen)")
        }
    }

    func testEscapeCancelsWhereverTheKeyboardIs() throws {
        for place in ["preview", "field", "nothing"] {
            completions = []
            let (parent, sheet, _, _) = try openSheet(drop: 0), root = try XCTUnwrap(sheet.contentView)
            switch place {
            case "preview": sheet.makeFirstResponder(views(PDFView.self, in: root).first)
            case "field": sheet.makeFirstResponder(views(NSTextField.self, in: root).first { $0.isEditable })
            default: sheet.makeFirstResponder(nil)
            }
            try pressEscape(in: sheet)
            XCTAssertNil(parent.attachedSheet, "from the \(place)")
            XCTAssertEqual(completions, [false], "from the \(place)")
        }
    }

    func testASmallScreenGetsASmallerSheetWithEveryControl() throws {
        XCTAssertEqual(PrintLayoutSession.sheetSize(on: NSSize(width: 1920, height: 1000), below: 52), NSSize(width: 980, height: 690))
        // 1024 x 768 with the Dock showing.
        let small = PrintLayoutSession.sheetSize(on: NSSize(width: 1024, height: 684), below: 52)
        XCTAssertEqual(small, NSSize(width: 980, height: 624))
        let (_, sheet, _, _) = try openSheet(drop: 0), root = try XCTUnwrap(sheet.contentView)
        for height in [small.height, 480] {
            sheet.setContentSize(NSSize(width: small.width, height: height))
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(root.frame.height, height, "the controls don't push the sheet taller")
            for control in views(NSControl.self, in: root) where !control.isHiddenOrHasHiddenAncestor && !(control is NSScroller) {
                XCTAssertTrue(root.bounds.insetBy(dx: -1, dy: -1).contains(control.convert(control.bounds, to: root)), "\(control) is out of a \(height)-point sheet")
            }
            let preview = try XCTUnwrap(views(PDFView.self, in: root).first)
            XCTAssertGreaterThan(preview.frame.height, height - 150, "the preview takes the room there is")
        }
        try pressEscape(in: sheet)
    }

    func testATaskHasABoxAndNoBullet() async throws {
        let body = """
        <ul><li>Plain</li><li class="vditor-task"><input disabled="" type="checkbox"> Water</li>\
        <li class="vditor-task vditor-task--done"><input checked="" disabled="" type="checkbox"> Rake</li></ul>
        """
        let print = PrintLayoutHTMLDocument.wrap(body: body, title: "Tasks", settings: .default, script: "")
        let file = HTMLDocument.wrap(body: body, css: ThemeStore.shared.theme(id: "quartz").css, title: "Tasks")
        for page in [print, file] {
            let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
            web.loadHTMLString(page, baseURL: nil)
            var styles: String?
            for _ in 0..<500 where styles?.isEmpty ?? true {
                try await Task.sleep(for: .milliseconds(10))
                styles = try? await web.evaluateJavaScript("[...document.querySelectorAll('li')].map(li => getComputedStyle(li).listStyleType).join(' ')") as? String
            }
            XCTAssertEqual(styles, "disc none none")
        }
    }
}
