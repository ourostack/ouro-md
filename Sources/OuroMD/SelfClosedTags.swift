import Foundation

/// A browser has no self-closed `<iframe />`: it takes what follows for the tag's content and doesn't show it.
/// `keepTextBelowClosedTags` in bridge.js does the same for File > Export and Print.
enum SelfClosedTags {
    /// Markdown takes the text below these three for their content too, so the parser gets a `<div>` in their place.
    static func hold(_ markdown: String) -> (markdown: String, mark: String) {
        var mark = "ouroheld"
        while markdown.contains(mark) { mark += "x" }
        mark = "div " + mark
        let text = markdown as NSString
        var held = "", from = 0
        for match in heldTag.matches(in: markdown, range: NSRange(location: 0, length: text.length)) {
            let tag = match.range(at: 1)
            guard blankLine.firstMatch(in: markdown, range: tag) == nil,
                  !closesLater(text.substring(with: match.range(at: 2)), in: text, from: NSMaxRange(tag)) else { continue }
            held += text.substring(with: NSRange(location: from, length: tag.location - from)) + mark
            from = tag.location
        }
        return (held + text.substring(from: from), mark)
    }

    /// Closes each self-closed tag that would hide the rest of the page.
    static func close(_ html: String) -> String {
        guard html.contains("/>") else { return html }
        let text = html as NSString
        var out = "", from = 0, at = 0
        while let match = anyTag.firstMatch(in: html, range: NSRange(location: at, length: text.length - at)) {
            at = NSMaxRange(match.range)
            guard match.range(at: 2).location != NSNotFound, match.range(at: 1).length == 0 else { continue }
            let name = text.substring(with: match.range(at: 2)), tag = name.lowercased()
            guard wordsOnly.contains(tag) || hiding.contains(tag) else { continue }
            if text.substring(with: match.range(at: 3)).hasSuffix("/"), !closesLater(name, in: text, from: at) {
                out += text.substring(with: NSRange(location: from, length: at - from)) + "</\(name)>"
                from = at
            } else if wordsOnly.contains(tag) {
                let end = text.range(of: "</\(name)(?=[\\s/>])", options: [.regularExpression, .caseInsensitive],
                                     range: NSRange(location: at, length: text.length - at))
                guard end.location != NSNotFound else { break }
                at = end.location
            }
        }
        return out + text.substring(from: from)
    }

    /// Nothing in these is a tag.
    private static let wordsOnly: Set<String> = [
        "iframe", "textarea", "title", "script", "style", "xmp", "noembed", "noframes",
    ]
    private static let hiding: Set<String> = [
        "noscript", "template", "select", "datalist", "details", "dialog", "object", "video", "audio", "canvas",
    ]
    private static let heldTag = try! NSRegularExpression(
        pattern: #"^[ \t>]*(?:(?:[-+*]|\d{1,9}[.)])[ \t>]+)*<((script|style|textarea)(?=[\s/])(?:"[^"]*"|'[^']*'|[^"'<>])*/>)"#,
        options: [.caseInsensitive, .anchorsMatchLines])
    private static let blankLine = try! NSRegularExpression(pattern: #"\n[ \t]*\r?\n"#)
    private static let anyTag = try! NSRegularExpression(
        pattern: #"<!--(?:-?>|[\s\S]*?(?:-->|\z))|<(/?)([a-z][^\s/>]*)((?:"[^"]*"|'[^']*'|[^"'>])*)>"#,
        options: .caseInsensitive)

    /// Whether the next tag with this name is a closing one.
    private static func closesLater(_ name: String, in text: NSString, from: Int) -> Bool {
        let next = text.range(of: "</?\(name)(?=[\\s/>])", options: [.regularExpression, .caseInsensitive],
                              range: NSRange(location: from, length: text.length - from))
        return next.location != NSNotFound && text.substring(with: next).hasPrefix("</")
    }
}
