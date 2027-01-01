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
        let whole = NSRange(location: 0, length: text.length)
        guard heldStart.firstMatch(in: markdown, range: whole) != nil else { return (markdown, mark) }
        var held = "", from = 0, start = 0
        // A <div> ends at a blank line, so each part between blank lines is on its own.
        for partEnd in blankLine.matches(in: markdown, range: whole).map({ NSMaxRange($0.range) }) + [text.length] {
            let open = lastLeftOpen(markdown, in: NSRange(location: start, length: partEnd - start))
            var at = start
            while let match = heldStart.firstMatch(in: markdown, range: NSRange(location: at, length: partEnd - at)),
                  let end = tagEnd(text, from: NSMaxRange(match.range), to: partEnd) {
                at = end
                let name = match.range(at: 1)
                guard text.character(at: end - 2) == slash, open < end,
                      !closesLater(text.substring(with: name), in: text, from: end) else { continue }
                held += text.substring(with: NSRange(location: from, length: name.location - from)) + mark
                from = name.location
            }
            start = partEnd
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
            guard match.range(at: 2).location != NSNotFound else { continue }
            guard let end = tagEnd(text, from: at, to: text.length) else { break }
            at = end
            guard match.range(at: 1).length == 0 else { continue }
            let name = text.substring(with: match.range(at: 2)), tag = name.lowercased()
            guard wordsOnly.contains(tag) || hiding.contains(tag) else { continue }
            if text.character(at: end - 2) == slash, !closesLater(name, in: text, from: at) {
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
    private static let slash = UInt16(UInt8(ascii: "/"))
    private static let heldStart = try! NSRegularExpression(
        pattern: #"^[ \t>]*(?:(?:[-+*]|\d{1,9}[.)])[ \t>]+)*<(script|style|textarea)(?=[\s/])"#,
        options: [.caseInsensitive, .anchorsMatchLines])
    private static let blankLine = try! NSRegularExpression(pattern: #"\n[ \t>]*\r?\n"#)
    private static let keepsBlankLines = try! NSRegularExpression(
        pattern: #"<(/?)(?:script|style|textarea|pre)(?=[\s/>])(?![^<>]*/>)"#, options: .caseInsensitive)
    private static let anyTag = try! NSRegularExpression(
        pattern: #"<!--(?:-?>|[\s\S]*?(?:-->|\z))|<(/?)([a-z][^\s/>]*)"#, options: .caseInsensitive)
    private static let tagStop = try! NSRegularExpression(pattern: #">|=\s*(["'])"#)

    /// Where a tag starts whose content goes on past this part, blank lines and all, or -1. It can't be inside a `<div>`.
    private static func lastLeftOpen(_ markdown: String, in part: NSRange) -> Int {
        guard let last = keepsBlankLines.matches(in: markdown, range: part).last,
              last.range(at: 1).length == 0 else { return -1 }
        return last.range.location
    }

    /// Where the tag ends whose name ends at `from`. A ">" in a quoted value doesn't end it.
    private static func tagEnd(_ text: NSString, from: Int, to limit: Int) -> Int? {
        var at = from
        while let stop = tagStop.firstMatch(in: text as String, range: NSRange(location: at, length: limit - at)) {
            at = NSMaxRange(stop.range)
            guard stop.range(at: 1).location != NSNotFound else { return at }
            let quote = text.range(of: text.substring(with: stop.range(at: 1)), options: .literal,
                                   range: NSRange(location: at, length: limit - at))
            guard quote.location != NSNotFound else { return nil }
            at = NSMaxRange(quote)
        }
        return nil
    }

    /// Whether the next tag with this name is a closing one.
    private static func closesLater(_ name: String, in text: NSString, from: Int) -> Bool {
        let next = text.range(of: "</?\(name)(?=[\\s/>])", options: [.regularExpression, .caseInsensitive],
                              range: NSRange(location: from, length: text.length - from))
        return next.location != NSNotFound && text.substring(with: next).hasPrefix("</")
    }
}
