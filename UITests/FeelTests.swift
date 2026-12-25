import OuroFeel
import XCTest

/// Ouro Feel on the built app: the page stays put sideways, and the header floats over it without hiding its end.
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
        let result = feel.viewportHolds(poses: [.current])
        print("PROBE \(result.text)")
        feel.expect(result)
    }

    func testTheHeaderFloatsOverThePageAndClearsItsEnd() {
        let feel = feel()
        let result = feel.chromeFloats(["File status"], poses: [.current])
        print("PROBE \(result.text)\n\(app.toolbars.firstMatch.debugDescription)")
        feel.expect(result)
    }
}
