import XCTest
import AppKit
@testable import OpenNotebook

final class CanvasEditingTests: XCTestCase {
    @MainActor
    func testMultiSelectionMarqueeGroupingAndDuplication() throws {
        let a = PageElement(frame: Frame(x: 20, y: 20, width: 100, height: 60), content: .richText(RichTextContent(text: "A")))
        let b = PageElement(frame: Frame(x: 150, y: 40, width: 100, height: 60), content: .richText(RichTextContent(text: "B")))
        let c = PageElement(frame: Frame(x: 500, y: 500, width: 100, height: 60), content: .richText(RichTextContent(text: "C")))
        var elements = [a, b, c]

        // Marquee intersects A and B, not C.
        let marqueeHits = CanvasOperations.elementsIntersecting(CGRect(x: 0, y: 0, width: 300, height: 200), in: elements)
        XCTAssertEqual(marqueeHits, [a.id, b.id])

        // Group A and B.
        let groupID = try XCTUnwrap(CanvasOperations.group([a.id, b.id], in: &elements))
        XCTAssertEqual(elements[0].groupID, groupID)
        XCTAssertEqual(elements[1].groupID, groupID)
        XCTAssertNil(elements[2].groupID)

        // Selecting just A expands to include grouped peer B.
        let expanded = CanvasOperations.expandSelectionWithGroups([a.id], in: elements)
        XCTAssertEqual(expanded, [a.id, b.id])

        // Duplicating A duplicates both grouped elements with a fresh group ID.
        let duplicated = CanvasOperations.duplicate([a.id], in: &elements, offset: CGSize(width: 30, height: 30))
        XCTAssertEqual(duplicated.count, 2)
        XCTAssertEqual(elements.count, 5)
        let dupGroupIDs = Set(elements.filter { duplicated.contains($0.id) }.compactMap(\.groupID))
        XCTAssertEqual(dupGroupIDs.count, 1)
        XCTAssertNotEqual(dupGroupIDs.first, groupID)

        // Ungroup clears groupID.
        XCTAssertTrue(CanvasOperations.ungroup([a.id], in: &elements))
        XCTAssertNil(elements[0].groupID)
        XCTAssertNil(elements[1].groupID)
    }

    @MainActor
    func testObjectAlignmentAndLayerOrdering() {
        let a = PageElement(frame: Frame(x: 20, y: 30, width: 100, height: 40), content: .richText(RichTextContent(text: "A")))
        let b = PageElement(frame: Frame(x: 180, y: 110, width: 120, height: 80), content: .richText(RichTextContent(text: "B")))
        let c = PageElement(frame: Frame(x: 60, y: 200, width: 80, height: 50), content: .richText(RichTextContent(text: "C")))
        var elements = [a, b, c]

        XCTAssertTrue(CanvasOperations.align([a.id, b.id], alignment: .left, in: &elements))
        XCTAssertEqual(elements[0].frame.x, 20, accuracy: 0.01)
        XCTAssertEqual(elements[1].frame.x, 20, accuracy: 0.01)

        XCTAssertTrue(CanvasOperations.align([a.id, b.id], alignment: .bottom, in: &elements))
        XCTAssertEqual(elements[0].frame.y + elements[0].frame.height, elements[1].frame.y + elements[1].frame.height, accuracy: 0.01)

        // Layer ordering: bring A to front -> [B, C, A].
        XCTAssertTrue(CanvasOperations.reorder([a.id], order: .bringToFront, in: &elements))
        XCTAssertEqual(elements.map(\.id), [b.id, c.id, a.id])

        // Send A backward 1 step -> [B, A, C].
        XCTAssertTrue(CanvasOperations.reorder([a.id], order: .sendBackward, in: &elements))
        XCTAssertEqual(elements.map(\.id), [b.id, a.id, c.id])

        // Send C to back -> [C, B, A].
        XCTAssertTrue(CanvasOperations.reorder([c.id], order: .sendToBack, in: &elements))
        XCTAssertEqual(elements.map(\.id), [c.id, b.id, a.id])
    }

    @MainActor
    func testNonDestructiveImageCropRotationAndCollapsibleNotesRoundTrip() throws {
        var doc = NotebookDocument()
        let pageID = try XCTUnwrap(doc.notebook.pages.keys.first)
        let originalBytes = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4])
        doc.media["photo.png"] = .data(originalBytes)

        let imageEl = PageElement(frame: Frame(x: 40, y: 40, width: 300, height: 200), content: .image(mediaName: "photo.png"))
        let noteEl = PageElement(frame: Frame(x: 40, y: 300, width: 320, height: 140), content: .richText(RichTextContent(text: "Heading\nBody line 1\nBody line 2")))
        var elements = [imageEl, noteEl]

        XCTAssertTrue(CanvasOperations.rotateImage(imageEl.id, deltaDegrees: 90, in: &elements))
        XCTAssertEqual(elements[0].imageRotation, 90)
        XCTAssertEqual(elements[0].frame.width, 200)
        XCTAssertEqual(elements[0].frame.height, 300)

        let crop = ImageCrop(x: 0.1, y: 0.15, width: 0.7, height: 0.6)
        XCTAssertTrue(CanvasOperations.cropImage(imageEl.id, crop: crop, in: &elements))
        XCTAssertEqual(elements[0].imageCrop, crop)

        // Collapse note -> compact height 36; expand restores content height.
        XCTAssertTrue(CanvasOperations.toggleCollapse(noteEl.id, in: &elements))
        XCTAssertEqual(elements[1].isCollapsed, true)
        XCTAssertEqual(elements[1].frame.height, 36)

        doc.notebook.pages[pageID]?.elements = elements
        let pkg = try doc.package()
        let reopened = try NotebookDocument.read(pkg)
        let restored = try XCTUnwrap(reopened.notebook.pages[pageID]?.elements)
        XCTAssertEqual(restored[0].imageRotation, 90)
        XCTAssertEqual(restored[0].imageCrop, crop)
        XCTAssertEqual(restored[1].isCollapsed, true)
        // Original media bytes are untouched.
        XCTAssertEqual(reopened.media["photo.png"]?.regularFileContents, originalBytes)

        // Expand restores height > 36.
        var expandedElements = restored
        XCTAssertTrue(CanvasOperations.toggleCollapse(noteEl.id, in: &expandedElements))
        XCTAssertNil(expandedElements[1].isCollapsed)
        XCTAssertGreaterThan(expandedElements[1].frame.height, 36)
    }

    @MainActor
    func testInternalPageHyperlinksValidationAndRoundTrip() throws {
        let targetID = UUID()
        let validURL = "kiyobumi://page/\(targetID.uuidString.lowercased())"
        XCTAssertTrue(NotebookDocument.validLink(validURL))
        XCTAssertFalse(NotebookDocument.validLink("kiyobumi://page/not-a-uuid"))
        XCTAssertFalse(NotebookDocument.validLink("javascript:alert(1)"))
        XCTAssertFalse(NotebookDocument.validLink("file:///etc/passwd"))

        var fmt = TextFormat()
        fmt.link = validURL
        let rich = RichTextContent(text: "See Target", runs: [TextSpan(location: 0, length: 10, format: fmt)], defaultFormat: TextFormat())
        var doc = NotebookDocument()
        let pageID = try XCTUnwrap(doc.notebook.pages.keys.first)
        doc.notebook.pages[pageID]?.elements = [PageElement(frame: Frame(x: 40, y: 40, width: 240, height: 60), content: .richText(rich))]
        let reopened = try NotebookDocument.read(doc.package())
        if case .richText(let restored) = reopened.notebook.pages[pageID]?.elements.first?.content {
            XCTAssertEqual(restored.runs.first?.format.link, validURL)
        } else {
            XCTFail("Expected richText element")
        }
    }

    @MainActor
    func testFindAndReplaceAcrossTextBoxesFlowBlocksAndTables() {
        var bold = TextFormat(); bold.bold = true
        let rich = RichTextContent(text: "Alpha beta alpha", runs: [TextSpan(location: 0, length: 5, format: bold)], defaultFormat: TextFormat())
        let textBox = PageElement(frame: Frame(x: 20, y: 20, width: 200, height: 60), content: .richText(rich))
        let table = PageElement(frame: Frame(x: 20, y: 100, width: 300, height: 80), content: .table(rows: [["alpha", "gamma"], ["delta", "ALPHA"]]))
        var flow = PageElement(frame: Frame(x: 20, y: 220, width: 300, height: 100), content: .richText(RichTextContent()))
        flow.flowBlocks = [PageElement(frame: Frame(x: 0, y: 0, width: 280, height: 50), content: .richText(RichTextContent(text: "Flow alpha item")))]
        var page = Page(title: "Search Test", elements: [textBox, table, flow])

        let insensitive = PageFindReplace.find("alpha", in: page, caseSensitive: false)
        XCTAssertEqual(insensitive.count, 5)

        let sensitive = PageFindReplace.find("Alpha", in: page, caseSensitive: true)
        XCTAssertEqual(sensitive.count, 1)

        let count = PageFindReplace.replaceAll("alpha", with: "Omega", in: &page, caseSensitive: false)
        XCTAssertEqual(count, 5)
        XCTAssertEqual(PageFindReplace.find("alpha", in: page, caseSensitive: false).count, 0)
        XCTAssertEqual(PageFindReplace.find("Omega", in: page, caseSensitive: true).count, 5)

        // Verify bold formatting survived replacement on the first rich text box.
        if case .richText(let updated) = page.elements[0].content {
            XCTAssertEqual(updated.text, "Omega beta Omega")
            XCTAssertEqual(updated.runs.first?.format.bold, true)
        } else { XCTFail("Expected richText") }
    }

    @MainActor
    func testFormatPainterCopiesAndAppliesStyle() {
        let tools = TextTools()
        tools.apply {
            $0.bold = true
            $0.italic = true
            $0.colorHex = "#D93025"
        }
        XCTAssertFalse(tools.isFormatPainterActive)
        tools.toggleFormatPainter()
        XCTAssertTrue(tools.isFormatPainterActive)
        XCTAssertEqual(tools.formatPainterStyle?.bold, true)
        XCTAssertEqual(tools.formatPainterStyle?.colorHex, "#D93025")

        var captured: TextFormat?
        tools.selectTable(id: UUID(), format: TextFormat()) { change in
            var target = TextFormat()
            change(&target)
            captured = target
        }
        XCTAssertFalse(tools.isFormatPainterActive)
        XCTAssertEqual(captured?.bold, true)
        XCTAssertEqual(captured?.italic, true)
        XCTAssertEqual(captured?.colorHex, "#D93025")
    }
}
