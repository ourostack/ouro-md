import Foundation

/// AppKit fades a window's header after its appearance changes, and the page inside it can't see that fade, so frames
/// drawn by the page don't show that the header has finished. Reads colours until two readings in a row agree and `ready`
/// accepts them. Returns false when that never happens in time.
@MainActor
func waitForSteadyColors(within seconds: TimeInterval = 15, _ read: () throws -> [Double],
                         ready: ([Double]) -> Bool) async throws -> Bool {
    let deadline = ProcessInfo.processInfo.systemUptime + seconds
    var last: [Double]?
    repeat {
        let now = try read()
        if let last, ready(now), zip(last, now).allSatisfy({ abs($0 - $1) < 0.5 }) { return true }
        last = now
        try await Task.sleep(for: .milliseconds(250))
    } while ProcessInfo.processInfo.systemUptime < deadline
    return false
}

func headerColorsMatch(_ rgb: [Double], darkTheme: Bool) -> Bool {
    rgb.allSatisfy { darkTheme ? $0 < 100 : $0 > 200 }
}
