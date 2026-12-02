// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit
import QuickLookUI
import SwiftUI

private let fileDragType = NSPasteboard.PasteboardType("dev.ry3ng.genieterm.file")

private final class RemoteFilePromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    let source: FileLocation
    let store: NativeFileStore

    init(_ entry: FileEntry, store: NativeFileStore) {
        source = entry.location
        self.store = store
        super.init()
        fileType = entry.directory ? "public.folder" : "public.data"
        delegate = self
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [fileDragType]
    }
    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == fileDragType ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == fileDragType { return try? JSONEncoder().encode(source) }
        return super.pasteboardPropertyList(forType: type)
    }
    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String { source.name }
    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        Task { @MainActor in
            do {
                guard let entry = try await store.stat(source) else { throw FileProblem("Source is unavailable.") }
                try await store.copy(entry, to: FileLocation(url.path), replacing: nil) { _ in }
                completionHandler(nil)
            } catch { completionHandler(error) }
        }
    }
}

@MainActor
private final class FileTable: NSTableView {
    weak var pane: NativeFilesView?

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        if index < 0 { deselectAll(nil) }
        else if !selectedRowIndexes.contains(index) {
            selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        return pane?.actionsMenu()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: pane?.openSelection()
        case 51, 117: pane?.removeSelection()
        case 49: pane?.previewSelection()
        default: super.keyDown(with: event)
        }
    }

    @objc func copy(_ sender: Any?) { pane?.copySelection() }
    @objc func paste(_ sender: Any?) { pane?.pasteSelection() }
}

@MainActor
final class NativeFilesView: NativeToolView, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate {
    let store: NativeFileStore
    private let table = FileTable()
    private let folderView = NSScrollView()
    private(set) var location: FileLocation
    private(set) var current: FileEntry?
    private var entries: [FileEntry] = []
    private(set) var visible: [FileEntry] = []
    private(set) var editor: NSTextView?
    private(set) var advanced: AdvancedEditor?
    private var switchingEditor = false
    private var original: Data?
    private var pageIndex: Int64?
    private var searchBar: PageSearchBar?
    private var lastMatch: (query: String, offset: Int64)?
    private(set) var searching: Task<Void, Never>?
    private var pageCount: Int64 { max(0, (current?.size ?? 1) - 1) / NativeFileStore.pageSize + 1 }
    private let pageBack = NSButton(title: "Previous", target: nil, action: nil)
    private let pageNext = NSButton(title: "Next", target: nil, action: nil)
    private var temporaryPreview: URL?
    private var quickLook: QLPreviewView?
    private var history: [FileLocation] = []
    private var cursor = -1
    private var editing = false
    private var showHidden: Bool
    private(set) var dirty = false
    private var saving = false
    private var mutating = false
    private(set) var reading: Task<Void, Never>? {
        didSet {
            let label = reading == nil ? "Reload" : "Stop opening"
            reloadButton?.image = NSImage(systemSymbolName: reading == nil ? "arrow.clockwise" : "xmark", accessibilityDescription: nil)
            reloadButton?.setAccessibilityLabel(label)
            reloadButton?.toolTip = label
        }
    }
    private var reloadButton: NSButton?
    private let retryButton = NSButton(title: "Retry Open", target: nil, action: nil)
    private var retryOpen: (() -> Void)? { didSet { retryButton.isHidden = retryOpen == nil } }
    private(set) var transfer: Task<Void, Never>?
    private var remaining: ArraySlice<FileLocation> = []
    private var transferTarget: FileLocation?
    private var total = 0
    private var skipped = 0
    enum TransferChoice { case keepBoth, skip, cancel, replace }
    private var decision: CheckedContinuation<TransferChoice, Never>?
    private(set) var conflictID: UUID?
    private var progressID: UUID?
    private let progress = NSProgressIndicator()
    private let transferButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var backButton: NSButton!
    private var nextButton: NSButton!
    private var saveButton: NSButton!
    private var toggleButton: NSButton!
    private var moreButton: NSButton!
    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    override init(client: WaveClient, block: [String: Any], settings: [String: Any], open: @escaping ([String: Any]) -> Void) {
        store = NativeFileStore(client: client)
        let config = block["meta"] as? [String: Any] ?? [:]
        location = Self.path(in: config)
        showHidden = settings["preview:showhiddenfiles"] as? Bool ?? true
        super.init(client: client, block: block, settings: settings, open: open)
        backButton = addButton("chevron.left", "Back", #selector(back))
        nextButton = addButton("chevron.right", "Forward", #selector(forward))
        addButton("arrow.up", "Enclosing folder", #selector(up))
        reloadButton = addButton("arrow.clockwise", "Reload", #selector(reload))
        toolbar.addArrangedSubview(address)
        address.placeholderString = "Path or genie://connection/path"
        address.action = #selector(go)
        toggleButton = addButton("eye", "Switch preview and editor", #selector(togglePreview))
        saveButton = addButton("square.and.arrow.down", "Save", #selector(saveDocument(_:)))
        moreButton = addButton("ellipsis.circle", "File actions", #selector(more))
        progress.style = .bar
        progress.controlSize = .small
        progress.widthAnchor.constraint(equalToConstant: 68).isActive = true
        footer.addArrangedSubview(progress)
        transferButton.target = self
        transferButton.action = #selector(transferAction)
        transferButton.bezelStyle = .rounded
        transferButton.controlSize = .small
        footer.addArrangedSubview(transferButton)
        retryButton.target = self
        retryButton.action = #selector(retryNavigation)
        retryButton.controlSize = .small
        retryButton.isHidden = true
        footer.addArrangedSubview(retryButton)
        for button in [pageBack, pageNext] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.action = #selector(turnPage(_:))
            button.isHidden = true
            footer.addArrangedSubview(button)
        }
        progress.isHidden = true
        transferButton.isHidden = true
        setupDirectory()
        navigate(location, edit: requestedEdit, persist: false)
    }

    required init?(coder: NSCoder) { nil }

    private static func path(in meta: [String: Any]) -> FileLocation {
        FileLocation(meta["file"] as? String ?? "~", connection: meta["connection"] as? String ?? "")
    }
    private var codeEditor: Bool { meta["view"] as? String == "codeeditor" }
    private var requestedEdit: Bool? { meta["edit"] as? Bool }
    private var folder: FileLocation { current?.directory == true ? location : location.parent }
    private var selected: [FileEntry] {
        if let current, !current.directory { return [current] }
        return table.selectedRowIndexes.compactMap { visible.indices.contains($0) ? visible[$0] : nil }
    }

    private func setupDirectory() {
        table.pane = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 24
        table.target = self
        table.doubleAction = #selector(openSelection)
        table.delegate = self
        table.dataSource = self
        table.registerForDraggedTypes([fileDragType, .fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        for (name, width) in [("Name", 240), ("Size", 90), ("Modified", 136)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(name))
            column.title = name
            column.width = CGFloat(width)
            column.minWidth = name == "Name" ? 120 : 64
            column.resizingMask = name == "Name" ? [.userResizingMask, .autoresizingMask] : [.userResizingMask]
            column.sortDescriptorPrototype = NSSortDescriptor(key: name, ascending: true)
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        applyDefaultSort()
        folderView.documentView = table
        folderView.hasVerticalScroller = true
        folderView.hasHorizontalScroller = true
        folderView.autohidesScrollers = true
    }

    private func applyDefaultSort() {
        let key = settings["preview:defaultsort"] as? String ?? "name"
        let column = ["modtime": "Modified", "modified": "Modified", "size": "Size"][key] ?? "Name"
        table.sortDescriptors = [NSSortDescriptor(key: column, ascending: key != "modtime")]
    }

    private func updateButtons() {
        backButton.isEnabled = cursor > 0
        nextButton.isEnabled = cursor + 1 < history.count
        saveButton.isHidden = !editing || current?.readOnly == true
        saveButton.isEnabled = dirty && !saving && !switchingEditor
        let canEditPage = pageIndex != nil && (current?.size ?? Int64.max) <= NativeFileStore.editLimit
        toggleButton.isHidden = (original == nil && !canEditPage) || current?.readOnly == true
        toggleButton.image = NSImage(systemSymbolName: editing ? "eye" : "pencil", accessibilityDescription: nil)
        pageBack.isHidden = pageIndex == nil
        pageNext.isHidden = pageIndex == nil
        pageBack.isEnabled = (pageIndex ?? 0) > 0
        pageNext.isEnabled = (pageIndex ?? 0) < pageCount - 1
    }

    @objc private func go() {
        do { navigate(try folder.parse(address.stringValue)) }
        catch {
            retryOpen = nil
            message(error.localizedDescription, error: true)
            address.selectText(nil)
        }
    }
    @objc private func back() { if cursor > 0 { navigate(history[cursor - 1], index: cursor - 1) } }
    @objc private func forward() { if cursor + 1 < history.count { navigate(history[cursor + 1], index: cursor + 1) } }
    @objc private func up() { navigate(location.parent) }
    @objc private func retryNavigation() { retryOpen?() }
    @objc private func reload() {
        guard let reading else { navigate(location, edit: cursor < 0 ? requestedEdit : editing); return }
        reading.cancel()
        self.reading = nil
        editor?.isEditable = editing
        address.stringValue = location.display
        updateButtons()
        if transfer == nil { message("Opening cancelled") }
    }
    @objc private func togglePreview() { navigate(location, edit: !editing) }

    func navigate(_ target: FileLocation, edit: Bool? = nil, index: Int? = nil, persist: Bool = true) {
        if advanced != nil, !saving, !switchingEditor {
            Task {
                if await switchEditor(advanced: false) { navigate(target, edit: edit, index: index, persist: persist) }
            }
            return
        }
        guard !disposed, mayLeaveEditor() else { address.stringValue = location.display; return }
        retryOpen = nil
        cancelSearch()
        let edit = edit ?? (codeEditor ? true : nil)
        reading?.cancel()
        address.stringValue = target.display
        if transfer == nil { message("Opening " + target.name + "…") }
        // Prevent a keystroke arriving during asynchronous navigation from being discarded.
        editor?.isEditable = false
        reading = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.store.connect(target)
                let info = try await self.store.stat(target)
                try Task.checkCancellation()
                guard info != nil || edit == true else { throw FileProblem("File does not exist.") }
                let entry = info ?? FileEntry(target)
                let list = entry.directory ? try await self.store.list(entry.location) : []
                var bytes: Data?
                let tabular = (entry.location.path as NSString).pathExtension.lowercased() == "csv"
                let previewLimit = edit == true || tabular ? NativeFileStore.editLimit : 2 * 1024 * 1024
                var page: String?
                if !entry.directory && entry.size > previewLimit {
                    page = try await self.store.page(entry, index: 0)
                }
                if !entry.directory && page == nil && entry.size <= NativeFileStore.editLimit {
                    bytes = info == nil ? Data() : try await self.store.read(entry)
                }
                let text = bytes.flatMap { NativeFileStore.utf8Text($0) }
                try Task.checkCancellation()
                // Prepare fallible previews before replacing the current file or history.
                let ext = (entry.location.path as NSString).pathExtension.lowercased()
                let formatted = ["md", "markdown", "csv", "svg", "html"].contains(ext)
                let editText = (edit ?? !formatted) && !entry.readOnly
                let needsPreview = !entry.directory && page == nil &&
                    (text == nil || (!editText && ["svg", "html"].contains(ext)))
                let preview = needsPreview ? try self.makePreview(entry, bytes: bytes) : nil
                let previous = self.location
                let focused = self.hasFocus
                self.endPreview()
                self.editor = nil
                self.original = nil
                self.pageIndex = nil
                self.searchBar = nil
                self.lastMatch = nil
                self.entries = list
                self.current = info
                self.location = entry.location
                self.address.stringValue = entry.location.display
                self.editing = false
                self.dirty = info == nil
                if let index { self.cursor = index }
                else if self.cursor < 0 || self.history[self.cursor] != self.location {
                    self.history.removeSubrange((self.cursor + 1)..<self.history.count)
                    self.history.append(self.location)
                    self.cursor = self.history.count - 1
                }
                if entry.directory {
                    self.show(self.folderView)
                    self.filterRows(preserveSelection: previous == self.location)
                    if previous != self.location {
                        if let row = self.visible.firstIndex(where: { $0.location == previous }) {
                            self.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                            self.table.scrollRowToVisible(row)
                        } else if !self.visible.isEmpty { self.table.scrollRowToVisible(0) }
                    }
                } else if let page {
                    self.pageIndex = 0
                    self.showText(page, markdown: false)
                } else if let preview {
                    self.original = text == nil ? nil : bytes
                    self.quickLook = preview.view as? QLPreviewView
                    self.temporaryPreview = preview.directory
                    self.show(preview.view)
                } else if let text {
                    self.original = bytes
                    self.editing = editText
                    if !self.editing && tabular {
                        if let table = NativeCSVView(text: text) { self.show(table) }
                        else { self.showText(text, markdown: false) }
                    } else {
                        self.showText(text, markdown: !self.editing && ["md", "markdown"].contains(ext))
                    }
                }
                if persist { self.record(["file": self.location.path, "connection": self.location.connection, "edit": self.editing]) }
                self.reading = nil
                self.updateButtons()
                self.describe()
                if focused { self.focus() }
            } catch {
                guard !Task.isCancelled else { return }
                self.reading = nil
                self.editor?.isEditable = self.editing
                self.address.stringValue = self.location.display
                self.retryOpen = { [weak self] in self?.navigate(target, edit: edit, index: index, persist: persist) }
                self.retryButton.toolTip = "Retry opening " + target.display
                self.retryButton.setAccessibilityLabel("Retry opening " + target.name)
                self.updateButtons()
                self.message("Couldn’t open " + target.name + ". " + error.localizedDescription, error: true)
            }
        }
    }

    private func describe() {
        guard transfer == nil else { return }
        if current?.directory == true {
            let count = visible.isEmpty ? (entries.isEmpty ? "Empty folder" : "Only hidden items") :
                "\(visible.count) " + (visible.count == 1 ? "item" : "items")
            message(count + (codeEditor ? "  ·  Choose a file or enter a new path to edit." : ""))
        }
        else if let pageIndex, let current {
            message("Page \(pageIndex + 1) of \(pageCount)  ·  \(Self.bytes(current.size))" +
                    (current.size > NativeFileStore.editLimit ? "  ·  10 MiB edit limit" : ""))
        }
        else if dirty { message(advanced == nil ? "Unsaved changes" : "Monaco  ·  Unsaved changes") }
        else if let current {
            message((advanced == nil ? "" : "Monaco  ·  ") + Self.bytes(current.size) + (current.readOnly ? "  ·  Read-only" : ""))
        }
    }

    private static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

    @objc private func turnPage(_ sender: NSButton) {
        if let pageIndex { loadPage(pageIndex + (sender === pageBack ? -1 : 1)) }
    }

    func loadPage(_ index: Int64) {
        guard !disposed, pageIndex != nil, let current, index >= 0, index < pageCount else { return }
        retryOpen = nil
        cancelSearch()
        reading?.cancel()
        reading = Task {
            do {
                guard let text = try await store.page(current, index: index) else {
                    throw FileProblem("This page is not UTF-8 text.")
                }
                guard try await store.stat(current.location) == current else { throw FileConflict() }
                try Task.checkCancellation()
                editor?.string = text
                editor?.setSelectedRange(NSRange(location: 0, length: 0))
                editor?.scrollRangeToVisible(NSRange(location: 0, length: 0))
                pageIndex = index
                lastMatch = nil
                address.stringValue = location.display
                describe()
            } catch {
                guard !Task.isCancelled else { return }
                message(error.localizedDescription, error: true)
            }
            reading = nil
            updateButtons()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if pageIndex != nil && hasFocus {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "f", modifiers == [.command] {
                showPageSearch()
                return true
            }
            if key == "g", modifiers == [.command] || modifiers == [.command, .shift] {
                if let bar = searchBar, !bar.field.stringValue.isEmpty {
                    editor?.enclosingScrollView?.isFindBarVisible = true
                    searchPages(bar.field.stringValue, backwards: modifiers.contains(.shift))
                } else { showPageSearch() }
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    private func showPageSearch() {
        guard let editor, let scroll = editor.enclosingScrollView, pageIndex != nil else { return }
        let bar = searchBar ?? PageSearchBar(width: scroll.bounds.width)
        searchBar = bar
        bar.onFind = { [weak self, weak bar] backwards in
            guard let bar else { return }
            self?.searchPages(bar.field.stringValue, backwards: backwards)
        }
        bar.onChange = { [weak self] in self?.cancelSearch() }
        bar.onDone = { [weak self] in
            guard let self else { return }
            if self.searching != nil { self.cancelSearch() }
            else {
                self.editor?.enclosingScrollView?.isFindBarVisible = false
                self.focus()
                self.describe()
            }
        }
        scroll.findBarView = bar
        scroll.isFindBarVisible = true
        window?.makeFirstResponder(bar.field)
        bar.field.selectText(nil)
    }

    func cancelSearch() {
        guard let searching else { return }
        searching.cancel()
        self.searching = nil
        searchBar?.done.title = "Done"
        describe()
    }

    func searchPages(_ query: String, backwards: Bool) {
        guard !disposed, reading == nil, let pageIndex, let current else { return }
        cancelSearch()
        guard !query.isEmpty else { describe(); return }
        let anchor: Int64
        if let lastMatch, lastMatch.query.utf8.elementsEqual(query.utf8) {
            anchor = lastMatch.offset + (backwards ? 0 : 1)
        } else {
            let start = pageIndex * NativeFileStore.pageSize
            anchor = backwards ? start + min(current.size - start, NativeFileStore.pageSize) : start
        }
        searchBar?.done.title = "Stop"
        searching = Task {
            do {
                let match = try await store.find(query, in: current, from: anchor, backwards: backwards) { value in
                    if !Task.isCancelled { self.message("Searching file… \(value)%") }
                }
                try Task.checkCancellation()
                if let match {
                    self.pageIndex = match.page
                    lastMatch = (query, match.offset)
                    editor?.string = match.text
                    editor?.setSelectedRange(match.selection)
                    editor?.scrollRangeToVisible(match.selection)
                    if window != nil { editor?.showFindIndicator(for: match.selection) }
                    updateButtons()
                    describe()
                } else {
                    lastMatch = nil
                    message("No matches in this file.")
                }
            } catch {
                guard !Task.isCancelled else { return }
                message(error.localizedDescription, error: true)
            }
            searching = nil
            searchBar?.done.title = "Done"
        }
    }

    private func filterRows(preserveSelection: Bool = true) {
        let selectedNames: Set<String> = preserveSelection ? Set(table.selectedRowIndexes.compactMap {
            visible.indices.contains($0) ? visible[$0].location.name : nil
        }) : []
        let sort = table.sortDescriptors.first
        visible = showHidden ? entries : entries.filter { !$0.location.name.hasPrefix(".") }
        if let sort, sort.key != "Name" || !sort.ascending {
            visible.sort { lhs, rhs in
                if lhs.directory != rhs.directory { return lhs.directory }
                let (a, b) = sort.ascending ? (lhs, rhs) : (rhs, lhs)
                if sort.key == "Modified", a.modified != b.modified { return (a.modified ?? .distantPast) < (b.modified ?? .distantPast) }
                if sort.key == "Size", a.size != b.size { return a.size < b.size }
                return a.location.name.localizedStandardCompare(b.location.name) == .orderedAscending
            }
        }
        table.deselectAll(nil)
        table.reloadData()
        if !selectedNames.isEmpty {
            let indices = IndexSet(visible.indices.filter { selectedNames.contains(visible[$0].location.name) })
            table.selectRowIndexes(indices, byExtendingSelection: false)
            if let row = indices.first { table.scrollRowToVisible(row) }
        }
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) { filterRows() }
    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let key = column?.identifier, visible.indices.contains(row) else { return nil }
        let item = visible[row]
        let cell = table.makeView(withIdentifier: key, owner: nil) as? NSTableCellView ?? NSTableCellView()
        if cell.textField == nil {
            cell.identifier = key
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: NSFont.systemFontSize)
            label.lineBreakMode = .byTruncatingMiddle
            label.autoresizingMask = [.width]
            cell.addSubview(label)
            cell.textField = label
            if key.rawValue == "Name" {
                let icon = NSImageView(frame: NSRect(x: 2, y: 4, width: 17, height: 16))
                cell.addSubview(icon)
                cell.imageView = icon
            }
        }
        let left: CGFloat = cell.imageView == nil ? 2 : 24
        cell.textField?.frame = NSRect(x: left, y: 3, width: max(1, cell.bounds.width - left - 4), height: 18)
        switch key.rawValue {
        case "Size": cell.textField?.stringValue = item.directory ? "—" : Self.bytes(item.size)
        case "Modified": cell.textField?.stringValue = item.modified.map(Self.stamp.string) ?? "—"
        default:
            cell.textField?.stringValue = item.location.name
            cell.imageView?.image = NSImage(systemSymbolName: item.link ? "link" : item.directory ? "folder.fill" : "doc", accessibilityDescription: nil)
            cell.imageView?.contentTintColor = item.directory ? .controlAccentColor : .secondaryLabelColor
        }
        cell.toolTip = item.location.name
        return cell
    }
    func tableView(_ tableView: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? {
        column?.identifier.rawValue == "Name" ? visible[row].location.name : nil
    }

    private func showText(_ text: String, markdown: Bool) {
        let scroll = pageIndex == nil ? NSTextView.scrollableTextView() : PagedTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return }
        (view as? PagedTextView)?.onFind = { [weak self] in self?.showPageSearch() }
        editor = view
        view.layoutManager?.allowsNonContiguousLayout = true
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.textContainerInset = NSSize(width: 10, height: 10)
        styleEditor(view, markdown: markdown)
        view.string = text
        if markdown, text.utf8.count <= FileText.markdownLimit,
           let formatted = try? FileText.markdown(text, size: view.font?.pointSize ?? 13) {
            view.isRichText = true
            view.textStorage?.setAttributedString(formatted)
            view.isEditable = false
            view.isSelectable = true
            show(MarkdownPreview(scroll: scroll, text: view, directory: location.parent, client: store.client))
            return
        }
        view.isEditable = editing
        view.isSelectable = true
        view.delegate = self
        show(scroll)
    }

    private func styleEditor(_ view: NSTextView, markdown: Bool) {
        let size = meta["editor:fontsize"] as? Double ?? settings["editor:fontsize"] as? Double ?? 13
        let font = NSFont.monospacedSystemFont(ofSize: max(8, min(48, size)), weight: .regular)
        if view.font != font { view.font = font }
        let wrap = markdown || (meta["editor:wordwrap"] as? Bool ?? settings["editor:wordwrap"] as? Bool ?? false)
        view.isHorizontallyResizable = !wrap
        view.enclosingScrollView?.hasHorizontalScroller = !wrap
        view.textContainer?.widthTracksTextView = wrap
        if !wrap {
            view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    private func endPreview() {
        (content.subviews.first as? MarkdownPreview)?.close()
        quickLook?.close()
        quickLook = nil
        if let temporaryPreview { try? FileManager.default.removeItem(at: temporaryPreview) }
        temporaryPreview = nil
    }

    private func makePreview(_ entry: FileEntry, bytes: Data?) throws -> (view: NSView, directory: URL?) {
        var directory: URL?
        defer { if let directory { try? FileManager.default.removeItem(at: directory) } }
        var file = entry.location.url
        if !entry.location.local {
            guard let bytes else {
                let button = NSButton(title: "Download \(Self.bytes(entry.size)) to preview…", target: self, action: #selector(download))
                return (NSStackView(views: [button]), nil)
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            directory = dir
            file = try FileLocation(dir.path).child(entry.location.name).url
            try bytes.write(to: file)
        }
        guard let preview = QLPreviewView(frame: .zero, style: .normal) else { throw FileProblem("Quick Look is unavailable.") }
        preview.autostarts = false
        preview.previewItem = file as NSURL
        let result = (preview, directory)
        directory = nil
        return result
    }

    func textDidChange(_ notification: Notification) {
        edited()
    }

    private func edited() {
        guard editing else { return }
        dirty = true
        updateButtons()
        describe()
    }

    private var editorSettings: [String: Any] { settings.merging(meta) { _, override in override } }
    private var draft: String? { advanced?.text ?? editor?.string }

    @objc private func toggleAdvanced() {
        let enable = advanced == nil
        Task { await switchEditor(advanced: enable) }
    }

    @discardableResult
    func switchEditor(advanced enable: Bool) async -> Bool {
        guard !disposed, editing, !switchingEditor, !saving, reading == nil else { return false }
        guard editor?.hasMarkedText() != true else { message("Finish composing text and try again."); return false }
        if enable == (advanced != nil) { return true }
        switchingEditor = true
        updateButtons()
        defer { switchingEditor = false; updateButtons() }
        do {
            if let advanced {
                let selection = try await advanced.snapshot(freeze: true)
                guard !disposed, self.advanced === advanced else { return false }
                restoreEditor(advanced)
                self.editor?.setSelectedRange(selection)
                self.editor?.scrollRangeToVisible(selection)
            } else {
                guard let editor else { return false }
                message("Opening Monaco…")
                editor.isEditable = false
                let view = AdvancedEditor(text: editor.string)
                advanced = view
                try await view.start(name: location.name, settings: editorSettings, selection: editor.selectedRange())
                guard !disposed else { return false }
                view.onEdit = { [weak self] in self?.edited() }
                view.onSave = { [weak self] in self?.saveDocument(nil) }
                view.onTermination = { [weak self] in
                    guard let self, let active = self.advanced else { return }
                    self.restoreEditor(active)
                    self.updateButtons()
                    self.message("Monaco stopped. Restored the last received edits.", error: true)
                }
                editor.delegate = nil
                self.editor = nil
                show(view)
            }
            focus()
            describe()
            return true
        } catch {
            if enable {
                advanced?.dispose()
                advanced = nil
                editor?.isEditable = true
            }
            message(error.localizedDescription, error: true)
            return false
        }
    }

    private func restoreEditor(_ view: AdvancedEditor) {
        let text = view.text
        view.dispose()
        advanced = nil
        showText(text, markdown: false)
        dirty = current == nil || Data(text.utf8) != original
    }

    @objc func saveDocument(_ sender: Any?) {
        guard editing, !saving, reading == nil else { return }
        Task { await save() }
    }

    func save() async {
        guard !disposed, !switchingEditor, !saving, reading == nil, dirty || advanced != nil, editing else { return }
        saving = true
        updateButtons()
        defer { saving = false; updateButtons() }
        do {
            if let advanced {
                _ = try await advanced.snapshot()
                guard !disposed, self.advanced === advanced else { return }
            }
            guard let text = draft else { return }
            let bytes = Data(text.utf8)
            if current != nil && original == bytes { dirty = false; describe(); return }
            dirty = true
            if location.local && location.parent.url.standardizedFileURL.path == client.configDirectory.standardizedFileURL.path
                && ["settings.json", "connections.json", "termthemes.json"].contains(location.name) {
                guard (try? JSONSerialization.jsonObject(with: bytes)) is [String: Any] else {
                    throw FileProblem("Enter a valid JSON object before saving the configuration.")
                }
            }
            do {
                try await store.save(location, bytes: bytes, baseline: current, original: current == nil ? nil : original)
            } catch is FileConflict {
                let alert = NSAlert()
                alert.messageText = "“\(location.name)” changed outside GenieTerm."
                alert.addButton(withTitle: "Keep Editing")
                alert.addButton(withTitle: "Reload")
                alert.addButton(withTitle: "Overwrite")
                switch alert.runModal() {
                case .alertThirdButtonReturn:
                    try await store.save(location, bytes: bytes, baseline: current, original: original, force: true)
                case .alertSecondButtonReturn:
                    if let advanced { restoreEditor(advanced) }
                    dirty = false
                    saving = false
                    navigate(location, edit: true)
                    return
                default: return
                }
            }
            original = bytes
            current = try await store.stat(location)
            dirty = draft.map { Data($0.utf8) } != bytes
            describe()
        } catch {
            message("Save failed. " + error.localizedDescription, error: true)
        }
    }

    private func mayLeaveEditor() -> Bool {
        if saving || mutating || switchingEditor { message("Wait for the current file operation to finish."); return false }
        if editor?.hasMarkedText() == true { message("Finish composing text and try again."); return false }
        // canClose is synchronous. A WebKit edit notification may still be in
        // flight, so always request a decision before closing an advanced editor.
        if advanced == nil {
            if !dirty { return true }
            if current != nil, let editor, Data(editor.string.utf8) == original { dirty = false; return true }
        }
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(location.name)”?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard Changes")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task {
                if advanced != nil, !(await switchEditor(advanced: false)) { return }
                await save()
            }
            return false
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    override func focus() {
        if current?.directory == true { window?.makeFirstResponder(table) }
        else if let advanced { advanced.focusEditor() }
        else if let editor { window?.makeFirstResponder(editor) }
        else { super.focus() }
    }
    override func canClose() -> Bool {
        guard mayLeaveEditor() else { return false }
        if transfer != nil {
            let alert = NSAlert()
            alert.messageText = "Cancel this file transfer and close?"
            alert.addButton(withTitle: "Keep Open")
            alert.addButton(withTitle: "Cancel Transfer and Close")
            return alert.runModal() == .alertSecondButtonReturn
        }
        return true
    }
    override func dispose() {
        super.dispose()
        cancelSearch()
        transfer?.cancel()
        if let conflictID { resolveConflict(conflictID, .cancel) }
        reading?.cancel()
        advanced?.dispose()
        advanced = nil
        endPreview()
        editor?.delegate = nil
    }
    override func updateBlock(_ block: [String: Any]) {
        let next = block["meta"] as? [String: Any] ?? [:]
        let changed = Self.path(in: meta) != Self.path(in: next) || meta["edit"] as? Bool != next["edit"] as? Bool
        let values = WorkspaceManager.settings
        if values["preview:showhiddenfiles"] as? Bool != settings["preview:showhiddenfiles"] as? Bool {
            showHidden = values["preview:showhiddenfiles"] as? Bool ?? true
            filterRows()
            describe()
        }
        meta = next
        let sortChanged = settings["preview:defaultsort"] as? String != values["preview:defaultsort"] as? String
        settings = values
        if sortChanged { applyDefaultSort() }
        if let editor, editing { styleEditor(editor, markdown: false) }
        advanced?.configure(editorSettings)
        if changed { navigate(Self.path(in: next), edit: requestedEdit, persist: false) }
    }
}

extension NativeFilesView {
    func actionsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let items = selected
        let idle = reading == nil && transfer == nil && !mutating && !saving
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
        }
        if !items.isEmpty {
            if current?.directory == true {
                add("Open", #selector(openSelection))
                add("Open in New Block", #selector(openNew))
                if items.count == 1 && !items[0].directory { add("Edit", #selector(editSelection)) }
                add("Rename…", #selector(renameSelection), enabled: idle && items.count == 1)
            }
            if location.local {
                add("Show in Finder", #selector(reveal))
                add("Open with Default App", #selector(openExternal))
            }
            menu.addItem(.separator())
            add("Copy", #selector(copySelection))
            add("Copy Path", #selector(copyPaths))
            add("Copy to Folder or Connection…", #selector(copyTo), enabled: idle)
            add(location.local ? "Copy to Local Folder…" : "Download…", #selector(download), enabled: idle)
            if current?.directory == true { add(location.local ? "Move to Trash…" : "Delete…", #selector(removeSelection), enabled: idle) }
        }
        if editor != nil || advanced != nil {
            menu.addItem(.separator())
            if editing {
                add(advanced == nil ? "Advanced Editor (Monaco)" : "Basic Editor", #selector(toggleAdvanced), enabled: idle && !switchingEditor)
            }
            add(pageIndex == nil ? "Find…" : "Find in File…", #selector(findText))
            if editing { add("Find and Replace…", #selector(replaceText)) }
            add(pageIndex == nil ? "Go to Line…" : "Go to Page…", #selector(jump))
        }
        if current?.directory == true {
            if !items.isEmpty { menu.addItem(.separator()) }
            add("New Folder…", #selector(newDirectory), enabled: idle)
            add("New File…", #selector(newFile), enabled: idle)
            add("Paste", #selector(pasteSelection), enabled: idle && !Self.sources(.general).isEmpty)
            add(location.local ? "Add Files…" : "Upload…", #selector(upload), enabled: idle)
            add("Open Terminal Here", #selector(openTerminal))
            menu.addItem(.separator())
            add(showHidden ? "Hide Hidden Files" : "Show Hidden Files", #selector(toggleHidden))
        }
        add("Open Local File or Folder…", #selector(chooseFile))
        return menu
    }

    @objc private func more() {
        let items = selected
        let source = location
        let actions = actionsMenu().items
        let title = items.count > 1 ? "\(items.count) items" : (items.first?.location.display ?? source.display)
        ToolPanels.shared.show("File Actions", size: NSSize(width: 380, height: CGFloat(min(630, 108 + actions.count * 33))), in: self) { close in
            FileActionList(title: title, actions: actions) { item in
                guard let action = item.action, !self.disposed, self.location == source, self.selected == items else {
                    close()
                    return
                }
                // Keep this page for Back when an action asks for text.
                let prompts = [#selector(self.newFile), #selector(self.newDirectory), #selector(self.renameSelection),
                               #selector(self.copyTo)]
                if !prompts.contains(action) && !(action == #selector(self.jump) && self.advanced == nil) { close() }
                NSApp.sendAction(action, to: self, from: item)
            }
        }
    }

    private func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = Int(action.rawValue)
        if let advanced { advanced.performTextFinderAction(item); return }
        guard let editor else { return }
        window?.makeFirstResponder(editor)
        editor.performTextFinderAction(item)
    }

    @objc private func findText() { find(.showFindInterface) }
    @objc private func replaceText() { find(.showReplaceInterface) }

    @objc private func jump() {
        if let advanced { advanced.action("editor.action.gotoLine"); return }
        guard let editor else { return }
        if let pageIndex {
            ask("Go to Page", value: String(pageIndex + 1), placeholder: "1–\(pageCount)", action: "Go") { input, close in
                guard let page = Int64(input), (1...self.pageCount).contains(page) else {
                    throw FileProblem("Enter a page between 1 and \(self.pageCount).")
                }
                close()
                self.loadPage(page - 1)
            }
        } else {
            ask("Go to Line", placeholder: "Line number", action: "Go") { input, close in
                guard self.editor === editor, let line = Int(input), let start = FileText.lineStart(line, in: editor.string as NSString) else {
                    throw FileProblem("Enter a line number in this document.")
                }
                close()
                let range = NSRange(location: start, length: 0)
                self.window?.makeFirstResponder(editor)
                editor.setSelectedRange(range)
                editor.scrollRangeToVisible(range)
            }
        }
    }
    @objc func openSelection() {
        if selected.count > 1 { openNew() }
        else if let item = selected.first { navigate(item.location) }
    }
    @objc private func openNew() { for item in selected { openBlock(item.location.block()) } }
    @objc private func editSelection() { if let item = selected.first { navigate(item.location, edit: true) } }
    func previewSelection() { if let item = selected.first { navigate(item.location, edit: false) } }
    @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting(selected.map { $0.location.url }) }
    @objc private func openExternal() { for item in selected where item.location.local { NSWorkspace.shared.open(item.location.url) } }
    @objc private func openTerminal() {
        openBlock(["view": "term", "controller": "shell", "connection": location.connection, "cmd:cwd": location.path])
    }
    @objc private func toggleHidden() { showHidden.toggle(); filterRows(); describe() }
    @objc private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        if location.local { panel.directoryURL = folder.url }
        if panel.runModal() == .OK, let url = panel.url { navigate(FileLocation(url.path)) }
    }

    private func ask(_ title: String, value: String = "", placeholder: String = "Name", action: String,
                     submit: @escaping (String, () -> Void) throws -> Void) {
        let source = location
        ToolPanels.shared.show(title, size: NSSize(width: 440, height: 212), in: self) { close in
            FilePrompt(value: value, path: source.display, placeholder: placeholder, action: action, close: close) { input in
                guard !self.disposed, self.location == source else { throw FileProblem("The file pane has changed.") }
                try submit(input, close)
            }
        }
    }

    private func changeFolder(_ change: @escaping () async throws -> FileLocation?) {
        guard !mutating, transfer == nil, reading == nil, current?.directory == true else { return }
        mutating = true
        Task {
            do {
                let target = try await change()
                mutating = false
                navigate(target ?? location, edit: target != nil, persist: target != nil)
            } catch {
                mutating = false
                if let list = try? await store.list(location) { entries = list; filterRows() }
                message(error.localizedDescription, error: true)
            }
        }
    }

    @objc private func newDirectory() { create(directory: true) }
    @objc private func newFile() { create(directory: false) }
    private func create(directory: Bool) {
        ask(directory ? "New Folder" : "New File", action: "Create") { name, close in
            let file = try self.location.child(name)
            close()
            self.changeFolder {
                try await self.store.create(file, directory: directory)
                return directory ? nil : file
            }
        }
    }

    @objc private func renameSelection() {
        guard selected.count == 1, let source = selected.first?.location else { return }
        ask("Rename", value: source.name, action: "Rename") { name, close in
            let destination = try source.parent.child(name)
            close()
            guard destination != source else { return }
            self.changeFolder {
                try await self.store.rename(source, to: destination)
                return nil
            }
        }
    }

    @objc func removeSelection() {
        let items = selected
        guard !items.isEmpty, current?.directory == true, transfer == nil, !mutating, reading == nil else { return }
        let description = items.count == 1 ? "“\(items[0].location.name)”" : "\(items.count) items"
        let alert = NSAlert()
        alert.messageText = location.local ? "Move \(description) to Trash?" : "Permanently delete \(description) on \(location.connection)?"
        alert.informativeText = location.display
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: location.local ? "Move to Trash" : "Delete")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        changeFolder {
            for item in items { try await self.store.delete(item.location) }
            return nil
        }
    }

    private static func pasteboardItem(_ file: FileLocation) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if let data = try? JSONEncoder().encode(file) { item.setData(data, forType: fileDragType) }
        if file.local { item.setString(file.url.absoluteString, forType: .fileURL) }
        item.setString(file.display, forType: .string)
        return item
    }

    static func sources(_ pasteboard: NSPasteboard) -> [FileLocation] {
        (pasteboard.pasteboardItems ?? []).compactMap { item in
            if let data = item.data(forType: fileDragType), let file = try? JSONDecoder().decode(FileLocation.self, from: data) {
                return FileLocation(file.path, connection: file.connection)
            }
            if let value = item.string(forType: .fileURL), let url = URL(string: value), url.isFileURL { return FileLocation(url.path) }
            return nil
        }
    }

    @objc func copySelection() {
        guard !selected.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(selected.map { Self.pasteboardItem($0.location) })
    }
    @objc private func copyPaths() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selected.map { $0.location.display }.joined(separator: "\n"), forType: .string)
    }
    @objc func pasteSelection() { enqueue(Self.sources(.general), to: folder) }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let entry = visible[row]
        if entry.location.local { return Self.pasteboardItem(entry.location) }
        return RemoteFilePromise(entry, store: store)
    }
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard transfer == nil, reading == nil, !mutating, current?.directory == true else { return [] }
        let onFolder = operation == .on && visible.indices.contains(row) && visible[row].directory
        tableView.setDropRow(onFolder ? row : -1, dropOperation: .on)
        return .copy
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation operation: NSTableView.DropOperation) -> Bool {
        let sources = Self.sources(info.draggingPasteboard)
        guard !sources.isEmpty, transfer == nil, reading == nil, !mutating else { return false }
        let target = visible.indices.contains(row) && visible[row].directory ? visible[row].location : location
        enqueue(sources, to: target)
        return true
    }

    @objc private func upload() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { enqueue(panel.urls.map { FileLocation($0.path) }, to: folder) }
    }

    @objc private func download() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Copy Here"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url { enqueue(selected.map(\.location), to: FileLocation(url.path)) }
    }

    @objc private func copyTo() {
        let sources = selected.map(\.location)
        let origin = folder
        ask("Copy to Folder", value: origin.display, placeholder: "Path or genie://host/path", action: "Copy") { input, close in
            let destination = try origin.parse(input)
            close()
            self.enqueue(sources, to: destination)
        }
    }

    func enqueue(_ sources: [FileLocation], to folder: FileLocation) {
        guard !disposed, !sources.isEmpty, transfer == nil, !mutating else { return }
        remaining = sources[...]
        transferTarget = folder
        total = sources.count
        skipped = 0
        resumeTransfer()
    }

    @objc private func transferAction() {
        if let transfer {
            transfer.cancel()
            transferButton.isEnabled = false
            message("Cancelling transfer…")
        } else { resumeTransfer() }
    }

    private func resumeTransfer() {
        guard let folder = transferTarget, transfer == nil else { return }
        progress.isHidden = false
        transferButton.isEnabled = true
        transferButton.isHidden = false
        transferButton.title = "Cancel"
        transfer = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.runTransfers(to: folder)
                self.transferButton.isHidden = true
                self.message(self.skipped == 0 ? "Copied \(self.total) items" : "Copy finished · \(self.skipped) skipped")
            } catch {
                self.transferButton.title = "Retry Copy"
                self.transferButton.isEnabled = true
                let cancelled = Task.isCancelled || error is CancellationError
                self.message(cancelled ? "Transfer cancelled" : error.localizedDescription, error: !cancelled)
            }
            self.progressID = nil
            self.progress.stopAnimation(nil)
            self.progress.isHidden = true
            self.transfer = nil
            if !self.disposed && self.location == folder && self.current?.directory == true {
                Task {
                    if let items = try? await self.store.list(folder), self.location == folder, !self.disposed {
                        self.entries = items
                        self.filterRows()
                    }
                }
            }
        }
    }

    private func chooseConflict(_ file: FileLocation, replace: Bool) async -> TransferChoice {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !disposed, !Task.isCancelled else { continuation.resume(returning: .cancel); return }
                conflictID = id
                decision = continuation
                message("Waiting for your choice")
                progress.stopAnimation(nil)
                progress.isHidden = true
                showNotice(NSHostingView(rootView: FileCollision(file: file, replace: replace) { [weak self] choice in
                    self?.resolveConflict(id, choice)
                }))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resolveConflict(id, .cancel) }
        }
    }

    func resolveConflict(_ id: UUID, _ choice: TransferChoice) {
        guard id == conflictID, let decision else { return }
        conflictID = nil
        self.decision = nil
        showNotice(nil)
        progress.isHidden = false
        decision.resume(returning: choice)
    }

    private func runTransfers(to target: FileLocation) async throws {
        try await store.connect(target)
        guard let destination = try await store.stat(target), destination.directory else { throw FileProblem("Choose an existing folder.") }
        let folder = destination.location
        while let location = remaining.first {
            try Task.checkCancellation()
            try await store.connect(location)
            guard let source = try await store.stat(location) else { throw FileProblem("Cannot find \(location.display).") }
            var file = try folder.child(location.name)
            var existing = try await store.stat(file)
            try Task.checkCancellation()
            if let conflict = existing {
                let canReplace = !conflict.directory && !conflict.link && !source.directory && file != location
                let choice = await chooseConflict(file, replace: canReplace)
                try Task.checkCancellation()
                switch choice {
                case .keepBoth:
                    file = try await store.uniqueName(file, directory: source.directory)
                    existing = nil
                case .skip:
                    remaining = remaining.dropFirst()
                    skipped += 1
                    continue
                case .replace where canReplace: break
                default: throw CancellationError()
                }
            }
            let id = UUID()
            progressID = id
            let title = "\(total - remaining.count + 1)/\(total)  \(location.name)"
            message(title)
            progress.isIndeterminate = true
            progress.startAnimation(nil)
            let skippedItems = try await store.copy(source, to: file, replacing: existing) { [weak self] value in
                DispatchQueue.main.async {
                    guard let self, self.progressID == id, self.transfer?.isCancelled == false else { return }
                    self.message(title + "  ·  " + Self.bytes(value.bytes) + (source.directory ? "  ·  \(value.files) files" : ""))
                    if !source.directory && source.size > 0 {
                        self.progress.isIndeterminate = false
                        self.progress.doubleValue = min(100, 100 * Double(value.bytes) / Double(source.size))
                    }
                }
            }
            skipped += skippedItems
            progressID = nil
            remaining = remaining.dropFirst()
        }
    }
}

@MainActor
private struct FileActionList: View {
    let title: String
    let actions: [NSMenuItem]
    let perform: (NSMenuItem) -> Void
    @State private var hover: Int?

    // Reuse the right-click menu's availability rules and selectors.
    private static let icons = [
        "openSelection": "doc", "openNew": "rectangle.split.2x1", "editSelection": "pencil",
        "renameSelection": "character.cursor.ibeam", "reveal": "folder", "openExternal": "arrow.up.forward.square",
        "copySelection": "doc.on.doc", "copyPaths": "link", "copyTo": "folder.badge.plus",
        "download": "square.and.arrow.down", "removeSelection": "trash", "toggleAdvanced": "chevron.left.forwardslash.chevron.right",
        "findText": "magnifyingglass", "replaceText": "text.magnifyingglass", "jump": "arrow.right.to.line",
        "newDirectory": "folder.badge.plus", "newFile": "doc.badge.plus", "pasteSelection": "doc.on.clipboard",
        "upload": "square.and.arrow.up", "openTerminal": "terminal", "toggleHidden": "eye", "chooseFile": "folder",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(title)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(actions.indices, id: \.self) { i in
                        let item = actions[i]
                        if let action = item.action {
                            Button { perform(item) } label: {
                                HStack(spacing: 9) {
                                    let key = NSStringFromSelector(action)
                                    Image(systemName: Self.icons[key] ?? "doc")
                                        .foregroundColor(key == "removeSelection" ? .red : Color(nsColor: Chrome.secondary))
                                        .frame(width: 16)
                                    Text(item.title).lineLimit(1)
                                    Spacer(minLength: 0)
                                }.padding(.horizontal, 9).frame(height: 30)
                                    .background(RoundedRectangle(cornerRadius: 6)
                                        .fill(hover == i ? Color(nsColor: Chrome.hover) : .clear))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(!item.isEnabled)
                                .onHover { if $0 { hover = i } else if hover == i { hover = nil } }
                        } else if item.isSeparatorItem { Divider().padding(.vertical, 5) }
                    }
                }
            }
        }
    }
}

@MainActor
private struct FilePrompt: View {
    @State var value: String
    let path: String
    let placeholder: String
    let action: String
    let close: () -> Void
    let submit: (String) throws -> Void
    @State private var error = ""
    @FocusState private var focus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(path).font(.callout).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(path)
            TextField(placeholder, text: $value).textFieldStyle(.roundedBorder).focused($focus)
                .onChange(of: value) { _ in error = "" }
            if !error.isEmpty { Text(error).font(.caption).foregroundColor(.orange) }
            else if action == "Copy" { Text(placeholder).font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Cancel", action: close)
                Button(action) {
                    do { try submit(value) }
                    catch { self.error = error.localizedDescription; focus = true }
                }.keyboardShortcut(.defaultAction).disabled(value.isEmpty)
            }
        }.onAppear { focus = true }
    }
}

@MainActor
private struct FileCollision: View {
    let file: FileLocation
    let replace: Bool
    let choose: (NativeFilesView.TransferChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Name already exists", systemImage: "doc.on.doc").font(.system(size: 12, weight: .medium))
            Text(file.display).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(file.display)
            HStack(spacing: 6) {
                Button("Keep Both") { choose(.keepBoth) }.buttonStyle(.borderedProminent)
                Button("Skip") { choose(.skip) }
                if replace { Button("Replace", role: .destructive) { choose(.replace) } }
            }.controlSize(.small)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(Color(nsColor: Chrome.raised))
    }
}
