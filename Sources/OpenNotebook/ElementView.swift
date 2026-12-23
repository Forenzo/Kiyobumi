import SwiftUI
import AppKit

@MainActor
struct ElementView: View {
    @Binding var element: PageElement
    let imageData: Data?
    let isSelected: Bool
    let isEditing: Bool
    let onDoneEditing: () -> Void
    let onSaveAttachment: () -> Void
    let textTools: TextTools
    let onMove: (CGSize) -> Void
    let onMoveEnd: () -> Void
    @KiyobumiState private var hovering = false
    let onRequestEditing: () -> Void
    var embedded = false
    var mediaLookup: (PageElement) -> Data? = { _ in nil }
    var saveEmbeddedAttachment: (PageElement) -> Void = { _ in }
    var onCheckpointUndo: () -> Void = {}

    private var canCollapse: Bool {
        if element.flowBlocks != nil { return true }
        switch element.content {
        case .text, .richText: return true
        default: return false
        }
    }

    private var collapsedSummary: String {
        if let blocks = element.flowBlocks {
            for block in blocks {
                switch block.content {
                case .richText(let r):
                    let line = r.text.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
                    if !line.isEmpty { return line }
                case .text(let md):
                    let line = md.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
                    if !line.isEmpty { return line }
                default: continue
                }
            }
            return "Collapsed note (\(blocks.count) blocks)"
        }
        switch element.content {
        case .richText(let r):
            let line = r.text.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
            return line.isEmpty ? "Collapsed note" : line
        case .text(let md):
            let line = md.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
            return line.isEmpty ? "Collapsed note" : line
        default:
            return "Collapsed item"
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if element.isCollapsed == true && canCollapse {
                HStack(spacing: 6) {
                    Button {
                        toggleCollapse()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("Expand note content")
                    Text(collapsedSummary)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("Collapsed")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.04)))
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { toggleCollapse() }
            } else if element.flowBlocks != nil {
                FlowBoxView(element: $element, editing: isEditing, tools: textTools,
                    onRequestEditing: onRequestEditing, onDoneEditing: onDoneEditing,
                    mediaLookup: mediaLookup, saveAttachment: saveEmbeddedAttachment,
                    onCheckpointUndo: onCheckpointUndo)
            } else {
                switch element.content {
                case .text(let markdown):
                    richEditor(RichTextCodec.fromMarkdown(markdown), legacy: true)
                case .richText(let value):
                    richEditor(value, legacy: false)
                case .table:
                    TableBlock(element: $element, editing: isEditing, embedded: embedded,
                               textTools: textTools, onRequestEditing: onRequestEditing,
                               onCheckpointUndo: onCheckpointUndo)
                case .image(let mediaName):
                    MediaImageView(
                        mediaName: mediaName,
                        data: imageData,
                        displaySize: CGSize(width: max(40, element.frame.width - 8), height: max(40, element.frame.height - 8)),
                        crop: element.imageCrop,
                        rotation: element.imageRotation
                    )
                case .attachment(_, let name):
                    HStack {
                        Image(systemName: "paperclip")
                        VStack(alignment: .leading) {
                            Text(name).font(.callout).lineLimit(1)
                            Button("Save attachment…", action: onSaveAttachment).font(.caption)
                        }
                    }.padding(6)
                case .ink: EmptyView()
                }
            }
        }
        .frame(width: max(0, element.frame.width - 8), height: max(0, element.frame.height - 8), alignment: .topLeading)
        .padding(4)
        .background(Color.clear)
        .overlay {
            if isSelected || hovering {
                Rectangle().strokeBorder(element.groupID != nil ? Color.purple : Color.accentColor,
                                         style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            if !embedded && canCollapse && (isSelected || hovering) && element.isCollapsed != true {
                Button {
                    toggleCollapse()
                } label: {
                    Image(systemName: "chevron.down.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.secondary)
                        .background(Circle().fill(Color.white.opacity(0.9)))
                }
                .buttonStyle(.plain)
                .padding(4)
                .help("Collapse note content")
            }
        }
        .overlay(alignment: .topLeading) {
            if !embedded && (element.isText || isTable || element.isCollapsed == true) {
                BoxMoveOutline(width: element.frame.width, height: element.frame.height,
                               onMove: onMove, onEnd: onMoveEnd)
            }
        }
        .onHover { hovering = $0 }
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme?.lowercased() == "kiyobumi" {
                RichTextCodec.openLink(url)
                return .handled
            }
            return ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
        })
        .onExitCommand(perform: onDoneEditing)
        .onAppear { fitTable() }
        .onChange(of: isEditing) { _ in fitTable() }
        .onChange(of: element.frame.width) { _ in fitTable() }
    }

    private func toggleCollapse() {
        onCheckpointUndo()
        var copy = element
        let next = !(copy.isCollapsed ?? false)
        copy.isCollapsed = next ? true : nil
        copy.frame.height = ElementLayout.height(copy, editing: false)
        element = copy
        if next { onDoneEditing() }
    }

    private var isTable: Bool {
        if case .table = element.content { return true }; return false
    }
    private func fitTable() {
        guard isTable || element.flowBlocks != nil else { return }
        let height = ElementLayout.height(element, editing: isEditing)
        if abs(element.frame.height - height) > 0.5 { element.frame.height = height }
    }
    private func richEditor(_ value: RichTextContent, legacy: Bool) -> some View {
        RichTextEditor(elementID: element.id, value: value, width: element.frame.width, editing: isEditing,
                       selected: isSelected, tools: textTools, onChange: { updated, height in
            var copy = element
            // Measuring a legacy box must not rewrite its Markdown. Conversion
            // occurs when the user edits, formats or toggles a task marker.
            if !legacy || isEditing || updated != value { copy.content = .richText(updated) }
            if updated != value {
                copy.frame.width = RichTextCodec.growingWidth(updated, current: copy.frame.width)
            }
            let fittedHeight = copy.frame.width == element.frame.width ? height
                : RichTextCodec.height(updated, width: copy.frame.width)
            copy.frame.height = max(element.minimumHeight ?? 0, fittedHeight)
            if copy != element { element = copy }
        }, onHeightChange: { measured, height in
            let current: RichTextContent
            switch element.content {
            case .richText(let value): current = value
            case .text(let source): current = RichTextCodec.fromMarkdown(source)
            default: return
            }
            guard current == measured else { return }
            // A deferred measurement may only adjust bounds, never replace text.
            let fitted = max(element.minimumHeight ?? 0, height)
            if abs(element.frame.height - fitted) > 0.5 { element.frame.height = fitted }
        }, onRequestEditing: onRequestEditing, onDoneEditing: onDoneEditing)
    }
}

@MainActor
private struct TableBlock: View {
    @Binding var element: PageElement
    let editing: Bool
    let embedded: Bool
    let textTools: TextTools
    let onRequestEditing: () -> Void
    let onCheckpointUndo: () -> Void

    @KiyobumiState private var dragWidths: [Double]?
    @KiyobumiState private var requestedCell: String?
    @KiyobumiState private var selection = TableCellSelection(row: 0, column: 0)
    @KiyobumiState private var pasteError: String?
    @StateObject private var navigation = TableCellNavigation()

    private var rows: [[String]] {
        if case .table(let r) = element.content { return r }
        return [[""]]
    }
    private var rowCount: Int { rows.count }
    private var columnCount: Int { rows.first?.count ?? 1 }
    private var contentWidth: Double { max(48, element.frame.width - 8) }
    private var widths: [Double] { ElementLayout.columns(rows, width: contentWidth, saved: element.tableColumnWidths) }
    private var heights: [Double] { ElementLayout.rows(for: element, columns: widths, minimum: 0) }
    private var style: TableStyle { TableOperations.effectiveStyle(for: element) }
    private var clampedSelection: TableCellSelection { selection.clamped(rows: rowCount, columns: columnCount) }

    var body: some View {
        let widths = self.widths
        let heights = self.heights
        let totalWidth = widths.reduce(0, +)
        let totalHeight = heights.reduce(0, +)
        let rowOffsets = prefixSums(heights)
        let colOffsets = prefixSums(widths)
        let activeSelection = clampedSelection

        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                ForEach(0..<rowCount, id: \.self) { r in
                    ForEach(0..<columnCount, id: \.self) { c in
                        if !TableOperations.isCoveredByMerge(in: element, row: r, column: c) {
                            let region = TableOperations.mergedRegion(in: element, at: r, column: c)
                            let rSpan = region?.rowSpan ?? 1
                            let cSpan = region?.colSpan ?? 1
                            let cellW = (c..<min(widths.count, c + cSpan)).reduce(0.0) { $0 + widths[$1] }
                            let cellH = (r..<min(heights.count, r + rSpan)).reduce(0.0) { $0 + heights[$1] }
                            let bgHex = TableOperations.effectiveCellBackground(in: element, row: r, column: c)
                            let align = TableOperations.alignment(in: element, row: r, column: c)
                            let cellSelected = editing && activeSelection.contains(row: r, column: c)

                            cellView(r, c, alignment: align)
                                .padding(.horizontal, ElementLayout.cellHorizontalPadding)
                                .padding(.vertical, ElementLayout.cellVerticalPadding)
                                .frame(width: cellW, height: cellH, alignment: align.frameAlignment)
                                .background(bgHex.map { Color(hex: $0) } ?? Color.clear)
                                .overlay {
                                    if cellSelected {
                                        Rectangle()
                                            .fill(Color.accentColor.opacity(activeSelection.isSingleCell ? 0.06 : 0.16))
                                            .allowsHitTesting(false)
                                        Rectangle()
                                            .strokeBorder(Color.accentColor.opacity(activeSelection.isSingleCell ? 0.55 : 0.9), lineWidth: activeSelection.isSingleCell ? 1 : 1.5)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .contextMenu { cellContextMenu(r, c) }
                                .contentShape(Rectangle())
                                .simultaneousGesture(TapGesture().onEnded {
                                    let shift = NSEvent.modifierFlags.contains(.shift)
                                    selectCell(row: r, column: c, extending: shift)
                                    if !editing {
                                        requestedCell = "\(r):\(c)"
                                        DispatchQueue.main.async { onRequestEditing() }
                                    }
                                })
                                .offset(x: colOffsets[c], y: rowOffsets[r])
                        }
                    }
                }

                // Configurable table borders drawn in a single lightweight Canvas.
                TableBordersOverlay(
                    element: element,
                    style: style,
                    widths: widths,
                    heights: heights,
                    rowOffsets: rowOffsets,
                    colOffsets: colOffsets,
                    rowCount: rowCount,
                    columnCount: columnCount
                )
                .frame(width: totalWidth, height: totalHeight)
                .allowsHitTesting(false)

                if editing {
                    ForEach(0..<columnCount, id: \.self) { column in
                        ColumnResizeHandle(onChange: { translation in
                            if dragWidths == nil {
                                onCheckpointUndo()
                                dragWidths = widths
                            }
                            guard let start = dragWidths else { return }
                            let resized = ElementLayout.resizedColumn(start, index: column, translation: translation)
                            var copy = element
                            copy.tableColumnWidths = resized.map { max(0.001, $0 - 48) }
                            copy.frame.width = resized.reduce(0, +) + 8
                            copy.frame.height = ElementLayout.height(copy, editing: true)
                            element = copy
                        }, onEnd: { dragWidths = nil })
                            .frame(width: 8, height: totalHeight)
                            .offset(x: widths.prefix(column + 1).reduce(0, +) - 4)
                            .help("Drag to resize this column independently")
                    }
                }
            }
            .frame(width: totalWidth, height: totalHeight, alignment: .topLeading)
        }
        .overlay(alignment: .topLeading) {
            if editing {
                contextualToolbar(activeSelection)
                    .offset(y: -40)
            }
        }
        .onChange(of: editing) { active in
            if !active {
                requestedCell = nil
                textTools.deselectTable(id: element.id)
            } else {
                syncTextTools(for: clampedSelection)
            }
        }
        .onChange(of: selection) { next in
            if editing { syncTextTools(for: next.clamped(rows: rowCount, columns: columnCount)) }
        }
        .onDisappear { textTools.deselectTable(id: element.id) }
        .alert("Table paste error", isPresented: Binding(
            get: { pasteError != nil }, set: { if !$0 { pasteError = nil } }
        )) { Button("OK") { pasteError = nil } } message: { Text(pasteError ?? "") }
    }

    private func prefixSums(_ values: [Double]) -> [Double] {
        var result: [Double] = []
        result.reserveCapacity(values.count)
        var sum = 0.0
        for v in values {
            result.append(sum)
            sum += v
        }
        return result
    }

    @ViewBuilder
    private func contextualToolbar(_ active: TableCellSelection) -> some View {
        HStack(spacing: 6) {
            Menu("Rows") {
                Button("Insert Row Above") { perform(.insertRowAbove) }
                Button("Insert Row Below") { perform(.insertRowBelow) }
                Button("Duplicate Row(s)") { perform(.duplicateRows) }
                Divider()
                Button("Move Row Up") { perform(.moveRowUp) }.disabled(active.rowRange.lowerBound <= 0)
                Button("Move Row Down") { perform(.moveRowDown) }.disabled(active.rowRange.lowerBound >= rowCount - 1)
                Divider()
                Button("Delete Row(s)", role: .destructive) { perform(.deleteRows) }
                    .disabled(rowCount - active.rowRange.count < 1)
            }
            Menu("Columns") {
                Button("Insert Column Before") { perform(.insertColumnBefore) }
                Button("Insert Column After") { perform(.insertColumnAfter) }
                Button("Duplicate Column(s)") { perform(.duplicateColumns) }
                Divider()
                Button("Move Column Left") { perform(.moveColumnLeft) }.disabled(active.colRange.lowerBound <= 0)
                Button("Move Column Right") { perform(.moveColumnRight) }.disabled(active.colRange.lowerBound >= columnCount - 1)
                Divider()
                Button("Delete Column(s)", role: .destructive) { perform(.deleteColumns) }
                    .disabled(columnCount - active.colRange.count < 1)
            }
            Divider().frame(height: 16)
            Button { perform(.align(.left)) } label: { Image(systemName: "text.alignleft") }.help("Align left")
            Button { perform(.align(.center)) } label: { Image(systemName: "text.aligncenter") }.help("Align center")
            Button { perform(.align(.right)) } label: { Image(systemName: "text.alignright") }.help("Align right")
            Menu {
                Button("None") { applyShading(nil) }
                ForEach(CellShading.palette, id: \.0) { item in
                    Button(item.0) { applyShading(item.1) }
                }
            } label: { Image(systemName: "paintbrush.fill") }.help("Cell shading")
            Divider().frame(height: 16)
            if !active.isSingleCell {
                Button("Merge") { perform(.mergeCells) }
                    .help("Merge selected cells")
            } else if TableOperations.canUnmerge(in: element, selection: active) {
                Button("Unmerge") { perform(.unmergeCells) }
                    .help("Split merged cell")
            }
            Menu("Cells") {
                Button("Copy Range (TSV)") { perform(.copySelection) }
                Button("Paste Range (TSV)") { perform(.pasteSelection) }
                Divider()
                Button("Merge Selected Cells") { perform(.mergeCells) }.disabled(active.isSingleCell)
                Button("Unmerge Cells") { perform(.unmergeCells) }
                    .disabled(!TableOperations.canUnmerge(in: element, selection: active))
            }
            Menu("Style") {
                ForEach(TableStylePreset.allCases, id: \.self) { preset in
                    Button(preset.displayName) { perform(.stylePreset(preset)) }
                }
                Divider()
                Button(style.headerRow ? "✓ Header Row" : "Header Row") { toggleStyle(\.headerRow) }
                Button(style.bandedRows ? "✓ Striped Rows" : "Striped Rows") { toggleStyle(\.bandedRows) }
                Divider()
                Button(style.showOuterBorder ? "✓ Outer Border" : "Outer Border") { toggleStyle(\.showOuterBorder) }
                Button(style.showHorizontalBorders ? "✓ Horizontal Borders" : "Horizontal Borders") { toggleStyle(\.showHorizontalBorders) }
                Button(style.showVerticalBorders ? "✓ Vertical Borders" : "Vertical Borders") { toggleStyle(\.showVerticalBorders) }
                Menu("Border Color") {
                    ForEach([("Gray", "#9CA3AF"), ("Charcoal", "#374151"), ("Slate", "#64748B"), ("Blue", "#60A5FA"), ("Light", "#D1D5DB")], id: \.0) { choice in
                        Button(choice.0) {
                            onCheckpointUndo()
                            var copy = element
                            var s = TableOperations.effectiveStyle(for: copy)
                            s.borderColorHex = choice.1
                            copy.tableStyle = s
                            element = copy
                        }
                    }
                }
            }
            if !active.isSingleCell {
                Text("\(active.rowRange.count)×\(active.colRange.count)")
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(Color(nsColor: .windowBackgroundColor))
        .cornerRadius(6)
        .shadow(color: .black.opacity(0.16), radius: 2)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func cellContextMenu(_ r: Int, _ c: Int) -> some View {
        Menu("Row") {
            Button("Insert Row Above") { selectCellIfOutside(r, c); perform(.insertRowAbove) }
            Button("Insert Row Below") { selectCellIfOutside(r, c); perform(.insertRowBelow) }
            Button("Duplicate Row") { selectCellIfOutside(r, c); perform(.duplicateRows) }
            Button("Move Row Up") { selectCellIfOutside(r, c); perform(.moveRowUp) }.disabled(r <= 0)
            Button("Move Row Down") { selectCellIfOutside(r, c); perform(.moveRowDown) }.disabled(r >= rowCount - 1)
            Divider()
            Button("Delete Row", role: .destructive) { selectCellIfOutside(r, c); perform(.deleteRows) }.disabled(rowCount <= 1)
        }
        Menu("Column") {
            Button("Insert Column Before") { selectCellIfOutside(r, c); perform(.insertColumnBefore) }
            Button("Insert Column After") { selectCellIfOutside(r, c); perform(.insertColumnAfter) }
            Button("Duplicate Column") { selectCellIfOutside(r, c); perform(.duplicateColumns) }
            Button("Move Column Left") { selectCellIfOutside(r, c); perform(.moveColumnLeft) }.disabled(c <= 0)
            Button("Move Column Right") { selectCellIfOutside(r, c); perform(.moveColumnRight) }.disabled(c >= columnCount - 1)
            Divider()
            Button("Delete Column", role: .destructive) { selectCellIfOutside(r, c); perform(.deleteColumns) }.disabled(columnCount <= 1)
        }
        Menu("Cell Alignment") {
            Button("Left") { selectCellIfOutside(r, c); perform(.align(.left)) }
            Button("Center") { selectCellIfOutside(r, c); perform(.align(.center)) }
            Button("Right") { selectCellIfOutside(r, c); perform(.align(.right)) }
        }
        Menu("Cell shading") {
            Button("None") { selectCellIfOutside(r, c); applyShading(nil) }
            ForEach(CellShading.palette, id: \.0) { item in
                Button(item.0) { selectCellIfOutside(r, c); applyShading(item.1) }
            }
        }
        Divider()
        Button("Copy Cells (TSV)") { selectCellIfOutside(r, c); perform(.copySelection) }
        Button("Paste Cells (TSV)") { selectCellIfOutside(r, c); perform(.pasteSelection) }
        if !clampedSelection.isSingleCell {
            Button("Merge Selected Cells") { perform(.mergeCells) }
        }
        if TableOperations.canUnmerge(in: element, selection: clampedSelection) {
            Button("Unmerge Cells") { perform(.unmergeCells) }
        }
        Menu("Table Style") {
            ForEach(TableStylePreset.allCases, id: \.self) { preset in
                Button(preset.displayName) { perform(.stylePreset(preset)) }
            }
        }
    }

    @ViewBuilder
    private func cellView(_ r: Int, _ c: Int, alignment: CellTextAlignment) -> some View {
        let rich = TableOperations.richText(for: element, row: r, column: c)
        if editing {
            TableCellEditor(
                richText: Binding(
                    get: { TableOperations.richText(for: element, row: r, column: c) },
                    set: { updated in
                        var copy = element
                        TableOperations.setCellRichText(in: &copy, row: r, column: c, richText: updated)
                        element = copy
                    }
                ),
                alignment: alignment,
                onColor: { color in
                    selectCellIfOutside(r, c)
                    applyShading(color)
                },
                onTableAction: { action in
                    selectCellIfOutside(r, c)
                    perform(action)
                },
                onFocusCell: { shiftHeld in
                    selectCell(row: r, column: c, extending: shiftHeld)
                },
                onShiftNavigate: { dr, dc in
                    extendSelection(rowDelta: dr, colDelta: dc)
                },
                onTabNavigate: { forward in
                    tabNavigate(from: TableCellCoord(row: r, column: c), forward: forward)
                },
                onCopyRange: {
                    let active = clampedSelection
                    guard !active.isSingleCell else { return false }
                    copySelectionToPasteboard(active)
                    return true
                },
                onPasteRange: {
                    guard let text = NSPasteboard.general.string(forType: .string) else { return false }
                    let isMultiCellPaste = text.contains("\t") || !clampedSelection.isSingleCell
                    guard isMultiCellPaste else { return false }
                    pasteFromPasteboard(at: TableCellCoord(row: r, column: c))
                    return true
                },
                canMergeCells: { !clampedSelection.isSingleCell },
                canUnmergeCells: { TableOperations.canUnmerge(in: element, selection: clampedSelection) },
                focusInitially: requestedCell == "\(r):\(c)",
                row: r,
                column: c,
                rowCount: rowCount,
                columnCount: columnCount,
                navigation: navigation
            )
        } else {
            let attr = AttributedString(RichTextCodec.attributed(rich.text.isEmpty ? RichTextContent(text: " ", defaultFormat: rich.defaultFormat) : rich))
            Text(attr)
                .multilineTextAlignment(alignment.textAlignment)
                .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func selectCell(row: Int, column: Int, extending: Bool) {
        let coord = TableCellCoord(row: row, column: column)
        if extending {
            selection = TableCellSelection(anchor: clampedSelection.anchor, focus: coord)
        } else {
            selection = TableCellSelection(anchor: coord, focus: coord)
        }
    }

    private func selectCellIfOutside(_ r: Int, _ c: Int) {
        if !clampedSelection.contains(row: r, column: c) {
            selection = TableCellSelection(row: r, column: c)
        }
    }

    private func extendSelection(rowDelta: Int, colDelta: Int) {
        let active = clampedSelection
        let nextRow = min(max(0, active.focus.row + rowDelta), rowCount - 1)
        let nextCol = min(max(0, active.focus.column + colDelta), columnCount - 1)
        selection = TableCellSelection(anchor: active.anchor, focus: TableCellCoord(row: nextRow, column: nextCol))
    }

    private func tabNavigate(from coord: TableCellCoord, forward: Bool) -> Bool {
        var r = coord.row
        var c = coord.column
        let step = forward ? 1 : -1
        for _ in 0..<(rowCount * columnCount + 2) {
            c += step
            if c >= columnCount {
                c = 0; r += 1
            } else if c < 0 {
                c = columnCount - 1; r -= 1
            }
            if r < 0 { return false }
            if r >= rowCount {
                // Tab from the final cell inserts a new row below (OneNote/Word style).
                onCheckpointUndo()
                var copy = element
                guard let newRow = TableOperations.insertRow(in: &copy, at: rowCount - 1, above: false) else { return false }
                element = copy
                selection = TableCellSelection(row: newRow, column: 0)
                requestedCell = "\(newRow):0"
                DispatchQueue.main.async {
                    _ = navigation.focus(row: newRow, column: 0, enterAtEnd: false)
                }
                return true
            }
            if !TableOperations.isCoveredByMerge(in: element, row: r, column: c) {
                selection = TableCellSelection(row: r, column: c)
                return navigation.focus(row: r, column: c, enterAtEnd: !forward)
            }
        }
        return false
    }

    private func syncTextTools(for active: TableCellSelection) {
        let anchor = active.anchor
        let rich = TableOperations.richText(for: element, row: anchor.row, column: anchor.column)
        let currentFormat = rich.runs.first?.format ?? rich.defaultFormat
        textTools.selectTable(id: element.id, format: currentFormat) { change in
            onCheckpointUndo()
            var copy = element
            TableOperations.applyCellFormat(in: &copy, selection: clampedSelection, change: change)
            element = copy
        }
    }

    private func applyShading(_ colorHex: String?) {
        onCheckpointUndo()
        var copy = element
        TableOperations.setCellShading(in: &copy, selection: clampedSelection, colorHex: colorHex)
        element = copy
    }

    private func toggleStyle(_ keyPath: WritableKeyPath<TableStyle, Bool>) {
        onCheckpointUndo()
        var copy = element
        var next = TableOperations.effectiveStyle(for: copy)
        next[keyPath: keyPath].toggle()
        copy.tableStyle = next
        copy.frame.height = ElementLayout.height(copy, editing: editing)
        element = copy
    }

    private func copySelectionToPasteboard(_ active: TableCellSelection) {
        let tsv = TableOperations.copyRange(from: element, selection: active)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(tsv, forType: .string)
    }

    private func pasteFromPasteboard(at anchor: TableCellCoord) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        onCheckpointUndo()
        var copy = element
        do {
            let pastedRange = try TableOperations.pasteRange(tsv: text, into: &copy, at: anchor)
            element = copy
            selection = pastedRange
        } catch {
            pasteError = error.localizedDescription
        }
    }

    private func perform(_ action: TableContextAction) {
        let active = clampedSelection
        switch action {
        case .insertRowAbove:
            onCheckpointUndo()
            var copy = element
            if let inserted = TableOperations.insertRow(in: &copy, at: active.rowRange.lowerBound, above: true) {
                element = copy
                selection = TableCellSelection(row: inserted, column: active.colRange.lowerBound)
            }
        case .insertRowBelow:
            onCheckpointUndo()
            var copy = element
            if let inserted = TableOperations.insertRow(in: &copy, at: active.rowRange.upperBound, above: false) {
                element = copy
                selection = TableCellSelection(row: inserted, column: active.colRange.lowerBound)
            }
        case .insertColumnBefore:
            onCheckpointUndo()
            var copy = element
            if let inserted = TableOperations.insertColumn(in: &copy, at: active.colRange.lowerBound, before: true) {
                element = copy
                selection = TableCellSelection(row: active.rowRange.lowerBound, column: inserted)
            }
        case .insertColumnAfter:
            onCheckpointUndo()
            var copy = element
            if let inserted = TableOperations.insertColumn(in: &copy, at: active.colRange.upperBound, before: false) {
                element = copy
                selection = TableCellSelection(row: active.rowRange.lowerBound, column: inserted)
            }
        case .duplicateRows:
            onCheckpointUndo()
            var copy = element
            if let dup = TableOperations.duplicateRows(in: &copy, range: active.rowRange) {
                element = copy
                selection = TableCellSelection(
                    anchor: TableCellCoord(row: dup.lowerBound, column: active.colRange.lowerBound),
                    focus: TableCellCoord(row: dup.upperBound, column: active.colRange.upperBound)
                )
            }
        case .duplicateColumns:
            onCheckpointUndo()
            var copy = element
            if let dup = TableOperations.duplicateColumns(in: &copy, range: active.colRange) {
                element = copy
                selection = TableCellSelection(
                    anchor: TableCellCoord(row: active.rowRange.lowerBound, column: dup.lowerBound),
                    focus: TableCellCoord(row: active.rowRange.upperBound, column: dup.upperBound)
                )
            }
        case .moveRowUp:
            let target = active.rowRange.lowerBound
            guard target > 0 else { return }
            onCheckpointUndo()
            var copy = element
            if TableOperations.moveRow(in: &copy, from: target, to: target - 1) {
                element = copy
                selection = TableCellSelection(row: target - 1, column: active.colRange.lowerBound)
            }
        case .moveRowDown:
            let target = active.rowRange.lowerBound
            guard target + 1 < rowCount else { return }
            onCheckpointUndo()
            var copy = element
            if TableOperations.moveRow(in: &copy, from: target, to: target + 1) {
                element = copy
                selection = TableCellSelection(row: target + 1, column: active.colRange.lowerBound)
            }
        case .moveColumnLeft:
            let target = active.colRange.lowerBound
            guard target > 0 else { return }
            onCheckpointUndo()
            var copy = element
            if TableOperations.moveColumn(in: &copy, from: target, to: target - 1) {
                element = copy
                selection = TableCellSelection(row: active.rowRange.lowerBound, column: target - 1)
            }
        case .moveColumnRight:
            let target = active.colRange.lowerBound
            guard target + 1 < columnCount else { return }
            onCheckpointUndo()
            var copy = element
            if TableOperations.moveColumn(in: &copy, from: target, to: target + 1) {
                element = copy
                selection = TableCellSelection(row: active.rowRange.lowerBound, column: target + 1)
            }
        case .deleteRows:
            onCheckpointUndo()
            var copy = element
            if TableOperations.deleteRows(in: &copy, range: active.rowRange) {
                element = copy
                let dims = TableOperations.dimensions(of: copy) ?? (1, 1)
                selection = TableCellSelection(row: min(active.rowRange.lowerBound, dims.rows - 1), column: min(active.colRange.lowerBound, dims.columns - 1))
            }
        case .deleteColumns:
            onCheckpointUndo()
            var copy = element
            if TableOperations.deleteColumns(in: &copy, range: active.colRange) {
                element = copy
                let dims = TableOperations.dimensions(of: copy) ?? (1, 1)
                selection = TableCellSelection(row: min(active.rowRange.lowerBound, dims.rows - 1), column: min(active.colRange.lowerBound, dims.columns - 1))
            }
        case .align(let alignment):
            onCheckpointUndo()
            var copy = element
            TableOperations.setCellAlignment(in: &copy, selection: active, alignment: alignment)
            element = copy
        case .mergeCells:
            onCheckpointUndo()
            var copy = element
            if TableOperations.mergeCells(in: &copy, selection: active) {
                element = copy
                selection = TableCellSelection(row: active.rowRange.lowerBound, column: active.colRange.lowerBound)
            }
        case .unmergeCells:
            onCheckpointUndo()
            var copy = element
            if TableOperations.unmergeCells(in: &copy, selection: active) {
                element = copy
            }
        case .copySelection:
            copySelectionToPasteboard(active)
        case .pasteSelection:
            pasteFromPasteboard(at: TableCellCoord(row: active.rowRange.lowerBound, column: active.colRange.lowerBound))
        case .stylePreset(let preset):
            onCheckpointUndo()
            var copy = element
            TableOperations.applyStylePreset(preset, to: &copy)
            element = copy
        }
    }
}

@MainActor
private struct TableBordersOverlay: View {
    let element: PageElement
    let style: TableStyle
    let widths: [Double]
    let heights: [Double]
    let rowOffsets: [Double]
    let colOffsets: [Double]
    let rowCount: Int
    let columnCount: Int

    var body: some View {
        Canvas { context, size in
            guard style.borderWidth > 0 else { return }
            var path = Path()
            for r in 0..<rowCount {
                for c in 0..<columnCount {
                    if TableOperations.isCoveredByMerge(in: element, row: r, column: c) { continue }
                    let region = TableOperations.mergedRegion(in: element, at: r, column: c)
                    let rSpan = region?.rowSpan ?? 1
                    let cSpan = region?.colSpan ?? 1
                    let x0 = colOffsets[c]
                    let y0 = rowOffsets[r]
                    let w = (c..<min(widths.count, c + cSpan)).reduce(0.0) { $0 + widths[$1] }
                    let h = (r..<min(heights.count, r + rSpan)).reduce(0.0) { $0 + heights[$1] }
                    if style.showHorizontalBorders {
                        if r > 0 {
                            path.move(to: CGPoint(x: x0, y: y0))
                            path.addLine(to: CGPoint(x: x0 + w, y: y0))
                        }
                        if r + rSpan < rowCount {
                            path.move(to: CGPoint(x: x0, y: y0 + h))
                            path.addLine(to: CGPoint(x: x0 + w, y: y0 + h))
                        }
                    }
                    if style.showVerticalBorders {
                        if c > 0 {
                            path.move(to: CGPoint(x: x0, y: y0))
                            path.addLine(to: CGPoint(x: x0, y: y0 + h))
                        }
                        if c + cSpan < columnCount {
                            path.move(to: CGPoint(x: x0 + w, y: y0))
                            path.addLine(to: CGPoint(x: x0 + w, y: y0 + h))
                        }
                    }
                }
            }
            if style.showOuterBorder {
                path.addRect(CGRect(origin: .zero, size: size).insetBy(dx: style.borderWidth / 2, dy: style.borderWidth / 2))
            }
            context.stroke(path, with: .color(Color(hex: style.borderColorHex)), lineWidth: style.borderWidth)
        }
    }
}

// A real text view gives Return its normal multiline editing semantics and rich cell text.
@MainActor
private struct TableCellEditor: NSViewRepresentable {
    @Binding var richText: RichTextContent
    let alignment: CellTextAlignment
    let onColor: (String?) -> Void
    let onTableAction: (TableContextAction) -> Void
    let onFocusCell: (Bool) -> Void
    let onShiftNavigate: (Int, Int) -> Void
    let onTabNavigate: (Bool) -> Bool
    let onCopyRange: () -> Bool
    let onPasteRange: () -> Bool
    let canMergeCells: () -> Bool
    let canUnmergeCells: () -> Bool
    let focusInitially: Bool
    let row: Int
    let column: Int
    let rowCount: Int
    let columnCount: Int
    let navigation: TableCellNavigation

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextView {
        let view = ShadedCellTextView(frame: .zero)
        configureHandlers(on: view)
        view.isRichText = true
        view.importsGraphics = false
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 14)
        view.textColor = .black
        view.appearance = NSAppearance(named: .aqua)
        view.insertionPointColor = .black
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = false
        view.autoresizingMask = [.width, .height]
        view.allowsUndo = true
        view.isContinuousSpellCheckingEnabled = true
        applyContent(to: view, rich: richText, alignment: alignment)
        context.coordinator.lastRichText = richText
        context.coordinator.lastAlignment = alignment
        view.delegate = context.coordinator
        navigation.register(view, row: row, column: column)
        if focusInitially {
            DispatchQueue.main.async { [weak view] in
                guard let view, !view.isUndoDetached, let window = view.window else { return }
                window.makeFirstResponder(view)
                view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
            }
        }
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        if let cellView = view as? ShadedCellTextView {
            configureHandlers(on: cellView)
        }
        context.coordinator.parent = self
        navigation.register(view, row: row, column: column)
        if (context.coordinator.lastRichText != richText || context.coordinator.lastAlignment != alignment) && !view.hasMarkedText() {
            if context.coordinator.lastRichText?.text != richText.text {
                (view as? UndoSafeTextView)?.resetTextUndo()
            }
            let selection = view.selectedRange()
            applyContent(to: view, rich: richText, alignment: alignment)
            context.coordinator.lastRichText = richText
            context.coordinator.lastAlignment = alignment
            let length = (richText.text as NSString).length
            let location = min(selection.location, length)
            view.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
        }
    }

    static func dismantleNSView(_ view: NSTextView, coordinator: Coordinator) {
        (view as? UndoSafeTextView)?.detachTextUndo()
        if let cell = view as? ShadedCellTextView {
            cell.onColor = nil
            cell.onTableAction = nil
            cell.onFocusCell = nil
            cell.onCopyRange = nil
            cell.onPasteRange = nil
            cell.canMergeCells = nil
            cell.canUnmergeCells = nil
        }
        coordinator.parent.navigation.remove(view, row: coordinator.parent.row, column: coordinator.parent.column)
        view.delegate = nil
    }

    private func configureHandlers(on view: ShadedCellTextView) {
        view.onColor = onColor
        view.onTableAction = onTableAction
        view.onFocusCell = onFocusCell
        view.onCopyRange = onCopyRange
        view.onPasteRange = onPasteRange
        view.canMergeCells = canMergeCells
        view.canUnmergeCells = canUnmergeCells
    }

    private func applyContent(to view: NSTextView, rich: RichTextContent, alignment: CellTextAlignment) {
        let attr = NSMutableAttributedString(attributedString: RichTextCodec.attributed(rich))
        let para = NSMutableParagraphStyle()
        para.alignment = alignment.nsAlignment
        if attr.length > 0 {
            attr.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: attr.length))
        }
        view.textStorage?.setAttributedString(attr)
        var typing = RichTextCodec.attributes(rich.defaultFormat)
        typing[.paragraphStyle] = para
        view.typingAttributes = typing
        view.alignment = alignment.nsAlignment
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TableCellEditor
        var lastRichText: RichTextContent?
        var lastAlignment: CellTextAlignment?
        private var committing = false
        init(_ parent: TableCellEditor) { self.parent = parent }

        func undoManager(for view: NSTextView) -> UndoManager? {
            (view as? UndoSafeTextView)?.textUndoManager
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.onFocusCell(false)
        }

        func textDidChange(_ notification: Notification) {
            guard !committing, let view = notification.object as? NSTextView, !view.hasMarkedText() else { return }
            committing = true
            defer { committing = false }
            let defaultFmt = RichTextCodec.style(view.typingAttributes)
            let updated = RichTextCodec.value(view.attributedString(), defaultFormat: defaultFmt)
            lastRichText = updated
            parent.richText = updated
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                textView.insertText("\n", replacementRange: textView.selectedRange())
                return true
            }
            if commandSelector == #selector(NSResponder.insertTab(_:)) {
                return parent.onTabNavigate(true)
            }
            if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
                return parent.onTabNavigate(false)
            }
            guard !textView.hasMarkedText() else { return false }
            let modifiers = NSApp.currentEvent?.modifierFlags.intersection([.shift, .command, .option, .control]) ?? []

            // Shift+Option+Arrow or Shift+Arrow at text boundaries extends rectangular cell selection.
            if modifiers.contains(.shift) && modifiers.isSubset(of: [.shift, .option]) {
                let atStart = textView.selectedRange().location == 0 && textView.selectedRange().length == 0
                let atEnd = textView.selectedRange().location == (textView.string as NSString).length && textView.selectedRange().length == 0
                let forceRange = modifiers.contains(.option)
                if commandSelector == #selector(NSResponder.moveLeftAndModifySelection(_:)), (forceRange || atStart) {
                    parent.onShiftNavigate(0, -1); return true
                }
                if commandSelector == #selector(NSResponder.moveRightAndModifySelection(_:)), (forceRange || atEnd) {
                    parent.onShiftNavigate(0, 1); return true
                }
                if commandSelector == #selector(NSResponder.moveUpAndModifySelection(_:)),
                   (forceRange || TableCellNavigation.atVerticalEdge(textView, top: true)) {
                    parent.onShiftNavigate(-1, 0); return true
                }
                if commandSelector == #selector(NSResponder.moveDownAndModifySelection(_:)),
                   (forceRange || TableCellNavigation.atVerticalEdge(textView, top: false)) {
                    parent.onShiftNavigate(1, 0); return true
                }
            }

            guard textView.selectedRange().length == 0, modifiers.isEmpty else { return false }
            let position = textView.selectedRange().location
            let length = (textView.string as NSString).length
            var rowDelta = 0
            var columnDelta = 0
            if commandSelector == #selector(NSResponder.moveLeft(_:)), position == 0 { columnDelta = -1 }
            else if commandSelector == #selector(NSResponder.moveRight(_:)), position == length { columnDelta = 1 }
            else if commandSelector == #selector(NSResponder.moveUp(_:)), TableCellNavigation.atVerticalEdge(textView, top: true) { rowDelta = -1 }
            else if commandSelector == #selector(NSResponder.moveDown(_:)), TableCellNavigation.atVerticalEdge(textView, top: false) { rowDelta = 1 }
            else { return false }

            // Step across any merged covered cells to reach the next visible neighbor.
            var nextRow = parent.row + rowDelta
            var nextCol = parent.column + columnDelta
            while nextRow >= 0 && nextRow < parent.rowCount && nextCol >= 0 && nextCol < parent.columnCount {
                if parent.navigation.move(from: textView, row: nextRow, column: nextCol, enterAtEnd: rowDelta < 0 || columnDelta < 0) {
                    parent.onFocusCell(false)
                    return true
                }
                nextRow += rowDelta
                nextCol += columnDelta
            }
            return false
        }
    }
}

@MainActor
final class TableCellNavigation: ObservableObject {
    private final class WeakCell {
        weak var view: NSTextView?
        init(_ view: NSTextView) { self.view = view }
    }
    private var cells: [String: WeakCell] = [:]
    func register(_ view: NSTextView, row: Int, column: Int) {
        cells["\(row):\(column)"] = WeakCell(view)
    }
    func remove(_ view: NSTextView, row: Int, column: Int) {
        let key = "\(row):\(column)"
        if cells[key]?.view === view { cells.removeValue(forKey: key) }
    }
    func focus(row: Int, column: Int, enterAtEnd: Bool) -> Bool {
        guard let target = cells["\(row):\(column)"]?.view,
              let window = target.window,
              window.makeFirstResponder(target) else { return false }
        let position = enterAtEnd ? (target.string as NSString).length : 0
        target.setSelectedRange(NSRange(location: position, length: 0))
        target.scrollRangeToVisible(target.selectedRange())
        return true
    }
    func move(from source: NSTextView, row: Int, column: Int, enterAtEnd: Bool) -> Bool {
        guard let target = cells["\(row):\(column)"]?.view,
              let window = source.window, target.window === window,
              window.makeFirstResponder(target) else { return false }
        let position = enterAtEnd ? (target.string as NSString).length : 0
        target.setSelectedRange(NSRange(location: position, length: 0))
        target.scrollRangeToVisible(target.selectedRange())
        return true
    }
    // Use displayed line fragments so wrapped text keeps ordinary Up/Down
    // movement until the caret reaches the first or last visual line.
    static func atVerticalEdge(_ view: NSTextView, top: Bool) -> Bool {
        let length = (view.string as NSString).length
        guard length > 0 else { return true }
        guard let layout = view.layoutManager, let container = view.textContainer else { return false }
        layout.ensureLayout(for: container)
        guard layout.numberOfGlyphs > 0 else { return true }
        let position = min(view.selectedRange().location, length)
        let trailingLine = view.string.hasSuffix("\n") || view.string.hasSuffix("\r")
        let firstY = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY
        let lastY = trailingLine ? layout.extraLineFragmentRect.minY
            : layout.lineFragmentRect(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil).minY
        let currentY: CGFloat
        if position == length && trailingLine { currentY = lastY }
        else {
            let glyph = layout.glyphIndexForCharacter(at: min(position, length - 1))
            currentY = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
        }
        return abs(currentY - (top ? firstY : lastY)) < 0.5
    }
}

// The same native view owns cursor tracking and dragging, so a SwiftUI text
// field or gesture layer cannot replace its cursor while over the divider.
@MainActor
private struct ColumnResizeHandle: NSViewRepresentable {
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ view: HandleView, context: Context) {
        view.onChange = onChange; view.onEnd = onEnd
        view.window?.invalidateCursorRects(for: view)
    }
    final class HandleView: NSView {
        var onChange: ((Double) -> Void)?
        var onEnd: (() -> Void)?
        private var area: NSTrackingArea?
        private var startX: CGFloat?
        private var dragScale: CGFloat = 1
        override var acceptsFirstResponder: Bool { false }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
            bounds.fill()
        }
        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let next = NSTrackingArea(rect: .zero,
                options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate],
                owner: self, userInfo: nil)
            addTrackingArea(next); area = next
        }
        override func cursorUpdate(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
        override func mouseEntered(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
        override func mouseMoved(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
        override func mouseExited(with event: NSEvent) {
            if startX == nil { NSCursor.arrow.set() }
        }
        override func mouseDown(with event: NSEvent) {
            startX = event.locationInWindow.x
            dragScale = max(0.01, abs(convert(bounds, to: nil).width) / max(1, bounds.width))
            NSCursor.resizeLeftRight.set()
            onChange?(0)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let startX else { return }
            NSCursor.resizeLeftRight.set()
            onChange?(Double((event.locationInWindow.x - startX) / dragScale))
        }
        override func mouseUp(with event: NSEvent) {
            if let startX { onChange?(Double((event.locationInWindow.x - startX) / dragScale)) }
            startX = nil; onEnd?()
            if bounds.contains(convert(event.locationInWindow, from: nil)) { NSCursor.resizeLeftRight.set() }
            else { NSCursor.arrow.set() }
        }
    }
}

private struct BoxMoveOutline: View {
    let width: Double
    let height: Double
    let onMove: (CGSize) -> Void
    let onEnd: () -> Void
    var body: some View {
        ZStack(alignment: .topLeading) {
            edge(width: width, height: 4)
            edge(width: width, height: 4).offset(y: max(0, height - 4))
            edge(width: 4, height: max(0, height - 8)).offset(y: 4)
            edge(width: 4, height: max(0, height - 8)).offset(x: max(0, width - 4), y: 4)
        }.frame(width: width, height: height, alignment: .topLeading)
    }
    private func edge(width: Double, height: Double) -> some View {
        Color.clear.frame(width: width, height: height).contentShape(Rectangle())
            .help("Drag border to move box")
            .onHover { inside in if inside { NSCursor.openHand.set() } else { NSCursor.arrow.set() } }
            .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("page"))
                .onChanged { NSCursor.closedHand.set(); onMove($0.translation) }
                .onEnded { _ in NSCursor.openHand.set(); onEnd() })
    }
}
