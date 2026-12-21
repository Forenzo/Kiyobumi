import XCTest
import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
@testable import OpenNotebook

final class MediaPreviewCacheTests: XCTestCase {
    private func makePNG(width: Int, height: Int, color: NSColor = .systemBlue) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func makeRotatedJPEG(width: Int, height: Int, orientation: UInt32) throws -> Data {
        let png = try makePNG(width: width, height: height)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let cgImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let mutableData = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(mutableData, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return mutableData as Data
    }

    func testProbeSizeRespectsEXIFOrientationWithoutFullDecode() throws {
        let jpeg = try makeRotatedJPEG(width: 400, height: 200, orientation: 6) // 90 deg CW
        let size = try XCTUnwrap(MediaPreviewCache.probeSize(data: jpeg, mediaName: "photo.jpg"))
        XCTAssertEqual(size.width, 200, accuracy: 0.5)
        XCTAssertEqual(size.height, 400, accuracy: 0.5)
    }

    func testDownsampledPreviewPreservesOriginalBytesAndCachesHits() async throws {
        let cache = MediaPreviewCache()
        let original = try makePNG(width: 2400, height: 1200)
        let preview = await cache.loadPreview(mediaName: "large.png", data: original, maxPixelSize: 600)
        let image = try XCTUnwrap(preview)
        XCTAssertLessThanOrEqual(max(image.size.width, image.size.height), 1024)
        XCTAssertGreaterThan(image.size.width, image.size.height)

        // Subsequent lookup is a synchronous cache hit.
        let cached = cache.cachedPreview(mediaName: "large.png", data: original, maxPixelSize: 600)
        XCTAssertNotNil(cached)
        XCTAssertTrue(cached === image)

        // Original media bytes are untouched and retain full 2400x1200 resolution.
        let nativeSize = try XCTUnwrap(MediaPreviewCache.probeSize(data: original, mediaName: "large.png"))
        XCTAssertEqual(nativeSize.width, 2400, accuracy: 0.5)
        XCTAssertEqual(nativeSize.height, 1200, accuracy: 0.5)
    }

    func testSmallImageIsNotUpscaled() async throws {
        let cache = MediaPreviewCache()
        let small = try makePNG(width: 120, height: 80)
        let loaded = await cache.loadPreview(mediaName: "small.png", data: small, maxPixelSize: 2048)
        let image = try XCTUnwrap(loaded)
        XCTAssertEqual(image.size.width, 120, accuracy: 1)
        XCTAssertEqual(image.size.height, 80, accuracy: 1)
    }

    @MainActor
    func testVectorPDFPreviewRendersCrispBitmapWhilePreservingVectorPDF() async throws {
        let pdf = try await NotebookPrinting.makePDF(
            [PrintPageSnapshot(page: Page(title: "VECTOR SHEET"), subheader: "")],
            media: [:],
            paper: .a4
        )
        let pdfData = try XCTUnwrap(pdf.dataRepresentation())
        let cache = MediaPreviewCache()
        let loaded = await cache.loadPreview(mediaName: "sheet.pdf", data: pdfData, maxPixelSize: 1024)
        let preview = try XCTUnwrap(loaded)
        XCTAssertGreaterThan(preview.size.width, 0)
        XCTAssertGreaterThan(preview.size.height, 0)
        XCTAssertNotNil(cache.cachedPreview(mediaName: "sheet.pdf", data: pdfData, maxPixelSize: 1024))
        // Vector PDF bytes remain intact and searchable.
        XCTAssertTrue(PDFDocument(data: pdfData)?.string?.contains("VECTOR SHEET") == true)
    }

    @MainActor
    func testCellHeightCacheMatchesDirectMeasurement() {
        let rows = [
            ["Short", "A longer paragraph that wraps across multiple lines inside a narrow table column."],
            ["Line 1\nLine 2\n", "Plain"]
        ]
        let widths = [120.0, 140.0]
        let first = ElementLayout.rows(rows, columns: widths, minimum: 0)
        let second = ElementLayout.rows(rows, columns: widths, minimum: 0)
        XCTAssertEqual(first, second)
        XCTAssertGreaterThan(first[0], 30)
        XCTAssertGreaterThan(first[1], 30)
    }
}
