// Copyright 2026, GenieTerm. Apache-2.0.
import AppKit

// The Rust store never mutates after construction. A sort owns its index and
// retains the table until it finishes, even when the user closes the document.
private final class CSVStore: @unchecked Sendable {
    private let handle: UnsafeMutableRawPointer
    let columns, firstRow, count: Int

    init?(_ contents: String) {
        var width = 0, height = 0, header = false
        guard let handle = gt_csv(contents, &width, &height, &header) else { return nil }
        self.handle = handle
        columns = width
        firstRow = header ? 1 : 0
        count = height - firstRow
    }
    deinit { gt_csv_free(handle) }

    func field(_ row: Int, _ column: Int) -> String {
        String(cString: gt_csv_field(handle, UInt32(row), column))
    }

    func order(by column: Int, descending: Bool) -> [UInt32] {
        var order = [UInt32](repeating: 0, count: count)
        gt_csv_order(handle, column, descending, &order, count)
        return order
    }
}

final class NativeCSVView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let store: CSVStore
    private let table = NSTableView()
    private var order: [UInt32]?
    private var sorting: Task<Void, Never>?

    init?(text: String) {
        guard let store = CSVStore(text) else { return nil }
        self.store = store
        super.init(frame: .zero)
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        for index in 0..<store.columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
            let name = store.firstRow == 1 ? store.field(0, index) : ""
            column.title = name.isEmpty ? "Column \(index + 1)" : String(name.prefix(128))
            column.headerToolTip = column.title + " · Click to sort"
            column.width = min(320, max(138, ceil(column.headerCell.cellSize.width) + 22))
            column.isEditable = false
            column.sortDescriptorPrototype = NSSortDescriptor(key: String(index), ascending: true)
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("CSV table")
        documentView = table
    }

    required init?(coder: NSCoder) { nil }

    func numberOfRows(in tableView: NSTableView) -> Int { store.count }

    private func value(_ row: Int, column: NSTableColumn) -> String {
        let source = order.map { Int($0[row]) } ?? row + store.firstRow
        return store.field(source, Int(column.identifier.rawValue) ?? 0)
    }

    func tableView(_ tableView: NSTableView, objectValueFor column: NSTableColumn?, row: Int) -> Any? {
        guard let column, (0..<store.count).contains(row) else { return nil }
        return String(value(row, column: column).prefix(512))
    }

    func tableView(_ tableView: NSTableView, toolTipFor cell: NSCell, rect: NSRectPointer,
                   tableColumn column: NSTableColumn?, row: Int, mouseLocation: NSPoint) -> String {
        guard let column, (0..<store.count).contains(row) else { return "" }
        return String(value(row, column: column).prefix(2048))
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        sorting?.cancel()
        guard let sort = tableView.sortDescriptors.first, let column = Int(sort.key ?? "") else {
            order = nil
            table.reloadData()
            return
        }
        let descending = !sort.ascending
        let store = self.store
        sorting = Task { [weak self] in
            let rows = await Task.detached { store.order(by: column, descending: descending) }.value
            guard !Task.isCancelled, let self else { return }
            self.table.deselectAll(nil)
            self.order = rows
            self.table.reloadData()
        }
    }

    // Preserve cell boundaries when pasted into a spreadsheet.
    static func pastedCell(_ value: String) -> String {
        guard value.contains("\t") || value.contains(where: \.isNewline) || value.contains("\"") else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    @objc func copy(_ sender: Any?) {
        let rows = table.selectedRowIndexes
        guard let first = rows.first else { return }
        var text = ""
        for row in rows {
            if row != first { text.append("\n") }
            for (index, column) in table.tableColumns.enumerated() {
                if index != 0 { text.append("\t") }
                text.append(Self.pastedCell(value(row, column: column)))
            }
        }
        copyToolText(text)
    }
}
