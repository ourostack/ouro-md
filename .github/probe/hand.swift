// hand key TOKEN... | hand drag X1 Y1 X2 Y2 HOLD_MS | hand clip html|rtf|plain TEXT [PLAIN] | hand pad X Y PIXELS TICKS | hand notch X Y LINES TICKS
// Real key, mouse and wheel events, posted where a keyboard and mouse post theirs.
import AppKit
let a = CommandLine.arguments, src = CGEventSource(stateID: .hidSystemState)
let codes: [String: CGKeyCode] = ["left": 123, "right": 124, "down": 125, "up": 126, "pgup": 116, "pgdn": 121, "home": 115, "end": 119, "ret": 36, "space": 49, "esc": 53, "del": 51, "tab": 48,
  "a": 0, "s": 1, "z": 6, "x": 7, "q": 12, "w": 13, "c": 8, "v": 9, "f": 3, "g": 5, "l": 37, "/": 44, "1": 18, "fdel": 117, "b": 11, "y": 16, "9": 25, "0": 29, "[": 33, "]": 30, "quote": 39, "k": 40]
func mouse(_ t: CGEventType, _ p: CGPoint) { let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!; e.flags = []; e.post(tap: .cghidEventTap) }
func n(_ i: Int) -> Double { Double(a[i])! }
switch a[1] {
case "key":
  for token in a.dropFirst(2) {
    if token.hasPrefix("t:") {
      for ch in token.dropFirst(2) { for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: ch == " " ? 49 : 0, keyDown: down)!; var u = Array(String(ch).utf16)
        e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u); e.flags = []; e.post(tap: .cghidEventTap); usleep(12000) } }
      continue
    }
    let split = token.components(separatedBy: "*"), times = split.count > 1 ? Int(split[1])! : 1
    var parts = split[0].components(separatedBy: "+"); let code = codes[parts.removeLast()]!; var f: CGEventFlags = []
    for p in parts { f.insert(["cmd": .maskCommand, "shift": .maskShift, "opt": .maskAlternate, "ctrl": .maskControl][p]!) }
    for _ in 0..<times { for down in [true, false] { let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)!; e.flags = f; e.post(tap: .cghidEventTap); usleep(15000) }; usleep(45000) }
    usleep(60000)
  }
case "dbl":
  let p = CGPoint(x: n(2), y: n(3)); mouse(.mouseMoved, p); usleep(100000)
  for k in 1...2 { for t in [CGEventType.leftMouseDown, .leftMouseUp] { let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!; e.flags = []; e.setIntegerValueField(.mouseEventClickState, value: Int64(k)); e.post(tap: .cghidEventTap); usleep(30000) }; usleep(k == 1 && a.count > 4 ? UInt32(n(4)) * 1000 : 50000) }
case "move": // picks up what is selected at X1 Y1 and drops it at X2 Y2. Sixth: opt (Option held to the drop), optup (let go before it), optfirst (held from before the press), cmd
  let p = CGPoint(x: n(2), y: n(3)), q = CGPoint(x: n(4), y: n(5)), how = a.count > 6 ? a[6] : ""
  var held: CGEventFlags = []
  func mod(_ down: Bool) { let f: CGEventFlags = how == "cmd" ? .maskCommand : .maskAlternate; held = down ? f : []
    let e = CGEvent(keyboardEventSource: src, virtualKey: how == "cmd" ? 55 : 58, keyDown: down)!; e.flags = held; e.post(tap: .cghidEventTap); usleep(150000) }
  func at(_ t: CGEventType, _ p: CGPoint) { let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!; e.flags = held; e.post(tap: .cghidEventTap) }
  if how == "optfirst" { mod(true) }
  at(.mouseMoved, p); usleep(200000); at(.leftMouseDown, p); usleep(600000)
  for i in 1...30 { let t = Double(i) / 30; at(.leftMouseDragged, CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)); usleep(30000)
    if i == 15, ["opt", "optup", "cmd"].contains(how) { mod(true) }; if i == 25, how == "optup" { mod(false) } }
  for i in 0..<8 { at(.leftMouseDragged, CGPoint(x: q.x + Double(i % 2), y: q.y)); usleep(50000) }
  at(.leftMouseUp, q); usleep(300000); if !held.isEmpty { mod(false) }
case "optword": // Option-Shift-Right, with each key's own press and release
  func k(_ c: CGKeyCode, _ down: Bool, _ f: CGEventFlags) { let e = CGEvent(keyboardEventSource: src, virtualKey: c, keyDown: down)!; e.flags = f; e.post(tap: .cghidEventTap); usleep(60000) }
  k(56, true, .maskShift); k(58, true, [.maskShift, .maskAlternate]); k(124, true, [.maskShift, .maskAlternate]); k(124, false, [.maskShift, .maskAlternate])
  if a.count > 2 { k(56, false, .maskAlternate); k(58, false, []) } else { k(58, false, .maskShift); k(56, false, []) }
case "dbldrag":
  let p = CGPoint(x: n(2), y: n(3)), q = CGPoint(x: n(4), y: n(5))
  func send(_ t: CGEventType, _ at: CGPoint, _ k: Int64) { let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: at, mouseButton: .left)!; e.flags = []; e.setIntegerValueField(.mouseEventClickState, value: k); e.post(tap: .cghidEventTap) }
  mouse(.mouseMoved, p); usleep(100000); send(.leftMouseDown, p, 1); usleep(30000); send(.leftMouseUp, p, 1); usleep(60000); send(.leftMouseDown, p, 2); usleep(60000)
  for i in 1...25 { let t = Double(i) / 25; send(.leftMouseDragged, CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t), 2); usleep(25000) }
  if a.count > 7 { let end = Date().addingTimeInterval(n(6) / 1000); var j = 0.0; while Date() < end { j = 1 - j; send(.leftMouseDragged, CGPoint(x: q.x + j, y: q.y), 2); usleep(12000) } }
  else { usleep(a.count > 6 ? UInt32(n(6)) * 1000 : 200000) }
  send(.leftMouseUp, q, 2)
case "drag":
  let p = CGPoint(x: n(2), y: n(3)), q = CGPoint(x: n(4), y: n(5))
  mouse(.mouseMoved, p); usleep(100000); mouse(.leftMouseDown, p); usleep(100000)
  for i in 1...25 { let t = Double(i) / 25; mouse(.leftMouseDragged, CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)); usleep(25000) }
  let end = Date().addingTimeInterval(n(6) / 1000); var j = 0.0
  while Date() < end { j = 1 - j; mouse(.leftMouseDragged, CGPoint(x: q.x + j, y: q.y)); usleep(50000) }
  mouse(.leftMouseUp, q)
case "clip":
  let b = NSPasteboard.general; b.clearContents()
  if a[2] == "html" { b.setString(a[3], forType: .html); b.setString(a[4], forType: .string) }
  else if a[2] == "rtf" {
    let s = NSMutableAttributedString(string: a[3], attributes: [.font: NSFont(name: "Helvetica", size: 14)!])
    b.setData(s.rtf(from: NSRange(location: 0, length: s.length), documentAttributes: [:])!, forType: .rtf); b.setString(a[3], forType: .string)
  } else { b.setString(a[3], forType: .string) }
case "clipraw": print("[" + (NSPasteboard.general.string(forType: a[2] == "html" ? .html : .string) ?? "") + "]", terminator: "")
case "clickshift":
  let p = CGPoint(x: n(2), y: n(3)); mouse(.mouseMoved, p); usleep(100000)
  for t in [CGEventType.leftMouseDown, .leftMouseUp] { let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!; e.flags = .maskShift; e.post(tap: .cghidEventTap); usleep(50000) }
case "triple":
  let p = CGPoint(x: n(2), y: n(3)); mouse(.mouseMoved, p); usleep(100000)
  for k in 1...3 { for t in [CGEventType.leftMouseDown, .leftMouseUp] { let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!; e.flags = []; e.setIntegerValueField(.mouseEventClickState, value: Int64(k)); e.post(tap: .cghidEventTap); usleep(30000) }; usleep(50000) }
case "clipget": print((NSPasteboard.general.types ?? []).map(\.rawValue).joined(separator: ", ")); print("[" + (NSPasteboard.general.string(forType: .string) ?? "") + "]")
case "pad", "notch": // pad: a finger moving on a trackpad, with its begin, change and end; notch: a plain mouse wheel's clicks
  let at = CGPoint(x: n(2), y: n(3)); mouse(.mouseMoved, at); usleep(150000); let ticks = Int(n(5))
  for i in 0..<ticks {
    let e = CGEvent(scrollWheelEvent2Source: src, units: a[1] == "pad" ? .pixel : .line, wheelCount: 1, wheel1: Int32(n(4)), wheel2: 0, wheel3: 0)!
    if a[1] == "pad" { e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1); e.setIntegerValueField(.scrollWheelEventScrollPhase, value: i == 0 ? 1 : i == ticks - 1 ? 4 : 2) }
    e.location = at; e.post(tap: .cghidEventTap); usleep(a[1] == "pad" ? 16000 : 60000)
  }
default: exit(2)
}
