import Foundation

public enum OuroMDRelease {
    public static let appName = "Ouro MD"
    public static let bundleIdentifier = "bot.ouro.md"
    public static let repository = "ourostack/ouro-md"
<<<<<<< HEAD
    public static let version = "0.9.176"
=======
    public static let version = "0.9.177"
>>>>>>> arimendelow/typing-counts-at-once
    public static let userAgent = "OuroMD/\(version)"
    public static let releaseDate = "2026-12-25"
    public static let positioningSubtitle = "Local Markdown workspace for Mac files."
    public static let releaseHighlights = [
<<<<<<< HEAD
=======
        "Words you have only just typed are no longer lost when you save or close straight away, or when another app changes the file while you type.",
>>>>>>> arimendelow/typing-counts-at-once
        "If your edits can't be saved, or another app changes the file, a bar above the page says so and keeps your edits.",
        "A file that can't be opened when Ouro MD starts now says so above the page, not in an alert.",
        "The sidebar's outline opens two levels deep, so a document under one main heading shows its sections. What you open or close stays that way while you type.",
        "Ouro MD no longer opens a window by itself after an update. What's New is in the Help menu.",
        "Replace Markdown Document now runs straight away from Siri, Shortcuts and agents, without a second question. The Edit menu still asks.",
        "Pasting from Teams, mail or a web page no longer freezes the editor when the text includes large pictures, and picture emoji arrive as real emoji.",
        "The Copy button on a code block stays in place while long lines scroll beneath it.",
        "A picture that can't load shows its description instead of a broken icon.",
        "Anonymous usage telemetry in direct-download builds is now off by default (opt-in under Settings > Telemetry), and App Store builds remain strictly telemetry-off.",
        "Ouro MD now uses the latest shared Ouro app shell.",
        "Release verification no longer fails when macOS keeps the installer disk image busy after the checks pass.",
        "In the command palette, the arrow keys now move through the commands, the selected one is highlighted and read by VoiceOver, and Return runs it.",
        "Ouro MD's shell checks now pass again: its control deck and pre-flight script meet ouro-native-apple-app-shell's adoption rules.",
        "The sidebar's empty folder, search notices and search results now use Ouro UI's empty state, button, banner and row.",
        "Add to Markdown Document and Replace Markdown Document are now in the Edit menu, and the same actions run from Shortcuts and from agents, with Open Markdown Document added for agents.",
        "The one-line installer now lives at ouroboros.bot/ouro-md-install.sh, and the download page at ouroboros.bot/ouro-md/download/. The old ouro.bot addresses forward there.",
        "Source mode now shows a scroll indicator on its preview pane, starting below the header.",
        "The scroll indicator now starts below the header instead of sliding under it.",
        "Agents can now read and edit your notes: run ouro-md --mcp --root <folder> to give Claude or another MCP client a folder, and replacing a whole document still asks you first.",
        "With Reduce Motion on, the change glow and focus dimming now fade gently instead of snapping away.",
        "Built with Xcode 27.2 and the macOS 27.2 SDK.",
        "Siri and Shortcuts get clearer answers: every error says what to do next, and replacing a whole document asks you first. Ouro MD now needs macOS 15 or later.",
        "Restore real document translucency behind the glass header, without false text reflections at the top.",
        "Start print previews fitted to the whole page, including large paper sizes.",
        "Keep zoom buttons in sync with the actual scale and preserve manual zoom across layout changes.",
        "Refresh capture feedback smoothly without delaying the first page, cancellation, or complete-output readiness.",
        "Keep print controls compact and show citation and heading choices without truncation.",
        "Capture cited PDFs without repeatedly restyling every page's footer, preserving each page's own notes.",
        "Print with the applied theme's fonts and type hierarchy, including bundled fonts, while keeping paper-safe colors and print controls.",
        "Open Print and PDF layout before document preparation begins, with visible loading feedback.",
        "Follow real page-capture progress, cancel preparation, or retry a failed layout without losing the previous preview.",
        "Keep navigating and zooming the previous layout while settings update; output waits for the complete current layout.",
        "Changing printer paper or orientation shows cancellable preparation before the final print operation.",
        "Print citations as page-bottom footnotes, keep accurately labeled endnotes, or preserve original links.",
        "Start each chosen heading level on a fresh page, with authored manual page breaks also supported.",
        "Navigate and zoom the first preview page while the rest prepares; request complete output without waiting at the preview.",
        "Print folded sections in full, retain field headings at page boundaries, and avoid sparse repeated-header table fragments.",
        "Print and PDF export share a paginated preview with adjustable margins, font size and line spacing.",
        "Turn on numbered external-link references for printed citations without changing your Markdown.",
        "Print layout preserves long paragraphs, multipage tables, table footers and clickable document links.",
        "Open folders as a local Markdown workspace for Mac files, with Search and Outline surfaces available from first launch.",
        "Follow links between local Markdown files into separate native windows while keeping the source workspace on disk.",
        "Use File menu and Command Palette actions for file handoff, plus PDF and HTML export commands. No account is required.",
        "Render HTML line breaks in the editor, including table cells, without changing the Markdown source.",
        "Text size now reflows the page, so the column stays centered and the side margins shrink in narrow windows.",
        "Selecting across bullets and numbered lists now draws one clean highlight, without seams around the markers.",
        "Built for macOS 27: the window adopts the current system design, with a glass toolbar and a floating status pill.",
        "Writing Tools rewrites text in place in the editor, and one undo reverts the whole rewrite.",
        "Siri, Shortcuts and Spotlight can open, read and add to your Markdown documents, including recent ones and unsaved edits.",
        "Keep keyboard editing, document anchors and change cues clear of the toolbar while real content scrolls behind native glass.",
        "Full-screen native toolbar glass follows the system toolbar lifecycle, including the auto-hidden toolbar when revealed.",
        "Click the filename for native Name, Tags, Where and lock controls; moving a document keeps pending edits and relative images intact.",
        "Pastes and Siri edits glow briefly; agent changes get quiet margin marks that clear as you scroll past, with Next change for off-screen edits.",
        "The file status uses plain language: Not versioned for local files outside version control, and Committed or Modified for versioned files.",
        "What's New scrolls inside the About window, keeping its action buttons reachable as the release notes grow.",
    ]
}
