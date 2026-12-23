import SwiftUI
import AppKit

enum CellTextAlignment: String, Codable, CaseIterable, Sendable {
    case left, center, right

    var nsAlignment: NSTextAlignment {
        switch self {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        }
    }

    var textAlignment: TextAlignment {
        switch self {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    var frameAlignment: Alignment {
        switch self {
        case .left: return .topLeading
        case .center: return .top
        case .right: return .topTrailing
        }
    }
}

enum TableStylePreset: String, Codable, CaseIterable, Sendable {
    case grid, headerRow, stripedRows, minimal, plain

    var displayName: String {
        switch self {
        case .grid: return "Classic Grid"
        case .headerRow: return "Header Row"
        case .stripedRows: return "Striped Rows"
        case .minimal: return "Minimal Horizontal"
        case .plain: return "Borderless"
        }
    }
}

struct TableStyle: Codable, Equatable, Sendable {
    var preset: TableStylePreset = .grid
    var borderColorHex: String = "#9CA3AF"
    var borderWidth: Double = 1.0
    var showHorizontalBorders: Bool = true
    var showVerticalBorders: Bool = true
    var showOuterBorder: Bool = true
    var headerRow: Bool = false
    var headerColorHex: String = "#E5ECF6"
    var bandedRows: Bool = false
    var bandColorHex: String = "#F7F9FC"

    static func forPreset(_ preset: TableStylePreset) -> TableStyle {
        switch preset {
        case .grid:
            return TableStyle(preset: .grid, borderColorHex: "#9CA3AF", borderWidth: 1.0,
                              showHorizontalBorders: true, showVerticalBorders: true, showOuterBorder: true,
                              headerRow: false, headerColorHex: "#E5ECF6", bandedRows: false, bandColorHex: "#F7F9FC")
        case .headerRow:
            return TableStyle(preset: .headerRow, borderColorHex: "#94A3B8", borderWidth: 1.0,
                              showHorizontalBorders: true, showVerticalBorders: true, showOuterBorder: true,
                              headerRow: true, headerColorHex: "#DCE7F7", bandedRows: false, bandColorHex: "#F7F9FC")
        case .stripedRows:
            return TableStyle(preset: .stripedRows, borderColorHex: "#CBD5E1", borderWidth: 1.0,
                              showHorizontalBorders: true, showVerticalBorders: false, showOuterBorder: true,
                              headerRow: true, headerColorHex: "#DCE7F7", bandedRows: true, bandColorHex: "#F4F7FB")
        case .minimal:
            return TableStyle(preset: .minimal, borderColorHex: "#CBD5E1", borderWidth: 1.0,
                              showHorizontalBorders: true, showVerticalBorders: false, showOuterBorder: false,
                              headerRow: true, headerColorHex: "#F1F5F9", bandedRows: false, bandColorHex: "#F7F9FC")
        case .plain:
            return TableStyle(preset: .plain, borderColorHex: "#D1D5DB", borderWidth: 1.0,
                              showHorizontalBorders: false, showVerticalBorders: false, showOuterBorder: false,
                              headerRow: false, headerColorHex: "#E5ECF6", bandedRows: false, bandColorHex: "#F7F9FC")
        }
    }
}

struct TableMergedRegion: Codable, Equatable, Hashable, Sendable {
    var row: Int
    var column: Int
    var rowSpan: Int
    var colSpan: Int

    var rowRange: ClosedRange<Int> { row...(row + max(1, rowSpan) - 1) }
    var colRange: ClosedRange<Int> { column...(column + max(1, colSpan) - 1) }

    func isAnchor(row r: Int, column c: Int) -> Bool {
        row == r && column == c
    }

    func contains(row r: Int, column c: Int) -> Bool {
        r >= row && r < row + rowSpan && c >= column && c < column + colSpan
    }

    func intersects(_ other: TableMergedRegion) -> Bool {
        row < other.row + other.rowSpan &&
        other.row < row + rowSpan &&
        column < other.column + other.colSpan &&
        other.column < column + colSpan
    }

    func intersects(rows: ClosedRange<Int>, columns: ClosedRange<Int>) -> Bool {
        row <= rows.upperBound &&
        rows.lowerBound < row + rowSpan &&
        column <= columns.upperBound &&
        columns.lowerBound < column + colSpan
    }
}

struct ImageCrop: Codable, Equatable, Sendable {
    var x: Double = 0
    var y: Double = 0
    var width: Double = 1
    var height: Double = 1

    var isFullFrame: Bool {
        abs(x) < 0.0001 && abs(y) < 0.0001 && abs(width - 1) < 0.0001 && abs(height - 1) < 0.0001
    }

    var isValid: Bool {
        [x, y, width, height].allSatisfy(\.isFinite) &&
        x >= 0 && y >= 0 && width > 0.01 && height > 0.01 &&
        x + width <= 1.0001 && y + height <= 1.0001
    }
}

struct TableCellCoord: Equatable, Hashable, Sendable {
    var row: Int
    var column: Int
    var key: String { "\(row):\(column)" }
}

struct TableCellSelection: Equatable, Sendable {
    var anchor: TableCellCoord
    var focus: TableCellCoord

    init(row: Int, column: Int) {
        let coord = TableCellCoord(row: row, column: column)
        self.anchor = coord
        self.focus = coord
    }

    init(anchor: TableCellCoord, focus: TableCellCoord) {
        self.anchor = anchor
        self.focus = focus
    }

    var rowRange: ClosedRange<Int> {
        min(anchor.row, focus.row)...max(anchor.row, focus.row)
    }

    var colRange: ClosedRange<Int> {
        min(anchor.column, focus.column)...max(anchor.column, focus.column)
    }

    var isSingleCell: Bool { anchor == focus }
    var cellCount: Int { rowRange.count * colRange.count }

    var allCoords: [TableCellCoord] {
        var list: [TableCellCoord] = []
        for r in rowRange {
            for c in colRange {
                list.append(TableCellCoord(row: r, column: c))
            }
        }
        return list
    }

    func contains(row: Int, column: Int) -> Bool {
        rowRange.contains(row) && colRange.contains(column)
    }

    func clamped(rows: Int, columns: Int) -> TableCellSelection {
        let maxR = max(0, rows - 1)
        let maxC = max(0, columns - 1)
        return TableCellSelection(
            anchor: TableCellCoord(row: min(max(0, anchor.row), maxR), column: min(max(0, anchor.column), maxC)),
            focus: TableCellCoord(row: min(max(0, focus.row), maxR), column: min(max(0, focus.column), maxC))
        )
    }
}

@MainActor
enum TableOperations {
    static let maxRows = 1_000
    static let maxColumns = 100
    static let maxCells = 20_000

    static func cellKey(_ row: Int, _ column: Int) -> String {
        "\(row):\(column)"
    }

    static func parseCellKey(_ key: String) -> (Int, Int)? {
        let parts = key.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, key == "\(parts[0]):\(parts[1])" else { return nil }
        return (parts[0], parts[1])
    }

    static func dimensions(of element: PageElement) -> (rows: Int, columns: Int)? {
        guard case .table(let rows) = element.content, let first = rows.first, !first.isEmpty else { return nil }
        return (rows.count, first.count)
    }

    static func effectiveStyle(for element: PageElement) -> TableStyle {
        element.tableStyle ?? TableStyle()
    }

    static func effectiveCellBackground(in element: PageElement, row: Int, column: Int) -> String? {
        if let explicit = element.tableCellColors?[cellKey(row, column)] {
            return explicit
        }
        let style = effectiveStyle(for: element)
        if style.headerRow && row == 0 {
            return style.headerColorHex
        }
        if style.bandedRows {
            let bodyIndex = style.headerRow ? (row - 1) : row
            if bodyIndex >= 0 && bodyIndex % 2 == 1 {
                return style.bandColorHex
            }
        }
        return nil
    }

    static func alignment(in element: PageElement, row: Int, column: Int) -> CellTextAlignment {
        element.tableCellAlignments?[cellKey(row, column)] ?? .left
    }

    static func richText(for element: PageElement, row: Int, column: Int) -> RichTextContent {
        guard case .table(let rows) = element.content,
              rows.indices.contains(row), rows[row].indices.contains(column) else {
            return RichTextContent()
        }
        let key = cellKey(row, column)
        if let stored = element.tableCellRichText?[key], stored.text == rows[row][column] {
            return stored
        }
        var content = RichTextCodec.fromMarkdown(rows[row][column])
        if effectiveStyle(for: element).headerRow && row == 0 && element.tableCellRichText?[key] == nil {
            content.defaultFormat.bold = true
            content.runs = content.runs.map { run in
                var copy = run
                copy.format.bold = true
                return copy
            }
        }
        return content
    }

    static func setCellRichText(in element: inout PageElement, row: Int, column: Int, richText: RichTextContent) {
        guard case .table(var rows) = element.content,
              rows.indices.contains(row), rows[row].indices.contains(column) else { return }
        rows[row][column] = richText.text
        element.content = .table(rows: rows)
        let key = cellKey(row, column)
        let isDefaultPlain = richText.defaultFormat == TextFormat() &&
            richText.runs.allSatisfy { $0.format == TextFormat() }
        var map = element.tableCellRichText ?? [:]
        if isDefaultPlain {
            map.removeValue(forKey: key)
        } else {
            map[key] = richText
        }
        element.tableCellRichText = map.isEmpty ? nil : map
        updateTableHeight(&element)
    }

    static func setCellPlainText(in element: inout PageElement, row: Int, column: Int, text: String) {
        guard case .table(var rows) = element.content,
              rows.indices.contains(row), rows[row].indices.contains(column) else { return }
        rows[row][column] = text
        element.content = .table(rows: rows)
        let key = cellKey(row, column)
        if var existing = element.tableCellRichText?[key] {
            existing.text = text
            let length = text.utf16.count
            existing.runs = existing.runs.compactMap { run in
                guard run.location < length else { return nil }
                let clampedLen = min(run.length, length - run.location)
                return clampedLen > 0 ? TextSpan(location: run.location, length: clampedLen, format: run.format) : nil
            }
            element.tableCellRichText?[key] = existing
        }
        updateTableHeight(&element)
    }

    // MARK: - Row & Column Structural Operations

    @discardableResult
    static func insertRow(in element: inout PageElement, at index: Int, above: Bool) -> Int? {
        guard case .table(var rows) = element.content, let colCount = rows.first?.count, colCount > 0 else { return nil }
        guard rows.count < maxRows, (rows.count + 1) * colCount <= maxCells else { return nil }
        let clamped = min(max(0, index), rows.count - 1)
        let insertionIndex = above ? clamped : clamped + 1
        rows.insert(Array(repeating: "", count: colCount), at: insertionIndex)
        element.content = .table(rows: rows)

        remapCellDictionaries(in: &element) { r, c in
            (r >= insertionIndex ? r + 1 : r, c)
        }
        if var merges = element.tableMergedRegions {
            merges = merges.map { region in
                var copy = region
                if copy.row >= insertionIndex {
                    copy.row += 1
                } else if copy.row < insertionIndex && copy.row + copy.rowSpan > insertionIndex {
                    copy.rowSpan += 1
                }
                return copy
            }
            element.tableMergedRegions = merges.isEmpty ? nil : merges
        }
        updateTableHeight(&element)
        return insertionIndex
    }

    @discardableResult
    static func insertColumn(in element: inout PageElement, at index: Int, before: Bool, defaultWidth: Double = 160) -> Int? {
        guard case .table(var rows) = element.content, let colCount = rows.first?.count, colCount > 0 else { return nil }
        guard colCount < maxColumns, rows.count * (colCount + 1) <= maxCells else { return nil }
        let clamped = min(max(0, index), colCount - 1)
        let insertionIndex = before ? clamped : clamped + 1

        var widths = ElementLayout.columns(rows, width: element.frame.width - 8, saved: element.tableColumnWidths)
        widths.insert(max(48.001, defaultWidth), at: insertionIndex)

        for r in rows.indices {
            rows[r].insert("", at: insertionIndex)
        }
        element.content = .table(rows: rows)
        applyWidths(widths, to: &element)

        remapCellDictionaries(in: &element) { r, c in
            (r, c >= insertionIndex ? c + 1 : c)
        }
        if var merges = element.tableMergedRegions {
            merges = merges.map { region in
                var copy = region
                if copy.column >= insertionIndex {
                    copy.column += 1
                } else if copy.column < insertionIndex && copy.column + copy.colSpan > insertionIndex {
                    copy.colSpan += 1
                }
                return copy
            }
            element.tableMergedRegions = merges.isEmpty ? nil : merges
        }
        updateTableHeight(&element)
        return insertionIndex
    }

    @discardableResult
    static func deleteRows(in element: inout PageElement, range: ClosedRange<Int>) -> Bool {
        guard case .table(var rows) = element.content, rows.count > 1 else { return false }
        let lower = max(0, range.lowerBound)
        let upper = min(rows.count - 1, range.upperBound)
        guard lower <= upper else { return false }
        let count = upper - lower + 1
        guard rows.count - count >= 1 else { return false }

        rows.removeSubrange(lower...upper)
        element.content = .table(rows: rows)

        remapCellDictionaries(in: &element) { r, c in
            if r >= lower && r <= upper { return nil }
            return (r > upper ? r - count : r, c)
        }
        if let merges = element.tableMergedRegions {
            let updated: [TableMergedRegion] = merges.compactMap { region in
                let rStart = region.row
                let rEnd = region.row + region.rowSpan - 1
                let survivingRows = (rStart...rEnd).filter { $0 < lower || $0 > upper }
                guard let first = survivingRows.first else { return nil }
                let newRow = first > upper ? first - count : first
                let newSpan = survivingRows.count
                guard newSpan > 1 || region.colSpan > 1 else { return nil }
                return TableMergedRegion(row: newRow, column: region.column, rowSpan: newSpan, colSpan: region.colSpan)
            }
            element.tableMergedRegions = updated.isEmpty ? nil : updated
        }
        updateTableHeight(&element)
        return true
    }

    @discardableResult
    static func deleteColumns(in element: inout PageElement, range: ClosedRange<Int>) -> Bool {
        guard case .table(var rows) = element.content, let colCount = rows.first?.count, colCount > 1 else { return false }
        let lower = max(0, range.lowerBound)
        let upper = min(colCount - 1, range.upperBound)
        guard lower <= upper else { return false }
        let count = upper - lower + 1
        guard colCount - count >= 1 else { return false }

        var widths = ElementLayout.columns(rows, width: element.frame.width - 8, saved: element.tableColumnWidths)
        widths.removeSubrange(lower...upper)

        for r in rows.indices {
            rows[r].removeSubrange(lower...upper)
        }
        element.content = .table(rows: rows)
        applyWidths(widths, to: &element)

        remapCellDictionaries(in: &element) { r, c in
            if c >= lower && c <= upper { return nil }
            return (r, c > upper ? c - count : c)
        }
        if let merges = element.tableMergedRegions {
            let updated: [TableMergedRegion] = merges.compactMap { region in
                let cStart = region.column
                let cEnd = region.column + region.colSpan - 1
                let survivingCols = (cStart...cEnd).filter { $0 < lower || $0 > upper }
                guard let first = survivingCols.first else { return nil }
                let newCol = first > upper ? first - count : first
                let newSpan = survivingCols.count
                guard region.rowSpan > 1 || newSpan > 1 else { return nil }
                return TableMergedRegion(row: region.row, column: newCol, rowSpan: region.rowSpan, colSpan: newSpan)
            }
            element.tableMergedRegions = updated.isEmpty ? nil : updated
        }
        updateTableHeight(&element)
        return true
    }

    @discardableResult
    static func duplicateRows(in element: inout PageElement, range: ClosedRange<Int>) -> ClosedRange<Int>? {
        guard case .table(var rows) = element.content, let colCount = rows.first?.count, colCount > 0 else { return nil }
        let lower = max(0, range.lowerBound)
        let upper = min(rows.count - 1, range.upperBound)
        guard lower <= upper else { return nil }
        let count = upper - lower + 1
        guard rows.count + count <= maxRows, (rows.count + count) * colCount <= maxCells else { return nil }

        let insertion = upper + 1
        let duplicated = Array(rows[lower...upper])
        rows.insert(contentsOf: duplicated, at: insertion)
        element.content = .table(rows: rows)

        let origColors = element.tableCellColors ?? [:]
        let origAligns = element.tableCellAlignments ?? [:]
        let origRich = element.tableCellRichText ?? [:]

        remapCellDictionaries(in: &element) { r, c in
            (r >= insertion ? r + count : r, c)
        }
        for offset in 0..<count {
            let srcRow = lower + offset
            let dstRow = insertion + offset
            for c in 0..<colCount {
                let srcKey = cellKey(srcRow, c)
                let dstKey = cellKey(dstRow, c)
                if let color = origColors[srcKey] {
                    var colors = element.tableCellColors ?? [:]
                    colors[dstKey] = color
                    element.tableCellColors = colors
                }
                if let align = origAligns[srcKey] {
                    var aligns = element.tableCellAlignments ?? [:]
                    aligns[dstKey] = align
                    element.tableCellAlignments = aligns
                }
                if let rich = origRich[srcKey] {
                    var map = element.tableCellRichText ?? [:]
                    map[dstKey] = rich
                    element.tableCellRichText = map
                }
            }
        }
        if let merges = element.tableMergedRegions {
            var nextMerges: [TableMergedRegion] = []
            for region in merges {
                if region.row >= insertion {
                    var shifted = region; shifted.row += count; nextMerges.append(shifted)
                } else if region.row >= lower && region.row + region.rowSpan - 1 <= upper {
                    nextMerges.append(region)
                    var cloned = region; cloned.row += count; nextMerges.append(cloned)
                } else if region.row < insertion && region.row + region.rowSpan > insertion {
                    var expanded = region; expanded.rowSpan += count; nextMerges.append(expanded)
                } else {
                    nextMerges.append(region)
                }
            }
            element.tableMergedRegions = nextMerges.isEmpty ? nil : nextMerges
        }
        updateTableHeight(&element)
        return insertion...(insertion + count - 1)
    }

    @discardableResult
    static func duplicateColumns(in element: inout PageElement, range: ClosedRange<Int>) -> ClosedRange<Int>? {
        guard case .table(var rows) = element.content, let colCount = rows.first?.count, colCount > 0 else { return nil }
        let lower = max(0, range.lowerBound)
        let upper = min(colCount - 1, range.upperBound)
        guard lower <= upper else { return nil }
        let count = upper - lower + 1
        guard colCount + count <= maxColumns, rows.count * (colCount + count) <= maxCells else { return nil }

        let insertion = upper + 1
        var widths = ElementLayout.columns(rows, width: element.frame.width - 8, saved: element.tableColumnWidths)
        let dupWidths = Array(widths[lower...upper])
        widths.insert(contentsOf: dupWidths, at: insertion)

        for r in rows.indices {
            let slice = Array(rows[r][lower...upper])
            rows[r].insert(contentsOf: slice, at: insertion)
        }
        element.content = .table(rows: rows)
        applyWidths(widths, to: &element)

        let origColors = element.tableCellColors ?? [:]
        let origAligns = element.tableCellAlignments ?? [:]
        let origRich = element.tableCellRichText ?? [:]

        remapCellDictionaries(in: &element) { r, c in
            (r, c >= insertion ? c + count : c)
        }
        for r in rows.indices {
            for offset in 0..<count {
                let srcCol = lower + offset
                let dstCol = insertion + offset
                let srcKey = cellKey(r, srcCol)
                let dstKey = cellKey(r, dstCol)
                if let color = origColors[srcKey] {
                    var colors = element.tableCellColors ?? [:]
                    colors[dstKey] = color
                    element.tableCellColors = colors
                }
                if let align = origAligns[srcKey] {
                    var aligns = element.tableCellAlignments ?? [:]
                    aligns[dstKey] = align
                    element.tableCellAlignments = aligns
                }
                if let rich = origRich[srcKey] {
                    var map = element.tableCellRichText ?? [:]
                    map[dstKey] = rich
                    element.tableCellRichText = map
                }
            }
        }
        if let merges = element.tableMergedRegions {
            var nextMerges: [TableMergedRegion] = []
            for region in merges {
                if region.column >= insertion {
                    var shifted = region; shifted.column += count; nextMerges.append(shifted)
                } else if region.column >= lower && region.column + region.colSpan - 1 <= upper {
                    nextMerges.append(region)
                    var cloned = region; cloned.column += count; nextMerges.append(cloned)
                } else if region.column < insertion && region.column + region.colSpan > insertion {
                    var expanded = region; expanded.colSpan += count; nextMerges.append(expanded)
                } else {
                    nextMerges.append(region)
                }
            }
            element.tableMergedRegions = nextMerges.isEmpty ? nil : nextMerges
        }
        updateTableHeight(&element)
        return insertion...(insertion + count - 1)
    }

    @discardableResult
    static func moveRow(in element: inout PageElement, from source: Int, to destination: Int) -> Bool {
        guard case .table(var rows) = element.content,
              rows.indices.contains(source), rows.indices.contains(destination), source != destination else { return false }
        let moved = rows.remove(at: source)
        rows.insert(moved, at: destination)
        element.content = .table(rows: rows)

        func mapRow(_ r: Int) -> Int {
            if r == source { return destination }
            if source < destination {
                if r > source && r <= destination { return r - 1 }
            } else {
                if r >= destination && r < source { return r + 1 }
            }
            return r
        }

        remapCellDictionaries(in: &element) { r, c in (mapRow(r), c) }
        if let merges = element.tableMergedRegions {
            let kept = merges.compactMap { region -> TableMergedRegion? in
                if region.rowSpan == 1 {
                    var copy = region
                    copy.row = mapRow(region.row)
                    return copy
                }
                // Drop multi-row merges split by reordering so invariants remain valid.
                let oldRange = region.row...(region.row + region.rowSpan - 1)
                let touched = oldRange.contains(source) || oldRange.contains(destination)
                if touched { return nil }
                var copy = region
                copy.row = mapRow(region.row)
                return copy
            }
            element.tableMergedRegions = kept.isEmpty ? nil : kept
        }
        updateTableHeight(&element)
        return true
    }

    @discardableResult
    static func moveColumn(in element: inout PageElement, from source: Int, to destination: Int) -> Bool {
        guard case .table(var rows) = element.content, let colCount = rows.first?.count,
              (0..<colCount).contains(source), (0..<colCount).contains(destination), source != destination else { return false }
        var widths = ElementLayout.columns(rows, width: element.frame.width - 8, saved: element.tableColumnWidths)
        let movedWidth = widths.remove(at: source)
        widths.insert(movedWidth, at: destination)

        for r in rows.indices {
            let cell = rows[r].remove(at: source)
            rows[r].insert(cell, at: destination)
        }
        element.content = .table(rows: rows)
        applyWidths(widths, to: &element)

        func mapCol(_ c: Int) -> Int {
            if c == source { return destination }
            if source < destination {
                if c > source && c <= destination { return c - 1 }
            } else {
                if c >= destination && c < source { return c + 1 }
            }
            return c
        }

        remapCellDictionaries(in: &element) { r, c in (r, mapCol(c)) }
        if let merges = element.tableMergedRegions {
            let kept = merges.compactMap { region -> TableMergedRegion? in
                if region.colSpan == 1 {
                    var copy = region
                    copy.column = mapCol(region.column)
                    return copy
                }
                let oldRange = region.column...(region.column + region.colSpan - 1)
                let touched = oldRange.contains(source) || oldRange.contains(destination)
                if touched { return nil }
                var copy = region
                copy.column = mapCol(region.column)
                return copy
            }
            element.tableMergedRegions = kept.isEmpty ? nil : kept
        }
        updateTableHeight(&element)
        return true
    }

    // MARK: - Copy / Paste Rectangular Cell Ranges

    static func copyRange(from element: PageElement, selection: TableCellSelection) -> String {
        guard case .table(let rows) = element.content, let colCount = rows.first?.count, colCount > 0 else { return "" }
        let clamped = selection.clamped(rows: rows.count, columns: colCount)
        return clamped.rowRange.map { r in
            clamped.colRange.map { c in
                encodeTSVCell(rows[r][c])
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    static func encodeTSVCell(_ value: String) -> String {
        let needsQuotes = value.contains("\t") || value.contains("\n") || value.contains("\r") || value.contains("\"")
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    @discardableResult
    static func pasteRange(tsv: String, into element: inout PageElement, at anchor: TableCellCoord) throws -> TableCellSelection {
        guard case .table(var rows) = element.content, let existingCols = rows.first?.count, existingCols > 0 else {
            throw NotebookFailure.invalid("Cannot paste into an empty table.")
        }
        let parsed = try TableText.parse(tsv)
        let startRow = max(0, min(anchor.row, rows.count - 1))
        let startCol = max(0, min(anchor.column, existingCols - 1))
        let neededRows = max(rows.count, startRow + parsed.count)
        let neededCols = max(existingCols, startCol + (parsed.first?.count ?? 0))

        guard neededRows <= maxRows, neededCols <= maxColumns, neededRows * neededCols <= maxCells else {
            throw NotebookFailure.invalid("Pasting this range exceeds table size limits (1,000 rows, 100 columns, 20,000 cells).")
        }

        var widths = ElementLayout.columns(rows, width: element.frame.width - 8, saved: element.tableColumnWidths)
        if neededCols > existingCols {
            let addedCols = neededCols - existingCols
            for r in rows.indices {
                rows[r].append(contentsOf: Array(repeating: "", count: addedCols))
            }
            widths.append(contentsOf: Array(repeating: 160.0, count: addedCols))
        }
        if neededRows > rows.count {
            let addedRows = neededRows - rows.count
            for _ in 0..<addedRows {
                rows.append(Array(repeating: "", count: neededCols))
            }
        }
        for (dr, pastedRow) in parsed.enumerated() {
            for (dc, text) in pastedRow.enumerated() {
                let r = startRow + dr
                let c = startCol + dc
                rows[r][c] = text
                let key = cellKey(r, c)
                if let existing = element.tableCellRichText?[key] {
                    let updated = RichTextContent(text: text, runs: [], defaultFormat: existing.defaultFormat)
                    element.tableCellRichText?[key] = updated
                }
            }
        }
        element.content = .table(rows: rows)
        if neededCols > existingCols {
            applyWidths(widths, to: &element)
        }
        updateTableHeight(&element)
        let endRow = startRow + max(0, parsed.count - 1)
        let endCol = startCol + max(0, (parsed.first?.count ?? 1) - 1)
        return TableCellSelection(
            anchor: TableCellCoord(row: startRow, column: startCol),
            focus: TableCellCoord(row: endRow, column: endCol)
        )
    }

    // MARK: - Formatting, Alignment, Shading, Styles & Merging

    static func setCellShading(in element: inout PageElement, selection: TableCellSelection, colorHex: String?) {
        guard let dims = dimensions(of: element) else { return }
        let clamped = selection.clamped(rows: dims.rows, columns: dims.columns)
        var colors = element.tableCellColors ?? [:]
        for coord in clamped.allCoords {
            if let colorHex { colors[coord.key] = colorHex }
            else { colors.removeValue(forKey: coord.key) }
        }
        element.tableCellColors = colors.isEmpty ? nil : colors
    }

    static func setCellAlignment(in element: inout PageElement, selection: TableCellSelection, alignment: CellTextAlignment) {
        guard let dims = dimensions(of: element) else { return }
        let clamped = selection.clamped(rows: dims.rows, columns: dims.columns)
        var map = element.tableCellAlignments ?? [:]
        for coord in clamped.allCoords {
            if alignment == .left { map.removeValue(forKey: coord.key) }
            else { map[coord.key] = alignment }
        }
        element.tableCellAlignments = map.isEmpty ? nil : map
    }

    static func applyCellFormat(in element: inout PageElement, selection: TableCellSelection, change: (inout TextFormat) -> Void) {
        guard let dims = dimensions(of: element) else { return }
        let clamped = selection.clamped(rows: dims.rows, columns: dims.columns)
        for coord in clamped.allCoords {
            guard !isCoveredByMerge(in: element, row: coord.row, column: coord.column) else { continue }
            var content = richText(for: element, row: coord.row, column: coord.column)
            change(&content.defaultFormat)
            if content.runs.isEmpty && !content.text.isEmpty {
                content.runs = [TextSpan(location: 0, length: content.text.utf16.count, format: content.defaultFormat)]
            } else {
                content.runs = content.runs.map { run in
                    var copy = run
                    change(&copy.format)
                    return copy
                }
            }
            setCellRichText(in: &element, row: coord.row, column: coord.column, richText: content)
        }
    }

    static func applyStylePreset(_ preset: TableStylePreset, to element: inout PageElement) {
        element.tableStyle = TableStyle.forPreset(preset)
        updateTableHeight(&element)
    }

    static func mergedRegion(in element: PageElement, at row: Int, column: Int) -> TableMergedRegion? {
        element.tableMergedRegions?.first { $0.contains(row: row, column: column) }
    }

    static func isCoveredByMerge(in element: PageElement, row: Int, column: Int) -> Bool {
        guard let region = mergedRegion(in: element, at: row, column: column) else { return false }
        return !region.isAnchor(row: row, column: column)
    }

    @discardableResult
    static func mergeCells(in element: inout PageElement, selection: TableCellSelection) -> Bool {
        guard case .table(var rows) = element.content, let colCount = rows.first?.count, colCount > 0 else { return false }
        let clamped = selection.clamped(rows: rows.count, columns: colCount)
        guard clamped.cellCount >= 2 else { return false }

        let candidate = TableMergedRegion(
            row: clamped.rowRange.lowerBound,
            column: clamped.colRange.lowerBound,
            rowSpan: clamped.rowRange.count,
            colSpan: clamped.colRange.count
        )
        var existing = element.tableMergedRegions ?? []
        // Reject partial overlaps; allow absorbing merges fully inside candidate.
        for region in existing where region.intersects(candidate) {
            let contained = region.row >= candidate.row &&
                region.row + region.rowSpan <= candidate.row + candidate.rowSpan &&
                region.column >= candidate.column &&
                region.column + region.colSpan <= candidate.column + candidate.colSpan
            if !contained { return false }
        }
        existing.removeAll { $0.intersects(candidate) }

        var combinedParts: [String] = []
        for r in candidate.rowRange {
            for c in candidate.colRange {
                let text = rows[r][c].trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { combinedParts.append(rows[r][c]) }
                if r != candidate.row || c != candidate.column {
                    rows[r][c] = ""
                    let key = cellKey(r, c)
                    element.tableCellColors?.removeValue(forKey: key)
                    element.tableCellAlignments?.removeValue(forKey: key)
                    element.tableCellRichText?.removeValue(forKey: key)
                }
            }
        }
        let anchorKey = cellKey(candidate.row, candidate.column)
        let mergedText = combinedParts.joined(separator: "\n")
        rows[candidate.row][candidate.column] = mergedText
        if var rich = element.tableCellRichText?[anchorKey] {
            if rich.text != mergedText {
                rich.text = mergedText
                rich.runs = mergedText.isEmpty ? [] : [TextSpan(location: 0, length: mergedText.utf16.count, format: rich.defaultFormat)]
                element.tableCellRichText?[anchorKey] = rich
            }
        }
        element.content = .table(rows: rows)
        existing.append(candidate)
        element.tableMergedRegions = existing
        cleanEmptyMetadata(&element)
        updateTableHeight(&element)
        return true
    }

    @discardableResult
    static func unmergeCells(in element: inout PageElement, selection: TableCellSelection) -> Bool {
        guard var merges = element.tableMergedRegions, !merges.isEmpty else { return false }
        let before = merges.count
        merges.removeAll { $0.intersects(rows: selection.rowRange, columns: selection.colRange) }
        guard merges.count != before else { return false }
        element.tableMergedRegions = merges.isEmpty ? nil : merges
        updateTableHeight(&element)
        return true
    }

    static func canUnmerge(in element: PageElement, selection: TableCellSelection) -> Bool {
        element.tableMergedRegions?.contains(where: { $0.intersects(rows: selection.rowRange, columns: selection.colRange) }) ?? false
    }

    // MARK: - Internal Helpers

    private static func applyWidths(_ widths: [Double], to element: inout PageElement) {
        element.tableColumnWidths = widths.map { max(0.001, $0 - 48) }
        element.frame.width = widths.reduce(0, +) + 8
    }

    private static func updateTableHeight(_ element: inout PageElement) {
        element.frame.height = ElementLayout.height(element)
    }

    private static func remapCellDictionaries(in element: inout PageElement, transform: (Int, Int) -> (Int, Int)?) {
        if let colors = element.tableCellColors {
            var next: [String: String] = [:]
            for (key, value) in colors {
                if let (r, c) = parseCellKey(key), let (nr, nc) = transform(r, c) {
                    next[cellKey(nr, nc)] = value
                }
            }
            element.tableCellColors = next.isEmpty ? nil : next
        }
        if let alignments = element.tableCellAlignments {
            var next: [String: CellTextAlignment] = [:]
            for (key, value) in alignments {
                if let (r, c) = parseCellKey(key), let (nr, nc) = transform(r, c) {
                    next[cellKey(nr, nc)] = value
                }
            }
            element.tableCellAlignments = next.isEmpty ? nil : next
        }
        if let richMap = element.tableCellRichText {
            var next: [String: RichTextContent] = [:]
            for (key, value) in richMap {
                if let (r, c) = parseCellKey(key), let (nr, nc) = transform(r, c) {
                    next[cellKey(nr, nc)] = value
                }
            }
            element.tableCellRichText = next.isEmpty ? nil : next
        }
    }

    private static func cleanEmptyMetadata(_ element: inout PageElement) {
        if element.tableCellColors?.isEmpty == true { element.tableCellColors = nil }
        if element.tableCellAlignments?.isEmpty == true { element.tableCellAlignments = nil }
        if element.tableCellRichText?.isEmpty == true { element.tableCellRichText = nil }
        if element.tableMergedRegions?.isEmpty == true { element.tableMergedRegions = nil }
    }
}
