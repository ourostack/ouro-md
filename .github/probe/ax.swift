// ax windows PID | ax press PID NAME | ax click X Y
import AppKit
import ApplicationServices
// Clicks carry no modifier keys: without this, a Shift or Control from the last key press sticks to the click.
func tap(_ t: CGEventType, _ q: CGPoint, _ b: CGMouseButton = .left) { let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: q, mouseButton: b)!; e.flags = []; e.post(tap: .cghidEventTap); usleep(60000) }
let a = CommandLine.arguments
func attr(_ e: AXUIElement, _ n: String) -> Any? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil }
func text(_ e: AXUIElement) -> [String] { ["AXTitle", "AXDescription", "AXValue"].compactMap { attr(e, $0) as? String }.filter { !$0.isEmpty } }
func walk(_ e: AXUIElement, _ depth: Int, _ visit: (AXUIElement, Int) -> Bool) -> Bool {
  if visit(e, depth) { return true }
  if depth > 25 || (attr(e, "AXRole") as? String) == "AXWebArea" { return false }
  for c in (attr(e, "AXChildren") as? [AXUIElement]) ?? [] where walk(c, depth + 1, visit) { return true }
  return false
}
if a[1] == "rightclick" { let q = CGPoint(x: Double(a[2])!, y: Double(a[3])!); tap(.rightMouseDown, q, .right); tap(.rightMouseUp, q, .right); exit(0) }
if a[1] == "click" {
  let p = CGPoint(x: Double(a[2])!, y: Double(a[3])!)
  for t in [CGEventType.leftMouseDown, .leftMouseUp] {
    tap(t, p)
  }
  exit(0)
}
guard let p = pid_t(a[2]) else { print("    the app is not running"); exit(1) }
let app = AXUIElementCreateApplication(p)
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
if a[1] == "clickside" || a[1] == "hasside" { // clicks the first text outside the page that contains NAME
  for w in windows {
    var at: CGPoint?
    _ = walk(w, 0) { e, _ in
      guard text(e).contains(where: { $0.contains(a[3]) }), ["AXStaticText", "AXButton", "AXRow", "AXCell"].contains(attr(e, "AXRole") as? String ?? ""), let pv = attr(e, "AXPosition"), let sv = attr(e, "AXSize") else { return false }
      var p = CGPoint.zero, z = CGSize.zero
      AXValueGetValue(pv as! AXValue, .cgPoint, &p); AXValueGetValue(sv as! AXValue, .cgSize, &z)
      at = CGPoint(x: p.x + min(z.width / 2, 60), y: p.y + z.height / 2); return true
    }
    if at != nil, a[1] == "hasside" { exit(0) }
    if let at { for t in [CGEventType.leftMouseDown, .leftMouseUp] { tap(t, at) }
      print("    clicked \(a[3]) at \(at)"); exit(0) }
  }
  print("    no \(a[3]) outside the page"); exit(1)
}
if a[1] == "clicktext" { // clicks the page text that contains NAME, in the main window
  func find(_ e: AXUIElement, _ web: Bool, _ d: Int) -> CGPoint? {
    let r = attr(e, "AXRole") as? String ?? ""
    if web, r == "AXStaticText", let v = attr(e, "AXValue") as? String, v.contains(a[3]) {
      var p = CGPoint.zero, z = CGSize.zero
      AXValueGetValue(attr(e, "AXPosition") as! AXValue, .cgPoint, &p); AXValueGetValue(attr(e, "AXSize") as! AXValue, .cgSize, &z)
      return CGPoint(x: p.x + z.width / 2, y: p.y + z.height / 2)
    }
    if d < 40 { for c in (attr(e, "AXChildren") as? [AXUIElement]) ?? [] { if let f = find(c, web || r == "AXWebArea", d + 1) { return f } } }
    return nil
  }
  for w in windows where (attr(w, "AXMain") as? Bool) == true {
    if let at = find(w, false, 0) {
      for t in [CGEventType.leftMouseDown, .leftMouseUp] { tap(t, at) }
      exit(0)
    }
  }
  print("    no page text \(a[3])"); exit(1)
}
if a[1] == "webnames" { // every named thing in the page that isn't plain text, and every element named like the row of buttons
  var seen: [String: Int] = [:], hits: [String] = []
  func go(_ e: AXUIElement, _ web: Bool, _ d: Int) {
    let r = attr(e, "AXRole") as? String ?? ""
    let t = (text(e) + [attr(e, "AXHelp") as? String ?? ""]).joined(separator: " ")
    if web {
      seen[r, default: 0] += 1
      if ["desktop", "tablet", "wechat", "zhihu"].contains(where: { t.lowercased().contains($0) }) { hits.append("\(r) \(t.prefix(60))") }
    }
    if d < 40 { for c in (attr(e, "AXChildren") as? [AXUIElement]) ?? [] { go(c, web || r == "AXWebArea", d + 1) } }
  }
  for w in windows { go(w, false, 0) }
  print("    button names in the page: \(hits.isEmpty ? "none" : hits.joined(separator: " | "))")
  print("    page elements: \(seen.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
  exit(0)
}
if a[1] == "at" { // x y of the point after PREFIX in the first page text that contains TEXT, right of MIN_X if given
  func far(_ e: AXUIElement) -> Bool { var p = CGPoint.zero; AXValueGetValue(attr(e, "AXPosition") as! AXValue, .cgPoint, &p); return a.count < 6 || p.x >= Double(a[5])! }
  func find(_ e: AXUIElement, _ web: Bool, _ d: Int) -> CGPoint? {
    let r = attr(e, "AXRole") as? String ?? ""
    if web, r == "AXStaticText", let v = attr(e, "AXValue") as? String, v.contains(a[3]), far(e) {
      var p = CGPoint.zero, z = CGSize.zero
      AXValueGetValue(attr(e, "AXPosition") as! AXValue, .cgPoint, &p); AXValueGetValue(attr(e, "AXSize") as! AXValue, .cgSize, &z)
      // The middle of PREFIX's last letter, where TEXT really is in this run.
      let lead = String(v[..<v.range(of: a[3])!.lowerBound]) + a[4], i = (lead as NSString).length - 1
      var cf = CFRange(location: i, length: 1), out: CFTypeRef?, box = CGRect.zero
      if AXUIElementCopyParameterizedAttributeValue(e, "AXBoundsForRange" as CFString, AXValueCreate(.cfRange, &cf)!, &out) == .success, let out {
        AXValueGetValue(out as! AXValue, .cgRect, &box)
        if box.width > 1, box.width < 40, CGRect(origin: p, size: z).insetBy(dx: -4, dy: -6).contains(box) { return CGPoint(x: box.midX, y: box.midY) }
      }
      if z.height > 40 { FileHandle.standardError.write("    AIM IS A GUESS: the text wraps\n".data(using: .utf8)!) }
      func w(_ s: String) -> CGFloat { NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 16)]).size().width }
      return CGPoint(x: p.x + z.width * (w(String(lead.dropLast())) + w(lead)) / 2 / w(v), y: p.y + z.height / 2)
    }
    if d < 40 { for c in (attr(e, "AXChildren") as? [AXUIElement]) ?? [] { if let f = find(c, web || r == "AXWebArea", d + 1) { return f } } }
    return nil
  }
  for w in windows { if let q = find(w, false, 0) { print("\(q.x) \(q.y)"); exit(0) } }
  exit(1)
}
if a[1] == "sel" { // the selected text, as the page itself reports it
  func go(_ e: AXUIElement, _ d: Int) -> String? {
    if (attr(e, "AXRole") as? String) == "AXWebArea", let r = attr(e, "AXSelectedTextMarkerRange") {
      var out: CFTypeRef?
      AXUIElementCopyParameterizedAttributeValue(e, "AXStringForTextMarkerRange" as CFString, r as CFTypeRef, &out)
      return out as? String ?? ""
    }
    if d < 40 { for c in (attr(e, "AXChildren") as? [AXUIElement]) ?? [] { if let f = go(c, d + 1) { return f } } }
    return nil
  }
  for w in windows { if let s = go(w, 0) { print(s, terminator: ""); exit(0) } }
  exit(1)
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
