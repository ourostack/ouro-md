import Foundation
import XCTest
@testable import OuroMD

@MainActor
final class OuroMDTelemetryTests: XCTestCase {
    private var scratch: ScratchUserDefaults!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        scratch = ScratchUserDefaults(label: "OuroMDTelemetryTests")
        defaults = scratch.defaults
    }

    override func tearDown() {
        scratch.remove()
        defaults = nil
        scratch = nil
        super.tearDown()
    }

    func testConfigurationLoadsEmbeddedPostHogBundleValues() throws {
        let bundle = try makeBundle(
            postHogKey: "phc_test",
            postHogHost: "https://eu.i.posthog.com"
        )

        let config = OuroMDTelemetryConfiguration.load(
            bundle: bundle,
            environment: [:],
            defaults: defaults
        )

        XCTAssertEqual(config?.apiKey, "phc_test")
        XCTAssertEqual(config?.host.absoluteString, "https://eu.i.posthog.com")
        XCTAssertEqual(config?.captureURL.absoluteString, "https://eu.i.posthog.com/i/v0/e/")
    }

    func testConfigurationIgnoresStoredPostHogDefaults() {
        defaults.set("phc_test", forKey: "ouro.telemetry.posthogKey")
        defaults.set("https://eu.i.posthog.com", forKey: "ouro.telemetry.posthogHost")

        let config = OuroMDTelemetryConfiguration.load(
            bundle: Bundle(for: Self.self),
            environment: [:],
            defaults: defaults
        )

        XCTAssertNil(config)
    }

    func testConfigurationRejectsInvalidEmbeddedHost() throws {
        let bundle = try makeBundle(
            postHogKey: "phc_test",
            postHogHost: "not a url"
        )

        let config = OuroMDTelemetryConfiguration.load(
            bundle: bundle,
            environment: [:],
            defaults: defaults
        )

        XCTAssertNil(config)
    }

    func testConfigurationIgnoresAmbientPostHogKeyEnvironmentAndSupportsDisableFlag() throws {
        let ambientEnvironmentConfig = OuroMDTelemetryConfiguration.load(
            bundle: Bundle(for: Self.self),
            environment: [
                "OURO_MD_POSTHOG_KEY": "phc_ambient",
                "VITE_POSTHOG_KEY": "phc_spoonjoy",
                "VITE_POSTHOG_HOST": "https://eu.i.posthog.com",
            ],
            defaults: defaults
        )

        XCTAssertNil(ambientEnvironmentConfig)

        let bundle = try makeBundle(
            postHogKey: "phc_spoonjoy",
            postHogHost: nil
        )

        let disabled = OuroMDTelemetryConfiguration.load(
            bundle: bundle,
            environment: [
                "VITE_POSTHOG_DISABLED": "true",
            ],
            defaults: defaults
        )
        XCTAssertNil(disabled)

        XCTAssertFalse(OuroMDTelemetryConfiguration.truthy("definitely no"))
    }

    func testConfigurationIgnoresEmbeddedPostHogKeyForAppStoreChannel() throws {
        let bundle = try makeBundle(
            postHogKey: "phc_test",
            postHogHost: "https://us.i.posthog.com",
            distributionChannel: "app-store"
        )

        let config = OuroMDTelemetryConfiguration.load(
            bundle: bundle,
            environment: [:],
            defaults: defaults
        )

        XCTAssertNil(config)
    }

    func testConfiguredTelemetryIsOffByDefaultAndDoesNotSendOrPersistDistinctID() {
        let config = OuroMDTelemetryConfiguration(
            apiKey: "phc_test",
            host: URL(string: "https://us.i.posthog.com")!
        )
        var requests: [URLRequest] = []
        let telemetry = OuroMDTelemetry(
            defaults: defaults,
            configuration: config,
            sender: { requests.append($0) },
            now: { Date(timeIntervalSince1970: 0) }
        )

        XCTAssertTrue(telemetry.isConfigured)
        XCTAssertFalse(telemetry.isEnabled)

        telemetry.capture("ouro_md_app_launched")

        XCTAssertTrue(requests.isEmpty)
        XCTAssertNil(defaults.object(forKey: OuroMDTelemetry.enabledDefaultsKey))
        XCTAssertNil(defaults.object(forKey: OuroMDTelemetry.distinctIDDefaultsKey))
    }

    func testCaptureSendsAnonymousPostHogPayloadAfterOptIn() throws {
        let config = OuroMDTelemetryConfiguration(
            apiKey: "phc_test",
            host: URL(string: "https://us.i.posthog.com")!
        )
        var requests: [URLRequest] = []
        let telemetry = OuroMDTelemetry(
            defaults: defaults,
            configuration: config,
            sender: { requests.append($0) },
            now: { Date(timeIntervalSince1970: 0) }
        )

        telemetry.setEnabled(true)
        telemetry.capture("ouro_md_test_event", properties: ["answer": .int(42), "ok": .bool(true), "ratio": .double(0.5)])

        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].url?.absoluteString, "https://us.i.posthog.com/i/v0/e/")
        XCTAssertEqual(requests[0].httpMethod, "POST")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Content-Type"), "application/json")

        let body = try XCTUnwrap(requests[0].httpBody)
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        let properties = try XCTUnwrap(json["properties"] as? [String: Any])

        XCTAssertEqual(json["api_key"] as? String, "phc_test")
        XCTAssertEqual(json["event"] as? String, "ouro_md_test_event")
        XCTAssertTrue((json["distinct_id"] as? String)?.hasPrefix("ouro-md-") == true)
        XCTAssertEqual(json["timestamp"] as? String, "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(properties["$process_person_profile"] as? Bool, false)
        XCTAssertEqual(properties["app_name"] as? String, "Ouro MD")
        XCTAssertEqual(properties["answer"] as? Int, 42)
        XCTAssertEqual(properties["ok"] as? Bool, true)
        XCTAssertEqual(properties["ratio"] as? Double, 0.5)
    }

    func testCaptureReusesExistingDistinctID() throws {
        defaults.set("existing-install", forKey: OuroMDTelemetry.distinctIDDefaultsKey)
        let config = OuroMDTelemetryConfiguration(
            apiKey: "phc_test",
            host: URL(string: "https://us.i.posthog.com")!
        )
        var requests: [URLRequest] = []
        let telemetry = OuroMDTelemetry(
            defaults: defaults,
            configuration: config,
            sender: { requests.append($0) },
            now: { Date(timeIntervalSince1970: 0) }
        )

        telemetry.setEnabled(true)
        telemetry.capture("ouro_md_test_event")

        let body = try XCTUnwrap(requests.first?.httpBody)
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        XCTAssertEqual(json["distinct_id"] as? String, "existing-install")
    }

    func testCaptureCanUseDefaultClockWithInjectedSender() {
        let config = OuroMDTelemetryConfiguration(
            apiKey: "phc_test",
            host: URL(string: "https://us.i.posthog.com")!
        )
        var requests: [URLRequest] = []
        let telemetry = OuroMDTelemetry(
            defaults: defaults,
            configuration: config,
            sender: { requests.append($0) }
        )

        telemetry.setEnabled(true)
        telemetry.capture("ouro_md_test_event")

        XCTAssertEqual(requests.count, 1)
    }

    func testUnconfiguredTelemetryStaysDisabledEvenIfOptedIn() {
        defaults.set(true, forKey: OuroMDTelemetry.enabledDefaultsKey)
        var requests: [URLRequest] = []
        let telemetry = OuroMDTelemetry(
            defaults: defaults,
            configuration: nil,
            sender: { requests.append($0) }
        )

        XCTAssertFalse(telemetry.isConfigured)
        XCTAssertFalse(telemetry.isEnabled)

        telemetry.setEnabled(true)
        telemetry.capture("ouro_md_test_event")

        XCTAssertFalse(telemetry.isEnabled)
        XCTAssertTrue(requests.isEmpty)
    }

    func testOptInEnablesCapturePersistsAndCanBeTurnedOff() {
        let config = OuroMDTelemetryConfiguration(
            apiKey: "phc_test",
            host: URL(string: "https://us.i.posthog.com")!
        )
        var requests: [URLRequest] = []
        let telemetry = OuroMDTelemetry(
            defaults: defaults,
            configuration: config,
            sender: { requests.append($0) }
        )

        XCTAssertFalse(telemetry.isEnabled)
        telemetry.capture("ouro_md_before_opt_in")
        XCTAssertTrue(requests.isEmpty)

        telemetry.setEnabled(true)
        XCTAssertTrue(telemetry.isEnabled)
        XCTAssertEqual(defaults.object(forKey: OuroMDTelemetry.enabledDefaultsKey) as? Bool, true)
        telemetry.capture("ouro_md_after_opt_in")
        XCTAssertEqual(requests.count, 1)

        let restoredOptIn = OuroMDTelemetry(
            defaults: defaults,
            configuration: config,
            sender: { requests.append($0) }
        )
        XCTAssertTrue(restoredOptIn.isEnabled)

        restoredOptIn.setEnabled(false)
        XCTAssertFalse(restoredOptIn.isEnabled)
        XCTAssertEqual(defaults.object(forKey: OuroMDTelemetry.enabledDefaultsKey) as? Bool, false)
        restoredOptIn.capture("ouro_md_after_opt_out")
        XCTAssertEqual(requests.count, 1)

        let restoredOptOut = OuroMDTelemetry(
            defaults: defaults,
            configuration: config,
            sender: { requests.append($0) }
        )
        XCTAssertFalse(restoredOptOut.isEnabled)
    }

    private func makeBundle(
        postHogKey: String,
        postHogHost: String?,
        distributionChannel: String? = nil
    ) throws -> Bundle {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OuroMDTelemetry-\(UUID().uuidString).bundle")
        let contents = root.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var plist: [String: Any] = [
            "CFBundleIdentifier": "bot.ouro.md.tests",
            "CFBundleExecutable": "",
            "OuroMDPostHogKey": postHogKey,
        ]
        if let postHogHost {
            plist["OuroMDPostHogHost"] = postHogHost
        }
        if let distributionChannel {
            plist[OuroMDDistribution.infoDictionaryKey] = distributionChannel
        }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
        return try XCTUnwrap(Bundle(url: root))
    }
}
