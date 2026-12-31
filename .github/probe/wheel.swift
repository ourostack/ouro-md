// wheel X Y PIXELS_PER_TICK TICKS : moves the pointer there and turns the wheel, a tick every 30 ms.
import AppKit
let a = CommandLine.arguments.dropFirst().map { Double($0)! }
let at = CGPoint(x: a[0], y: a[1])
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
usleep(150000)
for _ in 0..<Int(a[3]) {
  let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(a[2]), wheel2: 0, wheel3: 0)
  e?.location = at; e?.post(tap: .cghidEventTap); usleep(30000)
}
