import Foundation

/// The drawn diagrams and formulas in an exported page (`web/export-drawings.js` draws them).
enum ExportedDrawings {
    /// Whether the HTML may hold a diagram or formula. A page without one skips the drawing step.
    static func areNeeded(in html: String) -> Bool { html.contains("language-") }

    /// Adds KaTeX's styles and fonts to a page with a formula in it, so the page needs nothing beside it. They go last:
    /// as the first thing in the page they would take the first heading's place in the rules for page breaks.
    static func withFormulaStyle(_ html: String) -> String {
        guard html.contains("class=\"katex\"") else { return html }
        return html + "\n<style>\(formulaCSS)</style>\n"
    }

    static let formulaCSS: String = {
        guard let sheet = OuroResources.web("vditor/dist/js/katex/katex.min", "css"),
              let css = try? String(contentsOf: sheet, encoding: .utf8) else { return "" }
        return embeddingFonts(in: css) { name in
            OuroResources.web("vditor/dist/js/katex/fonts/\(name)", "woff2").flatMap { try? Data(contentsOf: $0) }
        }
    }()

    /// Replaces each `@font-face` source list with its WOFF2 file, in the style sheet itself.
    static func embeddingFonts(in css: String, font: (String) -> Data?) -> String {
        guard let sources = try? NSRegularExpression(pattern: #"src:url\(fonts/([\w-]+)\.woff2\)[^}]*"#) else { return css }
        var result = css
        for match in sources.matches(in: css, range: NSRange(css.startIndex..., in: css)).reversed() {
            guard let whole = Range(match.range, in: result), let name = Range(match.range(at: 1), in: result),
                  let data = font(String(result[name])) else { continue }
            result.replaceSubrange(whole, with: "src:url(data:font/woff2;base64,\(data.base64EncodedString())) format(\"woff2\")")
        }
        return result
    }
}
