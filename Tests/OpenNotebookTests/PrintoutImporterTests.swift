import XCTest
import AppKit
import PDFKit
import UniformTypeIdentifiers
@testable import OpenNotebook

final class PrintoutImporterTests: XCTestCase {
    private func temporaryFile(ext: String, data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kiyobumi-printout-\(UUID().uuidString).\(ext)")
        try data.write(to: url, options: .atomic)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    @MainActor
    func testContentTypesCoverAllSupportedPrintoutFormats() {
        let types = PrintoutImporter.contentTypes
        XCTAssertTrue(types.contains(.pdf))
        XCTAssertTrue(types.contains(.rtf))
        XCTAssertTrue(types.contains(.plainText))
        for ext in ["pdf", "doc", "docx", "odt", "rtf", "txt", "md"] {
            if let utType = UTType(filenameExtension: ext) {
                XCTAssertTrue(types.contains(where: { $0 == utType || utType.conforms(to: $0) }),
                              "Missing content type coverage for .\(ext)")
            }
        }
    }

    @MainActor
    func testPDFPrintoutHandlesRotatedPagesAndPreservesVectorData() async throws {
        let source = try await NotebookPrinting.makePDF([
            PrintPageSnapshot(page: Page(title: "PORTRAIT PAGE"), subheader: ""),
            PrintPageSnapshot(page: Page(title: "ROTATED LANDSCAPE"), subheader: "")
        ], media: [:], paper: .a4)
        source.page(at: 1)?.rotation = 90
        let bytes = try XCTUnwrap(source.dataRepresentation())
        let url = try temporaryFile(ext: "pdf", data: bytes)

        let sheets = try await PrintoutImporter.load(url) { _ in }
        XCTAssertEqual(sheets.count, 2)
        XCTAssertLessThan(sheets[0].size.width, sheets[0].size.height)
        XCTAssertGreaterThan(sheets[1].size.width, sheets[1].size.height)
        XCTAssertTrue(PDFDocument(data: sheets[0].data)?.string?.contains("PORTRAIT PAGE") == true)
        XCTAssertTrue(PDFDocument(data: sheets[1].data)?.string?.contains("ROTATED LANDSCAPE") == true)
    }

    @MainActor
    func testDOCXPrintoutImportsStyledContent() async throws {
        let attributed = NSAttributedString(
            string: "DOCX Heading\nSecond paragraph with styled content.",
            attributes: [.font: NSFont.boldSystemFont(ofSize: 16), .foregroundColor: NSColor.black]
        )
        let data = try attributed.data(
            from: NSRange(location: 0, length: attributed.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]
        )
        let url = try temporaryFile(ext: "docx", data: data)
        let sheets = try await PrintoutImporter.load(url) { _ in }
        XCTAssertGreaterThanOrEqual(sheets.count, 1)
        let extracted = sheets.compactMap { PDFDocument(data: $0.data)?.string }.joined(separator: "\n")
        XCTAssertTrue(extracted.contains("DOCX Heading"))
        XCTAssertTrue(extracted.contains("styled content"))
    }

    @MainActor
    func testODTPrintoutImportsContent() async throws {
        let attributed = NSAttributedString(
            string: "OpenDocument Text Sample\nKiyobumi ODT verification.",
            attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.black]
        )
        let data = try attributed.data(
            from: NSRange(location: 0, length: attributed.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.openDocument]
        )
        let url = try temporaryFile(ext: "odt", data: data)
        let sheets = try await PrintoutImporter.load(url) { _ in }
        XCTAssertGreaterThanOrEqual(sheets.count, 1)
        let extracted = sheets.compactMap { PDFDocument(data: $0.data)?.string }.joined(separator: "\n")
        XCTAssertTrue(extracted.contains("OpenDocument Text Sample"))
        XCTAssertTrue(extracted.contains("Kiyobumi ODT verification"))
    }

    @MainActor
    func testDOCPrintoutSupportsWordAndRTFBackedDocFiles() async throws {
        // Real-world .doc files are frequently saved as RTF with a .doc extension
        // (or legacy binary Word); verify fallback handles RTF-backed .doc cleanly.
        let attributed = NSAttributedString(
            string: "Legacy DOC Document\nVerified paragraph text.",
            attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black]
        )
        let rtfData = try attributed.data(
            from: NSRange(location: 0, length: attributed.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
        let url = try temporaryFile(ext: "doc", data: rtfData)
        let sheets = try await PrintoutImporter.load(url) { _ in }
        XCTAssertGreaterThanOrEqual(sheets.count, 1)
        let extracted = sheets.compactMap { PDFDocument(data: $0.data)?.string }.joined(separator: "\n")
        XCTAssertTrue(extracted.contains("Legacy DOC Document"))
        XCTAssertTrue(extracted.contains("Verified paragraph text"))
    }

    @MainActor
    func testRTFPrintoutHandlesPageBreaksAndOversizedEmbeddedImage() async throws {
        let content = NSMutableAttributedString(
            string: "RTF First Page\u{0C}RTF Second Page\n",
            attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black]
        )
        let largeImage = NSImage(size: NSSize(width: 1400, height: 1800))
        largeImage.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(origin: .zero, size: largeImage.size).fill()
        largeImage.unlockFocus()
        let attachment = NSTextAttachment()
        attachment.image = largeImage
        attachment.bounds = NSRect(origin: .zero, size: largeImage.size)
        content.append(NSAttributedString(attachment: attachment))
        content.append(NSAttributedString(string: "\nAfter Large Image", attributes: [.font: NSFont.systemFont(ofSize: 12)]))

        let rtfData = try content.data(
            from: NSRange(location: 0, length: content.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
        let url = try temporaryFile(ext: "rtf", data: rtfData)
        let sheets = try await PrintoutImporter.load(url) { _ in }
        XCTAssertGreaterThanOrEqual(sheets.count, 2)
        let extracted = sheets.compactMap { PDFDocument(data: $0.data)?.string }.joined(separator: "\n")
        XCTAssertTrue(extracted.contains("RTF First Page"))
        XCTAssertTrue(extracted.contains("RTF Second Page"))
        XCTAssertTrue(extracted.contains("After Large Image"))
    }

    @MainActor
    func testTXTPrintoutHandlesUTF16AndMultipageContent() async throws {
        let text = "UTF-16 Header 清文\n" + String(repeating: "Line of plain text\n", count: 90) + "FINAL TXT LINE"
        let utf16Data = try XCTUnwrap(text.data(using: .utf16))
        let url = try temporaryFile(ext: "txt", data: utf16Data)
        let sheets = try await PrintoutImporter.load(url) { _ in }
        XCTAssertGreaterThan(sheets.count, 1)
        let first = PDFDocument(data: sheets[0].data)?.string ?? ""
        let last = PDFDocument(data: sheets[sheets.count - 1].data)?.string ?? ""
        XCTAssertTrue(first.contains("UTF-16 Header"))
        XCTAssertTrue(last.contains("FINAL TXT LINE"))
    }

    @MainActor
    func testMarkdownPrintoutRendersHeadingsListsCodeAndQuotes() async throws {
        let markdown = """
        # Project Overview

        > Quoted design note

        - [ ] First checklist item
        - [x] Completed checklist item
        - Bullet with **bold** and *italic*

        ```swift
        let answer = 42
        ```

        ---

        Closing paragraph with `inlineCode`.
        """
        let url = try temporaryFile(ext: "md", data: Data(markdown.utf8))
        let sheets = try await PrintoutImporter.load(url) { _ in }
        XCTAssertGreaterThanOrEqual(sheets.count, 1)
        let extracted = sheets.compactMap { PDFDocument(data: $0.data)?.string }.joined(separator: "\n")
        XCTAssertTrue(extracted.contains("Project Overview"))
        XCTAssertTrue(extracted.contains("Quoted design note"))
        XCTAssertTrue(extracted.contains("☐ First checklist item"))
        XCTAssertTrue(extracted.contains("☑ Completed checklist item"))
        XCTAssertTrue(extracted.contains("let answer = 42"))
        XCTAssertTrue(extracted.contains("inlineCode"))
    }

    @MainActor
    func testPrintoutRendersVisibleDarkInkUnderDarkModeAppearance() async throws {
        let url = try temporaryFile(ext: "txt", data: Data("DARK MODE INK CHECK".utf8))
        let previousAppearance = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .darkAqua)
        defer { NSApp.appearance = previousAppearance }
        let sheets = try await PrintoutImporter.load(url) { _ in }
        XCTAssertEqual(sheets.count, 1)
        let pdf = try XCTUnwrap(PDFDocument(data: sheets[0].data))
        XCTAssertTrue(pdf.string?.contains("DARK MODE INK CHECK") == true)
        // Render page to bitmap and verify non-white ink pixels exist.
        let page = try XCTUnwrap(pdf.page(at: 0))
        let thumb = page.thumbnail(of: NSSize(width: 240, height: 340), for: .cropBox)
        let tiff = try XCTUnwrap(thumb.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        var hasDarkPixel = false
        for y in 0..<rep.pixelsHigh where !hasDarkPixel {
            for x in 0..<rep.pixelsWide {
                if let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   color.redComponent < 0.7 && color.greenComponent < 0.7 && color.blueComponent < 0.7 {
                    hasDarkPixel = true
                    break
                }
            }
        }
        XCTAssertTrue(hasDarkPixel, "Printout text must render as dark ink even when dark appearance is active")
    }
}
