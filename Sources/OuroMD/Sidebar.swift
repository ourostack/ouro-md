import OuroHX
import OuroMDAppSupport
import SwiftUI

enum SidebarMode: String {
    case outline
    case files
    case search
}

struct OutlineItem: Identifiable {
    let id = UUID()
    let index: Int
    let level: Int
    let text: String
}

/// Headings nested into a tree by level, for a collapsible outline.
struct OutlineNode: Identifiable {
    /// The headings above this one and its own, by text, with a count for a repeated name. The outline is rebuilt
    /// as somebody types, so what they opened or closed has to be found again by name.
    let id: [String]
    let item: OutlineItem
    var children: [OutlineNode]?

    /// The top two levels start open, so a title over its sections shows them and what is under each.
    var startsOpen: Bool { id.count <= 2 }

    static func build(from items: [OutlineItem]) -> [OutlineNode] {
        var index = 0
        func parse(minLevel: Int, under parent: [String]) -> [OutlineNode] {
            var nodes: [OutlineNode] = []
            var seen: [String: Int] = [:]
            while index < items.count {
                let item = items[index]
                if item.level < minLevel { break }
                index += 1
                let repeats = seen[item.text, default: 0]
                seen[item.text] = repeats + 1
                let id = parent + ["\(repeats) \(item.text)"]
                let children = parse(minLevel: item.level + 1, under: id)
                nodes.append(OutlineNode(id: id, item: item, children: children.isEmpty ? nil : children))
            }
            return nodes
        }
        return parse(minLevel: 1, under: [])
    }
}

/// One heading in the outline and, while it is open, the headings under it.
private struct OutlineBranch<Row: View>: View {
    let node: OutlineNode
    /// Only what the reader changed by hand, by node id.
    @Binding var changed: [[String]: Bool]
    let row: (OutlineItem) -> Row

    var body: some View {
        if let children = node.children {
            DisclosureGroup(isExpanded: Binding(
                get: { changed[node.id] ?? node.startsOpen },
                set: { changed[node.id] = $0 }
            )) {
                ForEach(children) { OutlineBranch(node: $0, changed: $changed, row: row) }
            } label: {
                row(node.item)
            }
        } else {
            row(node.item)
        }
    }
}

struct FolderItem: Identifiable {
    let id = UUID()
    let name: String
    let url: URL
    let isCurrent: Bool
}

/// Left sidebar: document outline (from rendered headings) or the mounted folder.
struct SidebarView: View {
    @ObservedObject var model: AppModel
    @State private var outlineChanged: [[String]: Bool] = [:]

    var body: some View {
        VStack(spacing: 0) {
            Picker("Sidebar section", selection: Binding(get: { model.sidebarMode }, set: { model.setSidebarMode($0) })) {
                Text("Outline").tag(SidebarMode.outline)
                Text("Files").tag(SidebarMode.files)
                Text("Search").tag(SidebarMode.search)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Sidebar section")
            .padding(8)
            Divider()
            switch model.sidebarMode {
            case .outline: outlineList
            case .files: FolderBrowserView(model: model)
            case .search: SearchPanelView(model: model)
            }
        }
        .frame(minWidth: 190)
    }

    @ViewBuilder private var outlineList: some View {
        VStack(spacing: 0) {
            if !model.outlineItems.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease").font(.system(size: 11)).foregroundStyle(.secondary)
                    TextField("Filter", text: Binding(get: { model.outlineFilter }, set: { model.outlineFilter = $0 }))
                        .textFieldStyle(.plain).font(.system(size: 12))
                        .accessibilityLabel("Filter outline")
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                Divider()
            }
            if model.outlineItems.isEmpty {
                placeholder("No headings")
            } else if !model.outlineFilter.isEmpty {
                if model.filteredOutline.isEmpty {
                    placeholder("No matches")
                } else {
                    List(model.filteredOutline) { item in
                        outlineRow(item, indent: true)
                    }
                    .listStyle(.sidebar)
                }
            } else {
                List {
                    ForEach(model.outlineTree) { node in
                        OutlineBranch(node: node, changed: $outlineChanged) { outlineRow($0, indent: false) }
                    }
                }
                .listStyle(.sidebar)
                .onChange(of: model.currentURL) { outlineChanged = [:] }
            }
        }
    }

    private func outlineRow(_ item: OutlineItem, indent: Bool) -> some View {
        let isActive = item.index == model.activeHeadingIndex
        return Text(item.text.isEmpty ? "Untitled" : item.text)
            .font(.system(size: 12))
            .fontWeight(isActive ? .semibold : .regular)
            .foregroundStyle(isActive ? Color.accentColor : Color.primary)
            .lineLimit(1)
            .padding(.leading, indent ? CGFloat(max(0, item.level - 1)) * 12 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { model.selectHeading(index: item.index) }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.selectHeading(index: item.index) }
    }

    private func placeholder(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text).font(.system(size: 12)).foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// File browser for the mounted folder: filename filter, tree or list view, and
/// a footer showing the folder name + new-file + view toggle.
struct FolderBrowserView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Search by file name", text: Binding(
                    get: { model.folderFilter }, set: { model.folderFilter = $0 }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .accessibilityLabel("Search by file name")
                if !model.folderFilter.isEmpty {
                    Button { model.folderFilter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.tertiary)
                        .accessibilityLabel("Clear filter")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            Divider()

            if let message = model.folderTruncationMessage {
                SidebarNotice("Folder scan limited", description: message, tone: .warning)
            }

            content

            Divider()
            footer
        }
    }

    @ViewBuilder private var content: some View {
        if model.mountedFolder == nil {
            SidebarEmptyState("No folder open", systemImage: "folder", description: "Open a folder to browse and search its Markdown files.") {
                OuroButton("Open Folder…", variant: .soft, size: .sm) { model.openFolderPanel() }
            }
        } else if !model.folderFilter.isEmpty {
            if model.filteredFolderFiles.isEmpty {
                SidebarEmptyState("No matching files", systemImage: "magnifyingglass", description: "No file name here contains “\(model.folderFilter)”.")
            } else {
                List(model.filteredFolderFiles) { fileRow($0, showParent: true) }.listStyle(.sidebar)
            }
        } else if model.useTreeView {
            List(model.folderTree, children: \.children) { node in nodeRow(node) }.listStyle(.sidebar)
        } else if model.folderFlat.isEmpty {
            SidebarEmptyState("No Markdown files here", systemImage: "doc.text", description: "This folder and its subfolders have no Markdown files.")
        } else {
            let duplicateNames = FolderDisplay.duplicateNames(in: model.folderFlat)
            List(model.folderFlat) { fileRow($0, showParent: FolderDisplay.hasDuplicateName($0, duplicateNames: duplicateNames)) }.listStyle(.sidebar)
        }
    }

    @ViewBuilder private func nodeRow(_ node: FolderNode) -> some View {
        if node.isDirectory {
            Label(node.name, systemImage: "folder").font(.system(size: 12)).lineLimit(1)
        } else {
            fileRow(node, showParent: false)
        }
    }

    private func fileRow(_ node: FolderNode, showParent: Bool) -> some View {
        let isCurrent = node.url == model.currentURL
        let accessibilityLabel = FolderDisplay.accessibilityLabel(for: node, under: model.mountedFolder, includeParent: showParent)
        return HStack(spacing: 6) {
            Image(systemName: "doc.text").foregroundStyle(isCurrent ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 0) {
                Text(node.name).font(.system(size: 12)).lineLimit(1)
                if showParent, let folder = model.mountedFolder {
                    Text(FolderDisplay.parentHint(node.url, under: folder))
                        .font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
        }
        .fontWeight(isCurrent ? .semibold : .regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { model.openFile(node.url) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAction { model.openFile(node.url) }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button { model.toggleFolderView() } label: {
                Image(systemName: model.useTreeView ? "list.bullet" : "list.bullet.indent")
            }
            .buttonStyle(.plain)
            .help(model.useTreeView ? "Switch to File List view" : "Switch to File Tree view")
            .accessibilityLabel(model.useTreeView ? "Switch to File List view" : "Switch to File Tree view")

            Spacer(minLength: 0)
            Button { model.openFolderPanel() } label: {
                Text(model.mountedFolderName).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Folder")
            .accessibilityValue(model.mountedFolderName)
            Spacer(minLength: 0)

            Menu {
                ForEach(FolderSort.allCases, id: \.self) { sort in
                    Button { model.setFolderSort(sort) } label: {
                        Label(sort.label, systemImage: model.folderSort == sort ? "checkmark" : "")
                    }
                }
            } label: { Image(systemName: "arrow.up.arrow.down") }
            .menuStyle(.borderlessButton).frame(width: 22)
            .help("Sort")
            .accessibilityLabel("Sort files")

            Button { model.newFileInMountedFolder() } label: { Image(systemName: "plus") }
                .buttonStyle(.plain).help("New File")
                .accessibilityLabel("New File")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

}

/// Ouro UI's empty state, centred in the sidebar's free height.
private struct SidebarEmptyState<Action: View>: View {
    let title: String
    let systemImage: String
    let description: String
    let action: Action

    init(_ title: String, systemImage: String, description: String, @ViewBuilder action: () -> Action) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
        self.action = action()
    }

    var body: some View {
        OuroEmptyState(title, systemImage: systemImage, description: description) { action }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension SidebarEmptyState where Action == EmptyView {
    init(_ title: String, systemImage: String, description: String) {
        self.init(title, systemImage: systemImage, description: description) { EmptyView() }
    }
}

/// Ouro UI's banner, inset from the sidebar's edges, for a notice about the folder or the search.
private struct SidebarNotice: View {
    let title: String
    let description: String?
    let tone: OuroTone

    init(_ title: String, description: String? = nil, tone: OuroTone) {
        self.title = title
        self.description = description
        self.tone = tone
    }

    var body: some View {
        OuroBanner(title, description: description, tone: tone)
            .padding(8)
    }
}

/// Whole-folder content search: query + options + streaming results with
/// highlighted match snippets, click to open.
struct SearchPanelView: View {
    @ObservedObject var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Search text in folder", text: Binding(get: { model.searchQuery }, set: { model.searchQuery = $0 }))
                    .textFieldStyle(.plain).font(.system(size: 12)).focused($focused)
                    .onSubmit { model.runFolderSearch() }
                    .accessibilityLabel("Search text in folder")
                if model.searching {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                        .accessibilityLabel("Searching folder")
                    Button { model.cancelFolderSearch() } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
                    .help("Cancel Search")
                    .accessibilityLabel("Cancel search")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            HStack(spacing: 6) {
                opt("Aa", model.searchCaseSensitive, "Case Sensitive") { model.searchCaseSensitive.toggle(); model.runFolderSearch() }
                opt("Word", model.searchWholeWord, "Whole Word") { model.searchWholeWord.toggle(); model.runFolderSearch() }
                opt(".*", model.searchRegexp, "Regular Expression") { model.searchRegexp.toggle(); model.runFolderSearch() }
                Spacer()
                Button("Search") { model.runFolderSearch() }
                    .controlSize(.small)
                    .accessibilityLabel("Search folder")
            }
            .padding(.horizontal, 8).padding(.bottom, 6)
            if let error = model.searchError {
                SidebarNotice("Search error", description: error, tone: .destructive)
            }
            if model.searchWasTruncated {
                SidebarNotice("Search limited", description: "Searched the first \(FolderScanner.maxFiles) files.", tone: .warning)
            }
            if model.searchWasCancelled {
                SidebarNotice("Search cancelled", tone: .secondary)
            }
            if let message = model.searchSkippedMessage {
                SidebarNotice("Search skipped files", description: message, tone: .warning)
            }
            Divider()
            results
        }
        .onAppear { focused = true }
    }

    @ViewBuilder private var results: some View {
        if model.searchError != nil {
            VStack { Spacer()
                Text("Fix the search pattern")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
                Spacer() }.frame(maxWidth: .infinity)
        } else if model.searchResults.isEmpty {
            VStack { Spacer()
                Text(model.searching ? "Searching…" : (model.searchQuery.isEmpty ? "Search the open folder" : "No matches"))
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
                Spacer() }.frame(maxWidth: .infinity)
        } else {
            List {
                ForEach(model.searchResults) { result in
                    Section {
                        OuroItem(result.name, description: result.parent, size: .sm, onPress: { model.openSearchResult(result) }) {
                            if result.count > 0 {
                                Text("\(result.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel(result.count == 1 ? "1 match" : "\(result.count) matches")
                            }
                        }
                        ForEach(result.snippets) { snippet in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(highlighted(snippet))
                                    .font(.system(size: 11)).lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { model.openSearchResult(result, snippet: snippet) }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityLabel("Open \(result.name) at line \(snippet.lineNumber)")
                            .accessibilityAction { model.openSearchResult(result, snippet: snippet) }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    private func highlighted(_ snippet: SearchSnippet) -> AttributedString {
        var attr = AttributedString(snippet.text)
        let chars = attr.characters
        guard snippet.matchStart >= 0, snippet.matchLength > 0,
              let start = chars.index(chars.startIndex, offsetBy: snippet.matchStart, limitedBy: chars.endIndex),
              let end = chars.index(start, offsetBy: snippet.matchLength, limitedBy: chars.endIndex) else {
            return attr
        }
        attr[start..<end].backgroundColor = .yellow.opacity(0.45)
        attr[start..<end].font = .system(size: 11, weight: .semibold)
        return attr
    }

    private func opt(_ label: String, _ isOn: Bool, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(isOn ? Color.accentColor.opacity(0.3) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain).help(help)
        .accessibilityLabel(help)
        .accessibilityValue(isOn ? "on" : "off")
    }
}

/// The editor surface plus an optional find bar overlay.
struct EditorPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GeometryReader { geometry in
            editor(topInset: geometry.safeAreaInsets.top)
        }
        .frame(minWidth: 400, minHeight: 320)
    }

    /// Only the document backdrop extends under native chrome. Floating editor
    /// controls stay in the safe area; flow and scroll padding keep editing clear.
    @ViewBuilder private func editor(topInset: CGFloat) -> some View {
        // Under a notice the page starts below the bar, so it has no title to keep clear of.
        let inset = model.notice == nil ? topInset : 0
        VStack(spacing: 0) {
            if let notice = model.notice {
                DocumentNoticeBar(model: model, notice: notice)
            }
            ZStack {
                if SystemDesign.usesGlass {
                    EditorWebView(model: model, headerInset: inset)
                        .ignoresSafeArea(.container, edges: .top)
                    if inset > 0 {
                        VStack(spacing: 0) {
                            DocumentHeaderBackdrop().frame(height: inset)
                            Spacer(minLength: 0)
                        }
                        .ignoresSafeArea(.container, edges: .top)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                } else {
                    EditorWebView(model: model)
                }
                if SystemDesign.usesGlass && model.statusBarVisible && !model.focusMode {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            DocumentStatusBar(model: model)
                        }
                    }
                    .padding(12)
                }
                VStack {
                    HStack {
                        Spacer()
                        if model.findVisible {
                            FindBar(model: model)
                                .padding([.top, .trailing], 10)
                        }
                    }
                    Spacer()
                }
                if model.commandPaletteVisible {
                    GeometryReader { proxy in
                        CommandPaletteView(model: model)
                            .frame(width: min(420, max(280, proxy.size.width - 32)))
                            .position(x: proxy.size.width / 2, y: min(max(170, proxy.size.height * 0.36), proxy.size.height / 2))
                    }
                }
            }
            if model.statusBarVisible && !model.focusMode && !SystemDesign.usesGlass {
                HStack {
                    Spacer()
                    DocumentStatusBar(model: model)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.regularMaterial)
                .overlay(Divider(), alignment: .top)
            }
        }
    }
}

/// Says what happened to the file, above the page, with the ways to put it right.
struct DocumentNoticeBar: View {
    @ObservedObject var model: AppModel
    let notice: DocumentNotice

    var body: some View {
        Group {
            switch notice {
            case .changedOnDisk:
                OuroBanner("\(model.windowTitle) changed on disk",
                           description: "Another program changed this file while you had unsaved edits. Nothing is saved until you choose.",
                           tone: .warning) {
                    HStack(spacing: 8) {
                        OuroButton("Keep My Edits", variant: .soft, size: .sm) { model.keepEdits() }
                        OuroButton("Reload from Disk", variant: .soft, size: .sm) { model.reloadFromDisk() }
                            .disabled(model.writingToolsActive)
                    }
                }
            case let .couldNotSave(reason):
                OuroBanner("Could not save \(model.windowTitle)",
                           description: "\(reason) Your edits are only in this window until a save works.",
                           tone: .destructive) {
                    HStack(spacing: 8) {
                        OuroButton("Try Again", variant: .soft, size: .sm) { model.save() }
                        OuroButton("Save As…", variant: .soft, size: .sm) { model.saveAs() }
                    }
                }
            case let .couldNotOpen(name):
                OuroBanner("Could not open \(name)",
                           description: "It was moved or deleted, or it isn’t a text file Ouro MD can read.",
                           tone: .warning, onDismiss: { model.dismissCouldNotOpen() }) {
                    OuroButton("Open…", variant: .soft, size: .sm) { model.openPanel() }
                }
            }
        }
        .padding(8)
        .background(Color(nsColor: NSColor(hex: model.theme.backgroundHex) ?? .windowBackgroundColor), ignoresSafeAreaEdges: .top)
    }
}

struct DocumentStatusBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Text("\(model.wordCount) words")
            Text("\(model.charCount) chars")
            Text(model.mode == "sv" ? "Source" : "Rich")
            Text(model.theme.displayName)
            if model.isDirty { Text("Edited") }
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, SystemDesign.usesGlass ? 10 : 8)
        .padding(.vertical, SystemDesign.usesGlass ? 5 : 4)
        .glassSurface(cornerRadius: SystemDesign.usesGlass ? 12 : 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Document status")
        .accessibilityValue("\(model.wordCount) words, \(model.charCount) characters, \(model.mode == "sv" ? "Source" : "Rich"), \(model.theme.displayName)\(model.isDirty ? ", edited" : "")")
    }
}

struct CommandPaletteView: View {
    @ObservedObject var model: AppModel
    @FocusState private var focused: Bool
    @State private var keys: CommandPaletteKeyMonitor?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "command")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                TextField("Command", text: Binding(get: { model.commandPaletteQuery }, set: { model.commandPaletteQuery = $0 }))
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { model.performSelectedCommandPaletteItem() }
                    .accessibilityLabel("Command")
                Button { model.closeCommandPalette() } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close command palette")
            }
            Divider()
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(model.commandPaletteItems.enumerated()), id: \.element.id) { index, item in
                            let selected = index == model.commandPaletteSelection
                            Button {
                                model.performCommandPaletteItem(item)
                            } label: {
                                HStack(spacing: 8) {
                                    Text(item.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                    Spacer()
                                    if let shortcut = item.shortcut {
                                        ShortcutBadge(text: shortcut)
                                    }
                                }
                                .contentShape(Rectangle())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(selected ? Color.accentColor.opacity(0.18) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .id(item.id)
                            .accessibilityLabel(item.shortcut.map { "\(item.title), \(spokenShortcut($0))" } ?? item.title)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                .frame(maxHeight: 260)
                .onChange(of: model.commandPaletteSelection) { _, index in
                    let items = model.commandPaletteItems
                    if items.indices.contains(index) { scroller.scrollTo(items[index].id) }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .glassSurface(cornerRadius: SystemDesign.usesGlass ? 18 : 8, elevated: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command palette")
        .onAppear { focused = true }
        // The arrow keys belong to the palette only while its field has focus: click into the document with the
        // palette still showing and they move the cursor there again.
        .onChange(of: focused) { _, isFocused in
            if isFocused {
                if keys == nil {
                    keys = CommandPaletteKeyMonitor { [model] offset in model.moveCommandPaletteSelection(by: offset) }
                }
                keys?.install()
            } else {
                keys?.invalidate()
            }
        }
        .onDisappear {
            keys?.invalidate()
            keys = nil
        }
        .onExitCommand { model.closeCommandPalette() }
    }

}

private struct FindBar: View {
    @ObservedObject var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11))
                TextField("Find", text: Binding(get: { model.findQuery }, set: { model.setFindQuery($0) }))
                    .textFieldStyle(.plain).frame(width: 150).focused($focused)
                    .onSubmit { model.findNext() }
                    .accessibilityLabel("Find")
                optionButton("Aa", isOn: model.findCaseSensitive, help: "Case Sensitive") { model.findCaseSensitive.toggle(); model.findNext() }
                optionButton("Word", isOn: model.findWholeWord, help: "Whole Word") { model.findWholeWord.toggle(); model.findNext() }
                Button { model.findPrev() } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain)
                    .accessibilityLabel("Previous match")
                Button { model.findNext() } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain)
                    .accessibilityLabel("Next match")
                Button { model.replaceVisible.toggle() } label: { Image(systemName: "arrow.2.squarepath") }
                    .buttonStyle(.plain).help("Toggle Replace")
                    .accessibilityLabel("Toggle Replace")
                Button { model.closeFind() } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                    .accessibilityLabel("Close Find")
            }
            if model.replaceVisible {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.uturn.forward").foregroundStyle(.secondary).font(.system(size: 11))
                    TextField("Replace", text: Binding(get: { model.replaceText }, set: { model.replaceText = $0 }))
                        .textFieldStyle(.plain).frame(width: 150)
                        .accessibilityLabel("Replace")
                    Button("Replace") { model.replaceNext() }.controlSize(.small)
                    Button("All") { model.replaceAll() }.controlSize(.small)
                }
            }
            if !model.findStatus.isEmpty {
                Text(model.findStatus).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10).padding(.vertical, 7)
        .glassSurface(cornerRadius: SystemDesign.usesGlass ? 14 : 8)
        .onAppear { focused = true }
    }

    private func optionButton(_ label: String, isOn: Bool, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(isOn ? Color.accentColor.opacity(0.3) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain).help(help)
        .accessibilityLabel(help)
        .accessibilityValue(isOn ? "on" : "off")
    }
}
