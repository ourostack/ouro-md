import AppKit
import OuroMDAppSupport
import OuroMDCore
import Combine
import UniformTypeIdentifiers

/// Imperative bridge to the live web editor, implemented by the web view's coordinator.
protocol EditorBridge: AnyObject {
    func setMarkdown(_ markdown: String)
    /// Replace content while preserving the reader's scroll position (external reload).
    func reloadMarkdown(_ markdown: String)
    /// Replace content as one undoable edit that marks the document edited
    /// (an assistant's change through Siri or Shortcuts).
    func applyEdit(_ markdown: String)
    func getMarkdown(_ completion: @escaping (String?) -> Void)
    func getHTML(_ completion: @escaping (String?) -> Void)
    func applyTheme(uiMode: String, css: String, codeTheme: String, background: String)
    func setMode(_ mode: String)
    func setOutline(_ on: Bool)
    func setFocusMode(_ on: Bool)
    func setTypewriter(_ on: Bool)
    func setAutoPair(_ on: Bool)
    func setEditable(_ editable: Bool)
    func scrollToHeading(_ index: Int)
    func scrollToAnchor(_ fragment: String)
    func find(_ query: String, backward: Bool, caseSensitive: Bool, wholeWord: Bool, regexp: Bool)
    func revealSearchMatch(
        lineNumber: Int,
        sourceColumn: Int,
        sourceLength: Int,
        matchOrdinal: Int,
        matchedText: String,
        query: String,
        caseSensitive: Bool,
        wholeWord: Bool,
        regexp: Bool
    )
    func replace(_ query: String, with replacement: String, all: Bool, caseSensitive: Bool, wholeWord: Bool, regexp: Bool, completion: @escaping (Int) -> Void)
    func clearFind()
    func execCommand(_ command: String)
    func insertText(_ text: String)
    func copyAs(_ mode: String)
    func setDocBase(_ directory: String?)
    /// `markdown` is the text that was read from the editor and written.
    func markSaved(_ markdown: String)
    func undo()
    func redo()
    func focusEditor()
    func printDocument()
    func exportPDF(to url: URL, settings: PrintLayoutSettings?, completion: @escaping (Result<Bool, Error>) -> Void)
    func setZoom(_ factor: Double)
}

extension EditorBridge {
    func applyEdit(_ markdown: String) { reloadMarkdown(markdown) }
}

extension EditorBridge {
    // Default no-op so existing conformers (test mocks) need no change; the real
    // WKWebView coordinator provides the actual implementation.
    func copyAs(_ mode: String) {}
    func scrollToAnchor(_ fragment: String) {}
    func setEditable(_ editable: Bool) {}
    func exportPDF(to url: URL, settings: PrintLayoutSettings?, completion: @escaping (Result<Bool, Error>) -> Void) {
        completion(.failure(NSError(domain: "ouro-md", code: 1, userInfo: [NSLocalizedDescriptionKey: "PDF export is not available in this editor."])))
    }
}

/// What a document has to tell the person, drawn as a bar above the page. A dialog would open over someone who is typing.
enum DocumentNotice: Equatable {
    /// Another program changed the file under unsaved edits. Autosave holds until the person chooses a version.
    case changedOnDisk
    /// Autosave couldn't write the file, and why. It keeps trying.
    case couldNotSave(String)
    /// The file this window came back with can't be read, so it shows the welcome page instead.
    case couldNotOpen(String)
}

/// Owns document state (current file, dirty flag, theme/mode) and orchestrates
/// file, theme, and export operations against the web editor.
final class AppModel: ObservableObject {
    private(set) var currentURL: URL?
    private(set) var isDirty = false {
        // Set when another document loads and when edits are saved, and either ends what a notice is about.
        didSet {
            guard !isDirty else { return }
            heldEdits = nil
            if notice != nil { notice = nil }
        }
    }
    @Published private(set) var notice: DocumentNotice? {
        didSet { if notice != nil, oldValue == nil { holdEdits() } }
    }
    /// The unsaved text while a notice is up, in case the editor crashes before it reaches the disk.
    private var heldEdits: String?
    private var holdEditsItem: DispatchWorkItem?
    /// The open file was deleted or moved on disk while we held it. The buffer is
    /// kept and the chrome shows a "deleted" marker. It is deliberately NOT marked
    /// as a normal unsaved edit, but close/quit still prompt and a save re-creates
    /// the file, so the in-memory copy is never lost silently.
    private(set) var deletedOnDisk = false
    private(set) var isReady = false
    private(set) var isFileLocked = false
    private(set) var themeID: String
    private(set) var lastLightThemeID: String
    private(set) var lastDarkThemeID: String
    private(set) var mode = "ir"
    private(set) var showOutline = false
    @Published private(set) var focusMode = false
    private(set) var typewriter = false
    @Published private(set) var zoom = 1.0
    @Published var autoSaveEnabled = true
    @Published var autoPairEnabled = true
    @Published private(set) var wordCount = 0
    @Published private(set) var charCount = 0
    @Published var sidebarVisible: Bool
    @Published var sidebarMode: SidebarMode = .outline
    /// Bottom-corner status HUD (word/char count, mode, theme). Hidden by
    /// default for a clean editor; toggled from View ▸ Toggle Status Bar and
    /// kept per-session rather than persisted.
    @Published var statusBarVisible = false
    @Published private(set) var outlineItems: [OutlineItem] = []
    @Published private(set) var activeHeadingIndex = -1
    @Published var outlineFilter = ""
    @Published private(set) var folderItems: [FolderItem] = []
    // Mounted-folder browser (Open Folder).
    @Published private(set) var mountedFolder: URL?
    @Published private(set) var folderTree: [FolderNode] = []
    @Published private(set) var folderFlat: [FolderNode] = []
    @Published private(set) var folderScanIsTruncated = false
    @Published var folderSort: FolderSort = .natural
    @Published var useTreeView = false
    @Published var folderFilter = ""
    @Published var findVisible = false
    @Published var findQuery = ""
    @Published var replaceVisible = false
    @Published var replaceText = ""
    @Published var findCaseSensitive = false
    @Published var findWholeWord = false
    @Published var findRegexp = false
    @Published var findStatus = ""
    // Folder content search (Search tab).
    @Published var searchQuery = ""
    @Published private(set) var searchResults: [SearchResult] = []
    @Published private(set) var searching = false
    @Published private(set) var searchWasTruncated = false
    @Published private(set) var searchWasCancelled = false
    @Published private(set) var searchSkippedUnreadableCount = 0
    @Published private(set) var searchSkippedBinaryCount = 0
    @Published private(set) var searchError: String?
    @Published var searchCaseSensitive = false
    @Published var searchWholeWord = false
    @Published var searchRegexp = false
    @Published var commandPaletteVisible = false
    @Published var commandPaletteQuery = "" {
        // A new query is a new list: the selection starts again at its first command.
        didSet { if commandPaletteQuery != oldValue { commandPaletteSelection = 0 } }
    }
    /// The command the palette's arrow keys have reached, an index into `commandPaletteItems`; Return runs it.
    @Published private(set) var commandPaletteSelection = 0
    @Published private(set) var documentTruth = DocumentTruthSnapshot(
        state: .untitled,
        absolutePath: nil,
        repositoryRoot: nil,
        relativePath: nil
    )

    weak var bridge: EditorBridge?
    /// Invoked whenever window-chrome-relevant state changes.
    var onChromeUpdate: (() -> Void)?
    var presentErrorHandler: ((String, Error) -> Void)?
    var telemetryHandler: ((String, [String: OuroMDTelemetryValue]) -> Void)?
    var openLinkedDocumentHandler: ((URL, String?) -> Void)?
    var documentTruthProvider = DocumentTruthProvider(gitRunner: ProcessDocumentTruthGitRunner()) {
        didSet { refreshDocumentTruth() }
    }
    var pasteboardWriter: (String) -> Void = { value in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
    var revealInFinderHandler: (URL) -> Void = { url in
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private let defaults = UserDefaults.standard
    private var pendingMarkdown: String?
    private var pendingAssistantEdit: String?
    /// Tests answer here (true replaces the version on disk) instead of the modal alert.
    var replaceOnDiskChooser: ((URL) -> Bool)?
    /// True while Writing Tools is editing the page. Autosave and live reload
    /// wait for it to finish, so neither writes or replaces text mid-rewrite.
    @Published private(set) var writingToolsActive = false
    private var externalContentDuringWritingTools: (disk: String, url: URL)?
    private var pendingAnchorFragment: String?
    private var autosaveItem: DispatchWorkItem?
    private var pendingFileWrites = 0
    /// The content currently on disk (last loaded or saved). Lets the file
    /// watcher distinguish a genuine external edit from our own save echo.
    private var lastLoadedContent: String?
    private var pendingRecoverySource: String?
    private var fileWatcher: FileWatcher?
    private var folderWatcher: FolderWatcher?
    private let folderScanQueue = DispatchQueue(label: "md.ouro.folderscan", qos: .userInitiated)
    private let contentSearcher = ContentSearcher()

    init() {
        let storedThemeID = defaults.string(forKey: "ouro.theme") ?? "quartz"
        let storedTheme = ThemeStore.shared.theme(id: storedThemeID)
        themeID = storedTheme.id
        lastLightThemeID = Self.rememberedThemeID(
            defaults: defaults,
            key: "ouro.theme.lastLight",
            uiMode: "classic",
            fallback: storedTheme.uiMode == "dark" ? "quartz" : storedTheme.id
        )
        lastDarkThemeID = Self.rememberedThemeID(
            defaults: defaults,
            key: "ouro.theme.lastDark",
            uiMode: "dark",
            fallback: storedTheme.uiMode == "dark" ? storedTheme.id : "graphite"
        )
        defaults.set(lastLightThemeID, forKey: "ouro.theme.lastLight")
        defaults.set(lastDarkThemeID, forKey: "ouro.theme.lastDark")
        // Closed by default. Sidebar visibility is a per-session state — revealed
        // on demand (⇧⌘L) or when a folder is opened — and deliberately not
        // restored across launches, so the editor always opens clean instead of
        // with the rail in your face.
        sidebarVisible = false
        autoSaveEnabled = defaults.object(forKey: "ouro.autosave") as? Bool ?? true
        autoPairEnabled = defaults.object(forKey: "ouro.autopair") as? Bool ?? true
        zoom = defaults.object(forKey: "ouro.zoom") as? Double ?? 1.0
        if let raw = defaults.string(forKey: "ouro.sidebarMode"), let mode = SidebarMode(rawValue: raw) {
            sidebarMode = mode
        }
    }

    private static func rememberedThemeID(defaults: UserDefaults, key: String, uiMode: String, fallback: String) -> String {
        guard let id = defaults.string(forKey: key) else { return fallback }
        let theme = ThemeStore.shared.theme(id: id)
        return theme.uiMode == uiMode ? theme.id : fallback
    }

    var theme: Theme { ThemeStore.shared.theme(id: themeID) }
    var windowTitle: String { currentURL?.lastPathComponent ?? "Untitled" }
    var documentTruthDisplayLabel: String {
        if deletedOnDisk { return "Deleted on disk" }
        if isDirty {
            guard currentURL != nil else { return "Unsaved changes" }
            return "\(documentTruth.label) · unsaved"
        }
        return documentTruth.label
    }

    private func refreshDocumentTruth() {
        documentTruth = documentTruthProvider.snapshot(for: currentURL)
    }

    /// Reads a text file tolerantly: UTF-8 first, then system detection, then
    /// common legacy encodings — so a non-UTF-8 document still opens instead of
    /// failing. (Saves are always written as UTF-8.)
    /// Whether a URL names a Markdown document Ouro MD opens.
    static func isMarkdownDocumentURL(_ url: URL) -> Bool { isMarkdownURL(url) }

    /// True when two URLs name the same file, whatever the spelling: symlinks
    /// (/tmp and /private/tmp), case on a case-insensitive volume, or `..`.
    static func isSameDocument(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b else { return false }
        let left = a.resolvingSymlinksInPath().standardizedFileURL
        let right = b.resolvingSymlinksInPath().standardizedFileURL
        if left == right { return true }
        guard let l = try? left.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
              let r = try? right.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier else { return false }
        return l.isEqual(r)
    }

    static func readText(at url: URL) -> String? {
        if let s = try? String(contentsOf: url, encoding: .utf8) { return s }
        var used: String.Encoding = .utf8
        if let s = try? String(contentsOf: url, usedEncoding: &used) { return s }
        for encoding: String.Encoding in [.utf16, .isoLatin1, .windowsCP1252, .macOSRoman] {
            if let s = try? String(contentsOf: url, encoding: encoding) { return s }
        }
        return nil
    }

    /// Some Windows apps start a UTF-8 file with an invisible mark, which Swift leaves out when it reads the text. A file
    /// that has it keeps it.
    static func startsWithMark(_ file: URL) -> Bool? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 3)) == Data([0xEF, 0xBB, 0xBF])
    }
    static func marked(_ text: String, _ hasMark: Bool) -> String {
        hasMark && !text.unicodeScalars.starts(with: ["\u{FEFF}"]) ? "\u{FEFF}" + text : text
    }
    /// The open document's own, which goes with it to a new name.
    private var hasOpeningMark = false
    private func noteOpeningMark() {
        guard let currentURL else { hasOpeningMark = false; return }
        hasOpeningMark = Self.startsWithMark(currentURL) ?? hasOpeningMark
    }

    static let mdTypes: [UTType] = {
        var types: [UTType] = []
        for ext in ["md", "markdown", "mdown", "mkd", "mdtext"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        types.append(contentsOf: [.plainText, .text])
        return types
    }()

    // MARK: - Editor lifecycle

    func editorDidBecomeReady() {
        isReady = true
        applyThemeToEditor()
        if let pending = pendingMarkdown, let bridge {
            bridge.setDocBase(currentURL?.deletingLastPathComponent().path)
            bridge.setMarkdown(pending)
            pendingMarkdown = nil
            // An assistant edited the document before the editor was ready:
            // apply it now as an edit, so it is undoable, marked dirty and saved.
            if let assistant = pendingAssistantEdit {
                pendingAssistantEdit = nil
                bridge.applyEdit(assistant)
            }
            if let source = pendingRecoverySource {
                pendingRecoverySource = nil
                captureTelemetry(
                    "ouro_md_editor_webview_recovery_completed",
                    properties: ["source": .string(source)]
                )
            }
        }
        bridge?.setMode(mode)
        bridge?.setOutline(showOutline)
        bridge?.setAutoPair(autoPairEnabled)
        bridge?.setEditable(!isFileLocked)
        bridge?.setZoom(zoom)
        // A newly opened document window should be ready to type into
        // immediately, without a stray click to place the caret first.
        bridge?.focusEditor()
        consumePendingAnchor()
        onChromeUpdate?()
    }

    /// `typing` is the first keystroke of an edit. The editor reports again once the person pauses, and autosave
    /// waits for that.
    func setDirty(_ dirty: Bool, typing: Bool = false) {
        if dirty != isDirty {
            isDirty = dirty
            refreshDocumentTruth()
            onChromeUpdate?()
        }
        if dirty, !typing { scheduleAutosave() }
    }

    func setCounts(words: Int, chars: Int) {
        wordCount = words
        charCount = chars
    }

    func setFileLocked(_ locked: Bool) {
        guard locked != isFileLocked else { return }
        isFileLocked = locked
        if locked { autosaveItem?.cancel() } else { scheduleAutosave() }
        bridge?.setEditable(!locked)
        onChromeUpdate?()
    }

    var hasPendingFileWrites: Bool { pendingFileWrites > 0 }

    func reportDocumentMetadataError(_ error: Error) {
        presentError("Could not prepare document controls", error)
        captureTelemetry("ouro_md_document_metadata_failed",
                         properties: ["code": .string("metadata_initialization_failed")])
    }

    func reportPrintError(_ error: Error) {
        presentError("Could not prepare print layout", error)
        captureTelemetry("ouro_md_print_failed", properties: ["code": .string("print_layout_failed")])
    }

    /// Auto-save silently persists a titled document a moment after the last
    /// edit, so the user rarely has to press ⌘S.
    /// The editor's current Markdown, including unsaved edits.
    func currentMarkdown() async -> String? {
        guard isReady, let bridge else { return currentURL.flatMap(AppModel.readText(at:)) }
        return await withCheckedContinuation { continuation in
            bridge.getMarkdown { continuation.resume(returning: $0) }
        }
    }

    /// Something the window can't close or quit over without asking: unsaved
    /// edits, a deleted file, or a Writing Tools session whose edits the model
    /// hasn't been told about yet.
    var hasUnsavedWork: Bool { isDirty || deletedOnDisk || writingToolsActive }

    /// Takes an assistant's (Siri, Shortcuts) rewrite of the open document as
    /// one undoable edit; autosave persists it like any other edit. Returns
    /// false, changing nothing, while a Writing Tools session owns the text.
    @discardableResult
    func applyAssistantEdit(_ markdown: String) -> Bool {
        guard !writingToolsActive, !isFileLocked else {
            captureTelemetry("ouro_md_document_assistant_edit_rejected",
                             properties: ["code": .string(isFileLocked ? "document_locked" : "writing_tools_active")])
            return false
        }
        if isReady, let bridge {
            bridge.applyEdit(markdown)
        } else {
            if pendingMarkdown == nil { pendingMarkdown = currentURL.flatMap(AppModel.readText(at:)) ?? lastLoadedContent ?? "" }
            pendingAssistantEdit = markdown
        }
        captureTelemetry("ouro_md_document_assistant_edit_applied")
        return true
    }

    /// `editorChanged` is the editor's own report, at the end of a session, of
    /// whether Writing Tools changed the text; its input events were held from
    /// the model during the session, so the model learns of the change here.
    func setWritingToolsActive(_ active: Bool, editorChanged: Bool = false) {
        guard !active || !isFileLocked else {
            captureTelemetry("ouro_md_document_assistant_edit_rejected",
                             properties: ["code": .string("document_locked")])
            return
        }
        guard active != writingToolsActive else { return }
        writingToolsActive = active
        if active {
            autosaveItem?.cancel()
            captureTelemetry("ouro_md_writing_tools_session_started")
            return
        }
        captureTelemetry("ouro_md_writing_tools_session_ended")
        if editorChanged { setDirty(true) }
        // An agent rewrote the file while Writing Tools was open: reconcile it
        // now, through the usual path (live reload, or a conflict if the
        // session left unsaved edits).
        if let deferred = externalContentDuringWritingTools {
            externalContentDuringWritingTools = nil
            if deferred.url == currentURL { reconcileExternalContent(deferred.disk, url: deferred.url) }
        }
        scheduleAutosave()
    }

    private var isAskingAboutUnsavedWork = false

    /// Shows a question about unsaved work whose second button drops it. Autosave waits for the answer, or it would
    /// write the changes while the person is choosing not to save them.
    static func askAboutUnsavedWork(in models: [AppModel],
                                    ask: () -> NSApplication.ModalResponse) -> NSApplication.ModalResponse {
        for model in models {
            model.isAskingAboutUnsavedWork = true
            model.autosaveItem?.cancel()
        }
        let answer = ask()
        for model in models {
            model.isAskingAboutUnsavedWork = false
            if answer != .alertSecondButtonReturn { model.scheduleAutosave() }
        }
        return answer
    }

    private var canAutosave: Bool {
        !isAskingAboutUnsavedWork && autoSaveEnabled && isDirty && currentURL != nil && !writingToolsActive && !isFileLocked && notice != .changedOnDisk
    }

    /// The editor reports only the first unsaved edit, so a failed autosave schedules the next try itself: nothing the
    /// person types would.
    private func scheduleAutosave(after delay: TimeInterval = 1.5) {
        guard canAutosave else { return }
        autosaveItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.canAutosave else { return }
            self.performSave(source: "autosave") { [weak self] saved in
                if !saved { self?.scheduleAutosave(after: 3) }
            }
        }
        autosaveItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Keeps `heldEdits` a few seconds fresh for as long as a notice is up.
    private func holdEdits() {
        holdEditsItem?.cancel()
        guard notice != nil else { return }
        if isReady, isDirty {
            bridge?.getMarkdown { [weak self] markdown in
                guard let self, self.isReady, self.isDirty, let markdown else { return }
                self.heldEdits = markdown
            }
        }
        let item = DispatchWorkItem { [weak self] in self?.holdEdits() }
        holdEditsItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }

    func setAutoSave(_ enabled: Bool) {
        autoSaveEnabled = enabled
        defaults.set(enabled, forKey: "ouro.autosave")
        scheduleAutosave()
    }

    func setAutoPair(_ enabled: Bool) {
        autoPairEnabled = enabled
        defaults.set(enabled, forKey: "ouro.autopair")
        bridge?.setAutoPair(enabled)
    }

    func setTextScale(_ value: Double) {
        zoom = min(max(value, 0.7), 2.0)
        defaults.set(zoom, forKey: "ouro.zoom")
        bridge?.setZoom(zoom)
    }

    // MARK: - File operations

    func loadWelcome() {
        pendingAnchorFragment = nil
        currentURL = nil
        lastLoadedContent = nil
        noteOpeningMark()
        deletedOnDisk = false
        refreshDocumentTruth()
        pushMarkdown(Welcome.markdown)
        isDirty = false
        onChromeUpdate?()
        captureTelemetry("ouro_md_welcome_loaded")
    }

    func newDocument() {
        confirmDiscard { [weak self] in
            guard let self else { return }
            self.pendingAnchorFragment = nil
            self.currentURL = nil
            self.lastLoadedContent = nil
            self.noteOpeningMark()
            self.stopWatching()
            self.refreshDocumentTruth()
            self.pushMarkdown("")
            self.isDirty = false
            self.onChromeUpdate?()
            self.captureTelemetry("ouro_md_document_created")
        }
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = AppModel.mdTypes
        panel.allowsOtherFileTypes = true
        if panel.runModal() == .OK, let url = panel.url { open(url: url) }
    }

    func open(url: URL) {
        open(url: url, afterOpen: nil)
    }

    /// Opens a Markdown link in a separate app window. Resolution happens in
    /// `DocumentLinkResolver`; the app delegate owns sandbox access because a
    /// sibling file may require a Powerbox grant in the App Store build.
    @discardableResult
    func openLinkedDocument(_ url: URL, fragment: String? = nil) -> Bool {
        let target = url.standardizedFileURL
        guard Self.isMarkdownURL(target) else {
            presentError(
                "Could not open \(target.lastPathComponent)",
                NSError(
                    domain: "ouro-md",
                    code: 4,
                    userInfo: [NSLocalizedDescriptionKey: "The linked file is not a supported Markdown document."]
                )
            )
            captureTelemetry(
                "ouro_md_linked_document_open_failed",
                properties: ["code": .string("unsupported_type")]
            )
            return false
        }
        guard let openLinkedDocumentHandler else {
            presentError(
                "Could not open \(target.lastPathComponent)",
                NSError(
                    domain: "ouro-md",
                    code: 5,
                    userInfo: [NSLocalizedDescriptionKey: "No document window is available for this link."]
                )
            )
            captureTelemetry(
                "ouro_md_linked_document_open_failed",
                properties: ["code": .string("window_unavailable")]
            )
            return false
        }
        openLinkedDocumentHandler(target, fragment)
        captureTelemetry("ouro_md_linked_document_opened")
        return true
    }

    func requestAnchorScroll(_ fragment: String?) {
        guard let fragment, !fragment.isEmpty else { return }
        pendingAnchorFragment = fragment
        consumePendingAnchor()
    }

    private func consumePendingAnchor() {
        guard isReady, let fragment = pendingAnchorFragment else { return }
        pendingAnchorFragment = nil
        bridge?.scrollToAnchor(fragment)
    }

    func reportLinkedDocumentOpenFailure(_ url: URL) {
        presentError(
            "Could not open \(url.lastPathComponent)",
            NSError(
                domain: "ouro-md",
                code: 6,
                userInfo: [NSLocalizedDescriptionKey: "The linked Markdown file does not exist or is not readable."]
            )
        )
        captureTelemetry(
            "ouro_md_linked_document_open_failed",
            properties: ["code": .string("missing_or_unreadable")]
        )
    }

    private func open(url: URL, afterOpen: (() -> Void)?) {
        confirmDiscard { [weak self] in
            guard let self else { return }
            guard let text = AppModel.readText(at: url) else {
                self.presentError("Could not open \(url.lastPathComponent)",
                                  NSError(domain: "ouro-md", code: 2, userInfo: [NSLocalizedDescriptionKey: "The file isn't a readable text document, or its encoding isn't supported."]))
                self.captureTelemetry(
                    "ouro_md_document_open_failed",
                    properties: [
                        "source": .string("open"),
                        "code": .string("unreadable"),
                        "markdown_type": .bool(Self.isMarkdownURL(url)),
                    ]
                )
                return
            }
            self.pendingAnchorFragment = nil
            self.currentURL = url
            self.lastLoadedContent = text
            self.noteOpeningMark()
            self.pushMarkdown(text)
            self.isDirty = false
            self.refreshDocumentTruth()
            DocumentAccess.noteRecent(url)
            self.refreshFolder()
            self.startWatching()
            self.onChromeUpdate?()
            self.captureTelemetry(
                "ouro_md_document_opened",
                properties: ["markdown_type": .bool(Self.isMarkdownURL(url))]
            )
            afterOpen?()
        }
    }

    @discardableResult
    func loadInitialFile(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard let text = AppModel.readText(at: url) else {
            loadWelcome()
            notice = .couldNotOpen(url.lastPathComponent)
            captureTelemetry(
                "ouro_md_document_open_failed",
                properties: [
                    "source": .string("launch"),
                    "code": .string("unreadable"),
                    "markdown_type": .bool(Self.isMarkdownURL(url)),
                ]
            )
            return false
        }
        pendingAnchorFragment = nil
        currentURL = url
        lastLoadedContent = text
        noteOpeningMark()
        pushMarkdown(text)
        isDirty = false
        refreshDocumentTruth()
        DocumentAccess.noteRecent(url)
        refreshFolder()
        startWatching()
        onChromeUpdate?()
        captureTelemetry(
            "ouro_md_document_opened",
            properties: [
                "source": .string("launch"),
                "markdown_type": .bool(Self.isMarkdownURL(url)),
            ]
        )
        return true
    }

    /// Renames the open file on disk to `rawName` (a bare filename in the same
    /// folder). Returns `nil` on success, or a human-readable message on failure.
    /// Untitled documents have no file to rename — the caller should run Save As.
    @discardableResult
    func renameCurrentFile(to rawName: String) -> String? {
        guard let url = currentURL else {
            captureTelemetry("ouro_md_document_rename_failed", properties: ["code": .string("unsaved")])
            return "This document hasn’t been saved yet."
        }
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            captureTelemetry("ouro_md_document_rename_failed", properties: ["code": .string("empty_name")])
            return "Please enter a name."
        }
        guard !name.contains("/"), !name.contains(":") else {
            captureTelemetry("ouro_md_document_rename_failed", properties: ["code": .string("invalid_name")])
            return "A file name can’t contain “/” or “:”."
        }
        // Keep the original extension when the user doesn't type one, so the
        // document stays a recognised Markdown file.
        if (name as NSString).pathExtension.isEmpty, !url.pathExtension.isEmpty {
            name += "." + url.pathExtension
        }
        let dest = url.deletingLastPathComponent().appendingPathComponent(name)
        if dest.standardizedFileURL == url.standardizedFileURL { return nil }
        if FileManager.default.fileExists(atPath: dest.path), !isSameFile(dest, url) {
            captureTelemetry("ouro_md_document_rename_failed", properties: ["code": .string("collision")])
            return "“\(name)” already exists in this folder."
        }
        do {
            try moveCurrentFile(to: dest)
            captureTelemetry(
                "ouro_md_document_renamed",
                properties: ["markdown_type": .bool(Self.isMarkdownURL(dest))]
            )
            return nil
        } catch {
            captureTelemetry("ouro_md_document_rename_failed", properties: ["code": .string("move_failed")])
            return error.localizedDescription
        }
    }

    func moveCurrentFile(to destination: URL, filePresenter: NSFilePresenter? = nil) throws {
        guard let source = currentURL else {
            throw NSError(domain: "ouro-md", code: 20,
                          userInfo: [NSLocalizedDescriptionKey: "Save this document before moving it."])
        }
        if source.standardizedFileURL == destination.standardizedFileURL { return }
        guard !writingToolsActive else {
            throw NSError(domain: "ouro-md", code: 21,
                          userInfo: [NSLocalizedDescriptionKey: "Wait for Writing Tools to finish before moving this document."])
        }
        guard pendingFileWrites == 0 else {
            throw NSError(domain: "ouro-md", code: 26,
                          userInfo: [NSLocalizedDescriptionKey: "Wait for the current save to finish before moving this document."])
        }
        guard !FileManager.default.fileExists(atPath: destination.path) || isSameFile(source, destination) else {
            throw NSError(domain: "ouro-md", code: 22,
                          userInfo: [NSLocalizedDescriptionKey: "“\(destination.lastPathComponent)” already exists in this folder."])
        }
        stopWatching()
        defer { startWatching() }
        // Native Rename already owns this document's file-access session.
        // Excluding its presenter avoids waiting for that same session to yield.
        let coordinator = NSFileCoordinator(filePresenter: filePresenter)
        var coordinationError: NSError?
        var moveError: Error?
        coordinator.coordinate(writingItemAt: source, options: .forMoving,
                               writingItemAt: destination, options: [],
                               error: &coordinationError) { coordinatedSource, coordinatedDestination in
            do {
                try FileManager.default.moveItem(at: coordinatedSource, to: coordinatedDestination)
                coordinator.item(at: coordinatedSource, didMoveTo: coordinatedDestination)
            } catch { moveError = error }
        }
        if let coordinationError { throw coordinationError }
        if let moveError { throw moveError }
        currentURL = destination
        bridge?.setDocBase(destination.deletingLastPathComponent().path)
        DocumentAccess.noteRecent(destination)
        refreshFolder()
        refreshDocumentTruth()
        onChromeUpdate?()
    }

    func save() { performSave { _ in } }

    /// Whether two paths resolve to the same file on disk. On a case-insensitive
    /// volume this lets a case-only rename (notes.md → Notes.md) through instead
    /// of mistaking the existing file for a collision.
    private func isSameFile(_ a: URL, _ b: URL) -> Bool {
        let ida = try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        let idb = try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        if let ida, let idb { return ida.isEqual(idb) }
        return a.standardizedFileURL == b.standardizedFileURL
    }

    func saveAs() {
        runSavePanel(defaultName: currentURL?.lastPathComponent ?? "Untitled.md") { [weak self] url in
            guard let self, let url else { return }
            self.performSaveAs(to: url) { _ in }
        }
    }

    func performSaveAs(to url: URL, completion: @escaping (Bool) -> Void) {
        guard pendingFileWrites == 0 else {
            let error = NSError(domain: "ouro-md", code: 26,
                                userInfo: [NSLocalizedDescriptionKey: "Wait for the current save to finish before saving to another location."])
            presentError("Could not save \(url.lastPathComponent)", error)
            captureTelemetry("ouro_md_document_save_failed",
                             properties: ["source": .string("save_as"), "code": .string("save_in_progress")])
            completion(false)
            return
        }
        let previousURL = currentURL
        currentURL = url
        let finish: (Bool) -> Void = { [weak self] ok in
            guard let self else { completion(ok); return }
            if ok {
                DocumentAccess.noteRecent(url)
            } else {
                self.currentURL = previousURL
                self.refreshDocumentTruth()
            }
            completion(ok)
        }
        if !isDirty, let previousURL {
            writeOriginalFileBytes(from: previousURL, to: url, telemetrySource: "save_as_copy", completion: finish)
        } else {
            writeMarkdown(to: url, allowCleanNoOp: false, replacing: true, telemetrySource: "save_as", completion: finish)
        }
    }

    /// Saves the current document, prompting for a location if it is untitled.
    func performSave(completion: @escaping (Bool) -> Void) {
        performSave(source: "manual", completion: completion)
    }

    private func performSave(source: String, completion: @escaping (Bool) -> Void) {
        if let url = currentURL {
            let replacing = notice == .changedOnDisk
            guard !replacing || confirmReplacingOnDisk(url) else { completion(false); return }
            writeMarkdown(to: url, replacing: replacing, telemetrySource: source, completion: completion)
        } else {
            runSavePanel(defaultName: "Untitled.md") { [weak self] url in
                guard let self, let url else { completion(false); return }
                self.performSaveAs(to: url, completion: completion)
            }
        }
    }

    private func writeMarkdown(
        to url: URL,
        allowCleanNoOp: Bool = true,
        replacing: Bool = false,
        telemetrySource: String = "manual",
        completion: @escaping (Bool) -> Void
    ) {
        let target = url.resolvingSymlinksInPath()
        if !isDirty, let lastLoadedContent {
            if allowCleanNoOp,
               let currentURL,
               currentURL.resolvingSymlinksInPath() == target,
               AppModel.readText(at: target) == lastLoadedContent {
                captureTelemetry(
                    "ouro_md_document_save_completed",
                    properties: [
                        "source": .string(telemetrySource),
                        "result": .string("clean_noop"),
                    ]
                )
                completion(true)
                return
            }
        }
        // Never save before the editor has loaded its content, and never write
        // when the editor can't hand back its text — either would clobber the
        // file with an empty string.
        guard isReady else {
            captureTelemetry(
                "ouro_md_document_save_failed",
                properties: ["source": .string(telemetrySource), "code": .string("editor_not_ready")]
            )
            completion(false)
            return
        }
        guard let bridge else {
            captureTelemetry(
                "ouro_md_document_save_failed",
                properties: ["source": .string(telemetrySource), "code": .string("bridge_unavailable")]
            )
            completion(false)
            return
        }
        pendingFileWrites += 1
        bridge.getMarkdown { [weak self] markdown in
            guard let self else { completion(false); return }
            defer { self.pendingFileWrites -= 1 }
            // An autosave already under way when the question came up.
            if telemetrySource == "autosave", self.isAskingAboutUnsavedWork { completion(false); return }
            guard let markdown else {
                self.captureTelemetry(
                    "ouro_md_document_save_failed",
                    properties: ["source": .string(telemetrySource), "code": .string("editor_value_unavailable")]
                )
                completion(false)
                return
            }
            // The watcher can be a second behind, so look at the file itself before writing over it.
            if !replacing, let baseline = self.lastLoadedContent,
               let disk = AppModel.readText(at: target), disk != baseline {
                self.reconcileExternalContent(disk, url: url)
                completion(!self.isDirty && !self.writingToolsActive)
                return
            }
            // Resolve symlinks so an atomic write updates the real file rather
            // than replacing the link with a regular file.
            self.writeResolvedMarkdown(
                markdown,
                to: target,
                displayURL: url,
                telemetrySource: telemetrySource,
                completion: completion
            )
        }
    }

    private func writeResolvedMarkdown(
        _ markdown: String,
        to target: URL,
        displayURL: URL,
        telemetrySource: String,
        completion: @escaping (Bool) -> Void
    ) {
        do {
            try Self.marked(markdown, hasOpeningMark).write(to: target, atomically: true, encoding: .utf8)
            lastLoadedContent = markdown
            bridge?.markSaved(markdown)
            markSaveSucceeded(telemetrySource: telemetrySource, result: "written")
            completion(true)
        } catch {
            if telemetrySource == "autosave" {
                // macOS names the file as the missing folder.
                let folder = target.deletingLastPathComponent()
                let failure = DocumentNotice.couldNotSave(FileManager.default.fileExists(atPath: folder.path)
                    ? error.localizedDescription : "Its folder, “\(folder.lastPathComponent)”, is no longer there.")
                // Trying again and failing the same way is not news.
                guard notice != failure else { completion(false); return }
                notice = failure
            } else {
                presentError("Could not save \(displayURL.lastPathComponent)", error)
            }
            captureTelemetry(
                "ouro_md_document_save_failed",
                properties: ["source": .string(telemetrySource), "code": .string("write_failed")]
            )
            completion(false)
        }
    }

    private func writeOriginalFileBytes(
        from sourceURL: URL,
        to destinationURL: URL,
        telemetrySource: String,
        completion: @escaping (Bool) -> Void
    ) {
        let source = sourceURL.resolvingSymlinksInPath()
        let target = destinationURL.resolvingSymlinksInPath()
        do {
            if source != target {
                let data = try Data(contentsOf: source)
                try data.write(to: target, options: .atomic)
            }
            lastLoadedContent = AppModel.readText(at: target) ?? lastLoadedContent
            // The editor had nothing unsaved, so it isn't told: an edit it makes from here on isn't in the copy.
            markSaveSucceeded(telemetrySource: telemetrySource, result: "written")
            completion(true)
        } catch {
            presentError("Could not save \(destinationURL.lastPathComponent)", error)
            captureTelemetry(
                "ouro_md_document_save_failed",
                properties: ["source": .string(telemetrySource), "code": .string("write_failed")]
            )
            completion(false)
        }
    }

    private func markSaveSucceeded(telemetrySource: String, result: String) {
        isDirty = false
        startWatching()
        refreshDocumentTruth()
        onChromeUpdate?()
        captureTelemetry(
            "ouro_md_document_save_completed",
            properties: [
                "source": .string(telemetrySource),
                "result": .string(result),
            ]
        )
    }

    // MARK: - Live external reload

    /// Begin watching the current file for external edits (e.g. an agent
    /// rewriting it). Safe to call repeatedly; re-targets the current URL.
    private func startWatching() {
        stopWatching()
        deletedOnDisk = false
        guard let url = currentURL else { return }
        let watcher = FileWatcher(url: url) { [weak self] in
            self?.handleExternalChange()
        }
        fileWatcher = watcher
        watcher.start()
        reconcileAfterWatchStart(url)
    }

    private func reconcileAfterWatchStart(_ url: URL) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.currentURL == url else { return }
            self.handleExternalChange()
        }
    }

    private func stopWatching() {
        deletedOnDisk = false
        fileWatcher?.stop()
        fileWatcher = nil
    }

    /// Called on the main queue when the open file changes on disk.
    private func handleExternalChange() {
        guard let url = currentURL else { return }
        guard let disk = AppModel.readText(at: url) else {
            // Unreadable: possibly the momentary gap during an atomic save,
            // possibly a real deletion/move. Confirm before declaring it gone.
            confirmDeletionIfStillMissing(url)
            return
        }
        noteOpeningMark()
        reconcileExternalContent(disk, url: url)
    }

    /// Applies on-disk content the watcher surfaced. Clears a prior "deleted"
    /// flag if the file has returned, then live-reloads (or flags a conflict when
    /// the reader has unsaved edits).
    private func reconcileExternalContent(_ disk: String, url: URL) {
        if writingToolsActive {
            externalContentDuringWritingTools = (disk, url)
            return
        }
        if deletedOnDisk {
            deletedOnDisk = false
            refreshDocumentTruth()
            onChromeUpdate?()
            captureTelemetry("ouro_md_document_restored_on_disk")
        }
        // Our own save (or no real change) — nothing to do, unless the other
        // program just put back the version the edits were made on.
        guard disk != lastLoadedContent else {
            if notice == .changedOnDisk { resumeAutosave() }
            return
        }

        if isDirty {
            guard notice != .changedOnDisk else { return }
            notice = .changedOnDisk
            captureTelemetry("ouro_md_document_external_change_conflict")
        } else {
            lastLoadedContent = disk
            refreshDocumentTruth()
            guard isReady, let bridge else {
                pendingMarkdown = disk
                captureTelemetry(
                    "ouro_md_document_external_reload_queued",
                    properties: ["reason": .string(isReady ? "bridge_unavailable" : "editor_not_ready")]
                )
                return
            }
            bridge.reloadMarkdown(disk)   // preserves scroll position
            captureTelemetry("ouro_md_document_external_reload_completed")
        }
    }

    /// A watcher fire found the file unreadable. Distinguish a real deletion/move
    /// from the momentary gap of an atomic save by re-checking after a short grace
    /// period; only then surface it (VSCode-style: keep the buffer and mark the
    /// document deleted — distinct from a normal unsaved edit. A save re-creates
    /// the file and close/quit prompt, so the kept buffer is never lost silently).
    private func confirmDeletionIfStillMissing(_ url: URL) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.currentURL == url else { return }
            if let disk = AppModel.readText(at: url) {
                self.reconcileExternalContent(disk, url: url)
                return
            }
            guard !self.deletedOnDisk else { return }
            self.deletedOnDisk = true
            // The other version is gone, so there is nothing left to choose between.
            if self.notice == .changedOnDisk { self.resumeAutosave() }
            self.refreshDocumentTruth()
            self.onChromeUpdate?()
            self.captureTelemetry("ouro_md_document_deleted_on_disk")
        }
    }

    #if DEBUG
    func markDeletedOnDiskForTesting() {
        deletedOnDisk = true
        refreshDocumentTruth()
        onChromeUpdate?()
    }

    func reconcileExternalChangeForTesting() {
        handleExternalChange()
    }
    #endif

    // MARK: - The person's answer to a notice

    /// Loads the version on disk as it is now, dropping the unsaved edits.
    func reloadFromDisk() {
        guard let url = currentURL, let disk = AppModel.readText(at: url) else { return }
        lastLoadedContent = disk
        bridge?.reloadMarkdown(disk)
        isDirty = false
        refreshDocumentTruth()
        onChromeUpdate?()
        captureTelemetry("ouro_md_document_external_conflict_resolved", properties: ["choice": .string("reload")])
    }

    /// Keeps the unsaved edits; autosave writes them over the version on disk.
    func keepEdits() {
        // The version they were asked about is the new baseline, so it isn't raised again.
        lastLoadedContent = currentURL.flatMap(AppModel.readText(at:)) ?? lastLoadedContent
        noteOpeningMark()
        resumeAutosave()
        captureTelemetry("ouro_md_document_external_conflict_resolved", properties: ["choice": .string("keep_edits")])
    }

    func dismissCouldNotOpen() {
        if case .couldNotOpen = notice { notice = nil }
    }

    private func resumeAutosave() {
        notice = nil
        scheduleAutosave()
    }

    /// Asked only when the person saves, closes or quits while the two versions still differ.
    private func confirmReplacingOnDisk(_ url: URL) -> Bool {
        if let replaceOnDiskChooser { return replaceOnDiskChooser(url) }
        let alert = NSAlert()
        alert.messageText = "Replace the version of \(url.lastPathComponent) on disk?"
        alert.informativeText = "Another program changed this file while you had unsaved edits. Saving replaces its version with yours."
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - Export

    func exportHTML() {
        runSavePanel(defaultName: exportBaseName() + ".html", types: [.html]) { [weak self] url in
            guard let self, let url else { return }
            self.bridge?.getHTML { body in
                guard let body else {
                    self.captureTelemetry(
                        "ouro_md_export_failed",
                        properties: ["format": .string("html"), "code": .string("editor_html_unavailable")]
                    )
                    self.presentError("Could not export HTML", NSError(domain: "ouro-md", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: "The document couldn't be prepared, so no file was written. Try again.",
                    ]))
                    return
                }
                let doc = HTMLDocument.wrap(body: body, css: self.theme.css, title: url.lastPathComponent)
                do {
                    try doc.write(to: url, atomically: true, encoding: .utf8)
                    self.captureTelemetry("ouro_md_export_completed", properties: ["format": .string("html")])
                } catch {
                    self.presentError("Could not export HTML", error)
                    self.captureTelemetry("ouro_md_export_failed", properties: ["format": .string("html")])
                }
            }
        }
    }

    func exportPDF() {
        runSavePanel(defaultName: exportBaseName() + ".pdf", types: [.pdf]) { [weak self] url in
            guard let self, let url else { return }
            self.exportPDF(to: url)
        }
    }

    func exportPDF(to url: URL, completion: @escaping (Bool) -> Void = { _ in }) {
        guard isReady, let bridge else {
            presentError("Could not export PDF", NSError(domain: "ouro-md", code: 1, userInfo: [NSLocalizedDescriptionKey: "Wait for the editor to finish loading."]))
            captureTelemetry("ouro_md_export_failed", properties: ["format": .string("pdf")])
            completion(false)
            return
        }
        bridge.exportPDF(to: url, settings: nil) { [weak self] result in
            guard let self else { completion(false); return }
            switch result {
            case .success(let written):
                self.captureTelemetry(written ? "ouro_md_export_completed" : "ouro_md_export_cancelled", properties: ["format": .string("pdf")])
                completion(written)
            case .failure(let error):
                self.presentError("Could not export PDF", error)
                self.captureTelemetry("ouro_md_export_failed", properties: ["format": .string("pdf")])
                completion(false)
            }
        }
    }

    private func exportBaseName() -> String {
        currentURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
    }

    // MARK: - View / theme / format

    func setTheme(id: String) {
        let selected = ThemeStore.shared.theme(id: id)
        themeID = selected.id
        rememberAppearanceTheme(selected)
        defaults.set(selected.id, forKey: "ouro.theme")
        applyThemeToEditor()
        onChromeUpdate?()
    }

    func setAppearance(_ value: String) {
        let wantsDark = value == "dark"
        let preferred = wantsDark ? lastDarkThemeID : lastLightThemeID
        let expectedMode = wantsDark ? "dark" : "classic"
        let fallback = wantsDark ? "graphite" : "quartz"
        let preferredTheme = ThemeStore.shared.theme(id: preferred)
        setTheme(id: preferredTheme.uiMode == expectedMode ? preferredTheme.id : fallback)
    }

    private func rememberAppearanceTheme(_ theme: Theme) {
        if theme.uiMode == "dark" {
            lastDarkThemeID = theme.id
            defaults.set(theme.id, forKey: "ouro.theme.lastDark")
        } else {
            lastLightThemeID = theme.id
            defaults.set(theme.id, forKey: "ouro.theme.lastLight")
        }
    }

    private func applyThemeToEditor() {
        // Light themes use the bundled "github" hljs base; the editor CSS then
        // overrides token colors to the editor's light syntax palette.
        let codeTheme = theme.uiMode == "dark" ? "github-dark" : "github"
        bridge?.applyTheme(uiMode: theme.uiMode, css: theme.editorCSS, codeTheme: codeTheme, background: theme.backgroundHex)
    }

    func setMode(_ newMode: String) {
        mode = newMode
        bridge?.setMode(newMode)
    }

    func toggleOutline() {
        showOutline.toggle()
        bridge?.setOutline(showOutline)
    }

    func toggleFocusMode() {
        focusMode.toggle()
        bridge?.setFocusMode(focusMode)
    }

    func toggleTypewriter() {
        typewriter.toggle()
        bridge?.setTypewriter(typewriter)
    }

    // MARK: - Sidebar

    func setSidebarMode(_ mode: SidebarMode) {
        sidebarMode = mode
        defaults.set(mode.rawValue, forKey: "ouro.sidebarMode")
    }

    func setSidebarVisible(_ visible: Bool) {
        // Per-session only — not persisted, so the app reopens with the sidebar
        // closed regardless of the last session's state.
        sidebarVisible = visible
    }

    func updateOutline(_ items: [OutlineItem]) {
        outlineItems = items
    }

    func selectHeading(index: Int) {
        bridge?.scrollToHeading(index)
    }

    func setActiveHeading(_ index: Int) { activeHeadingIndex = index }

    /// The web content process crashed. Recover the document content (from disk,
    /// which auto-save keeps current, falling back to the last loaded text) so
    /// the reloaded editor isn't left blank and work isn't lost.
    func editorCrashed() {
        isReady = false
        // The reloaded page starts with no Writing Tools session; don't leave
        // autosave and reloads held for one that is gone.
        writingToolsActive = false
        externalContentDuringWritingTools = nil
        if isDirty, let heldEdits {
            // Put them back as an edit on the version they were made on, so a save still sees another program's.
            pendingMarkdown = lastLoadedContent ?? ""
            pendingAssistantEdit = pendingAssistantEdit ?? heldEdits
            pendingRecoverySource = "unsaved_edits"
            captureTelemetry("ouro_md_editor_webview_crashed")
            return
        }
        let diskContent = currentURL.flatMap { AppModel.readText(at: $0) }
        let recovered = diskContent ?? lastLoadedContent ?? ""
        pendingMarkdown = recovered
        // The page now holds the version on disk, so the next edit is a first edit again and autosaves.
        if diskContent != nil {
            lastLoadedContent = diskContent
            noteOpeningMark()
            isDirty = false
        }
        pendingRecoverySource = diskContent != nil ? "disk" : (lastLoadedContent != nil ? "last_loaded" : "empty")
        captureTelemetry("ouro_md_editor_webview_crashed")
    }

    /// Flat heading list nested into a tree by heading level (for a collapsible
    /// outline). Stack-based: each heading attaches under the nearest shallower one.
    var outlineTree: [OutlineNode] {
        OutlineNode.build(from: outlineItems)
    }

    /// Headings matching the outline filter (case-insensitive substring).
    var filteredOutline: [OutlineItem] {
        let q = outlineFilter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return outlineItems }
        return outlineItems.filter { $0.text.lowercased().contains(q) }
    }

    func openFolderItem(_ item: FolderItem) {
        guard item.url != currentURL else { return }
        open(url: item.url)
    }

    /// Opens a file from the folder browser (keeps the mounted folder intact).
    func openFile(_ url: URL) {
        guard url != currentURL else { return }
        open(url: url)
    }

    /// Creates a new empty markdown file in the mounted folder and opens it.
    func newFileInMountedFolder() {
        guard let folder = mountedFolder else { newDocument(); return }
        var name = "Untitled.md"
        var counter = 1
        var url = folder.appendingPathComponent(name)
        while FileManager.default.fileExists(atPath: url.path) {
            counter += 1
            name = "Untitled \(counter).md"
            url = folder.appendingPathComponent(name)
        }
        do {
            try "".write(to: url, atomically: true, encoding: .utf8)
            open(url: url)
        } catch {
            presentError("Could not create \(name)", error)
        }
    }

    // MARK: - Folder browser (Open Folder)

    func openFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { openFolder(url) }
    }

    func openFolder(_ url: URL) {
        mountedFolder = url
        sidebarMode = .files
        sidebarVisible = true
        DocumentAccess.noteRecent(url)
        startFolderWatching()
        rescanFolder()
        onChromeUpdate?()
        captureTelemetry("ouro_md_folder_opened")
    }

    func closeFolder() {
        mountedFolder = nil
        folderTree = []
        folderFlat = []
        folderScanIsTruncated = false
        folderWatcher?.stop()
        folderWatcher = nil
        onChromeUpdate?()
    }

    /// Auto-mounts a file's parent folder the first time a file is opened, so
    /// the sidebar is populated without an explicit Open Folder.
    private func ensureFolderMounted(for fileURL: URL) {
        guard mountedFolder == nil else { rescanFolder(); return }
        let parent = fileURL.deletingLastPathComponent()
        mountedFolder = parent
        startFolderWatching()
        rescanFolder()
    }

    func setFolderSort(_ sort: FolderSort) {
        guard sort != folderSort else { return }
        folderSort = sort
        rescanFolder()
    }

    func toggleFolderView() { useTreeView.toggle() }

    private func startFolderWatching() {
        folderWatcher?.stop()
        guard let folder = mountedFolder else { return }
        let watcher = FolderWatcher(url: folder) { [weak self] in self?.rescanFolder() }
        folderWatcher = watcher
        watcher.start()
    }

    /// Re-scans the mounted folder off the main thread, then publishes.
    func rescanFolder() {
        guard let folder = mountedFolder else {
            folderTree = []
            folderFlat = []
            folderScanIsTruncated = false
            return
        }
        let sort = folderSort
        folderScanQueue.async { [weak self] in
            let snapshot = FolderScanner.snapshot(at: folder, sort: sort)
            DispatchQueue.main.async {
                guard let self, self.mountedFolder == folder else { return }
                self.folderTree = snapshot.tree
                self.folderFlat = snapshot.flat
                self.folderScanIsTruncated = snapshot.isTruncated
            }
        }
    }

    /// Files matching the current filename filter (fuzzy: space-separated terms
    /// matched as an ordered subsequence for quick narrowing).
    var filteredFolderFiles: [FolderNode] {
        let query = folderFilter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return folderFlat }
        let terms = query.lowercased().split(separator: " ").map(String.init)
        return folderFlat.filter { node in
            let name = node.name.lowercased()
            var idx = name.startIndex
            for term in terms {
                guard let r = name.range(of: term, range: idx..<name.endIndex) else { return false }
                idx = r.upperBound
            }
            return true
        }
    }

    var mountedFolderName: String { mountedFolder?.lastPathComponent ?? "Open Folder…" }
    var folderTruncationMessage: String? {
        folderScanIsTruncated ? "Showing first \(folderFlat.count) files" : nil
    }

    func refreshFolder() {
        // Folder browser now tracks an explicitly-mounted folder; opening a file
        // auto-mounts its parent the first time so the sidebar isn't empty.
        if let url = currentURL { ensureFolderMounted(for: url) }
    }

    // MARK: - Find & Replace

    func setFindQuery(_ query: String) {
        findQuery = query
        findCurrent()
    }

    private func findCurrent() { bridge?.find(findQuery, backward: false, caseSensitive: findCaseSensitive, wholeWord: findWholeWord, regexp: findRegexp) }
    func findNext() { bridge?.find(findQuery, backward: false, caseSensitive: findCaseSensitive, wholeWord: findWholeWord, regexp: findRegexp) }
    func findPrev() { bridge?.find(findQuery, backward: true, caseSensitive: findCaseSensitive, wholeWord: findWholeWord, regexp: findRegexp) }

    func showFind() { findVisible = true; replaceVisible = false }
    func showReplace() { findVisible = true; replaceVisible = true }
    func closeFind() { findVisible = false; replaceVisible = false; findStatus = ""; bridge?.clearFind() }
    func toggleFind() { findVisible.toggle(); if !findVisible { closeFind() } }

    func replaceNext() {
        guard !isFileLocked else { findStatus = "Unlock the document to replace text."; return }
        guard !findQuery.isEmpty else { return }
        bridge?.replace(findQuery, with: replaceText, all: false, caseSensitive: findCaseSensitive, wholeWord: findWholeWord, regexp: findRegexp) { [weak self] n in
            self?.findStatus = n > 0 ? "Replaced 1" : "Not found"
        }
    }

    func replaceAll() {
        guard !isFileLocked else { findStatus = "Unlock the document to replace text."; return }
        guard !findQuery.isEmpty else { return }
        bridge?.replace(findQuery, with: replaceText, all: true, caseSensitive: findCaseSensitive, wholeWord: findWholeWord, regexp: findRegexp) { [weak self] n in
            self?.findStatus = "Replaced \(n) occurrence\(n == 1 ? "" : "s")"
        }
    }

    func zoomIn() { setTextScale(zoom + 0.1) }
    func zoomOut() { setTextScale(zoom - 0.1) }
    func actualSize() { setTextScale(1.0) }
    func format(_ command: String) { bridge?.execCommand(command) }

    func printDocument() { bridge?.printDocument() }
    func undo() { bridge?.undo() }
    func redo() { bridge?.redo() }

    @discardableResult
    func copyCurrentFilePath() -> Bool {
        guard let path = documentTruth.absolutePath else { return false }
        pasteboardWriter(path)
        return true
    }

    @discardableResult
    func copyCurrentFileRelativePath() -> Bool {
        guard let path = documentTruth.relativePath else { return false }
        pasteboardWriter(path)
        return true
    }

    @discardableResult
    func copyCurrentGitDiffCommand() -> Bool {
        guard let command = documentTruth.gitDiffCommand else { return false }
        pasteboardWriter(command)
        return true
    }

    @discardableResult
    func revealCurrentFileInFinder() -> Bool {
        guard let path = documentTruth.absolutePath else { return false }
        revealInFinderHandler(URL(fileURLWithPath: path))
        return true
    }

    var commandPaletteItems: [CommandPaletteItem] {
        CommandPaletteCatalog.filter(CommandPaletteCatalog.items(), query: commandPaletteQuery)
    }

    func showCommandPalette() {
        commandPaletteQuery = ""
        commandPaletteSelection = 0
        commandPaletteVisible = true
    }

    /// Moves the palette's selection by `offset` commands, stopping at the first and the last.
    func moveCommandPaletteSelection(by offset: Int) {
        let count = commandPaletteItems.count
        guard count > 0 else { return }
        commandPaletteSelection = min(max(commandPaletteSelection + offset, 0), count - 1)
    }

    /// Runs the command the selection is on, the first one until the arrow keys move it.
    func performSelectedCommandPaletteItem() {
        let items = commandPaletteItems
        guard !items.isEmpty else { return }
        performCommandPaletteItem(items[min(commandPaletteSelection, items.count - 1)])
    }

    func closeCommandPalette() {
        commandPaletteVisible = false
        commandPaletteQuery = ""
    }

    func performCommandPaletteItem(_ item: CommandPaletteItem) {
        closeCommandPalette()
        performPaletteCommand(id: item.id)
    }

    private func performPaletteCommand(id: String) {
        if id.hasPrefix("theme.") {
            setTheme(id: String(id.dropFirst("theme.".count)))
            return
        }
        switch id {
        case "file.new": newDocument()
        case "file.open": openPanel()
        case "file.open-folder": openFolderPanel()
        case "file.save": save()
        case "file.save-as": saveAs()
        case "file.reveal-in-finder": revealCurrentFileInFinder()
        case "file.copy-path": copyCurrentFilePath()
        case "file.copy-relative-path": copyCurrentFileRelativePath()
        case "file.copy-git-diff-command": copyCurrentGitDiffCommand()
        case "file.export-html": exportHTML()
        case "file.export-pdf": exportPDF()
        case "file.print": printDocument()
        case "edit.command-palette": showCommandPalette()
        case "edit.find": showFind()
        case "edit.replace": showReplace()
        case "edit.find-next": findNext()
        case "edit.find-previous": findPrev()
        case "edit.paste-plain": pasteAsPlainText()
        case "edit.copy-markdown": copyAsMarkdown()
        case "edit.copy-html": copyAsHTML()
        case "format.bold": format("bold")
        case "format.italic": format("italic")
        case "format.strike": format("strike")
        case "format.code": format("code")
        case "format.link": format("link")
        case "paragraph.h1": format("h1")
        case "paragraph.h2": format("h2")
        case "paragraph.h3": format("h3")
        case "paragraph.h4": format("h4")
        case "paragraph.h5": format("h5")
        case "paragraph.h6": format("h6")
        case "paragraph.body": format("paragraph")
        case "paragraph.ul": format("ul")
        case "paragraph.ol": format("ol")
        case "paragraph.task": format("task")
        case "paragraph.quote": format("quote")
        case "paragraph.codeblock": format("codeblock")
        case "paragraph.table": format("table")
        case "paragraph.math": format("math")
        case "paragraph.hr": format("hr")
        case "view.source": setMode(mode == "sv" ? "ir" : "sv")
        case "view.focus": toggleFocusMode()
        case "view.typewriter": toggleTypewriter()
        case "view.toggle-sidebar": setSidebarVisible(!sidebarVisible)
        case "view.search-sidebar": setSidebarMode(.search); setSidebarVisible(true)
        case "view.files-sidebar": setSidebarMode(.files); setSidebarVisible(true)
        case "view.outline-sidebar": setSidebarMode(.outline); setSidebarVisible(true)
        case "view.actual-size": actualSize()
        case "view.zoom-in": zoomIn()
        case "view.zoom-out": zoomOut()
        case "help.about":
            Task { @MainActor in
                (NSApp.delegate as? AppDelegate)?.showAbout(nil)
            }
        case "help.whats-new":
            Task { @MainActor in
                (NSApp.delegate as? AppDelegate)?.showWhatsNew(nil)
            }
        case "help.check-updates":
            Task { @MainActor in
                (NSApp.delegate as? AppDelegate)?.checkForUpdates(nil)
            }
        case "help.open-latest-release":
            Task { @MainActor in
                (NSApp.delegate as? AppDelegate)?.openLatestReleasePage(nil)
            }
        case "help.keyboard-shortcuts":
            Task { @MainActor in
                (NSApp.delegate as? AppDelegate)?.showKeyboardShortcuts(nil)
            }
        default: break
        }
    }

    /// Releases the document's background resources when its window closes, so
    /// nothing keeps watching the filesystem after the window is gone.
    func teardown() {
        autosaveItem?.cancel()
        fileWatcher?.stop()
        fileWatcher = nil
        folderWatcher?.stop()
        folderWatcher = nil
        contentSearcher.cancel()
    }

    func copyAsMarkdown() {
        bridge?.copyAs("markdown")
    }

    func copyAsHTML() {
        bridge?.copyAs("html")
    }

    func copyAsPlainText() {
        bridge?.copyAs("plain")
    }

    func pasteAsPlainText() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        bridge?.insertText(text)
    }

    // MARK: - Folder content search (Search tab)

    func runFolderSearch() {
        let query = searchQuery
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        searchResults = []
        searchWasTruncated = false
        searchWasCancelled = false
        searchSkippedUnreadableCount = 0
        searchSkippedBinaryCount = 0
        searchError = nil
        guard let folder = mountedFolder ?? currentURL?.deletingLastPathComponent(),
              !trimmed.isEmpty else {
            searching = false
            contentSearcher.cancel()
            return
        }
        if let error = ContentSearcher.regexError(
            trimmed,
            caseSensitive: searchCaseSensitive,
            wholeWord: searchWholeWord,
            regexp: searchRegexp
        ) {
            searching = false
            contentSearcher.cancel()
            searchError = "Invalid regular expression: \(error)"
            return
        }
        if mountedFolder == nil { mountedFolder = folder }
        searching = true
        contentSearcher.search(query, in: folder,
                               caseSensitive: searchCaseSensitive, wholeWord: searchWholeWord, regexp: searchRegexp,
                               onResult: { [weak self] result in self?.appendSearchResult(result) },
                               onComplete: { [weak self] completion in
                                   self?.searchWasTruncated = completion.isTruncated
                                   self?.searchWasCancelled = completion.isCancelled
                                   self?.searchSkippedUnreadableCount = completion.skippedUnreadableCount
                                   self?.searchSkippedBinaryCount = completion.skippedBinaryCount
                                   self?.searching = false
                               })
    }

    func cancelFolderSearch() {
        guard searching else { return }
        contentSearcher.cancel()
        searching = false
        searchWasCancelled = true
    }

    private func appendSearchResult(_ result: SearchResult) {
        searchResults.append(result)
        searchResults.sort { a, b in
            if a.nameMatched != b.nameMatched { return a.nameMatched }
            if a.count != b.count { return a.count > b.count }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    var searchSkippedMessage: String? {
        Self.searchSkippedMessage(
            unreadableCount: searchSkippedUnreadableCount,
            binaryCount: searchSkippedBinaryCount
        )
    }

    static func searchSkippedMessage(unreadableCount: Int, binaryCount: Int) -> String? {
        let skipped = unreadableCount + binaryCount
        guard skipped > 0 else { return nil }
        var parts: [String] = []
        if unreadableCount > 0 {
            parts.append("\(unreadableCount) unreadable")
        }
        if binaryCount > 0 {
            parts.append("\(binaryCount) binary")
        }
        return "Skipped \(parts.joined(separator: ", ")) file\(skipped == 1 ? "" : "s")"
    }

    func openSearchResult(_ result: SearchResult) {
        if let snippet = result.snippets.first {
            openSearchResult(result, snippet: snippet)
        } else {
            openFile(result.url)
        }
    }

    func openSearchResult(_ result: SearchResult, snippet: SearchSnippet) {
        let reveal: () -> Void = { [weak self] in
            self?.revealSearchResult(snippet)
        }
        if result.url == currentURL {
            reveal()
        } else {
            open(url: result.url, afterOpen: reveal)
        }
    }

    private func revealSearchResult(_ snippet: SearchSnippet) {
        let query = searchQuery.trimmingCharacters(in: .whitespaces)
        findVisible = true
        findQuery = query
        findCaseSensitive = searchCaseSensitive
        findWholeWord = searchWholeWord
        findRegexp = searchRegexp
        findStatus = "Line \(snippet.lineNumber)"
        bridge?.revealSearchMatch(
            lineNumber: snippet.lineNumber,
            sourceColumn: snippet.sourceMatchStart,
            sourceLength: snippet.sourceMatchLength,
            matchOrdinal: snippet.matchOrdinal,
            matchedText: snippet.matchedText,
            query: query,
            caseSensitive: searchCaseSensitive,
            wholeWord: searchWholeWord,
            regexp: searchRegexp
        )
    }

    // MARK: - Helpers

    private func pushMarkdown(_ markdown: String) {
        if isReady {
            bridge?.setDocBase(currentURL?.deletingLastPathComponent().path)
            bridge?.setMarkdown(markdown)
        } else {
            pendingMarkdown = markdown
        }
    }

    func confirmDiscard(then proceed: @escaping () -> Void) {
        guard isDirty else { proceed(); return }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes made to \(windowTitle)?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        switch AppModel.askAboutUnsavedWork(in: [self], ask: { alert.runModal() }) {
        case .alertFirstButtonReturn: performSave { ok in if ok { proceed() } }
        case .alertSecondButtonReturn: proceed()
        default: break
        }
    }

    private func runSavePanel(defaultName: String, types: [UTType] = AppModel.mdTypes,
                              completion: @escaping (URL?) -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = types
        panel.nameFieldStringValue = defaultName
        panel.canCreateDirectories = true
        completion(panel.runModal() == .OK ? panel.url : nil)
    }

    private func presentError(_ message: String, _ error: Error) {
        if let presentErrorHandler {
            presentErrorHandler(message, error)
            return
        }
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.runModal()
    }

    private static func isMarkdownURL(_ url: URL) -> Bool {
        ["md", "markdown", "mdown", "mkd", "mdtext"].contains(url.pathExtension.lowercased())
    }

    private func captureTelemetry(
        _ event: String,
        properties: [String: OuroMDTelemetryValue] = [:]
    ) {
        if let telemetryHandler {
            telemetryHandler(event, properties)
            return
        }
        Task { @MainActor in
            OuroMDTelemetry.shared.capture(event, properties: properties)
        }
    }
}
