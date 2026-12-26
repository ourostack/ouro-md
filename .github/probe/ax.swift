// ax windows PID | ax press PID NAME | ax click X Y
import AppKit
import ApplicationServices
let a = CommandLine.arguments
func attr(_ e: AXUIElement, _ n: String) -> Any? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil }
func text(_ e: AXUIElement) -> [String] { ["AXTitle", "AXDescription", "AXValue"].compactMap { attr(e, $0) as? String }.filter { !$0.isEmpty } }
func walk(_ e: AXUIElement, _ depth: Int, _ visit: (AXUIElement, Int) -> Bool) -> Bool {
  if visit(e, depth) { return true }
  if depth > 25 || (attr(e, "AXRole") as? String) == "AXWebArea" { return false }
  for c in (attr(e, "AXChildren") as? [AXUIElement]) ?? [] where walk(c, depth + 1, visit) { return true }
  return false
}
if a[1] == "click" {
  let p = CGPoint(x: Double(a[2])!, y: Double(a[3])!)
  for t in [CGEventType.leftMouseDown, .leftMouseUp] {
    CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap); usleep(60000)
  }
  exit(0)
}
let app = AXUIElementCreateApplication(pid_t(a[2])!)
let windows = (attr(app, "AXWindows") as? [AXUIElement]) ?? []
if a[1] == "windows" {
  print("    trusted \(AXIsProcessTrusted()), \(windows.count) window(s)")
  for w in windows {
    print("    - window \(text(w)) \(attr(w, "AXSubrole") ?? "") main=\(attr(w, "AXMain") ?? "")")
    _ = walk(w, 0) { e, d in
      let r = attr(e, "AXRole") as? String ?? ""
      if d > 0, ["AXButton", "AXStaticText", "AXSheet"].contains(r), !text(e).isEmpty { print("        \(r) \(text(e))") }
      return false
    }
  }
  exit(0)
}
if a[1] == "page" {
  func all(_ e: AXUIElement, _ inWeb: Bool, _ d: Int, _ out: inout [String]) {
    let r = attr(e, "AXRole") as? String ?? ""
    if inWeb, r == "AXStaticText", let v = attr(e, "AXValue") as? String { out.append(v) }
    if d < 40 { for c in (attr(e, "AXChildren") as? [AXUIElement]) ?? [] { all(c, inWeb || r == "AXWebArea", d + 1, &out) } }
  }
  for w in windows { var o: [String] = []; all(w, false, 0, &o); print("    page: \(o.joined(separator: " / "))") }
  exit(0)
}
for w in windows {
  if walk(w, 0, { e, _ in
    guard (attr(e, "AXRole") as? String) == "AXButton", text(e).contains(a[3]) else { return false }
    print("    pressed \(a[3]): \(AXUIElementPerformAction(e, kAXPressAction as CFString) == .success)"); return true
  }) { exit(0) }
}
print("    no button \(a[3])"); exit(1)
