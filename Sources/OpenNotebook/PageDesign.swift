import SwiftUI
import AppKit

struct PaperDesign: Codable, Equatable, Sendable {
    var paperColor = "#FFFFFF"
    var ruleColor = "#D6E4F5"
    var spacing: Double = 28
    var marginEnabled = false
    var marginPosition: Double = 48
    var marginColor = "#DA9B9B"
}

extension PageElement {
    mutating func trimCellColors() {
        guard case .table(let rows) = content, let colors = tableCellColors else { return }
        tableCellColors = colors.filter { key, _ in
            let parts = key.split(separator: ":").compactMap { Int($0) }
            return parts.count == 2 && rows.indices.contains(parts[0]) && rows[parts[0]].indices.contains(parts[1])
        }
    }
}

// Spreadsheet TSV supports quoted tabs, newlines and doubled quotation marks.
enum TableText {
    static func parse(_ text: String) throws -> [[String]] {
        guard !text.isEmpty, text.utf8.count <= 10_000_000 else {
            throw NotebookFailure.invalid("Copy some tab-separated text first (up to 10 MB).")
        }
        let chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        var rows: [[String]] = []; var row: [String] = []; var cell = ""
        var quoted = false; var closed = false; var i = 0
        while i < chars.count {
            let ch = chars[i]
            if quoted {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" { cell.append("\""); i += 1 }
                    else { quoted = false; closed = true }
                } else { cell.append(ch) }
            } else if ch == "\t" || ch == "\n" {
                row.append(cell); cell = ""; closed = false
                if ch == "\n" { rows.append(row); row = [] }
            } else if ch == "\"" && cell.isEmpty && !closed { quoted = true }
            else {
                guard !closed else { throw NotebookFailure.invalid("Unexpected text after a quoted table cell.") }
                cell.append(ch)
            }
            guard row.count <= 100, rows.count <= 1000 else { throw NotebookFailure.invalid("Tables support up to 1,000 rows and 100 columns.") }
            i += 1
        }
        guard !quoted else { throw NotebookFailure.invalid("A quoted table cell was not closed.") }
        if chars.last != "\n" || !row.isEmpty || !cell.isEmpty { row.append(cell); rows.append(row) }
        let columns = rows.map(\.count).max() ?? 0
        guard columns > 0, columns <= 100, rows.count <= 1000, rows.count * columns <= 20_000 else {
            throw NotebookFailure.invalid("Tables support up to 20,000 cells.")
        }
        return rows.map { $0 + Array(repeating: "", count: columns - $0.count) }
    }
}

@MainActor
struct PaperDesignSheet: View {
    @Environment(\.dismiss) private var dismiss
    @KiyobumiState var design: PaperDesign
    @KiyobumiState var background: PageBackground
    let apply: (PaperDesign, PageBackground) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Page design").font(.title2)
            Picker("Ruling", selection: $background) {
                Text("Plain").tag(PageBackground.plain)
                Text("Ruled").tag(PageBackground.ruled)
                Text("Grid").tag(PageBackground.grid)
            }.pickerStyle(.segmented)
            ColorPicker("Paper colour", selection: colour(\.paperColor), supportsOpacity: false)
            ColorPicker("Rule colour", selection: colour(\.ruleColor), supportsOpacity: false)
            HStack { Text("Rule spacing"); Slider(value: $design.spacing, in: 8...96, step: 1); Text("\(Int(design.spacing)) pt").monospacedDigit() }
            Toggle("Show margin line", isOn: $design.marginEnabled)
            HStack { Text("Margin position"); Slider(value: $design.marginPosition, in: 0...400, step: 1); Text("\(Int(design.marginPosition)) pt").monospacedDigit() }.disabled(!design.marginEnabled)
            ColorPicker("Margin colour", selection: colour(\.marginColor), supportsOpacity: false).disabled(!design.marginEnabled)
            Text("Ruling and margins are visual guides; they do not move existing content.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Reset") { design = PaperDesign(); background = .plain }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply(design, background); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 480)
    }
    private func colour(_ key: WritableKeyPath<PaperDesign, String>) -> Binding<Color> {
        Binding(get: { Color(hex: design[keyPath: key]) }, set: { design[keyPath: key] = $0.hex })
    }
}

@MainActor
enum CellShading {
    static let palette: [(String, String)] = [("Yellow", "#FFF3B0"), ("Green", "#D9EAD3"), ("Blue", "#D9E8FB"), ("Pink", "#F4D7E6"), ("Grey", "#E5E5E5"), ("White", "#FFFFFF")]
}

@MainActor
enum TableContextAction {
    case insertRowAbove, insertRowBelow
    case insertColumnBefore, insertColumnAfter
    case duplicateRows, duplicateColumns
    case moveRowUp, moveRowDown
    case moveColumnLeft, moveColumnRight
    case deleteRows, deleteColumns
    case align(CellTextAlignment)
    case mergeCells, unmergeCells
    case copySelection, pasteSelection
    case stylePreset(TableStylePreset)
}

@MainActor
final class ShadedCellTextView: UndoSafeTextView {
    var onColor: ((String?) -> Void)?
    var onTableAction: ((TableContextAction) -> Void)?
    var onFocusCell: ((Bool) -> Void)? // true = shift held (extend selection)
    var onCopyRange: (() -> Bool)?
    var onPasteRange: (() -> Bool)?
    var canMergeCells: (() -> Bool)?
    var canUnmergeCells: (() -> Bool)?

    override func mouseDown(with event: NSEvent) {
        let shiftHeld = event.modifierFlags.contains(.shift)
        onFocusCell?(shiftHeld)
        if shiftHeld {
            return
        }
        super.mouseDown(with: event)
    }

    override func copy(_ sender: Any?) {
        if onCopyRange?() == true { return }
        super.copy(sender)
    }

    override func paste(_ sender: Any?) {
        if onPasteRange?() == true { return }
        super.paste(sender)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        menu.addItem(.separator())

        let rowMenu = NSMenu(title: "Row")
        addActionItem(to: rowMenu, title: "Insert Row Above", tag: 1)
        addActionItem(to: rowMenu, title: "Insert Row Below", tag: 2)
        addActionItem(to: rowMenu, title: "Duplicate Row", tag: 5)
        addActionItem(to: rowMenu, title: "Move Row Up", tag: 7)
        addActionItem(to: rowMenu, title: "Move Row Down", tag: 8)
        rowMenu.addItem(.separator())
        addActionItem(to: rowMenu, title: "Delete Row", tag: 11)
        let rowRoot = NSMenuItem(title: "Row", action: nil, keyEquivalent: "")
        rowRoot.submenu = rowMenu
        menu.addItem(rowRoot)

        let colMenu = NSMenu(title: "Column")
        addActionItem(to: colMenu, title: "Insert Column Before", tag: 3)
        addActionItem(to: colMenu, title: "Insert Column After", tag: 4)
        addActionItem(to: colMenu, title: "Duplicate Column", tag: 6)
        addActionItem(to: colMenu, title: "Move Column Left", tag: 9)
        addActionItem(to: colMenu, title: "Move Column Right", tag: 10)
        colMenu.addItem(.separator())
        addActionItem(to: colMenu, title: "Delete Column", tag: 12)
        let colRoot = NSMenuItem(title: "Column", action: nil, keyEquivalent: "")
        colRoot.submenu = colMenu
        menu.addItem(colRoot)

        let alignMenu = NSMenu(title: "Cell Alignment")
        addActionItem(to: alignMenu, title: "Align Left", tag: 20)
        addActionItem(to: alignMenu, title: "Align Center", tag: 21)
        addActionItem(to: alignMenu, title: "Align Right", tag: 22)
        let alignRoot = NSMenuItem(title: "Cell Alignment", action: nil, keyEquivalent: "")
        alignRoot.submenu = alignMenu
        menu.addItem(alignRoot)

        let shading = NSMenu(title: "Cell shading")
        for (index, choice) in ([("None", "")] + CellShading.palette).enumerated() {
            let item = NSMenuItem(title: choice.0, action: #selector(setCellShading(_:)), keyEquivalent: "")
            item.target = self; item.tag = index; shading.addItem(item)
        }
        let shadingRoot = NSMenuItem(title: "Cell shading", action: nil, keyEquivalent: "")
        shadingRoot.submenu = shading
        menu.addItem(shadingRoot)

        if canMergeCells?() == true {
            addActionItem(to: menu, title: "Merge Selected Cells", tag: 30)
        }
        if canUnmergeCells?() == true {
            addActionItem(to: menu, title: "Unmerge Cells", tag: 31)
        }
        addActionItem(to: menu, title: "Copy Cells (TSV)", tag: 32)
        addActionItem(to: menu, title: "Paste Cells (TSV)", tag: 33)

        let styleMenu = NSMenu(title: "Table Style")
        for (idx, preset) in TableStylePreset.allCases.enumerated() {
            addActionItem(to: styleMenu, title: preset.displayName, tag: 40 + idx)
        }
        let styleRoot = NSMenuItem(title: "Table Style", action: nil, keyEquivalent: "")
        styleRoot.submenu = styleMenu
        menu.addItem(styleRoot)

        return menu
    }

    private func addActionItem(to menu: NSMenu, title: String, tag: Int) {
        let item = NSMenuItem(title: title, action: #selector(runTableAction(_:)), keyEquivalent: "")
        item.target = self
        item.tag = tag
        menu.addItem(item)
    }

    @objc private func setCellShading(_ sender: NSMenuItem) {
        onColor?(sender.tag == 0 ? nil : CellShading.palette[sender.tag - 1].1)
    }

    @objc private func runTableAction(_ sender: NSMenuItem) {
        switch sender.tag {
        case 1: onTableAction?(.insertRowAbove)
        case 2: onTableAction?(.insertRowBelow)
        case 3: onTableAction?(.insertColumnBefore)
        case 4: onTableAction?(.insertColumnAfter)
        case 5: onTableAction?(.duplicateRows)
        case 6: onTableAction?(.duplicateColumns)
        case 7: onTableAction?(.moveRowUp)
        case 8: onTableAction?(.moveRowDown)
        case 9: onTableAction?(.moveColumnLeft)
        case 10: onTableAction?(.moveColumnRight)
        case 11: onTableAction?(.deleteRows)
        case 12: onTableAction?(.deleteColumns)
        case 20: onTableAction?(.align(.left))
        case 21: onTableAction?(.align(.center))
        case 22: onTableAction?(.align(.right))
        case 30: onTableAction?(.mergeCells)
        case 31: onTableAction?(.unmergeCells)
        case 32: onTableAction?(.copySelection)
        case 33: onTableAction?(.pasteSelection)
        case 40..<(40 + TableStylePreset.allCases.count):
            onTableAction?(.stylePreset(TableStylePreset.allCases[sender.tag - 40]))
        default: break
        }
    }
}
