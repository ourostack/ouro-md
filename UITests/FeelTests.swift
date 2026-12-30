import OuroFeel
import XCTest

/// Ouro Feel on the built app: the page stays put sideways, the header floats over it without hiding its end, and every
/// main screen passes `look()`, every check Feel can make by looking, so one it gains later runs here once the app takes it.
/// A new main screen needs a test here.
/// scripts/run-feel-checks.sh says which app and which document.
@MainActor
final class FeelTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        let bundle = try XCTUnwrap(environment["OURO_FEEL_APP"], "run this through scripts/run-feel-checks.sh")
        let document = try XCTUnwrap(environment["OURO_FEEL_DOCUMENT"], "run this through scripts/run-feel-checks.sh")
        app = XCUIApplication(url: URL(fileURLWithPath: bundle))
        // The app opens the first argument that isn't a flag, so the document goes first.
        app.launchArguments = [document]
        app.launchEnvironment["OURO_MD_TELEMETRY_DISABLED"] = "1"
        app.launch()
    }

    override func tearDown() async throws { app?.terminate() }

    /// The page is on screen once its own first heading is.
    private func feel() -> OuroFeel {
        OuroFeel(app, ready: { $0.webViews.staticTexts["The first line of the page"].exists })
    }

    func testThePageHoldsStillSideways() {
        let feel = feel()
        feel.expect(feel.viewportHolds(poses: [.current]))
    }

    func testTheHeaderFloatsOverThePageAndClearsItsEnd() {
        let feel = feel()
        feel.expect(feel.chromeFloats(["File Status"], poses: [.current]))
    }

    func testTheDocument() {
        look(feel(), "document", sign: heading)
    }

    /// The source and its preview, side by side, so the page's words are there twice.
    func testSourceCodeMode() {
        choose("View", "Source Code Mode")
        // A heading's value is its level, a number, and BEGINSWITH throws on one.
        let words = app.webViews.staticTexts.matching(NSPredicate { element, _ in
            ((element as? NSObject)?.value(forKey: "value") as? String)?.hasPrefix("Paragraph 1 says") == true
        })
        look(feel(), "source code mode", sign: words.element(boundBy: 1))
    }

    /// Export > PDF… opens the same sheet.
    func testPrintLayout() {
        choose("File", "Print…")
        let ready = app.buttons.matching(NSPredicate(format: "title == 'Continue to Print' AND enabled == true")).firstMatch
        look(feel(), "print layout", sign: ready)
    }

    func testTheOutline() {
        choose("View", "Outline")
        look(feel(), "outline", sign: app.radioButtons["Outline"])
    }

    func testTheFiles() {
        choose("View", "File Tree")
        look(feel(), "files", sign: app.radioButtons["Files"])
    }

    func testSearchResults() {
        choose("View", "Search")
        let field = app.textFields["Search text in folder"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the search panel never opened")
        field.click()
        field.typeText("harbour\r")
        look(feel(), "search", sign: app.descendants(matching: .any)["Open A long page.md at line 3"].firstMatch)
    }

    func testTheCommandPalette() {
        choose("Edit", "Command Palette…")
        look(feel(), "command palette", sign: app.buttons["Close command palette"])
    }

    func testFindAndReplace() {
        choose("Edit", "Find", "Find…")
        let toggle = app.descendants(matching: .any)["Toggle Replace"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "the find bar never opened")
        toggle.click()
        look(feel(), "find and replace", sign: app.textFields["Replace"])
    }

    func testSettings() { lookAlone("Ouro MD", "Settings…", window: "Preferences") }
    func testKeyboardShortcuts() { lookAlone("Help", "Keyboard Shortcuts…", window: "Keyboard Shortcuts") }
    func testAbout() { lookAlone("Ouro MD", "About Ouro MD", window: "About Ouro MD") }

    private var heading: XCUIElement { app.webViews.staticTexts["The first line of the page"].firstMatch }

    private func choose(_ menu: String, _ items: String...) {
        XCTAssertTrue(heading.waitForExistence(timeout: 30), "the page never opened")
        let menu = app.menuBars.menuBarItems[menu]
        menu.click()
        for item in items { menu.menuItems[item].firstMatch.click() }
    }

    /// Feel reads every window the app has open, so a window of its own is looked at with the document closed.
    private func lookAlone(_ menu: String, _ item: String, window title: String) {
        choose(menu, item)
        let window = app.windows[title]
        XCTAssertTrue(window.waitForExistence(timeout: 10), "\(title) never opened")
        // The close button by its place: XCUITest found none in the document's window while another was in front.
        let document = app.windows["A long page.md"]
        document.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 26, dy: 26)).click()
        XCTAssertTrue(document.waitForNonExistence(timeout: 10), "the document never closed")
        look(OuroFeel(app), title, sign: window)
    }

    /// Every check `look()` makes, with a picture of the screen it judged. One failure never hides the next.
    private func look(_ feel: OuroFeel, _ screen: String, sign: XCUIElement, line: UInt = #line) {
        XCTAssertTrue(sign.waitForExistence(timeout: 30), "\(screen) never opened", line: line)
        // A panel slides in, and a page draws after its words are there.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let picture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        picture.name = "\(screen).png"
        picture.lifetime = .keepAlways
        add(picture)
        print("LOOK: \(screen)")
        print(app.debugDescription)
        continueAfterFailure = true
        feel.expect(feel.look(), line: line)
        continueAfterFailure = false
    }
}
