import SwiftUI
import AppKit

enum CanvasAlignment: String, CaseIterable, Sendable {
    case left, centerHorizontal, right, top, centerVertical, bottom
}

enum CanvasLayerOrder: String, CaseIterable, Sendable {
    case bringToFront, bringForward, sendBackward, sendToBack
}

@MainActor
enum CanvasOperations {
    static func expandSelectionWithGroups(_ ids: Set<UUID>, in elements: [PageElement]) -> Set<UUID> {
        guard !ids.isEmpty else { return [] }
        var groupIDs: Set<UUID> = []
        for element in elements where ids.contains(element.id) {
            if let g = element.groupID { groupIDs.insert(g) }
        }
        guard !groupIDs.isEmpty else { return ids }
        var expanded = ids
        for element in elements {
            if let g = element.groupID, groupIDs.contains(g) {
                expanded.insert(element.id)
            }
        }
        return expanded
    }

    static func elementsIntersecting(_ rect: CGRect, in elements: [PageElement]) -> Set<UUID> {
        let normalized = rect.standardized
        guard normalized.width > 2 || normalized.height > 2 else { return [] }
        var hits: Set<UUID> = []
        for element in elements {
            if case .ink = element.content { continue }
            let f = element.frame
            let frameRect = CGRect(x: f.x, y: f.y, width: max(1, f.width), height: max(1, f.height))
            if frameRect.intersects(normalized) {
                hits.insert(element.id)
            }
        }
        return expandSelectionWithGroups(hits, in: elements)
    }

    @discardableResult
    static func group(_ ids: Set<UUID>, in elements: inout [PageElement]) -> UUID? {
        let expanded = expandSelectionWithGroups(ids, in: elements)
        let matchingIndices = elements.indices.filter { expanded.contains(elements[$0].id) }
        guard matchingIndices.count >= 2 else { return nil }
        let newGroupID = UUID()
        for idx in matchingIndices {
            elements[idx].groupID = newGroupID
        }
        return newGroupID
    }

    @discardableResult
    static func ungroup(_ ids: Set<UUID>, in elements: inout [PageElement]) -> Bool {
        let expanded = expandSelectionWithGroups(ids, in: elements)
        var changed = false
        for idx in elements.indices where expanded.contains(elements[idx].id) {
            if elements[idx].groupID != nil {
                elements[idx].groupID = nil
                changed = true
            }
        }
        return changed
    }

    static func hasGroupedElement(_ ids: Set<UUID>, in elements: [PageElement]) -> Bool {
        elements.contains { ids.contains($0.id) && $0.groupID != nil }
    }

    @discardableResult
    static func duplicate(_ ids: Set<UUID>, in elements: inout [PageElement], offset: CGSize = CGSize(width: 24, height: 24)) -> Set<UUID> {
        let expanded = expandSelectionWithGroups(ids, in: elements)
        guard !expanded.isEmpty else { return [] }
        var groupMap: [UUID: UUID] = [:]
        var clones: [PageElement] = []
        var newIDs: Set<UUID> = []

        for element in elements where expanded.contains(element.id) {
            var copy = element
            copy.id = UUID()
            copy.frame.x = max(0, copy.frame.x + Double(offset.width))
            copy.frame.y = max(0, copy.frame.y + Double(offset.height))
            if let oldGroup = copy.groupID {
                if let mapped = groupMap[oldGroup] {
                    copy.groupID = mapped
                } else {
                    let mapped = UUID()
                    groupMap[oldGroup] = mapped
                    copy.groupID = mapped
                }
            }
            if let blocks = copy.flowBlocks {
                copy.flowBlocks = blocks.map { block in
                    var b = block
                    b.id = UUID()
                    return b
                }
            }
            if case .ink(let strokes) = copy.content {
                copy.content = .ink(strokes: strokes.map { s in
                    var sc = s; sc.id = UUID(); return sc
                })
            }
            clones.append(copy)
            newIDs.insert(copy.id)
        }
        elements.append(contentsOf: clones)
        return newIDs
    }

    @discardableResult
    static func align(_ ids: Set<UUID>, alignment: CanvasAlignment, in elements: inout [PageElement]) -> Bool {
        let indices = elements.indices.filter { ids.contains(elements[$0].id) }
        guard indices.count >= 2 else { return false }
        let frames = indices.map { elements[$0].frame }
        guard let minX = frames.map(\.x).min(),
              let maxX = frames.map({ $0.x + $0.width }).max(),
              let minY = frames.map(\.y).min(),
              let maxY = frames.map({ $0.y + $0.height }).max() else { return false }

        let centerX = (minX + maxX) / 2
        let centerY = (minY + maxY) / 2
        var changed = false

        for idx in indices {
            let f = elements[idx].frame
            var nextX = f.x
            var nextY = f.y
            switch alignment {
            case .left: nextX = minX
            case .centerHorizontal: nextX = max(0, centerX - f.width / 2)
            case .right: nextX = max(0, maxX - f.width)
            case .top: nextY = minY
            case .centerVertical: nextY = max(0, centerY - f.height / 2)
            case .bottom: nextY = max(0, maxY - f.height)
            }
            if abs(nextX - f.x) > 0.01 || abs(nextY - f.y) > 0.01 {
                elements[idx].frame.x = nextX
                elements[idx].frame.y = nextY
                changed = true
            }
        }
        return changed
    }

    @discardableResult
    static func reorder(_ ids: Set<UUID>, order: CanvasLayerOrder, in elements: inout [PageElement]) -> Bool {
        let expanded = expandSelectionWithGroups(ids, in: elements)
        guard !expanded.isEmpty, expanded.count < elements.count else { return false }
        let before = elements.map(\.id)

        switch order {
        case .bringToFront:
            let unselected = elements.filter { !expanded.contains($0.id) }
            let selected = elements.filter { expanded.contains($0.id) }
            elements = unselected + selected
        case .sendToBack:
            let selected = elements.filter { expanded.contains($0.id) }
            let unselected = elements.filter { !expanded.contains($0.id) }
            elements = selected + unselected
        case .bringForward:
            for idx in stride(from: elements.count - 2, through: 0, by: -1) {
                if expanded.contains(elements[idx].id) && !expanded.contains(elements[idx + 1].id) {
                    elements.swapAt(idx, idx + 1)
                }
            }
        case .sendBackward:
            for idx in 1..<elements.count {
                if expanded.contains(elements[idx].id) && !expanded.contains(elements[idx - 1].id) {
                    elements.swapAt(idx, idx - 1)
                }
            }
        }
        return elements.map(\.id) != before
    }

    @discardableResult
    static func rotateImage(_ id: UUID, deltaDegrees: Int, in elements: inout [PageElement]) -> Bool {
        guard let idx = elements.firstIndex(where: { $0.id == id }),
              case .image = elements[idx].content else { return false }
        let current = elements[idx].imageRotation ?? 0
        let normalized = ((current + deltaDegrees) % 360 + 360) % 360
        elements[idx].imageRotation = normalized == 0 ? nil : normalized
        if abs(deltaDegrees) % 180 == 90 {
            let oldW = elements[idx].frame.width
            elements[idx].frame.width = elements[idx].frame.height
            elements[idx].frame.height = oldW
        }
        return true
    }

    @discardableResult
    static func cropImage(_ id: UUID, crop: ImageCrop?, in elements: inout [PageElement]) -> Bool {
        guard let idx = elements.firstIndex(where: { $0.id == id }),
              case .image = elements[idx].content else { return false }
        if let crop {
            guard crop.isValid else { return false }
            elements[idx].imageCrop = crop.isFullFrame ? nil : crop
        } else {
            elements[idx].imageCrop = nil
        }
        return true
    }

    @discardableResult
    static func toggleCollapse(_ id: UUID, in elements: inout [PageElement]) -> Bool {
        guard let idx = elements.firstIndex(where: { $0.id == id }) else { return false }
        let canCollapse: Bool
        if elements[idx].flowBlocks != nil {
            canCollapse = true
        } else {
            switch elements[idx].content {
            case .text, .richText: canCollapse = true
            default: canCollapse = false
            }
        }
        guard canCollapse else { return false }
        let next = !(elements[idx].isCollapsed ?? false)
        elements[idx].isCollapsed = next ? true : nil
        elements[idx].frame.height = ElementLayout.height(elements[idx])
        return true
    }
}

// MARK: - Find and Replace across text boxes, flow blocks, and tables

@MainActor
enum PageFindReplace {
    struct Match: Equatable, Identifiable, Sendable {
        let id = UUID()
        let elementID: UUID
        let blockID: UUID?
        let tableCoord: TableCellCoord?
        let range: NSRange
        let snippet: String
    }

    static func find(_ query: String, in page: Page, caseSensitive: Bool = false) -> [Match] {
        guard !query.isEmpty else { return [] }
        let options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var matches: [Match] = []

        func scanText(_ text: String, elementID: UUID, blockID: UUID?, coord: TableCellCoord?) {
            let ns = text as NSString
            var searchStart = 0
            while searchStart < ns.length {
                let range = ns.range(of: query, options: options, range: NSRange(location: searchStart, length: ns.length - searchStart))
                if range.location == NSNotFound || range.length == 0 { break }
                let snipStart = max(0, range.location - 18)
                let snipEnd = min(ns.length, NSMaxRange(range) + 18)
                let snippet = ns.substring(with: NSRange(location: snipStart, length: snipEnd - snipStart))
                    .replacingOccurrences(of: "\n", with: " ")
                matches.append(Match(elementID: elementID, blockID: blockID, tableCoord: coord, range: range, snippet: snippet))
                searchStart = NSMaxRange(range)
            }
        }

        func scanElement(_ element: PageElement, containerID: UUID, blockID: UUID?) {
            switch element.content {
            case .text(let md):
                scanText(md, elementID: containerID, blockID: blockID, coord: nil)
            case .richText(let rich):
                scanText(rich.text, elementID: containerID, blockID: blockID, coord: nil)
            case .table(let rows):
                for r in rows.indices {
                    for c in rows[r].indices {
                        scanText(rows[r][c], elementID: containerID, blockID: blockID, coord: TableCellCoord(row: r, column: c))
                    }
                }
            default: break
            }
        }

        for element in page.elements {
            if let blocks = element.flowBlocks {
                for block in blocks {
                    scanElement(block, containerID: element.id, blockID: block.id)
                }
            } else {
                scanElement(element, containerID: element.id, blockID: nil)
            }
        }
        return matches
    }

    @discardableResult
    static func replace(match: Match, with replacement: String, in page: inout Page) -> Bool {
        guard let elemIdx = page.elements.firstIndex(where: { $0.id == match.elementID }) else { return false }
        if let blockID = match.blockID {
            guard var blocks = page.elements[elemIdx].flowBlocks,
                  let bIdx = blocks.firstIndex(where: { $0.id == blockID }) else { return false }
            guard replaceInElement(&blocks[bIdx], coord: match.tableCoord, range: match.range, with: replacement) else { return false }
            page.elements[elemIdx].flowBlocks = blocks
            FlowLayout.fit(&page.elements[elemIdx])
            return true
        }
        return replaceInElement(&page.elements[elemIdx], coord: match.tableCoord, range: match.range, with: replacement)
    }

    @discardableResult
    static func replaceAll(_ query: String, with replacement: String, in page: inout Page, caseSensitive: Bool = false) -> Int {
        guard !query.isEmpty else { return 0 }
        let matches = find(query, in: page, caseSensitive: caseSensitive)
        guard !matches.isEmpty else { return 0 }
        // Apply in reverse order so earlier NSRanges remain valid.
        var count = 0
        for match in matches.reversed() {
            if replace(match: match, with: replacement, in: &page) {
                count += 1
            }
        }
        return count
    }

    private static func replaceInElement(_ element: inout PageElement, coord: TableCellCoord?, range: NSRange, with replacement: String) -> Bool {
        switch element.content {
        case .text(let md):
            let ns = md as NSString
            guard NSMaxRange(range) <= ns.length else { return false }
            let updated = ns.replacingCharacters(in: range, with: replacement)
            element.content = .text(markdown: updated)
            element.frame.height = ElementLayout.height(element)
            return true
        case .richText(let rich):
            guard let updated = replaceInRichText(rich, range: range, with: replacement) else { return false }
            element.content = .richText(updated)
            element.frame.height = ElementLayout.height(element)
            return true
        case .table(let rows):
            guard let coord, rows.indices.contains(coord.row), rows[coord.row].indices.contains(coord.column) else { return false }
            let key = TableOperations.cellKey(coord.row, coord.column)
            if let existingRich = element.tableCellRichText?[key], existingRich.text == rows[coord.row][coord.column] {
                guard let updated = replaceInRichText(existingRich, range: range, with: replacement) else { return false }
                TableOperations.setCellRichText(in: &element, row: coord.row, column: coord.column, richText: updated)
                return true
            }
            let ns = rows[coord.row][coord.column] as NSString
            guard NSMaxRange(range) <= ns.length else { return false }
            let updated = ns.replacingCharacters(in: range, with: replacement)
            TableOperations.setCellPlainText(in: &element, row: coord.row, column: coord.column, text: updated)
            return true
        default:
            return false
        }
    }

    private static func replaceInRichText(_ rich: RichTextContent, range: NSRange, with replacement: String) -> RichTextContent? {
        let attributed = NSMutableAttributedString(attributedString: RichTextCodec.attributed(rich))
        guard NSMaxRange(range) <= attributed.length else { return nil }
        let attrs: [NSAttributedString.Key: Any]
        if range.location < attributed.length {
            attrs = attributed.attributes(at: range.location, effectiveRange: nil)
        } else {
            attrs = RichTextCodec.attributes(rich.defaultFormat)
        }
        attributed.replaceCharacters(in: range, with: NSAttributedString(string: replacement, attributes: attrs))
        return RichTextCodec.value(attributed, defaultFormat: rich.defaultFormat)
    }
}

// MARK: - Direct Clipboard Image Extraction

enum ClipboardImageHelper {
    static func extractImageData(from pasteboard: NSPasteboard = .general) -> (data: Data, ext: String)? {
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            return (png, "png")
        }
        let jpegType = NSPasteboard.PasteboardType("public.jpeg")
        if let jpg = pasteboard.data(forType: jpegType), !jpg.isEmpty {
            return (jpg, "jpg")
        }
        if let tiff = pasteboard.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return (png, "png")
        }
        if let image = NSImage(pasteboard: pasteboard),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return (png, "png")
        }
        return nil
    }
}

// MARK: - Image Crop & Rotation Sheet

@MainActor
struct ImageCropSheet: View {
    @Environment(\.dismiss) private var dismiss
    let mediaName: String
    let imageData: Data?
    @KiyobumiState var left: Double
    @KiyobumiState var right: Double
    @KiyobumiState var top: Double
    @KiyobumiState var bottom: Double
    @KiyobumiState var rotation: Int
    let onApply: (ImageCrop?, Int) -> Void

    init(mediaName: String, imageData: Data?, crop: ImageCrop?, rotation: Int, onApply: @escaping (ImageCrop?, Int) -> Void) {
        self.mediaName = mediaName
        self.imageData = imageData
        let c = crop ?? ImageCrop()
        self._left = KiyobumiState(initialValue: c.x)
        self._right = KiyobumiState(initialValue: max(0, 1.0 - c.x - c.width))
        self._top = KiyobumiState(initialValue: c.y)
        self._bottom = KiyobumiState(initialValue: max(0, 1.0 - c.y - c.height))
        self._rotation = KiyobumiState(initialValue: rotation)
        self.onApply = onApply
    }

    private var currentCrop: ImageCrop {
        let w = max(0.05, 1.0 - left - right)
        let h = max(0.05, 1.0 - top - bottom)
        let x = min(left, 1.0 - w)
        let y = min(top, 1.0 - h)
        return ImageCrop(x: x, y: y, width: w, height: h)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Crop & Rotate Image").font(.title2)
            ZStack {
                Color.black.opacity(0.06)
                MediaImageView(
                    mediaName: mediaName,
                    data: imageData,
                    displaySize: CGSize(width: 360, height: 240),
                    crop: currentCrop.isFullFrame ? nil : currentCrop,
                    rotation: rotation
                )
                .frame(maxWidth: 340, maxHeight: 220)
            }
            .frame(height: 240)
            .cornerRadius(8)

            Group {
                HStack { Text("Left"); Slider(value: $left, in: 0...max(0, 0.9 - right)); Text("\(Int(left * 100))%").frame(width: 38).monospacedDigit() }
                HStack { Text("Right"); Slider(value: $right, in: 0...max(0, 0.9 - left)); Text("\(Int(right * 100))%").frame(width: 38).monospacedDigit() }
                HStack { Text("Top"); Slider(value: $top, in: 0...max(0, 0.9 - bottom)); Text("\(Int(top * 100))%").frame(width: 38).monospacedDigit() }
                HStack { Text("Bottom"); Slider(value: $bottom, in: 0...max(0, 0.9 - top)); Text("\(Int(bottom * 100))%").frame(width: 38).monospacedDigit() }
            }.font(.callout)

            HStack(spacing: 12) {
                Button { rotation = (rotation + 270) % 360 } label: { Label("Rotate Left", systemImage: "rotate.left") }
                Button { rotation = (rotation + 90) % 360 } label: { Label("Rotate Right", systemImage: "rotate.right") }
                Text("\(rotation)°").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Reset") { left = 0; right = 0; top = 0; bottom = 0; rotation = 0 }
            }

            Text("Cropping and rotation are non-destructive; the original image file in your notebook stays intact.")
                .font(.caption).foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    let crop = currentCrop
                    onApply(crop.isFullFrame ? nil : crop, rotation)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}

// MARK: - Internal Notebook Hyperlink Picker

struct NotebookPageLinkTarget: Identifiable, Hashable, Sendable {
    let id: UUID
    let title: String
    let sectionName: String
    var urlString: String { "kiyobumi://page/\(id.uuidString.lowercased())" }
}

@MainActor
struct InternalPageLinkSheet: View {
    @Environment(\.dismiss) private var dismiss
    let targets: [NotebookPageLinkTarget]
    let onInsert: (NotebookPageLinkTarget) -> Void
    @KiyobumiState private var filter = ""

    private var filtered: [NotebookPageLinkTarget] {
        let trimmed = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return targets }
        return targets.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed) || $0.sectionName.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Insert Link to Notebook Page").font(.title3)
            TextField("Filter pages…", text: $filter).textFieldStyle(.roundedBorder)
            List(filtered) { target in
                Button {
                    onInsert(target)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(target.title).foregroundStyle(.primary)
                            Text(target.sectionName).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "link")
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(height: 260)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
