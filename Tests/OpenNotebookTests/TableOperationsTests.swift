import XCTest
import AppKit
import PDFKit
@testable import OpenNotebook

final class TableOperationsTests: XCTestCase {
    @MainActor
    private func makeSampleTable() -> PageElement {
        var table = PageElement(
            frame: Frame(x: 48, y: 48, width: 468, height: 120),
            content: .table(rows: [
                ["Name", "Role", "Score"],
                ["Alice", "Lead", "95"],
                ["Bob", "Dev", "88"]
            ]),
            tableColumnWidths: [152, 102, 62] // actual widths = [200, 150, 110], sum = 460 + 8 = 468
        )
        table.tableCellColors = ["0:0": "#FFF3B0", "2:2": "#D9EAD3"]
        table.tableCellAlignments = ["0:2": .right, "1:1": .center]
        var boldFormat = TextFormat()
        boldFormat.bold = true
        boldFormat.colorHex = "#1A56DB"
        table.tableCellRichText = [
            "1:0": RichTextContent(text: "Alice", runs: [TextSpan(location: 0, length: 5, format: boldFormat)], defaultFormat: boldFormat)
        ]
        return table
    }

    @MainActor
    func testInsertRowsAboveAndBelowShiftsAllMetadata() {
        var table = makeSampleTable()
        let insertedAbove = TableOperations.insertRow(in: &table, at: 1, above: true)
        XCTAssertEqual(insertedAbove, 1)
        if case .table(let rows) = table.content {
            XCTAssertEqual(rows.count, 4)
            XCTAssertEqual(rows[0], ["Name", "Role", "Score"])
            XCTAssertEqual(rows[1], ["", "", ""])
            XCTAssertEqual(rows[2], ["Alice", "Lead", "95"])
            XCTAssertEqual(rows[3], ["Bob", "Dev", "88"])
        } else { XCTFail("Expected table") }
        XCTAssertEqual(table.tableCellColors?["0:0"], "#FFF3B0")
        XCTAssertEqual(table.tableCellColors?["3:2"], "#D9EAD3")
        XCTAssertNil(table.tableCellColors?["2:2"])
        XCTAssertEqual(table.tableCellAlignments?["2:1"], .center)
        XCTAssertEqual(table.tableCellRichText?["2:0"]?.text, "Alice")

        let insertedBelow = TableOperations.insertRow(in: &table, at: 2, above: false)
        XCTAssertEqual(insertedBelow, 3)
        if case .table(let rows) = table.content {
            XCTAssertEqual(rows.count, 5)
            XCTAssertEqual(rows[3], ["", "", ""])
            XCTAssertEqual(rows[4], ["Bob", "Dev", "88"])
        }
        XCTAssertEqual(table.tableCellColors?["4:2"], "#D9EAD3")
    }

    @MainActor
    func testInsertColumnsBeforeAndAfterPreservesExistingWidthsAndMetadata() {
        var table = makeSampleTable()
        let inserted = TableOperations.insertColumn(in: &table, at: 1, before: true, defaultWidth: 160)
        XCTAssertEqual(inserted, 1)
        if case .table(let rows) = table.content {
            XCTAssertEqual(rows[0], ["Name", "", "Role", "Score"])
            XCTAssertEqual(rows[1], ["Alice", "", "Lead", "95"])
            let widths = ElementLayout.columns(rows, width: table.frame.width - 8, saved: table.tableColumnWidths)
            XCTAssertEqual(widths.count, 4)
            XCTAssertEqual(widths[0], 200, accuracy: 0.1)
            XCTAssertEqual(widths[1], 160, accuracy: 0.1)
            XCTAssertEqual(widths[2], 150, accuracy: 0.1)
            XCTAssertEqual(widths[3], 110, accuracy: 0.1)
        } else { XCTFail("Expected table") }
        XCTAssertEqual(table.tableCellColors?["2:3"], "#D9EAD3")
        XCTAssertEqual(table.tableCellAlignments?["0:3"], .right)
        XCTAssertEqual(table.tableCellAlignments?["1:2"], .center)

        let after = TableOperations.insertColumn(in: &table, at: 3, before: false, defaultWidth: 120)
        XCTAssertEqual(after, 4)
        if case .table(let rows) = table.content {
            XCTAssertEqual(rows[0].count, 5)
        }
    }

    @MainActor
    func testDeleteRowsAndColumnsEnforcesMinimumAndShiftsMetadata() {
        var table = makeSampleTable()
        XCTAssertTrue(TableOperations.deleteRows(in: &table, range: 1...1))
        if case .table(let rows) = table.content {
            XCTAssertEqual(rows, [["Name", "Role", "Score"], ["Bob", "Dev", "88"]])
        }
        XCTAssertEqual(table.tableCellColors?["1:2"], "#D9EAD3")
        XCTAssertNil(table.tableCellRichText?["1:0"])

        // Deleting all rows must be refused.
        XCTAssertFalse(TableOperations.deleteRows(in: &table, range: 0...1))

        XCTAssertTrue(TableOperations.deleteColumns(in: &table, range: 1...1))
        if case .table(let rows) = table.content {
            XCTAssertEqual(rows, [["Name", "Score"], ["Bob", "88"]])
            let widths = ElementLayout.columns(rows, width: table.frame.width - 8, saved: table.tableColumnWidths)
            XCTAssertEqual(widths[0], 200, accuracy: 0.1)
            XCTAssertEqual(widths[1], 110, accuracy: 0.1)
        }
        XCTAssertEqual(table.tableCellColors?["1:1"], "#D9EAD3")
        XCTAssertEqual(table.tableCellAlignments?["0:1"], .right)
        XCTAssertFalse(TableOperations.deleteColumns(in: &table, range: 0...1))
    }

    @MainActor
    func testDuplicateRowsAndColumnsClonesContentStylesAndWidths() {
        var table = makeSampleTable()
        let dupRows = TableOperations.duplicateRows(in: &table, range: 1...1)
        XCTAssertEqual(dupRows, 2...2)
        if case .table(let rows) = table.content {
            XCTAssertEqual(rows[1], ["Alice", "Lead", "95"])
            XCTAssertEqual(rows[2], ["Alice", "Lead", "95"])
            XCTAssertEqual(rows[3], ["Bob", "Dev", "88"])
        }
        XCTAssertEqual(table.tableCellRichText?["2:0"]?.runs.first?.format.bold, true)
        XCTAssertEqual(table.tableCellAlignments?["2:1"], .center)
        XCTAssertEqual(table.tableCellColors?["3:2"], "#D9EAD3")

        let dupCols = TableOperations.duplicateColumns(in: &table, range: 0...0)
        XCTAssertEqual(dupCols, 1...1)
        if case .table(let rows) = table.content {
            XCTAssertEqual(rows[0], ["Name", "Name", "Role", "Score"])
            let widths = ElementLayout.columns(rows, width: table.frame.width - 8, saved: table.tableColumnWidths)
            XCTAssertEqual(widths[0], 200, accuracy: 0.1)
            XCTAssertEqual(widths[1], 200, accuracy: 0.1)
        }
        XCTAssertEqual(table.tableCellColors?["0:1"], "#FFF3B0")
    }

    @MainActor
    func testReorderRowsAndColumnsPreservesMetadataAndWidths() {
        var table = makeSampleTable()
        XCTAssertTrue(TableOperations.moveRow(in: &table, from: 2, to: 1))
        if case .table(let rows) = table.content {
            XCTAssertEqual(rows[1], ["Bob", "Dev", "88"])
            XCTAssertEqual(rows[2], ["Alice", "Lead", "95"])
        }
        XCTAssertEqual(table.tableCellColors?["1:2"], "#D9EAD3")
        XCTAssertEqual(table.tableCellRichText?["2:0"]?.text, "Alice")

        XCTAssertTrue(TableOperations.moveColumn(in: &table, from: 0, to: 2))
        if case .table(let rows) = table.content {
            XCTAssertEqual(rows[0], ["Role", "Score", "Name"])
            let widths = ElementLayout.columns(rows, width: table.frame.width - 8, saved: table.tableColumnWidths)
            XCTAssertEqual(widths[0], 150, accuracy: 0.1)
            XCTAssertEqual(widths[1], 110, accuracy: 0.1)
            XCTAssertEqual(widths[2], 200, accuracy: 0.1)
        }
        XCTAssertEqual(table.tableCellColors?["0:2"], "#FFF3B0")
    }

    @MainActor
    func testCopyAndPasteRectangularRangesAndAutoExpansion() throws {
        var table = makeSampleTable()
        let sel = TableCellSelection(anchor: TableCellCoord(row: 0, column: 1), focus: TableCellCoord(row: 1, column: 2))
        let tsv = TableOperations.copyRange(from: table, selection: sel)
        XCTAssertEqual(tsv, "Role\tScore\nLead\t95")

        // Paste starting at bottom-right cell (2, 2) should auto-expand table to 4x4.
        let pasted = try TableOperations.pasteRange(tsv: tsv, into: &table, at: TableCellCoord(row: 2, column: 2))
        XCTAssertEqual(pasted.rowRange, 2...3)
        XCTAssertEqual(pasted.colRange, 2...3)
        if case .table(let rows) = table.content {
            XCTAssertEqual(rows.count, 4)
            XCTAssertEqual(rows[0].count, 4)
            XCTAssertEqual(rows[2][2], "Role")
            XCTAssertEqual(rows[2][3], "Score")
            XCTAssertEqual(rows[3][2], "Lead")
            XCTAssertEqual(rows[3][3], "95")
        } else { XCTFail("Expected table") }
    }

    @MainActor
    func testMergeAndUnmergeCellsAndSchema7RoundTrip() async throws {
        var table = makeSampleTable()
        let mergeSel = TableCellSelection(anchor: TableCellCoord(row: 1, column: 0), focus: TableCellCoord(row: 2, column: 1))
        XCTAssertTrue(TableOperations.mergeCells(in: &table, selection: mergeSel))
        XCTAssertEqual(table.tableMergedRegions, [TableMergedRegion(row: 1, column: 0, rowSpan: 2, colSpan: 2)])
        XCTAssertTrue(TableOperations.isCoveredByMerge(in: table, row: 2, column: 1))
        XCTAssertFalse(TableOperations.isCoveredByMerge(in: table, row: 1, column: 0))
        if case .table(let rows) = table.content {
            XCTAssertTrue(rows[1][0].contains("Alice"))
            XCTAssertTrue(rows[1][0].contains("Bob"))
            XCTAssertEqual(rows[2][1], "")
        }

        // Apply style preset + rich cell formatting + alignment.
        TableOperations.applyStylePreset(.stripedRows, to: &table)
        TableOperations.setCellAlignment(in: &table, selection: TableCellSelection(row: 0, column: 1), alignment: .center)
        TableOperations.applyCellFormat(in: &table, selection: TableCellSelection(row: 0, column: 0)) { $0.italic = true }

        // Test both standalone and embedded table round-trip in Schema 7.
        var embeddedContainer = PageElement(frame: Frame(x: 48, y: 260, width: 520, height: 180), content: .richText(RichTextContent()))
        var embeddedTable = table
        embeddedTable.id = UUID()
        embeddedContainer.flowBlocks = [embeddedTable]

        var doc = NotebookDocument()
        let pageID = try XCTUnwrap(doc.notebook.pages.keys.first)
        doc.notebook.pages[pageID]?.elements = [table, embeddedContainer]

        let pkg = try doc.package()
        let manifestData = try XCTUnwrap(pkg.fileWrappers?["manifest.json"]?.regularFileContents)
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        XCTAssertEqual(manifest["schemaVersion"] as? Int, 7)

        let reopened = try NotebookDocument.read(pkg)
        let restoredTable = try XCTUnwrap(reopened.notebook.pages[pageID]?.elements.first)
        XCTAssertEqual(restoredTable.tableMergedRegions, table.tableMergedRegions)
        XCTAssertEqual(restoredTable.tableStyle, table.tableStyle)
        XCTAssertEqual(restoredTable.tableCellAlignments, table.tableCellAlignments)
        XCTAssertEqual(restoredTable.tableCellRichText, table.tableCellRichText)

        // Verify PDF printing renders styled merged tables cleanly.
        let pdf = try await NotebookPrinting.makePDF(
            [PrintPageSnapshot(page: try XCTUnwrap(reopened.notebook.pages[pageID]), subheader: "")],
            media: [:],
            paper: .a4
        )
        XCTAssertGreaterThanOrEqual(pdf.pageCount, 1)
        XCTAssertTrue(pdf.string?.contains("Alice") == true)

        // Unmerge restores independent cells.
        XCTAssertTrue(TableOperations.unmergeCells(in: &table, selection: TableCellSelection(row: 1, column: 0)))
        XCTAssertNil(table.tableMergedRegions)
    }

    @MainActor
    func testOverlappingMergedRegionsRejectedByValidation() throws {
        var table = makeSampleTable()
        table.tableMergedRegions = [
            TableMergedRegion(row: 0, column: 0, rowSpan: 2, colSpan: 2),
            TableMergedRegion(row: 1, column: 1, rowSpan: 2, colSpan: 2)
        ]
        var doc = NotebookDocument()
        let pageID = try XCTUnwrap(doc.notebook.pages.keys.first)
        doc.notebook.pages[pageID]?.elements = [table]
        XCTAssertThrowsError(try doc.package())
    }
}
