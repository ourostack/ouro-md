// moment FILE KEYS MS_PER_KEY GAP_MS ACTION WATCH_MS
// Presses real key codes, then acts GAP_MS after the last key, all in one process, and says when FILE changes.
// KEYS: letters and spaces; < Backspace, ^ Return, @ Command-V, % Command-X, ~ Command-Z, ( select word left. ACTION: write, writemid, save, close, red, quit, none.
import AppKit
let a = CommandLine.arguments
let file = a[1], keys = Array(a[2]), per = UInt32(a[3])! * 1000, gap = UInt32(a[4])! * 1000, action = a[5], watch = Double(a[6])! / 1000
let src = CGEventSource(stateID: .hidSystemState)
let codes: [Character: CGKeyCode] = ["a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,"q":12,"w":13,"e":14,"r":15,"y":16,"t":17,"o":31,"u":32,"i":34,"p":35,"l":37,"j":38,"k":40,"n":45,"m":46," ":49,"<":51,"^":36]
func press(_ c: CGKeyCode, _ flags: CGEventFlags = []) {
  for down in [true, false] { let e = CGEvent(keyboardEventSource: src, virtualKey: c, keyDown: down)!; e.flags = flags; e.post(tap: .cghidEventTap); usleep(8000) }
}
func body() -> String { ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "(no file)").replacingOccurrences(of: "\n", with: "/") }
var last = body(); let t0 = Date(); var tLast = t0
func ms() -> Int { Int(Date().timeIntervalSince(tLast) * 1000) }
func other() {
  let text = "# Paper Boats\n\nFirst line.\n\nLast line.\n\nOther program was here.\n"
  try! text.write(toFile: file, atomically: true, encoding: .utf8); last = text.replacingOccurrences(of: "\n", with: "/")
}
func look() { let now = body(); if now != last { print("    file changed at \(ms()) ms: \(now)"); last = now } }
func pause(_ us: UInt32) { let end = Date().addingTimeInterval(Double(us) / 1e6); while Date() < end { look(); usleep(3000) } }
for (i, k) in keys.enumerated() {
  if k == "@" { press(9, .maskCommand) } else if k == "%" { press(7, .maskCommand) } else if k == "~" { press(6, .maskCommand) } else if k == "(" { press(123, [.maskShift, .maskAlternate]) } else { press(codes[k]!) }
  tLast = Date()
  if action == "writemid", i == keys.count / 2 { other(); print("    other program wrote the file during typing, after key \(i + 1) of \(keys.count)") }
  if i < keys.count - 1 { pause(per) }
}
pause(gap)
print("    \(action) at \(ms()) ms after the last key")
switch action {
case "write": look(); other()
case "save": press(1, .maskCommand)
case "close": press(13, .maskCommand)
case "quit": press(12, .maskCommand)
case "red": for t in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: CGPoint(x: 26, y: 57), mouseButton: .left)!.post(tap: .cghidEventTap); usleep(30000) }
default: break
}
while Date().timeIntervalSince(tLast) < watch {
  look(); usleep(5000)
}
print("    file at \(ms()) ms: \(last)")
