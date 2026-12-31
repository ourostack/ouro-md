import WebKit
final class D: NSObject, WKNavigationDelegate {
  func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
    w.evaluateJavaScript("document.body.innerText") { r, e in print(r as? String ?? "error \(String(describing: e))"); exit(0) }
  }
}
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
let d = D(), w = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600)); w.navigationDelegate = d
let html = try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
w.loadHTMLString(html, baseURL: nil)
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("timed out"); exit(1) }
app.run()
