import Combine
import OuroMDCore
import Foundation
import PostHogKit

typealias OuroMDTelemetryValue = EventValue

struct OuroMDTelemetryConfiguration: Equatable, Sendable {
    static let defaultHost = "https://us.i.posthog.com"

    var apiKey: String
    var host: URL

    static func load(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> OuroMDTelemetryConfiguration? {
        if truthy(environment["OURO_MD_TELEMETRY_DISABLED"])
            || truthy(environment["VITE_POSTHOG_DISABLED"]) {
            return nil
        }

        if OuroMDDistribution.channel(infoDictionary: bundle.infoDictionary) == .appStore {
            return nil
        }

        _ = defaults

        let apiKey = firstNonEmpty(
            bundle.object(forInfoDictionaryKey: "OuroMDPostHogKey") as? String
        )
        guard let apiKey else { return nil }

        let hostValue = firstNonEmpty(
            bundle.object(forInfoDictionaryKey: "OuroMDPostHogHost") as? String,
            defaultHost
        ) ?? defaultHost
        guard let host = URL(string: hostValue), host.scheme != nil, host.host != nil else {
            return nil
        }

        return OuroMDTelemetryConfiguration(apiKey: apiKey, host: host)
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    static func truthy(_ value: String?) -> Bool {
        guard let value else { return false }
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes", "on":
            return true
        default:
            return false
        }
    }
}

@MainActor
final class OuroMDTelemetry: ObservableObject {
    static let shared = OuroMDTelemetry()
    static let enabledDefaultsKey = "ouro.telemetry.enabled"
    nonisolated static let distinctIDDefaultsKey = "ouro.telemetry.distinctID"
    static let defaultEnabled = false

    @Published private(set) var isConfigured: Bool
    @Published private(set) var isEnabled: Bool

    private let defaults: UserDefaults
    private let posthog: PostHogSender

    init(
        defaults: UserDefaults = .standard,
        configuration: OuroMDTelemetryConfiguration? = OuroMDTelemetryConfiguration.load(),
        sender: @escaping (URLRequest) -> Void = PostHogSender.sendInBackground
    ) {
        self.defaults = defaults
        self.isConfigured = configuration != nil
        self.isEnabled = configuration != nil
            && (defaults.object(forKey: Self.enabledDefaultsKey) as? Bool ?? Self.defaultEnabled)
        // Only `capture` sends, on the main actor.
        nonisolated(unsafe) let sender = sender
        nonisolated(unsafe) let defaults = defaults
        posthog = PostHogSender(
            key: configuration?.apiKey,
            host: configuration?.host ?? PostHogSender.defaultHost,
            who: { Self.distinctID(in: defaults) },
            about: { Self.standardProperties() },
            transport: { request in
                var request = request
                request.setValue(OuroMDRelease.userAgent, forHTTPHeaderField: "User-Agent")
                sender(request)
            }
        )
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.enabledDefaultsKey)
        isEnabled = enabled && isConfigured
    }

    func capture(_ event: String, properties: [String: OuroMDTelemetryValue] = [:]) {
        guard isEnabled else { return }
        posthog.send(event, properties)
    }

    private nonisolated static func distinctID(in defaults: UserDefaults) -> String {
        if let existing = defaults.string(forKey: distinctIDDefaultsKey),
           !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return existing
        }
        let generated = "ouro-md-\(UUID().uuidString.lowercased())"
        defaults.set(generated, forKey: distinctIDDefaultsKey)
        return generated
    }

    private nonisolated static func standardProperties() -> [String: OuroMDTelemetryValue] {
        [
            "$lib": .string("ouro-md-swift"),
            "app_name": .string(OuroMDRelease.appName),
            "app_version": .string(OuroMDRelease.version),
            "bundle_id": .string(OuroMDRelease.bundleIdentifier),
            "os_version": .string(ProcessInfo.processInfo.operatingSystemVersionString),
            "architecture": .string(architecture),
        ]
    }

    private nonisolated static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }
}
