// Copyright 2026, GenieTerm. Apache-2.0.

import AppKit

@MainActor
func testFiles(client: WaveClient) async throws {
    let fm = FileManager.default
    let changes = try SettingsEdits.values(["term:fontsize": "16", "term:scrollback": "0", "commandai:model": ""])
    guard changes["term:fontsize"] as? Double == 16, changes["term:scrollback"] as? Int == 0,
          changes["commandai:model"] is NSNull else { throw FileProblem("Settings value types differ from the schema.") }
    let root = FileLocation(fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).path)
    try fm.createDirectory(at: root.url, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root.url) }
    let store = NativeFileStore(client: client)
    let source = try root.child("src")
    let target = try root.child("dest")
    try await store.create(source, directory: true)
    try await store.create(target, directory: true)
    let note = try source.child("测试 #%.txt")
    let link = try source.child("alias.txt")
    let bytes = Data("测试文件\n".utf8)
    try await store.save(note, bytes: bytes, baseline: nil, original: nil)
    try fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: note.path)
    try fm.createSymbolicLink(at: link.url, withDestinationURL: note.url)
    let before = try await store.stat(link)
    let replacement = Data("新的内容\r\n".utf8)
    try await store.save(link, bytes: replacement, baseline: before, original: bytes)
    let saved = try await store.stat(link)
    guard saved?.link == true, saved?.mode == 0o750, try Data(contentsOf: note.url) == replacement else {
        throw FileProblem("Save lost the file, mode or symlink.")
    }
    do {
        try await store.save(link, bytes: bytes, baseline: before, original: bytes)
        throw FileProblem("Stale save was accepted.")
    } catch is FileConflict {}
    do {
        _ = try source.child("../escape")
        throw FileConflict()
    } catch is FileProblem {}
    let remote = try source.parse("genie://demo/~/space #%.txt")
    guard remote.uri == "genie://demo/~/space #%.txt" else { throw FileProblem("Remote path lost characters.") }

    let pane = makeFileView(client: client, block: ["meta": source.block()], open: { _ in }) as! NativeFilesView
    defer { pane.dispose() }
    pane.frame = NSRect(x: 0, y: 0, width: 650, height: 400)
    pane.layoutSubtreeIfNeeded()
    await pane.reading?.value
    guard pane.visible.count == 2,
          pane.toolbar.frame.height >= 28,
          pane.content.bounds.height > 100,
          pane.footer.frame.minX == 0,
          pane.footer.frame.width == pane.bounds.width,
          pane.content.subviews.first?.frame == pane.content.bounds else {
        throw FileProblem("File list failed: \(pane.status.stringValue).")
    }
    // Verify the rendered Files pane paints both toolbar and table rows (guarding
    // against macOS 14+ clipsToBounds=false overdraw from sibling dividers).
    let pixelWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 400),
                               styleMask: [.borderless], backing: .buffered, defer: false)
    pixelWindow.isReleasedWhenClosed = false
    pixelWindow.appearance = NSAppearance(named: .darkAqua)
    pixelWindow.contentView?.addSubview(pane)
    pixelWindow.layoutIfNeeded()
    if let rep = pane.bitmapImageRepForCachingDisplay(in: pane.bounds) {
        pane.cacheDisplay(in: pane.bounds, to: rep)
        var colors = Set<Int>()
        for y in stride(from: 6, to: min(rep.pixelsHigh, 120), by: 4) {
            for x in stride(from: 8, to: min(rep.pixelsWide, 420), by: 8) {
                if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                    let key = (Int(c.redComponent * 31) << 10) | (Int(c.greenComponent * 31) << 5) | Int(c.blueComponent * 31)
                    colors.insert(key)
                }
            }
        }
        guard colors.count >= 4 else {
            throw FileProblem("Files pane rendered as a blank uniform surface (distinct colors: \(colors.count)).")
        }
    }
    pane.removeFromSuperview()
    pixelWindow.close()
    let table = (pane.content.subviews.first as? NSScrollView)?.documentView as! NSTableView
    table.selectRowIndexes(IndexSet(integersIn: 0..<2), byExtendingSelection: false)
    let drag = NSPasteboard.withUniqueName()
    defer { drag.releaseGlobally() }
    drag.writeObjects(table.selectedRowIndexes.compactMap { pane.tableView(table, pasteboardWriterForRow: $0) })
    let dragged = NativeFilesView.sources(drag)
    guard dragged.count == 2, dragged.contains(note), dragged.contains(link) else { throw FileProblem("Invalid drag items.") }
    pane.enqueue(dragged, to: target)
    await pane.transfer?.value
    guard try await store.list(target).count == 2 else { throw FileProblem(pane.status.stringValue) }
    let copy = try target.child(note.name)
    let unique = try await store.uniqueName(copy, directory: false)
    try await store.rename(copy, to: unique)
    guard try Data(contentsOf: unique.url) == replacement, unique.name == "测试 #% 2.txt" else {
        throw FileProblem("Copy or rename lost content.")
    }
    let nested = try source.child("nested")
    let folder = try await store.stat(source)!
    do {
        try await store.copy(folder, to: nested, replacing: nil) { _ in }
        throw FileConflict()
    } catch is FileProblem {}
    let cancelled = Task { try await store.copy(folder, to: target.child("interrupted"), replacing: nil) { _ in } }
    cancelled.cancel()
    do { _ = try await cancelled.value; throw FileProblem("Cancellation was ignored.") }
    catch is CancellationError {}
    guard try fm.contentsOfDirectory(atPath: target.path).count == 2 else { throw FileProblem("Unfinished transfer remained.") }

    try await testFileConflicts(client, folder: target, file: unique, bytes: replacement)
    pane.navigate(note, edit: true)
    await pane.reading?.value
    guard let editor = pane.editor, editor.isEditable else { throw FileProblem("Editor unavailable.") }
    editor.insertText("完成", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
    guard pane.dirty else { throw FileProblem("Editor change wasn't tracked.") }
    await pane.save()
    guard !pane.dirty, try String(contentsOf: note.url, encoding: .utf8) == "完成" else { throw FileProblem(pane.status.stringValue) }
    guard editor.usesFindBar, pane.actionsMenu().item(withTitle: "Find and Replace…") != nil,
          FileText.lineStart(2, in: "🐈\r\n好\n") == 4,
          FileText.lineStart(3, in: "🐈\r\n好\n") == 6,
          FileText.lineStart(4, in: "🐈\r\n好\n") == nil else { throw FileProblem("Editor navigation failed.") }
    let rendered = try FileText.markdown("# Title\n\n- **Bold**\n- Plain", size: 13)
    guard rendered.string == "Title\n•  Bold\n•  Plain",
          let font = rendered.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, font.pointSize > 13 else {
        throw FileProblem("Markdown lost its structure.")
    }
    let list = try source.child("table.csv")
    guard NativeCSVView.pastedCell("中文") == "中文",
          NativeCSVView.pastedCell("a\tb\n\"c\"") == "\"a\tb\n\"\"c\"\"\"" else {
        throw FileProblem("Multiline CSV paste crossed a cell boundary.")
    }
    try Data("名字,数量\r\n一,11\r\n二,2\r\n".utf8).write(to: list.url)
    pane.navigate(list, edit: false)
    await pane.reading?.value
    guard let csv = pane.content.subviews.first as? NativeCSVView,
          let csvTable = csv.documentView as? NSTableView,
          csv.numberOfRows(in: csvTable) == 2, csvTable.tableColumns[1].title == "数量" else {
        throw FileProblem("CSV preview lost a row or header.")
    }
    csvTable.sortDescriptors = [NSSortDescriptor(key: "1", ascending: true)]
    for _ in 0..<100 {
        if csv.tableView(csvTable, objectValueFor: csvTable.tableColumns[0], row: 0) as? String == "二" { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    guard csv.tableView(csvTable, objectValueFor: csvTable.tableColumns[0], row: 0) as? String == "二" else {
        throw FileProblem("CSV preview did not sort numerically.")
    }
    let large = try source.child("large.log")
    let first = "\u{feff}" + String(repeating: "a", count: Int(NativeFileStore.pageSize) - 4) + "🐈"
    var fixture = Data(first.utf8) + Data(repeating: 66, count: NativeFileStore.editLimit)
    let second = 2 * Int(NativeFileStore.pageSize) + (1 << 20) - 1
    fixture.replaceSubrange(second..<(second + 4), with: "🐈".utf8)
    try fixture.write(to: large.url)
    pane.navigate(large, edit: true)
    await pane.reading?.value
    guard pane.editor?.isEditable == false, pane.editor?.string == first else { throw FileProblem("Invalid first page.") }
    pane.loadPage(1)
    await pane.reading?.value
    guard pane.editor?.string == String(repeating: "B", count: Int(NativeFileStore.pageSize) - 3) else {
        throw FileProblem("Paging split a UTF-8 scalar.")
    }
    let find = NSMenuItem()
    find.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
    pane.editor?.performTextFinderAction(find)
    guard let bar = pane.editor?.enclosingScrollView?.findBarView as? PageSearchBar else {
        throw FileProblem("Paged document did not open whole-file search.")
    }
    bar.field.stringValue = "🐈B"
    for (backwards, page) in [(false, 18), (false, 1), (true, 18)] {
        bar.onFind?(backwards)
        await pane.searching?.value
        guard let view = pane.editor, !view.isEditable, !pane.dirty,
              (view.string as NSString).substring(with: view.selectedRange()) == "🐈B",
              pane.status.stringValue.hasPrefix("Page \(page) of") else {
            throw FileProblem("Cross-page search failed. " + pane.status.stringValue)
        }
    }
    pane.searchPages("absent", backwards: false)
    let pending = pane.searching
    pane.cancelSearch()
    await pending?.value
    guard pane.searching == nil, pane.status.stringValue.hasPrefix("Page 18 of") else {
        throw FileProblem("Cancelled search changed the displayed page.")
    }
    try await testDiagnosticNavigation(client, folder: source)
    try await testAdvancedEditor(pane, file: source.child("example.json"))

    let web = makeFileView(client: client, block: ["meta": ["view": "web", "url": ""]], open: { _ in }) as! NativeWebView
    defer { web.dispose() }
    web.web.loadHTMLString("<p>A</p><p>B</p>", baseURL: nil)
    for _ in 0..<200 {
        if let values = try? await web.selector(["selector": "p", "opts": ["all": true, "inner": true]]), values == ["A", "B"] {
            web.webViewWebContentProcessDidTerminate(web.web)
            guard !web.footer.isHidden, web.footer.arrangedSubviews.contains(where: {
                ($0 as? NSButton)?.title == "Retry"
            }) else { throw FileProblem("Browser termination left a blank pane with no way to retry.") }
            return
        }
        try await Task.sleep(nanoseconds: 25_000_000)
    }
    throw FileProblem("Web selector did not return the loaded page.")
}

@MainActor
func testDiagnosticNavigation(_ client: WaveClient, folder: FileLocation) async throws {
    let file = try folder.child("diagnostic.md")
    let source = "# Heading\r\n🐈问题\r\n"
    try Data(source.utf8).write(to: file.url)
    defer { try? FileManager.default.removeItem(at: file.url) }
    var opened: [ToolData] = []
    let context = ToolContext(client: client, terminal: nil, block: ["meta": ["cmd:cwd": folder.path]]) { opened.append($0) }
    for token in ["elapsed:12", "8.1:2", "diagnostic.md", "custom://host/file:4"] {
        context.openTarget(token, forward: false)
    }
    guard opened.isEmpty else { throw FileProblem("Ordinary terminal output opened a Files pane.") }
    let ssh = ToolContext(client: client, terminal: nil, block: ["meta": ["cmd:cwd": "/src", "connection": "test-ssh"]]) { opened.append($0) }
    ssh.openTarget("main.swift:42", forward: false)
    guard opened.last?["connection"] as? String == "test-ssh", opened.last?["file"] as? String == "/src/main.swift",
          opened.last?["file:position"] as? String == "42" else { throw FileProblem("Diagnostic lost its SSH location.") }
    context.openTarget("diagnostic.md:2:2", forward: false)
    guard opened.count == 2, let meta = opened.last, meta["file"] as? String == file.path else {
        throw FileProblem("Bare diagnostic target did not resolve against the terminal directory.")
    }
    let pane = makeFileView(client: client, block: ["meta": meta], open: { _ in }) as! NativeFilesView
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = pane
    defer { pane.dispose(); window.close() }
    await pane.reading?.value
    let offset = (source as NSString).range(of: "问题").location
    guard pane.editor?.string == source, pane.editor?.selectedRange().location == offset,
          FileText.sourceOffset("2:99", in: source as NSString) == offset + 2,
          FileText.sourceOffset("4", in: source as NSString) == nil else {
        throw FileProblem("Diagnostic line or Unicode column was lost in the Files pane.")
    }

    func command(_ code: UInt16, _ key: String) -> Bool {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: key,
                                           charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else { return false }
        return window.performKeyEquivalent(with: event)
    }
    pane.focus()
    guard command(14, "e") else { throw FileProblem("Files ignored the Edit keyboard shortcut.") }
    await pane.reading?.value
    guard pane.editor?.isEditable == true else { throw FileProblem("Edit shortcut did not open the source editor.") }
    _ = command(126, "\u{f700}")
    guard pane.reading == nil, pane.location == file else { throw FileProblem("Filesystem shortcuts intercepted editor cursor navigation.") }
    guard command(14, "e") else { throw FileProblem("Files ignored the Preview keyboard shortcut.") }
    await pane.reading?.value
    guard pane.content.subviews.first is MarkdownPreview, command(126, "\u{f700}") else {
        throw FileProblem("Files did not switch back to the formatted preview or handle its parent shortcut.")
    }
    await pane.reading?.value
    guard pane.location == folder, command(123, "\u{f702}") else { throw FileProblem("Files did not navigate to the parent folder.") }
    await pane.reading?.value
    guard pane.location == file, command(124, "\u{f703}") else { throw FileProblem("Files did not navigate back to the document.") }
    await pane.reading?.value
    guard pane.location == folder else { throw FileProblem("Files did not navigate forward to the folder.") }
    guard command(31, "o"), let picker = window.attachedSheet as? NSOpenPanel else {
        throw FileProblem("Open shortcut did not present the picker in the Files window.")
    }
    picker.cancel(nil)
}

@MainActor
private func testAdvancedEditor(_ pane: NativeFilesView, file: FileLocation) async throws {
    pane.navigate(file, edit: true)
    await pane.reading?.value
    guard let editor = pane.editor else { throw FileProblem("Basic editor missing.") }
    editor.insertText("{\r\n\"🐈\": !\r\n}", replacementRange: NSRange(location: 0, length: 0))
    guard await pane.switchEditor(advanced: true), let monaco = pane.advanced, pane.dirty,
          try await monaco.evaluateJavaScript("editor.getModel().getLanguageId()") as? String == "json" else {
        throw FileProblem("Cannot open Monaco. " + pane.status.stringValue)
    }
    // This error underline comes from the JSON language worker.
    var checked = false
    for _ in 0..<120 {
        let query = "editor.getModel().getAllDecorations().some(d => d.options.className === 'squiggly-error')"
        if try await monaco.evaluateJavaScript(query) as? Bool == true { checked = true; break }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    guard checked else { throw FileProblem("Monaco did not highlight invalid JSON.") }
    _ = try await monaco.evaluateJavaScript("""
        editor.executeEdits('input', [{range:{startLineNumber:2,startColumn:7,endLineNumber:2,endColumn:8},text:'12'}])
        """)
    await pane.save()
    let expected = "{\r\n\"🐈\": 12\r\n}"
    guard !pane.dirty, try Data(contentsOf: file.url) == Data(expected.utf8) else {
        throw FileProblem("Monaco save lost an edit. " + pane.status.stringValue)
    }
    _ = try await monaco.evaluateJavaScript("""
        editor.executeEdits('input', [{range:{startLineNumber:2,startColumn:7,endLineNumber:2,endColumn:9},text:'42'}])
        """)
    guard await pane.switchEditor(advanced: false), pane.dirty, pane.editor?.string == "{\r\n\"🐈\": 42\r\n}" else {
        throw FileProblem("Switching editor lost unsaved changes.")
    }
    await pane.save()
    guard await pane.switchEditor(advanced: true), let closing = pane.advanced else {
        throw FileProblem("Cannot prepare Monaco for close.")
    }
    let original = try Data(contentsOf: file.url)
    // Queue a real WebKit keystroke, then close before yielding for its edit notification.
    func queueKey() {
        closing.evaluateJavaScript("editor.setPosition({lineNumber:1,column:2}); editor.trigger('keyboard','type',{text:'X'})", completionHandler: nil)
    }
    func close(choosing response: NSApplication.ModalResponse) async -> (allowed: Bool, prompted: Bool) {
        var prompted = false
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                if NSApp.modalWindow != nil {
                    prompted = true
                    NSApp.stopModal(withCode: response)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        let review = CloseReview()
        defer { review.finish() }
        return (await pane.canClose(review), prompted)
    }
    queueKey()
    let cancelled = await close(choosing: .alertSecondButtonReturn)
    guard cancelled.prompted, !cancelled.allowed, pane.dirty, try Data(contentsOf: file.url) == original,
          try await closing.evaluateJavaScript("editor.getRawOptions().readOnly") as? Bool == false else {
        throw FileProblem("Keep Editing lost the pending keystroke or left the editor locked.")
    }
    queueKey()
    let saved = await close(choosing: .alertFirstButtonReturn)
    guard saved.prompted, saved.allowed, !pane.dirty,
          try Data(contentsOf: file.url) == Data("{XX\r\n\"🐈\": 42\r\n}".utf8) else {
        throw FileProblem("Closing Monaco failed to save the last keystroke.")
    }
    // An accepted pane stays frozen while the rest of its tab or window is reviewed.
    let review = CloseReview()
    defer { review.finish() }
    guard await pane.canClose(review),
          try await closing.evaluateJavaScript("editor.getRawOptions().readOnly") as? Bool == true,
          await !pane.canClose(CloseReview()) else {
        throw FileProblem("A second close could change an already reviewed editor.")
    }
}

@MainActor
func testRemoteFiles(client: WaveClient, connection: String, directory: String) async throws {
    guard !connection.isEmpty, connection != "local", directory.hasPrefix("/") else {
        throw FileProblem("Remote test requires an isolated remote connection and absolute test directory.")
    }
    let store = NativeFileStore(client: client)
    let fm = FileManager.default
    let local = FileLocation(fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).path)
    try fm.createDirectory(at: local.url, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: local.url) }
    let base = try FileLocation(directory, connection: connection).child("genieterm-" + UUID().uuidString)
    try await store.connect(base)
    try await store.create(base, directory: true)
    do {
        let source = try local.child("源 #%.txt")
        let bytes = Data(String(repeating: "试验\n", count: 180_000).utf8)
        try bytes.write(to: source.url)
        let uploaded = try base.child(source.name)
        try await store.copy(store.stat(source)!, to: uploaded, replacing: nil) { _ in }
        let files = try await store.list(base)
        guard files.map(\.location) == [uploaded], let remote = try await store.stat(uploaded) else {
            throw FileProblem("SSH directory listing lost the uploaded file.")
        }
        let downloaded = try local.child("downloaded")
        let untouched = Data("existing".utf8)
        try untouched.write(to: downloaded.url)
        let existing = try await store.stat(downloaded)
        let interrupted = Task {
            try await store.copy(remote, to: downloaded, replacing: existing) { progress in
                if progress.bytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await interrupted.value; throw FileProblem("Download continued after cancellation.") }
        catch is CancellationError {}
        guard try Data(contentsOf: downloaded.url) == untouched else { throw FileProblem("Partial download replaced the destination.") }
        try await store.copy(remote, to: downloaded, replacing: existing) { _ in }
        guard try Data(contentsOf: downloaded.url) == bytes else { throw FileProblem("SSH download differs from upload.") }
        let name = try base.child("notes.md")
        try await store.rename(uploaded, to: name)
        let pane = makeFileView(client: client, block: ["meta": name.block(edit: true)], open: { _ in }) as! NativeFilesView
        defer { pane.dispose() }
        await pane.reading?.value
        guard pane.editor?.isEditable == true, let before = pane.current else { throw FileProblem(pane.status.stringValue) }
        let edited = Data("远程修改\n".utf8)
        try await store.save(name, bytes: edited, baseline: before, original: bytes)
        do {
            try await store.save(name, bytes: bytes, baseline: before, original: bytes)
            throw FileProblem("Concurrent remote edits were overwritten.")
        } catch is FileConflict {}
        let empty = try base.child("empty")
        try await store.create(empty, directory: false)
        let downloadedFolder = try local.child("folder")
        try await store.copy(store.stat(base)!, to: downloadedFolder, replacing: nil) { _ in }
        guard try Data(contentsOf: downloadedFolder.child(name.name).url) == edited,
              try Data(contentsOf: downloadedFolder.child(empty.name).url).isEmpty else {
            throw FileProblem("SSH directory download is incomplete.")
        }
        try await store.delete(empty)
        guard try await store.stat(empty) == nil else { throw FileProblem("SSH delete failed.") }
        var large = Data(repeating: 65, count: 8 * 1024 * 1024)
        let split = Int(NativeFileStore.pageSize) - 2
        large.replaceSubrange(split..<(split + 6), with: "边界".utf8)
        try await store.save(name, bytes: large, baseline: store.stat(name), original: edited)
        guard let updated = try await store.stat(name), updated.size == large.count,
              try await store.page(updated, index: 2)?.utf8.count == Int(NativeFileStore.pageSize) else {
            throw FileProblem("SSH large document save or preview failed.")
        }
        guard let match = try await store.find("边界", in: updated, from: 0, backwards: false, progress: { _ in }),
              match.offset == split, (match.text as NSString).substring(with: match.selection) == "边界" else {
            throw FileProblem("SSH search lost a match across a page boundary.")
        }
    } catch {
        try? await store.delete(base)
        throw error
    }
    try await store.delete(base)
}

@MainActor
private func testFileConflicts(_ client: WaveClient, folder: FileLocation, file: FileLocation, bytes: Data) async throws {
    let pane = NativeFilesView(client: client, block: ["meta": folder.block()], settings: [:]) { _ in }
    defer { pane.dispose() }
    pane.frame = NSRect(x: 0, y: 0, width: 310, height: 360)
    await pane.reading?.value
    let missing = try folder.child("retry-\(UUID().uuidString).txt")
    pane.navigate(missing, edit:false, persist:false)
    await pane.reading?.value
    guard pane.location == folder, pane.address.stringValue == folder.display, pane.current?.directory == true,
          let retry = pane.footer.arrangedSubviews.first(where: { $0.toolTip == "Retry opening " + missing.display }) as? NSButton,
          !retry.isHidden else { throw FileProblem("Failed navigation mismatched the visible path or lost retry.") }
    try Data("available".utf8).write(to: missing.url)
    retry.performClick(nil)
    await pane.reading?.value
    guard pane.location == missing, retry.isHidden else { throw FileProblem("File retry lost its target.") }
    pane.navigate(folder, persist:false)
    await pane.reading?.value
    guard let scroll = pane.content.subviews.first as? NSScrollView, let table = scroll.documentView as? NSTableView,
          table.selectedRow >= 0, pane.visible[table.selectedRow].location == missing else {
        throw FileProblem("Returning to the folder lost the selected file.")
    }
    try FileManager.default.removeItem(at: missing.url)
    pane.navigate(file, persist:false)
    let opening = pane.reading
    let stop = pane.toolbar.arrangedSubviews.first(where: { $0.toolTip == "Stop opening" }) as? NSButton
    stop?.performClick(nil)
    await opening?.value
    guard stop?.toolTip == "Reload", pane.location == folder, pane.address.stringValue == folder.display else {
        throw FileProblem("Cancelled navigation replaced the folder.")
    }
    func conflict() async throws -> UUID {
        pane.enqueue([file], to: folder)
        for _ in 0..<200 {
            if let id = pane.conflictID {
                pane.layoutSubtreeIfNeeded()
                guard pane.content.bounds.height > 80 else { throw FileProblem("File list lost during name conflict.") }
                return id
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw FileProblem("Expected an inline choice for an existing file.")
    }
    let other = try await pane.store.uniqueName(file, directory: false)
    let first = try await conflict()
    pane.resolveConflict(first, .keepBoth)
    await pane.transfer?.value
    guard try Data(contentsOf: other.url) == bytes else { throw FileProblem("Keep Both failed.") }
    try FileManager.default.removeItem(at: other.url)
    let second = try await conflict()
    pane.resolveConflict(first, .keepBoth)
    guard pane.conflictID == second else { throw FileProblem("Stale click affected another transfer.") }
    pane.resolveConflict(second, .skip)
    await pane.transfer?.value
    _ = try await conflict()
    pane.transfer?.cancel()
    await pane.transfer?.value
    _ = try await conflict()
    pane.dispose()
    await pane.transfer?.value
    guard pane.conflictID == nil, try Data(contentsOf: file.url) == bytes,
          !FileManager.default.fileExists(atPath: other.path) else {
        throw FileProblem("Cancelling a file conflict changed the original or left a copy.")
    }
}

@MainActor
func testConnectionSwitch(_ manager: WorkspaceManager, window: WorkspaceWindow) async throws {
    let env = ProcessInfo.processInfo.environment
    guard env["GENIETERM_TEST_SSH"] == "1", let host = env["GENIETERM_TEST_FILE_CONNECTION"],
          let remote = env["GENIETERM_TEST_FILE_DIRECTORY"], let tab = window.active else {
        throw FileProblem("Connection switching requires the isolated SSH fixture.")
    }
    let names = ["a": SSHDisplay(["display:hidden": true]), "b": SSHDisplay(["display:name": "Build"])]
    let ports = HostPort.rows([
        ["pid": 4001, "address": "::", "port": 8080], ["pid": 4001, "address": "0.0.0.0", "port": 8080],
        ["pid": 4002, "address": "::", "port": 8080], ["port": 70000],
    ])
    var forward = ForwardDefinition()
    forward.remote = " 65535 "
    forward.address = " "
    let automatic = try forward.fields()
    forward.local = "65536"
    guard automatic["remoteport"] as? Int == 65535, automatic["localport"] as? Int == 0,
          automatic["remotehost"] as? String == "127.0.0.1", (try? forward.fields()) == nil else {
        throw FileProblem("Forwarding form mishandled an automatic or out-of-range port.")
    }
    guard SSHDisplay.matching(["a","b"], config: names, query: "") == ["local","b"],
          SSHDisplay.matching(["b"], config: names, query: "build") == ["b"],
          !canChangeConnection(["view": "term", "controller": "cmd"]),
          !canChangeConnection(["view": "term", "controller": "shell", "cmd:initscript.zsh": "true"]),
          ports.map(\.address) == ["127.0.0.1","::1"] else {
        throw FileProblem("Connection aliases, protected commands or listener grouping failed.")
    }
    let node = PaneNode(blockID: "a")
    node.split(with: PaneNode(blockID: "b"), horizontal: true, before: false)
    let split = PaneSplit(node: node, changed: {})
    split.frame.size = NSSize(width: 700, height: 400)
    let retained = NSView(), moved = NSView()
    split.addSubview(retained)
    split.addSubview(moved)
    split.adjustSubviews()
    moved.removeFromSuperview()
    split.splitView(split, resizeSubviewsWithOldSize: split.frame.size)
    guard retained.frame == split.bounds else { throw FileProblem("Split did not fill its bounds during remount.") }
    let count = tab.panes.count
    _ = try await manager.client.rpc("connensure", ["connname":host])
    try await manager.addBlock(["view":"preview", "file":manager.client.configDirectory.path], in: window)
    guard let fileID = tab.focusedPane?.id else { throw FileProblem("Missing Files pane.") }
    for target in [host, "local"] {
        try await manager.perform("change-connection", value: target, in: window)
        guard let files = tab.focusedPane?.body as? NativeFilesView, tab.focusedPane?.id == fileID,
              tab.panes.count == count + 1 else { throw FileProblem("Switch did not keep the Files pane.") }
        await files.reading?.value
        guard files.current?.directory == true, files.location.local == (target == "local"),
              files.location.path == (target == "local" ? FileLocation("~").path : "~") else {
            throw FileProblem("Files did not reset to the host home. " + files.status.stringValue)
        }
        let button = files.toolbar.arrangedSubviews.first { $0.toolTip == "File actions" } as? NSButton
        button?.performClick(nil)
        guard ToolPanels.shared.surface(in: window)?.current?.title == "File Actions",
              let item = files.actionsMenu().item(withTitle: "New File…"), let action = item.action else {
            throw FileProblem("File actions did not open inside the workspace.")
        }
        NSApp.sendAction(action, to: files, from: item)
        guard ToolPanels.shared.surface(in: window)?.depth == 2, window.attachedSheet == nil else {
            throw FileProblem("New file prompt did not keep its navigation context.")
        }
        ToolPanels.shared.dismiss(in: window)
    }
    try await manager.perform("close-block", in: window)

    try await manager.addBlock(["view":"term", "controller":"shell", "term:durable":false], in: window)
    guard let shellID = tab.focusedPane?.id else { throw FileProblem("Missing test shell.") }
    for target in ["local", host, "local"] {
        try await manager.perform("change-connection", value: target, in: window)
        guard let shell = tab.focusedPane?.terminal, tab.focusedPane?.id == shellID,
              tab.panes.count == count + 1 else { throw FileProblem("Switch did not keep the terminal pane.") }
        let home = target == "local" ? env["HOME"] : remote
        var ready = false
        for _ in 0..<600 {
            if let grid = shell.currentGrid(), grid.bracketedpaste, grid.latest?.running != true, URL(string: grid.directory)?.path == home {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard ready else { throw FileProblem("No interactive prompt on \(target) after switch (cwd \(shell.cwd)).") }
    }
    try await manager.perform("close-block", in: window)
    print("In-place local/SSH/local shell and Files switches, inline file actions and port grouping passed.")
}
