import AppKit

@MainActor
enum ElementLayout {
    static let cellHorizontalPadding: Double = 8
    static let cellVerticalPadding: Double = 3
    static func columns(_ rows: [[String]], width: Double, saved: [Double]?) -> [Double] {
        let count = max(1, rows.first?.count ?? 1)
        let weights = saved.flatMap { $0.count == count && $0.allSatisfy({ $0.isFinite && $0 > 0 }) ? $0 : nil }
            ?? Array(repeating: 1, count: count)
        let available = max(Double(count) * 48, width)
        let extra = max(0, available - Double(count) * 48)
        let total = weights.reduce(0, +)
        return weights.map { 48 + extra * $0 / total }
    }
    // Preserve all other widths; the table grows or shrinks with this column.
    static func resizedColumn(_ widths: [Double], index: Int, translation: Double) -> [Double] {
        guard widths.indices.contains(index), translation.isFinite else { return widths }
        var result = widths
        let otherWidths = widths.reduce(0, +) - widths[index]
        let maximum = max(48.001, 100_000 - otherWidths - 8)
        result[index] = max(48.001, min(maximum, widths[index] + translation))
        return result
    }
    static func cell(_ text: String) -> NSAttributedString {
        RichTextCodec.attributed(RichTextCodec.fromMarkdown(text.isEmpty ? " " : text))
    }
    private final class BoxedDouble {
        let value: Double
        init(_ value: Double) { self.value = value }
    }
    private static let cellHeightCache: NSCache<NSString, BoxedDouble> = {
        let cache = NSCache<NSString, BoxedDouble>()
        cache.countLimit = 4096
        return cache
    }()
    static func measureCellHeight(_ text: String, width: Double) -> Double {
        let quantizedWidth = Int((max(1, width) * 2).rounded())
        let key = "\(quantizedWidth)|\(text)" as NSString
        if let cached = cellHeightCache.object(forKey: key) {
            return cached.value
        }
        let measuredText = text.hasSuffix("\n") || text.hasSuffix("\r") ? text + " " : text
        let rect = cell(measuredText).boundingRect(with: NSSize(width: max(1, width), height: 1_000_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        let plain = NSAttributedString(string: measuredText.isEmpty ? " " : measuredText, attributes: [.font: NSFont.systemFont(ofSize: 14)])
            .boundingRect(with: NSSize(width: max(1, width), height: 1_000_000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let result = ceil(Double(max(rect.height, plain.height))) + 2 * cellVerticalPadding
        cellHeightCache.setObject(BoxedDouble(result), forKey: key)
        return result
    }
    static func measureRichCellHeight(_ value: RichTextContent, width: Double) -> Double {
        let measured = value.text.hasSuffix("\n") || value.text.hasSuffix("\r")
            ? RichTextContent(text: value.text + " ", runs: value.runs, defaultFormat: value.defaultFormat)
            : value
        let attributed = RichTextCodec.attributed(measured.text.isEmpty ? RichTextContent(text: " ", defaultFormat: measured.defaultFormat) : measured)
        let rect = attributed.boundingRect(with: NSSize(width: max(1, width), height: 1_000_000),
                                           options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(Double(max(rect.height, CGFloat(value.defaultFormat.fontSize * 1.2)))) + 2 * cellVerticalPadding
    }
    static func rows(_ rows: [[String]], columns: [Double], minimum: Double) -> [Double] {
        var heights = rows.map { row in
            row.enumerated().map { index, text in
                let width = max(1, columns[index] - 2 * cellHorizontalPadding)
                return measureCellHeight(text, width: width)
            }.max() ?? 23
        }
        let extra = max(0, minimum - heights.reduce(0, +)) / Double(max(1, heights.count))
        for i in heights.indices { heights[i] += extra }
        return heights
    }
    static func rows(for element: PageElement, columns: [Double], minimum: Double = 0) -> [Double] {
        guard case .table(let grid) = element.content else { return [] }
        let hasRich = element.tableCellRichText != nil || (element.tableStyle?.headerRow == true)
        let hasMerges = !(element.tableMergedRegions?.isEmpty ?? true)
        guard hasRich || hasMerges else {
            return rows(grid, columns: columns, minimum: minimum)
        }
        var heights = grid.indices.map { r -> Double in
            grid[r].indices.map { c -> Double in
                if let region = TableOperations.mergedRegion(in: element, at: r, column: c) {
                    if !region.isAnchor(row: r, column: c) || region.rowSpan > 1 { return 23 }
                    let spanWidth = (c..<(min(columns.count, c + region.colSpan))).reduce(0.0) { $0 + columns[$1] }
                    let available = max(1, spanWidth - 2 * cellHorizontalPadding)
                    let key = TableOperations.cellKey(r, c)
                    if element.tableCellRichText?[key] != nil || (element.tableStyle?.headerRow == true && r == 0) {
                        return measureRichCellHeight(TableOperations.richText(for: element, row: r, column: c), width: available)
                    }
                    return measureCellHeight(grid[r][c], width: available)
                }
                let width = max(1, columns[c] - 2 * cellHorizontalPadding)
                let key = TableOperations.cellKey(r, c)
                if element.tableCellRichText?[key] != nil || (element.tableStyle?.headerRow == true && r == 0) {
                    return measureRichCellHeight(TableOperations.richText(for: element, row: r, column: c), width: width)
                }
                return measureCellHeight(grid[r][c], width: width)
            }.max() ?? 23
        }
        for region in element.tableMergedRegions ?? [] where region.rowSpan > 1 {
            let rEnd = min(heights.count, region.row + region.rowSpan)
            let cEnd = min(columns.count, region.column + region.colSpan)
            guard region.row < rEnd, region.column < cEnd else { continue }
            let spanWidth = (region.column..<cEnd).reduce(0.0) { $0 + columns[$1] }
            let available = max(1, spanWidth - 2 * cellHorizontalPadding)
            let needed = measureRichCellHeight(TableOperations.richText(for: element, row: region.row, column: region.column), width: available)
            let currentSum = (region.row..<rEnd).reduce(0.0) { $0 + heights[$1] }
            if needed > currentSum {
                heights[rEnd - 1] += needed - currentSum
            }
        }
        let extra = max(0, minimum - heights.reduce(0, +)) / Double(max(1, heights.count))
        for i in heights.indices { heights[i] += extra }
        return heights
    }
    static func height(_ element: PageElement, editing: Bool = false) -> Double {
        if element.isCollapsed == true {
            return 36
        }
        if element.flowBlocks != nil {
            var copy = element
            FlowLayout.fit(&copy)
            return copy.frame.height
        }
        let minimum = element.minimumHeight ?? 0
        switch element.content {
        case .text(let text): return max(minimum, RichTextCodec.height(RichTextCodec.fromMarkdown(text), width: element.frame.width))
        case .richText(let text): return max(minimum, RichTextCodec.height(text, width: element.frame.width))
        case .table(let data):
            let widths = columns(data, width: element.frame.width - 8, saved: element.tableColumnWidths)
            return rows(for: element, columns: widths, minimum: 0).reduce(0, +) + 8
        default: return max(minimum, element.frame.height)
        }
    }
    static func minimumWidth(_ element: PageElement) -> Double {
        if let blocks = element.flowBlocks {
            return max(88, (blocks.map { minimumWidth($0) }.max() ?? 80) + 8)
        }
        if case .table(let rows) = element.content { return Double(rows.first?.count ?? 1) * 48 + 8 }
        return 80
    }
}

@MainActor
enum PageHeaderLayout {
    static func height(title: String, width: Double) -> Double {
        let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 28)])
        let measured = text.boundingRect(with: NSSize(width: max(1, width - 96), height: 68),
            options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        let titleHeight = min(68, max(34, ceil(Double(measured))))
        // One 28-point ruled line less beneath the subtitle; reserve extra
        // space when a long title occupies its permitted second line.
        return 116 + titleHeight - 34
    }
}
