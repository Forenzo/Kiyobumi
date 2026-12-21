import AppKit
import PDFKit
import UniformTypeIdentifiers

struct PrintoutSheet: Sendable {
    let data: Data
    let size: CGSize
}

@MainActor
enum PrintoutImporter {
    static let pageSize = NSSize(width: 595.28, height: 841.89)
    static let pageMargin: CGFloat = 36
    static let contentSize = NSSize(width: pageSize.width - 2 * pageMargin, height: pageSize.height - 2 * pageMargin)
    static let maxInputBytes = 50 * 1024 * 1024
    static let maxOutputBytes = 200 * 1024 * 1024
    static let maxPages = 200

    static let contentTypes: [UTType] = {
        var types: [UTType] = [.pdf, .rtf, .plainText]
        let explicitIdentifiers = [
            "com.microsoft.word.doc",
            "org.openxmlformats.wordprocessingml.document",
            "org.oasis-open.opendocument.text",
            "net.daringfireball.markdown"
        ]
        for identifier in explicitIdentifiers {
            if let type = UTType(identifier) { types.append(type) }
        }
        for ext in ["pdf", "doc", "docx", "odt", "rtf", "txt", "md", "markdown"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        var seen: Set<UTType> = []
        return types.filter { seen.insert($0).inserted }
    }()

    static func load(_ url: URL, progress: (String) -> Void) async throws -> [PrintoutSheet] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let resolvedURL = url.resolvingSymlinksInPath()
        let values = try resolvedURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= maxInputBytes else {
            throw NotebookFailure.invalid("Choose a document no larger than 50 MB.")
        }
        progress("Reading document…")
        let data = try await Task.detached(priority: .userInitiated) {
            try Data(contentsOf: resolvedURL)
        }.value
        try Task.checkCancellation()
        guard data.count <= maxInputBytes else {
            throw NotebookFailure.invalid("Choose a document no larger than 50 MB.")
        }
        let ext = resolvedURL.pathExtension.lowercased()
        if ext == "pdf" || isPDFData(data) {
            return try await loadPDF(data: data, progress: progress)
        }

        let attributed = try loadAttributedDocument(data: data, ext: ext)
        guard attributed.length <= 2_000_000 else {
            throw NotebookFailure.invalid("This document is too long. Import a smaller part.")
        }
        return try await paginateAttributedDocument(attributed, progress: progress)
    }

    // MARK: - PDF import (preserves vector PDF pages without rasterization)

    private static func isPDFData(_ data: Data) -> Bool {
        let header = Data("%PDF-".utf8)
        guard data.count >= header.count else { return false }
        let prefix = data.prefix(1024)
        return prefix.range(of: header) != nil
    }

    private static func loadPDF(data: Data, progress: (String) -> Void) async throws -> [PrintoutSheet] {
        guard let document = PDFDocument(data: data), !document.isLocked else {
            throw NotebookFailure.invalid("This PDF is unreadable or password protected. Save an unlocked copy first.")
        }
        guard document.pageCount > 0, document.pageCount <= maxPages else {
            throw NotebookFailure.invalid("Import up to \(maxPages) PDF pages at a time.")
        }
        var result: [PrintoutSheet] = []
        var total = 0
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else {
                throw NotebookFailure.invalid("PDF page \(index + 1) could not be read. Nothing was inserted.")
            }
            guard let bytes = extractSinglePagePDF(page) else {
                throw NotebookFailure.invalid("PDF page \(index + 1) could not be extracted. Nothing was inserted.")
            }
            var box = page.bounds(for: .cropBox)
            if !box.width.isFinite || !box.height.isFinite || box.width <= 0 || box.height <= 0 {
                box = page.bounds(for: .mediaBox)
            }
            var size = box.size
            if abs(page.rotation) % 180 == 90 {
                size = CGSize(width: size.height, height: size.width)
            }
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
                throw NotebookFailure.invalid("The PDF has an invalid page size.")
            }
            total += bytes.count
            guard total <= maxOutputBytes else {
                throw NotebookFailure.invalid("This printout exceeds 200 MB. Import a smaller page range.")
            }
            result.append(PrintoutSheet(data: bytes, size: size))
            progress("Preparing PDF page \(index + 1) of \(document.pageCount)…")
            await Task.yield()
        }
        return result
    }

    private static func extractSinglePagePDF(_ page: PDFPage) -> Data? {
        if let direct = page.dataRepresentation,
           !direct.isEmpty,
           let parsed = PDFDocument(data: direct),
           parsed.pageCount == 1,
           parsed.page(at: 0) != nil {
            return direct
        }
        let single = PDFDocument()
        let copy = (page.copy() as? PDFPage) ?? page
        single.insert(copy, at: 0)
        if let fallback = single.dataRepresentation(),
           !fallback.isEmpty,
           PDFDocument(data: fallback)?.page(at: 0) != nil {
            return fallback
        }
        return nil
    }

    // MARK: - Text, Markdown, RTF, DOC, DOCX, ODT decoding

    private static func loadAttributedDocument(data: Data, ext: String) throws -> NSAttributedString {
        switch ext {
        case "txt":
            let text = decodePlainText(data)
            return NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: NSColor.black
            ])
        case "md", "markdown":
            let text = decodePlainText(data)
            return renderMarkdown(text)
        case "rtf", "doc", "docx", "odt":
            return try decodeFormattedDocument(data: data, ext: ext)
        default:
            throw NotebookFailure.invalid("Use PDF, Word (.doc/.docx), ODT, RTF, TXT or Markdown. Export other document types to PDF first.")
        }
    }

    static func decodePlainText(_ data: Data) -> String {
        if data.isEmpty { return "" }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let utf16 = String(data: data, encoding: .utf16) { return utf16 }
        var converted: NSString?
        let encoding = NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &converted, usedLossyConversion: nil)
        if encoding != 0, let converted {
            return converted as String
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func decodeFormattedDocument(data: Data, ext: String) throws -> NSAttributedString {
        var candidates: [NSAttributedString.DocumentType] = []
        switch ext {
        case "rtf": candidates.append(.rtf)
        case "doc": candidates.append(.docFormat)
        case "docx": candidates.append(.officeOpenXML)
        case "odt": candidates.append(.openDocument)
        default: break
        }
        // Fallback detection by file signature handles misnamed files (e.g., RTF saved as .doc).
        if data.starts(with: Data("{\\rtf".utf8)) {
            candidates.append(.rtf)
        } else if data.starts(with: Data([0x50, 0x4B, 0x03, 0x04])) {
            if data.range(of: Data("word/".utf8)) != nil {
                candidates.append(.officeOpenXML)
            }
            if data.range(of: Data("content.xml".utf8)) != nil || data.range(of: Data("opendocument".utf8)) != nil {
                candidates.append(.openDocument)
            }
        } else if data.starts(with: Data([0xD0, 0xCF, 0x11, 0xE0])) {
            candidates.append(.docFormat)
        } else if data.range(of: Data("<html".utf8)) != nil || data.range(of: Data("<HTML".utf8)) != nil {
            candidates.append(.html)
        }

        var ordered: [NSAttributedString.DocumentType] = []
        for candidate in candidates where !ordered.contains(candidate) {
            ordered.append(candidate)
        }

        var lastError: Error?
        let aqua = NSAppearance(named: .aqua)
        for type in ordered {
            var loaded: NSAttributedString?
            var thrown: Error?
            let attempt = {
                do {
                    loaded = try NSAttributedString(data: data, options: [.documentType: type], documentAttributes: nil)
                } catch {
                    thrown = error
                }
            }
            if let aqua {
                aqua.performAsCurrentDrawingAppearance(attempt)
            } else {
                attempt()
            }
            if let loaded { return loaded }
            lastError = thrown
        }
        throw lastError ?? NotebookFailure.invalid("This document could not be read. Export it to PDF in its original app.")
    }

    static func renderMarkdown(_ source: String) -> NSAttributedString {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        let result = NSMutableAttributedString()
        let baseFont = NSFont.systemFont(ofSize: 12)
        let codeFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        let codeBackground = NSColor(srgbRed: 0.95, green: 0.96, blue: 0.97, alpha: 1)
        let quoteColor = NSColor(srgbRed: 0.28, green: 0.30, blue: 0.34, alpha: 1)
        var inCodeFence = false

        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeFence.toggle()
                continue
            }
            if result.length > 0 {
                result.append(NSAttributedString(string: "\n", attributes: [.font: baseFont, .foregroundColor: NSColor.black]))
            }
            if inCodeFence {
                let paragraph = NSMutableParagraphStyle()
                paragraph.headIndent = 14
                paragraph.firstLineHeadIndent = 14
                paragraph.lineSpacing = 2
                let content = line.isEmpty ? " " : line
                result.append(NSAttributedString(string: content, attributes: [
                    .font: codeFont,
                    .foregroundColor: NSColor.black,
                    .backgroundColor: codeBackground,
                    .paragraphStyle: paragraph
                ]))
                continue
            }
            if let heading = parseHeading(line) {
                let sizes: [CGFloat] = [22, 18, 15.5, 14, 13, 12]
                let size = sizes[min(max(0, heading.level - 1), sizes.count - 1)]
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacingBefore = index == 0 ? 0 : 10
                paragraph.paragraphSpacing = 4
                let inline = inlineMarkdown(heading.text, fontSize: size, bold: true, color: .black, paragraph: paragraph)
                result.append(inline)
                continue
            }
            if isHorizontalRule(trimmed) {
                let paragraph = NSMutableParagraphStyle()
                paragraph.paragraphSpacingBefore = 6
                paragraph.paragraphSpacing = 6
                result.append(NSAttributedString(string: String(repeating: "─", count: 48), attributes: [
                    .font: NSFont.systemFont(ofSize: 10),
                    .foregroundColor: NSColor.gray,
                    .paragraphStyle: paragraph
                ]))
                continue
            }
            if line.hasPrefix("> ") || line == ">" {
                let text = line.hasPrefix("> ") ? String(line.dropFirst(2)) : ""
                let paragraph = NSMutableParagraphStyle()
                paragraph.headIndent = 16
                paragraph.firstLineHeadIndent = 16
                paragraph.paragraphSpacing = 3
                result.append(inlineMarkdown(text, fontSize: 12, bold: false, color: quoteColor, paragraph: paragraph))
                continue
            }
            let transformed = transformListLine(line)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2
            paragraph.paragraphSpacing = 2
            result.append(inlineMarkdown(transformed, fontSize: 12, bold: false, color: .black, paragraph: paragraph))
        }
        return result
    }

    private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        var count = 0
        for ch in line {
            if ch == "#" { count += 1 } else { break }
        }
        guard (1...6).contains(count) else { return nil }
        let remainder = line.dropFirst(count)
        guard remainder.first == " " else { return nil }
        return (count, String(remainder.dropFirst()).trimmingCharacters(in: .whitespaces))
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3 else { return false }
        return stripped.allSatisfy { $0 == "-" } || stripped.allSatisfy { $0 == "*" } || stripped.allSatisfy { $0 == "_" }
    }

    private static func transformListLine(_ line: String) -> String {
        let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" })
        let rest = String(line.dropFirst(leadingSpaces.count))
        if rest.hasPrefix("- [ ] ") || rest.hasPrefix("* [ ] ") {
            return String(leadingSpaces) + "☐ " + String(rest.dropFirst(6))
        }
        if rest.hasPrefix("- [x] ") || rest.hasPrefix("- [X] ") || rest.hasPrefix("* [x] ") || rest.hasPrefix("* [X] ") {
            return String(leadingSpaces) + "☑ " + String(rest.dropFirst(6))
        }
        if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
            return String(leadingSpaces) + "• " + String(rest.dropFirst(2))
        }
        return line
    }

    private static func inlineMarkdown(
        _ line: String,
        fontSize: CGFloat,
        bold: Bool,
        color: NSColor,
        paragraph: NSParagraphStyle
    ) -> NSAttributedString {
        guard !line.isEmpty else {
            return NSAttributedString(string: "", attributes: [
                .font: bold ? NSFont.boldSystemFont(ofSize: fontSize) : NSFont.systemFont(ofSize: fontSize),
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ])
        }
        guard let parsed = try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return NSAttributedString(string: line, attributes: [
                .font: bold ? NSFont.boldSystemFont(ofSize: fontSize) : NSFont.systemFont(ofSize: fontSize),
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ])
        }
        let output = NSMutableAttributedString()
        for run in parsed.runs {
            let chunk = String(parsed.characters[run.range])
            let intent = run.inlinePresentationIntent ?? []
            var font: NSFont
            if intent.contains(.code) {
                font = NSFont.monospacedSystemFont(ofSize: max(9.5, fontSize - 1), weight: bold ? .semibold : .regular)
            } else {
                font = bold ? NSFont.boldSystemFont(ofSize: fontSize) : NSFont.systemFont(ofSize: fontSize)
                if intent.contains(.stronglyEmphasized) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                }
                if intent.contains(.emphasized) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                }
            }
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
            if intent.contains(.code) {
                attrs[.backgroundColor] = NSColor(srgbRed: 0.94, green: 0.95, blue: 0.96, alpha: 1)
            }
            if intent.contains(.strikethrough) {
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if let link = run.link, RichTextCodec.safeLink(link) {
                attrs[.link] = link
                attrs[.foregroundColor] = NSColor(srgbRed: 0.08, green: 0.35, blue: 0.72, alpha: 1)
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            output.append(NSAttributedString(string: chunk, attributes: attrs))
        }
        return output
    }

    // MARK: - Attributed string normalization & TextKit pagination

    private static func splitByPageBreaks(_ attributed: NSAttributedString) -> [NSAttributedString] {
        guard attributed.length > 0 else { return [attributed] }
        let nsString = attributed.string as NSString
        var sections: [NSAttributedString] = []
        var location = 0
        while location < nsString.length {
            let searchRange = NSRange(location: location, length: nsString.length - location)
            let found = nsString.range(of: "\u{0C}", options: [], range: searchRange)
            if found.location == NSNotFound {
                let slice = attributed.attributedSubstring(from: searchRange)
                if slice.length > 0 || sections.isEmpty { sections.append(slice) }
                break
            }
            let sliceRange = NSRange(location: location, length: found.location - location)
            if sliceRange.length > 0 {
                sections.append(attributed.attributedSubstring(from: sliceRange))
            }
            location = found.location + found.length
        }
        return sections.isEmpty ? [NSAttributedString(string: "")] : sections
    }

    private static func normalizeForPrintout(_ source: NSAttributedString) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: source)
        let fullRange = NSRange(location: 0, length: mutable.length)
        guard fullRange.length > 0 else { return mutable }

        let aqua = NSAppearance(named: .aqua)
        let maxWidth = contentSize.width
        let maxHeight = contentSize.height - 4

        let normalizeWork = {
            mutable.enumerateAttributes(in: fullRange, options: []) { attributes, range, _ in
                if attributes[.font] == nil {
                    mutable.addAttribute(.font, value: NSFont.systemFont(ofSize: 12), range: range)
                }
                if let color = attributes[.foregroundColor] as? NSColor {
                    if let resolved = color.usingColorSpace(.sRGB) {
                        mutable.addAttribute(.foregroundColor, value: resolved, range: range)
                    }
                } else {
                    mutable.addAttribute(.foregroundColor, value: NSColor.black, range: range)
                }
                if let bg = attributes[.backgroundColor] as? NSColor, let resolved = bg.usingColorSpace(.sRGB) {
                    mutable.addAttribute(.backgroundColor, value: resolved, range: range)
                }
                if let style = attributes[.paragraphStyle] as? NSParagraphStyle {
                    let clamped = style.mutableCopy() as! NSMutableParagraphStyle
                    var changed = false
                    let maxIndent = maxWidth * 0.65
                    if clamped.firstLineHeadIndent < 0 || clamped.firstLineHeadIndent > maxIndent {
                        clamped.firstLineHeadIndent = min(max(0, clamped.firstLineHeadIndent), maxIndent)
                        changed = true
                    }
                    if clamped.headIndent < 0 || clamped.headIndent > maxIndent {
                        clamped.headIndent = min(max(0, clamped.headIndent), maxIndent)
                        changed = true
                    }
                    if clamped.tailIndent > 0 && clamped.tailIndent < clamped.headIndent + 60 {
                        clamped.tailIndent = 0
                        changed = true
                    } else if clamped.tailIndent < 0 && maxWidth + clamped.tailIndent < clamped.headIndent + 60 {
                        clamped.tailIndent = 0
                        changed = true
                    }
                    if changed {
                        mutable.addAttribute(.paragraphStyle, value: clamped, range: range)
                    }
                }
                if let attachment = attributes[.attachment] as? NSTextAttachment {
                    fitAttachment(attachment, maxWidth: maxWidth, maxHeight: maxHeight)
                }
            }
        }
        if let aqua {
            aqua.performAsCurrentDrawingAppearance(normalizeWork)
        } else {
            normalizeWork()
        }
        return mutable
    }

    private static func fitAttachment(_ attachment: NSTextAttachment, maxWidth: CGFloat, maxHeight: CGFloat) {
        var intrinsic = attachment.bounds.size
        if intrinsic.width <= 0 || intrinsic.height <= 0 {
            if let image = attachment.image, image.size.width > 0, image.size.height > 0 {
                intrinsic = image.size
            } else if let cell = attachment.attachmentCell as? NSTextAttachmentCell {
                intrinsic = cell.cellSize()
            } else if let data = attachment.fileWrapper?.regularFileContents,
                      let image = NSImage(data: data),
                      image.size.width > 0, image.size.height > 0 {
                attachment.image = image
                intrinsic = image.size
            }
        }
        guard intrinsic.width > 0, intrinsic.height > 0 else { return }
        if intrinsic.width > maxWidth || intrinsic.height > maxHeight {
            let scale = min(maxWidth / intrinsic.width, maxHeight / intrinsic.height)
            let fitted = NSSize(width: max(1, floor(intrinsic.width * scale)), height: max(1, floor(intrinsic.height * scale)))
            attachment.bounds = NSRect(origin: .zero, size: fitted)
            if let image = attachment.image {
                let copy = image.copy() as? NSImage ?? image
                copy.size = fitted
                attachment.image = copy
            }
        }
    }

    private static func paginateAttributedDocument(
        _ attributed: NSAttributedString,
        progress: (String) -> Void
    ) async throws -> [PrintoutSheet] {
        let sections = splitByPageBreaks(attributed)
        var sheets: [PrintoutSheet] = []
        var total = 0

        for section in sections {
            let normalized = normalizeForPrintout(section)
            let storage = NSTextStorage(attributedString: normalized)
            let manager = NSLayoutManager()
            storage.addLayoutManager(manager)
            if storage.length > 0 {
                manager.ensureGlyphs(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
            }
            var consumed = 0
            repeat {
                try Task.checkCancellation()
                guard sheets.count < maxPages else {
                    throw NotebookFailure.invalid("This document exceeds \(maxPages) printout pages.")
                }
                let container = NSTextContainer(containerSize: contentSize)
                container.lineFragmentPadding = 0
                manager.addTextContainer(container)
                manager.ensureLayout(for: container)
                let range = manager.glyphRange(for: container)
                if storage.length > 0 && (range.length == 0 || NSMaxRange(range) <= consumed) {
                    throw NotebookFailure.invalid("Part of this document cannot fit on a page. Export it to PDF in its original app.")
                }
                let view = TextPrintSheet(storage: storage, manager: manager, range: range)
                let bytes = view.renderPDFData()
                guard !bytes.isEmpty else {
                    throw NotebookFailure.invalid("A printout page could not be rendered.")
                }
                total += bytes.count
                guard total <= maxOutputBytes else {
                    throw NotebookFailure.invalid("This printout exceeds 200 MB.")
                }
                sheets.append(PrintoutSheet(data: bytes, size: view.bounds.size))
                consumed = NSMaxRange(range)
                progress("Preparing document page \(sheets.count)…")
                await Task.yield()
            } while consumed < manager.numberOfGlyphs
        }
        return sheets
    }
}

@MainActor
private final class TextPrintSheet: NSView {
    let storage: NSTextStorage
    let manager: NSLayoutManager
    let range: NSRange
    init(storage: NSTextStorage, manager: NSLayoutManager, range: NSRange) {
        self.storage = storage
        self.manager = manager
        self.range = range
        super.init(frame: NSRect(origin: .zero, size: PrintoutImporter.pageSize))
        self.appearance = NSAppearance(named: .aqua)
    }
    required init?(coder: NSCoder) { fatalError("Not used") }
    override var isFlipped: Bool { true }

    func renderPDFData() -> Data {
        var result = Data()
        if let aqua = NSAppearance(named: .aqua) {
            aqua.performAsCurrentDrawingAppearance {
                result = self.dataWithPDF(inside: self.bounds)
            }
        } else {
            result = self.dataWithPDF(inside: self.bounds)
        }
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        let drawContent = {
            NSColor.white.setFill()
            self.bounds.fill()
            let origin = NSPoint(x: PrintoutImporter.pageMargin, y: PrintoutImporter.pageMargin)
            self.manager.drawBackground(forGlyphRange: self.range, at: origin)
            self.manager.drawGlyphs(forGlyphRange: self.range, at: origin)
        }
        if let aqua = NSAppearance(named: .aqua) {
            aqua.performAsCurrentDrawingAppearance(drawContent)
        } else {
            drawContent()
        }
    }
}
