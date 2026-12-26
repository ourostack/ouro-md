// ocr PICTURE SPLIT_X MODE : reads the words in a picture of the screen, on this Mac.
// top = every line in the window's first 260 points; seq = the paragraph numbers in each pane, with gaps; find:WORD
import AppKit
import Vision
let a = CommandLine.arguments
let img = NSImage(contentsOfFile: a[1])!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; r.usesLanguageCorrection = false
try! VNImageRequestHandler(cgImage: img).perform([r])
let W = 1024.0, H = 768.0, split = Double(a[2])!
let lines = (r.results ?? []).compactMap { o -> (x: Double, y: Double, y2: Double, s: String)? in
  guard let s = o.topCandidates(1).first?.string else { return nil }
  let b = o.boundingBox; return (b.minX * W, (1 - b.maxY) * H, (1 - b.minY) * H, s)
}.filter { $0.y > 30 && $0.y < 706 }.sorted { $0.y < $1.y }
let names = ["desktop", "tablet", "wechat", "zhihu"]
let hit = lines.filter { l in names.contains { l.s.lowercased().contains($0) } }
switch a[3] {
case "top": for l in lines where l.y < 260 { print("      x \(Int(l.x)) y \(Int(l.y))-\(Int(l.y2)): \(l.s)") }
case "seq":
  for (n, side) in [("left", lines.filter { $0.x < split }), ("right", lines.filter { $0.x >= split })] {
    let nums = side.compactMap { l -> Int? in guard let m = l.s.range(of: #"Paragraph [0-9]+"#, options: .regularExpression) else { return nil }; return Int(l.s[m].dropFirst(10)) }
    guard let lo = nums.min(), let hi = nums.max() else { print("      \(n): no paragraphs read"); continue }
    let gone = (lo...hi).filter { !nums.contains($0) }
    let ys = side.map(\.y); let gaps = zip(ys, ys.dropFirst()).map { $1 - $0 }.max() ?? 0
    print("      \(n): paragraphs \(lo) to \(hi), missing \(gone), first line at y \(Int(ys.min() ?? 0)), widest step \(Int(gaps))")
  }
default: let w = String(a[3].dropFirst(5)); for l in lines where l.s.contains(w) { print("      '\(l.s)' x \(Int(l.x)) y \(Int(l.y))-\(Int(l.y2))") }
}
print("      button names drawn on the screen: \(hit.map { "\($0.s) at x \(Int($0.x)) y \(Int($0.y))" })")
