import AppKit
import ApplicationServices
import WebKit
import OuroHX
import XCTest
@testable import OuroMD

@MainActor
final class NativeAccessibilityPreferenceTests: XCTestCase {
    func testHostedNativePreferencesAndAccessibilityExposure() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["GITHUB_ACTIONS"] == "true" && env["OURO_ACCESSIBILITY_PROOF"] == "1",
                          "never change preferences or present windows on the operator's Mac")
        let output = URL(fileURLWithPath: env["OURO_ACCESSIBILITY_OUTPUT"] ?? ".build/accessibility-proof")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let expectedMotion = env["OURO_EXPECT_REDUCE_MOTION"] == "1"
        let expectedTransparency = env["OURO_EXPECT_REDUCE_TRANSPARENCY"] == "1"
        let workspace = NSWorkspace.shared
        var evidence: [String: Any] = [
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "expectedMotion": expectedMotion, "expectedTransparency": expectedTransparency,
            "nativeMotion": workspace.accessibilityDisplayShouldReduceMotion,
            "nativeTransparency": workspace.accessibilityDisplayShouldReduceTransparency,
            "voiceOverTraversal": "not exercised; AX exposure is not VoiceOver traversal"
        ]
        defer {
            try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("accessibility.json"))
        }
        let propagated = workspace.accessibilityDisplayShouldReduceMotion == expectedMotion
            && workspace.accessibilityDisplayShouldReduceTransparency == expectedTransparency
        evidence["preferencesPropagated"] = propagated
        try XCTSkipUnless(propagated, "hosted preference write did not reach NSWorkspace; no qualification claimed")
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.finishLaunching()
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/Harbor field notes.md")
        let controller = DocumentWindowController(filePath: fixture.path, selfTest: false, useAutosave: false)
        controller.model.autoSaveEnabled = false
        defer { controller.model.teardown(); controller.window.delegate = nil; controller.window.close() }
        controller.revealSidebar(mode: .outline)
        controller.show(cascadeFrom: nil)
        func findWeb(_ view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            return view.subviews.lazy.compactMap { findWeb($0) }.first
        }
        var web: WKWebView?
        for _ in 0..<200 {
            NSApp.updateWindows()
            if controller.model.isReady, let content = controller.window.contentView {
                web = findWeb(content)
                if web != nil { break }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let editor = try XCTUnwrap(web)
        var reducedMotion: Bool?
        for _ in 0..<100 {
            reducedMotion = try await editor.evaluateJavaScript("matchMedia('(prefers-reduced-motion: reduce)').matches") as? Bool
            if reducedMotion == expectedMotion { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(reducedMotion, expectedMotion, "timed out waiting for WebKit's native reduced-motion preference")
        evidence["webReducedMotion"] = reducedMotion ?? false
        XCTAssertEqual(reducedMotion, expectedMotion, "the real WebKit media query must follow the native preference")
        let bodyText = try await editor.evaluateJavaScript("document.body.textContent.includes('A thoughtful first visit')") as? Bool
        XCTAssertEqual(bodyText, true)
        _ = try await editor.evaluateJavaScript("""
        (() => {
          const root = document.querySelector('.vditor-ir .vditor-reset');
          root.focus();
          const range = document.createRange();
          range.selectNodeContents(root.querySelector('p')); range.collapse(false);
          getSelection().removeAllRanges(); getSelection().addRange(range);
        })()
        """)
        // The page samples its own glow: a busy app can leave more than a whole glow between two questions from here.
        _ = try await editor.evaluateJavaScript("""
        (() => {
          const samples = window.__ouroGlowSamples = [], start = performance.now();
          window.__ouroGlowEnded = false;
          let shown = false;
          const timer = setInterval(() => {
            const level = Number(getComputedStyle(document.documentElement).getPropertyValue('--ouro-flash'));
            samples.push({time: (performance.now() - start) / 1000, level});
            shown = shown || level > 0;
            if (shown && level === 0) { clearInterval(timer); window.__ouroGlowEnded = true; }
          }, 40);
        })()
        """)
        controller.window.makeFirstResponder(editor)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(" Leave room for discovery.", forType: .string)
        XCTAssertTrue(NSApplication.shared.sendAction(#selector(NSText.paste(_:)), to: editor, from: nil))
        let start = ProcessInfo.processInfo.systemUptime
        // The glow starts when WebKit has processed the paste and any scroll has settled, which a slow runner can delay;
        // the loop ends on the glow's own state (seen, then back to 0), and this bound only stops a glow that never ends.
        while ProcessInfo.processInfo.systemUptime - start < 30 {
            pump()
            try await Task.sleep(for: .milliseconds(40))
            if try await editor.evaluateJavaScript("window.__ouroGlowEnded") as? Bool == true { break }
        }
        let glowSamples = try await editor.evaluateJavaScript("window.__ouroGlowSamples") as? [[String: Any]] ?? []
        let timing = try await editor.evaluateJavaScript("window.__ouroLastChangeFlash && window.__ouroLastChangeFlash.timing") as? [String: Any]
        evidence["nativePasteGlowSamples"] = glowSamples
        evidence["nativePasteGlowTiming"] = timing ?? [:]
        XCTAssertEqual(timing?["hold"] as? Int, expectedMotion ? 900 : 0)
        // Reduce Motion holds the glow, then crossfades it out over Ouro HX's reduced-motion crossfade.
        let crossfadeMs = Int((OuroMotion.reducedMotionCrossfade * 1000).rounded())
        XCTAssertEqual(timing?["fade"] as? Int, expectedMotion ? crossfadeMs : 1100)
        let positiveLevels = glowSamples.compactMap { $0["level"] as? Double }.filter { $0 > 0 }
        XCTAssertFalse(positiveLevels.isEmpty, "real native Paste must produce visible feedback after WebKit processes it")
        let timed = glowSamples.compactMap { sample -> (time: Double, level: Double)? in
            guard let time = sample["time"] as? Double, let level = sample["level"] as? Double else { return nil }
            return (time, level)
        }
        if expectedMotion {
            // Held at full strength for most of the 900 ms hold, then gone within the crossfade; both are measured through
            // samples, so each allows for how late the slowest sample came.
            let slack = max(0.4, zip(timed, timed.dropFirst()).map { $1.time - $0.time }.max() ?? 0)
            let firstShown = timed.first { $0.level > 0 }?.time
            let firstFading = timed.first { $0.level > 0 && $0.level < 0.99 }?.time
            let firstGone = timed.first { $0.time > (firstShown ?? .infinity) && $0.level == 0 }?.time
            XCTAssertNotNil(firstShown)
            if let firstShown, let firstGone {
                XCTAssertGreaterThanOrEqual((firstFading ?? firstGone) - firstShown, 0.9 - slack,
                                            "Reduce Motion holds the feedback at full strength before it crossfades")
                XCTAssertLessThanOrEqual(firstGone - (firstFading ?? firstGone), Double(crossfadeMs) / 1000 + slack,
                                         "Reduce Motion clears the feedback with the reduced-motion crossfade, not a long fade")
            }
        } else {
            XCTAssertGreaterThan((positiveLevels.max() ?? 0) - (positiveLevels.min() ?? 0), 0.03,
                                 "actual non-reduced feedback must fade after it begins, not relative to action dispatch")
        }
        XCTAssertEqual(glowSamples.last?["level"] as? Double ?? -1, 0, accuracy: 0.01)

        // Traverse accessibilityChildren only, never ordinary subviews or labels.
        var nodes: [[String: String]] = []
        var seen = Set<ObjectIdentifier>()
        func visit(_ object: Any, depth: Int) {
            guard depth < 30, let reference = object as AnyObject? else { return }
            guard seen.insert(ObjectIdentifier(reference)).inserted else { return }
            let role = reference.accessibilityRole?()?.rawValue ?? ""
            let label = reference.accessibilityLabel?() ?? ""
            let title = reference.accessibilityTitle?() ?? ""
            let value: String
            if let object = reference as? NSObject, object.responds(to: #selector(NSAccessibilityProtocol.accessibilityValue)) {
                value = object.perform(#selector(NSAccessibilityProtocol.accessibilityValue))?.takeUnretainedValue() as? String ?? ""
            } else { value = "" }
            nodes.append(["role": role, "label": label, "title": title, "value": value])
            for child in reference.accessibilityChildren?() ?? [] { visit(child, depth: depth + 1) }
        }
        visit(controller.window, depth: 0)
        evidence["nativeAXNodes"] = nodes
        let strings = nodes.flatMap { [$0["label"] ?? "", $0["title"] ?? "", $0["value"] ?? ""] }
        XCTAssertTrue(strings.contains { $0.contains("Sidebar") },
                      "the app's real sidebar control must be exposed, not just traffic lights")
        XCTAssertTrue(strings.contains { $0.contains("File Status") },
                      "the app-specific file-status control must be exposed, not just traffic lights")
        evidence["swiftUIOutlineAXExposed"] = strings.contains { $0.contains("Filter outline") }
        let editorExposed = nodes.contains { $0["role"] == "AXWebArea" }
            && strings.contains { $0.contains("thoughtful first visit") }
        evidence["editorContentAXExposed"] = editorExposed
        evidence["editorAXVerdict"] = editorExposed ? "exposed in native AX hierarchy" : "not established by in-process hierarchy; not qualified"
        let application = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        var windows: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windows)
        evidence["crossProcessAXStatus"] = status.rawValue
        evidence["crossProcessAXTrusted"] = AXIsProcessTrusted()
        evidence["crossProcessAXWindowCount"] = (windows as? [Any])?.count ?? 0
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", "\(controller.window.windowNumber)",
                             output.appendingPathComponent("preference-window.png").path]
        try capture.run()
        capture.waitUntilExit()
        XCTAssertEqual(capture.terminationStatus, 0)
        var notifications = 0
        let observer = workspace.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { notifications += 1 } }
        func setPreference(_ key: String, _ value: Bool) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
            process.arguments = ["write", "com.apple.universalaccess", key, "-bool", value ? "true" : "false"]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw NSError(domain: "AccessibilityPreferences", code: 1) }
        }
        defer {
            workspace.notificationCenter.removeObserver(observer)
            try? setPreference("reduceMotion", expectedMotion)
            try? setPreference("reduceTransparency", expectedTransparency)
        }
        try setPreference("reduceMotion", !expectedMotion)
        try setPreference("reduceTransparency", !expectedTransparency)
        for _ in 0..<50 {
            pump()
            if workspace.accessibilityDisplayShouldReduceMotion == !expectedMotion
                && workspace.accessibilityDisplayShouldReduceTransparency == !expectedTransparency { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let livePropagated = workspace.accessibilityDisplayShouldReduceMotion == !expectedMotion
            && workspace.accessibilityDisplayShouldReduceTransparency == !expectedTransparency
        evidence["liveTogglePropagated"] = livePropagated
        evidence["liveDisplayChangeNotifications"] = notifications
        evidence["liveNativeMotion"] = workspace.accessibilityDisplayShouldReduceMotion
        evidence["liveNativeTransparency"] = workspace.accessibilityDisplayShouldReduceTransparency
        if livePropagated {
            for _ in 0..<50 {
                pump()
                if try await editor.evaluateJavaScript("matchMedia('(prefers-reduced-motion: reduce)').matches") as? Bool == !expectedMotion { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let liveQuery = try await editor.evaluateJavaScript("matchMedia('(prefers-reduced-motion: reduce)').matches") as? Bool
            evidence["liveWebReducedMotion"] = liveQuery ?? false
            XCTAssertEqual(liveQuery, !expectedMotion, "actual WebKit must track the live OS toggle")
            let liveCapture = Process()
            liveCapture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            liveCapture.arguments = ["-x", "-o", "-l", "\(controller.window.windowNumber)",
                                     output.appendingPathComponent("live-toggled-window.png").path]
            try liveCapture.run()
            liveCapture.waitUntilExit()
            XCTAssertEqual(liveCapture.terminationStatus, 0)
        }
        evidence["verdict"] = "native preference propagation, WK media query and app-specific native controls checked; editor AX availability separately reported; not VoiceOver traversal"
    }

    private func pump() {
        for _ in 0..<3 {
            if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.005),
                                          inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            NSApp.updateWindows()
        }
    }
}
