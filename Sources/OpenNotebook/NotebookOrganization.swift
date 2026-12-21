import Foundation
import SwiftUI
import AppKit

// MARK: - Section Groups, Favorites, Page Sorting (ancillary metadata)

struct SectionGroup: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var sectionIDs: [UUID] = []
    var isCollapsed: Bool = false
}

enum PageSortOrder: String, Codable, CaseIterable, Sendable {
    case manual
    case titleAscending
    case titleDescending
    case modifiedNewest
    case createdNewest

    var displayName: String {
        switch self {
        case .manual: return "Manual Order"
        case .titleAscending: return "Title (A–Z)"
        case .titleDescending: return "Title (Z–A)"
        case .modifiedNewest: return "Recently Modified"
        case .createdNewest: return "Recently Created"
        }
    }
}

struct NotebookOrganizationMetadata: Codable, Equatable, Sendable {
    static let fileName = "kiyobumi-organization.json"
    var format = "org.kiyobumi.organization"
    var version = 1
    var sectionGroups: [SectionGroup] = []
    var favoritePageIDs: [String] = []
    var sectionSortOrders: [String: PageSortOrder] = [:]

    var isEmpty: Bool {
        sectionGroups.isEmpty && favoritePageIDs.isEmpty && sectionSortOrders.isEmpty
    }

    static func read(_ file: StoredFile?) throws -> Self {
        guard let file else { return Self() }
        guard let data = file.regularFileContents else {
            throw NotebookFailure.invalid("The saved organization metadata is not a regular file.")
        }
        let result = try JSONDecoder().decode(Self.self, from: data)
        guard result.format == "org.kiyobumi.organization", result.version == 1 else {
            throw NotebookFailure.invalid("Unsupported organization metadata format.")
        }
        return result
    }

    func storedFile() throws -> StoredFile {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return .data(try encoder.encode(self))
    }

    // MARK: Section Groups

    mutating func createGroup(name: String, sectionIDs: [UUID] = []) -> SectionGroup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "Section Group" : trimmed
        for sid in sectionIDs { removeSectionFromGroups(sid) }
        let group = SectionGroup(name: title, sectionIDs: sectionIDs, isCollapsed: false)
        sectionGroups.append(group)
        return group
    }

    mutating func renameGroup(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = sectionGroups.firstIndex(where: { $0.id == id }) else { return }
        sectionGroups[idx].name = trimmed
    }

    mutating func deleteGroup(_ id: UUID) {
        sectionGroups.removeAll { $0.id == id }
    }

    mutating func assignSection(_ sectionID: UUID, toGroup groupID: UUID?) {
        removeSectionFromGroups(sectionID)
        if let groupID, let idx = sectionGroups.firstIndex(where: { $0.id == groupID }) {
            if !sectionGroups[idx].sectionIDs.contains(sectionID) {
                sectionGroups[idx].sectionIDs.append(sectionID)
            }
        }
    }

    mutating func toggleGroupCollapsed(_ id: UUID) {
        guard let idx = sectionGroups.firstIndex(where: { $0.id == id }) else { return }
        sectionGroups[idx].isCollapsed.toggle()
    }

    mutating func removeSectionFromGroups(_ sectionID: UUID) {
        for idx in sectionGroups.indices {
            sectionGroups[idx].sectionIDs.removeAll { $0 == sectionID }
        }
    }

    func groupID(for sectionID: UUID) -> UUID? {
        sectionGroups.first(where: { $0.sectionIDs.contains(sectionID) })?.id
    }

    // MARK: Favorites

    func isFavorite(_ pageID: UUID) -> Bool {
        favoritePageIDs.contains(pageID.uuidString.lowercased())
    }

    mutating func toggleFavorite(_ pageID: UUID) {
        let key = pageID.uuidString.lowercased()
        if let idx = favoritePageIDs.firstIndex(of: key) {
            favoritePageIDs.remove(at: idx)
        } else {
            favoritePageIDs.append(key)
        }
    }

    // MARK: Page Sorting

    func sortOrder(for sectionID: UUID) -> PageSortOrder {
        sectionSortOrders[sectionID.uuidString.lowercased()] ?? .manual
    }

    mutating func setSortOrder(_ order: PageSortOrder, for sectionID: UUID) {
        let key = sectionID.uuidString.lowercased()
        if order == .manual {
            sectionSortOrders.removeValue(forKey: key)
        } else {
            sectionSortOrders[key] = order
        }
    }

    func orderedPageIDs(in section: Section, pages: [UUID: Page]) -> [UUID] {
        let order = sortOrder(for: section.id)
        guard order != .manual else { return section.pageIDs }
        return section.pageIDs.sorted { a, b in
            let pa = pages[a]
            let pb = pages[b]
            switch order {
            case .manual: return false
            case .titleAscending:
                return (pa?.displayTitle ?? "").localizedCaseInsensitiveCompare(pb?.displayTitle ?? "") == .orderedAscending
            case .titleDescending:
                return (pa?.displayTitle ?? "").localizedCaseInsensitiveCompare(pb?.displayTitle ?? "") == .orderedDescending
            case .modifiedNewest:
                return (pa?.modifiedAt ?? .distantPast) > (pb?.modifiedAt ?? .distantPast)
            case .createdNewest:
                return (pa?.createdAt ?? .distantPast) > (pb?.createdAt ?? .distantPast)
            }
        }
    }

    mutating func prune(validSectionIDs: Set<UUID>, validPageIDs: Set<UUID>) {
        let validPageKeys = Set(validPageIDs.map { $0.uuidString.lowercased() })
        let validSectionKeys = Set(validSectionIDs.map { $0.uuidString.lowercased() })
        for idx in sectionGroups.indices {
            sectionGroups[idx].sectionIDs.removeAll { !validSectionIDs.contains($0) }
        }
        favoritePageIDs.removeAll { !validPageKeys.contains($0) }
        sectionSortOrders = sectionSortOrders.filter { validSectionKeys.contains($0.key) }
    }
}

// MARK: - Recently Deleted Pages & Sections (ancillary trash metadata)

struct DeletedPageItem: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var page: Page
    var subheader: String = ""
    var originalSectionID: UUID
    var originalSectionName: String
    var deletedAt = Date()
}

struct DeletedSectionItem: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var section: Section
    var pages: [Page]
    var subheaders: [String: String] = [:]
    var deletedAt = Date()
}

struct NotebookTrashMetadata: Codable, Equatable, Sendable {
    static let fileName = "kiyobumi-trash.json"
    static let maxDeletedPages = 200
    static let maxDeletedSections = 50
    var format = "org.kiyobumi.trash"
    var version = 1
    var deletedPages: [DeletedPageItem] = []
    var deletedSections: [DeletedSectionItem] = []

    var isEmpty: Bool { deletedPages.isEmpty && deletedSections.isEmpty }
    var totalCount: Int { deletedPages.count + deletedSections.count }

    static func read(_ file: StoredFile?) throws -> Self {
        guard let file else { return Self() }
        guard let data = file.regularFileContents else {
            throw NotebookFailure.invalid("The saved trash metadata is not a regular file.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let result = try decoder.decode(Self.self, from: data)
        guard result.format == "org.kiyobumi.trash", result.version == 1 else {
            throw NotebookFailure.invalid("Unsupported trash metadata format.")
        }
        return result
    }

    func storedFile() throws -> StoredFile {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return .data(try encoder.encode(self))
    }

    mutating func appendPage(_ item: DeletedPageItem) {
        deletedPages.insert(item, at: 0)
        if deletedPages.count > Self.maxDeletedPages {
            deletedPages = Array(deletedPages.prefix(Self.maxDeletedPages))
        }
    }

    mutating func appendSection(_ item: DeletedSectionItem) {
        deletedSections.insert(item, at: 0)
        if deletedSections.count > Self.maxDeletedSections {
            deletedSections = Array(deletedSections.prefix(Self.maxDeletedSections))
        }
    }
}

// MARK: - Pure Organization Operations (Section Duplication, Soft Delete/Restore, Cross-Notebook Copy/Move)

enum NotebookOrganizationOperations {
    static func referencedMediaNames(in page: Page) -> Set<String> {
        var names: Set<String> = []
        for element in page.elements.flatMap({ [$0] + ($0.flowBlocks ?? []) }) {
            switch element.content {
            case .image(let name), .attachment(let name, _):
                names.insert(name)
            default: break
            }
        }
        return names
    }

    static func clonePageWithFreshIDs(_ page: Page, mediaRemap: [String: String] = [:]) -> Page {
        var copy = page
        copy.id = UUID()
        copy.createdAt = Date()
        copy.modifiedAt = Date()
        copy.elements = copy.elements.map { cloneElement($0, mediaRemap: mediaRemap) }
        return copy
    }

    private static func cloneElement(_ element: PageElement, mediaRemap: [String: String]) -> PageElement {
        var copy = element
        copy.id = UUID()
        if let blocks = copy.flowBlocks {
            copy.flowBlocks = blocks.map { cloneElement($0, mediaRemap: mediaRemap) }
        }
        switch copy.content {
        case .image(let name):
            if let mapped = mediaRemap[name] { copy.content = .image(mediaName: mapped) }
        case .attachment(let name, let fileName):
            if let mapped = mediaRemap[name] { copy.content = .attachment(mediaName: mapped, fileName: fileName) }
        case .ink(let strokes):
            copy.content = .ink(strokes: strokes.map { s in var sc = s; sc.id = UUID(); return sc })
        default: break
        }
        return copy
    }

    @discardableResult
    static func duplicateSection(
        _ sectionID: UUID,
        in notebook: inout Notebook,
        headers: inout PageHeaderMetadata
    ) -> Section? {
        guard let idx = notebook.sections.firstIndex(where: { $0.id == sectionID }) else { return nil }
        let source = notebook.sections[idx]
        var newPageIDs: [UUID] = []
        for pid in source.pageIDs {
            guard let original = notebook.pages[pid] else { continue }
            var cloned = clonePageWithFreshIDs(original)
            cloned.title = original.title
            cloned.createdAt = original.createdAt
            cloned.modifiedAt = Date()
            notebook.pages[cloned.id] = cloned
            newPageIDs.append(cloned.id)
            let sub = headers.text(for: pid)
            if !sub.isEmpty { headers.set(sub, for: cloned.id) }
        }
        let duplicated = Section(
            id: UUID(),
            name: source.name + " (copy)",
            colorHex: source.colorHex,
            pageIDs: newPageIDs
        )
        notebook.sections.insert(duplicated, at: idx + 1)
        return duplicated
    }

    @discardableResult
    static func softDeletePage(
        _ pageID: UUID,
        from sectionID: UUID,
        in notebook: inout Notebook,
        headers: inout PageHeaderMetadata,
        trash: inout NotebookTrashMetadata
    ) -> Bool {
        guard let sIdx = notebook.sections.firstIndex(where: { $0.id == sectionID }),
              let pIdx = notebook.sections[sIdx].pageIDs.firstIndex(of: pageID),
              let page = notebook.pages.removeValue(forKey: pageID) else { return false }
        let sectionName = notebook.sections[sIdx].name
        notebook.sections[sIdx].pageIDs.remove(at: pIdx)
        let sub = headers.text(for: pageID)
        headers.remove([pageID])
        trash.appendPage(DeletedPageItem(
            page: page,
            subheader: sub,
            originalSectionID: sectionID,
            originalSectionName: sectionName,
            deletedAt: Date()
        ))
        return true
    }

    @discardableResult
    static func softDeleteSection(
        _ sectionID: UUID,
        in notebook: inout Notebook,
        headers: inout PageHeaderMetadata,
        trash: inout NotebookTrashMetadata
    ) -> Bool {
        guard let sIdx = notebook.sections.firstIndex(where: { $0.id == sectionID }) else { return false }
        let section = notebook.sections.remove(at: sIdx)
        var removedPages: [Page] = []
        var removedSubheaders: [String: String] = [:]
        for pid in section.pageIDs {
            if let page = notebook.pages.removeValue(forKey: pid) {
                removedPages.append(page)
            }
            let sub = headers.text(for: pid)
            if !sub.isEmpty { removedSubheaders[pid.uuidString.lowercased()] = sub }
        }
        headers.remove(section.pageIDs)
        trash.appendSection(DeletedSectionItem(
            section: section,
            pages: removedPages,
            subheaders: removedSubheaders,
            deletedAt: Date()
        ))
        return true
    }

    @discardableResult
    static func restorePage(
        _ itemID: UUID,
        into notebook: inout Notebook,
        headers: inout PageHeaderMetadata,
        trash: inout NotebookTrashMetadata
    ) -> (sectionID: UUID, pageID: UUID)? {
        guard let idx = trash.deletedPages.firstIndex(where: { $0.id == itemID }) else { return nil }
        let item = trash.deletedPages.remove(at: idx)
        var restoredPage = item.page
        if notebook.pages[restoredPage.id] != nil {
            restoredPage = clonePageWithFreshIDs(restoredPage)
            restoredPage.title = item.page.title
        }
        let targetSectionIndex: Int
        if let existing = notebook.sections.firstIndex(where: { $0.id == item.originalSectionID }) {
            targetSectionIndex = existing
        } else if !notebook.sections.isEmpty {
            targetSectionIndex = 0
        } else {
            let recreated = Section(id: item.originalSectionID, name: item.originalSectionName, pageIDs: [])
            notebook.sections.append(recreated)
            targetSectionIndex = 0
        }
        notebook.pages[restoredPage.id] = restoredPage
        notebook.sections[targetSectionIndex].pageIDs.append(restoredPage.id)
        if !item.subheader.isEmpty {
            headers.set(item.subheader, for: restoredPage.id)
        }
        return (notebook.sections[targetSectionIndex].id, restoredPage.id)
    }

    @discardableResult
    static func restoreSection(
        _ itemID: UUID,
        into notebook: inout Notebook,
        headers: inout PageHeaderMetadata,
        trash: inout NotebookTrashMetadata
    ) -> Section? {
        guard let idx = trash.deletedSections.firstIndex(where: { $0.id == itemID }) else { return nil }
        let item = trash.deletedSections.remove(at: idx)
        var restoredSection = item.section
        if notebook.sections.contains(where: { $0.id == restoredSection.id }) {
            restoredSection.id = UUID()
        }
        var finalPageIDs: [UUID] = []
        let pageLookup = Dictionary(uniqueKeysWithValues: item.pages.map { ($0.id, $0) })
        for oldID in item.section.pageIDs {
            guard var page = pageLookup[oldID] else { continue }
            if notebook.pages[page.id] != nil {
                let originalTitle = page.title
                page = clonePageWithFreshIDs(page)
                page.title = originalTitle
            }
            notebook.pages[page.id] = page
            finalPageIDs.append(page.id)
            if let sub = item.subheaders[oldID.uuidString.lowercased()], !sub.isEmpty {
                headers.set(sub, for: page.id)
            }
        }
        restoredSection.pageIDs = finalPageIDs
        notebook.sections.append(restoredSection)
        return restoredSection
    }

    @discardableResult
    static func copyPage(
        _ pageID: UUID,
        from source: NotebookDocument,
        into destination: inout NotebookDocument,
        targetSectionID: UUID? = nil
    ) throws -> Page {
        guard let original = source.notebook.pages[pageID] else {
            throw NotebookFailure.invalid("The selected page could not be found.")
        }
        let neededMedia = referencedMediaNames(in: original)
        var remap: [String: String] = [:]
        for mediaName in neededMedia {
            guard let file = source.media[mediaName] else { continue }
            if let existing = destination.media[mediaName], existing != file {
                let ext = URL(fileURLWithPath: mediaName).pathExtension
                let fresh = UUID().uuidString.lowercased() + (ext.isEmpty ? ".bin" : "." + ext)
                destination.media[fresh] = file
                remap[mediaName] = fresh
            } else {
                destination.media[mediaName] = file
            }
        }
        var cloned = clonePageWithFreshIDs(original, mediaRemap: remap)
        cloned.title = original.title
        cloned.createdAt = original.createdAt
        cloned.modifiedAt = Date()

        let sectionIndex: Int
        if let targetSectionID, let idx = destination.notebook.sections.firstIndex(where: { $0.id == targetSectionID }) {
            sectionIndex = idx
        } else if !destination.notebook.sections.isEmpty {
            sectionIndex = 0
        } else {
            destination.notebook.sections.append(Section(name: "Imported Pages", pageIDs: []))
            sectionIndex = 0
        }
        destination.notebook.pages[cloned.id] = cloned
        destination.notebook.sections[sectionIndex].pageIDs.append(cloned.id)

        if let srcHeaders = try? PageHeaderMetadata.read(source.ancillary[PageHeaderMetadata.fileName]) {
            let sub = srcHeaders.text(for: pageID)
            if !sub.isEmpty {
                var dstHeaders = (try? PageHeaderMetadata.read(destination.ancillary[PageHeaderMetadata.fileName])) ?? PageHeaderMetadata()
                dstHeaders.set(sub, for: cloned.id)
                destination.ancillary[PageHeaderMetadata.fileName] = try dstHeaders.storedFile()
            }
        }
        try destination.validate()
        return cloned
    }

    @discardableResult
    static func copyPageToNotebookFile(
        pageID: UUID,
        from source: NotebookDocument,
        destinationURL: URL,
        targetSectionID: UUID? = nil
    ) throws -> Page {
        let scoped = destinationURL.startAccessingSecurityScopedResource()
        defer { if scoped { destinationURL.stopAccessingSecurityScopedResource() } }
        let wrapper = try FileWrapper(url: destinationURL, options: .immediate)
        var destDoc = try NotebookDocument.read(wrapper)
        let copied = try copyPage(pageID, from: source, into: &destDoc, targetSectionID: targetSectionID)
        let updatedPackage = try destDoc.package()
        try updatedPackage.write(to: destinationURL, options: .atomic, originalContentsURL: destinationURL)
        return copied
    }
}
