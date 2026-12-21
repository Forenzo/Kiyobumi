import XCTest
import Foundation
@testable import OpenNotebook

final class NotebookOrganizationTests: XCTestCase {
    func testSectionGroupsFavoritesAndSortingRoundTrip() throws {
        var org = NotebookOrganizationMetadata()
        let s1 = UUID(), s2 = UUID()
        let pA = Page(title: "Zebra", createdAt: Date(timeIntervalSince1970: 1000), modifiedAt: Date(timeIntervalSince1970: 2000))
        let pB = Page(title: "Alpha", createdAt: Date(timeIntervalSince1970: 3000), modifiedAt: Date(timeIntervalSince1970: 1500))
        let pC = Page(title: "Middle", createdAt: Date(timeIntervalSince1970: 2000), modifiedAt: Date(timeIntervalSince1970: 4000))
        let section = Section(id: s1, name: "Notes", pageIDs: [pA.id, pB.id, pC.id])
        let pages = [pA.id: pA, pB.id: pB, pC.id: pC]

        let group = org.createGroup(name: "Projects", sectionIDs: [s1])
        org.assignSection(s2, toGroup: group.id)
        XCTAssertEqual(org.groupID(for: s1), group.id)
        XCTAssertEqual(org.groupID(for: s2), group.id)
        org.toggleGroupCollapsed(group.id)
        XCTAssertEqual(org.sectionGroups.first?.isCollapsed, true)
        org.renameGroup(group.id, to: "Work")
        XCTAssertEqual(org.sectionGroups.first?.name, "Work")

        org.toggleFavorite(pB.id)
        XCTAssertTrue(org.isFavorite(pB.id))
        XCTAssertFalse(org.isFavorite(pA.id))

        org.setSortOrder(.titleAscending, for: s1)
        XCTAssertEqual(org.orderedPageIDs(in: section, pages: pages), [pB.id, pC.id, pA.id])
        org.setSortOrder(.titleDescending, for: s1)
        XCTAssertEqual(org.orderedPageIDs(in: section, pages: pages), [pA.id, pC.id, pB.id])
        org.setSortOrder(.modifiedNewest, for: s1)
        XCTAssertEqual(org.orderedPageIDs(in: section, pages: pages), [pC.id, pA.id, pB.id])
        org.setSortOrder(.createdNewest, for: s1)
        XCTAssertEqual(org.orderedPageIDs(in: section, pages: pages), [pB.id, pC.id, pA.id])

        // Ancillary file round-trip inside NotebookDocument.
        var doc = NotebookDocument(notebook: Notebook(name: "Org", sections: [section, Section(id: s2, name: "Second")], pages: pages))
        doc.ancillary[NotebookOrganizationMetadata.fileName] = try org.storedFile()
        let reopened = try NotebookDocument.read(doc.package())
        let restored = try NotebookOrganizationMetadata.read(reopened.ancillary[NotebookOrganizationMetadata.fileName])
        XCTAssertEqual(restored, org)

        // Deleting group keeps sections intact.
        org.deleteGroup(group.id)
        XCTAssertTrue(org.sectionGroups.isEmpty)
        XCTAssertNil(org.groupID(for: s1))
    }

    func testSectionDuplicationAndSoftDeleteRestoreTrash() throws {
        let p1 = Page(title: "First", elements: [PageElement(frame: Frame(x: 10, y: 10, width: 100, height: 40), content: .richText(RichTextContent(text: "Hello")))])
        let p2 = Page(title: "Second")
        let s1 = Section(name: "Main", colorHex: "#3B82F6", pageIDs: [p1.id, p2.id])
        var notebook = Notebook(name: "Test", sections: [s1], pages: [p1.id: p1, p2.id: p2])
        var headers = PageHeaderMetadata()
        headers.set("Sub 1", for: p1.id)
        var trash = NotebookTrashMetadata()

        // Duplicate section clones pages with fresh IDs and subheaders.
        let dup = try XCTUnwrap(NotebookOrganizationOperations.duplicateSection(s1.id, in: &notebook, headers: &headers))
        XCTAssertEqual(dup.name, "Main (copy)")
        XCTAssertEqual(dup.pageIDs.count, 2)
        XCTAssertNotEqual(dup.pageIDs[0], p1.id)
        XCTAssertEqual(headers.text(for: dup.pageIDs[0]), "Sub 1")

        // Soft-delete a page and restore it.
        XCTAssertTrue(NotebookOrganizationOperations.softDeletePage(p1.id, from: s1.id, in: &notebook, headers: &headers, trash: &trash))
        XCTAssertNil(notebook.pages[p1.id])
        XCTAssertEqual(trash.deletedPages.count, 1)
        XCTAssertEqual(headers.text(for: p1.id), "")

        let trashItemID = try XCTUnwrap(trash.deletedPages.first?.id)
        let restoredPage = try XCTUnwrap(NotebookOrganizationOperations.restorePage(trashItemID, into: &notebook, headers: &headers, trash: &trash))
        XCTAssertEqual(restoredPage.sectionID, s1.id)
        XCTAssertEqual(restoredPage.pageID, p1.id)
        XCTAssertNotNil(notebook.pages[p1.id])
        XCTAssertEqual(headers.text(for: p1.id), "Sub 1")
        XCTAssertTrue(trash.deletedPages.isEmpty)

        // Soft-delete an entire section, round-trip trash file, and restore it.
        XCTAssertTrue(NotebookOrganizationOperations.softDeleteSection(dup.id, in: &notebook, headers: &headers, trash: &trash))
        XCTAssertEqual(notebook.sections.count, 1)
        XCTAssertEqual(trash.deletedSections.count, 1)

        let trashFile = try trash.storedFile()
        var restoredTrash = try NotebookTrashMetadata.read(trashFile)
        XCTAssertEqual(restoredTrash.deletedSections.count, 1)

        let secTrashID = try XCTUnwrap(restoredTrash.deletedSections.first?.id)
        let restoredSection = try XCTUnwrap(NotebookOrganizationOperations.restoreSection(secTrashID, into: &notebook, headers: &headers, trash: &restoredTrash))
        XCTAssertEqual(restoredSection.name, "Main (copy)")
        XCTAssertEqual(restoredSection.pageIDs.count, 2)
        XCTAssertEqual(notebook.sections.count, 2)
        XCTAssertTrue(restoredTrash.isEmpty)
    }

    func testCopyPageBetweenNotebooksCopiesMediaAndHandlesCollisions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kiyobumi-xfer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        var src = NotebookDocument()
        let srcPageID = try XCTUnwrap(src.notebook.pages.keys.first)
        src.notebook.pages[srcPageID]?.title = "Shared Notes"
        let srcImageBytes = Data([1, 2, 3, 4, 5])
        src.media["shared.png"] = .data(srcImageBytes)
        src.notebook.pages[srcPageID]?.elements.append(
            PageElement(frame: Frame(x: 20, y: 20, width: 200, height: 100), content: .image(mediaName: "shared.png"))
        )
        var srcHeaders = PageHeaderMetadata()
        srcHeaders.set("Subtitle preserved", for: srcPageID)
        src.ancillary[PageHeaderMetadata.fileName] = try srcHeaders.storedFile()

        // Destination already has a DIFFERENT file named "shared.png" to test collision remapping.
        var dst = NotebookDocument()
        dst.notebook.name = "Destination"
        dst.media["shared.png"] = .data(Data([9, 9, 9]))
        let dstURL = dir.appendingPathComponent("Destination.onbook")
        try dst.package().write(to: dstURL, options: .atomic, originalContentsURL: nil)

        let copied = try NotebookOrganizationOperations.copyPageToNotebookFile(
            pageID: srcPageID,
            from: src,
            destinationURL: dstURL
        )
        XCTAssertNotEqual(copied.id, srcPageID)

        let reloaded = try NotebookDocument.read(FileWrapper(url: dstURL, options: .immediate))
        let reloadedPage = try XCTUnwrap(reloaded.notebook.pages[copied.id])
        XCTAssertEqual(reloadedPage.title, "Shared Notes")
        // Original destination "shared.png" must remain untouched.
        XCTAssertEqual(reloaded.media["shared.png"]?.regularFileContents, Data([9, 9, 9]))
        // Copied page's image must point to a remapped media entry with source bytes.
        let imageMediaName = reloadedPage.elements.compactMap { el -> String? in
            if case .image(let name) = el.content { return name }
            return nil
        }.first
        let mappedName = try XCTUnwrap(imageMediaName)
        XCTAssertNotEqual(mappedName, "shared.png")
        XCTAssertEqual(reloaded.media[mappedName]?.regularFileContents, srcImageBytes)

        let dstHeaders = try PageHeaderMetadata.read(reloaded.ancillary[PageHeaderMetadata.fileName])
        XCTAssertEqual(dstHeaders.text(for: copied.id), "Subtitle preserved")
    }

    func testLocalBackupsPageHistoryDeduplicationAndRetention() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kiyobumi-backups-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let manager = NotebookBackupManager(rootDirectory: dir)
        var doc = NotebookDocument()
        let pageID = try XCTUnwrap(doc.notebook.pages.keys.first)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertTrue(manager.shouldCreateAutomaticBackup(for: doc.notebook.id, now: t0))
        _ = try manager.createBackup(notebook: doc.notebook, subheaders: [:], reason: "Initial", now: t0)
        XCTAssertFalse(manager.shouldCreateAutomaticBackup(for: doc.notebook.id, now: t0.addingTimeInterval(60)))
        XCTAssertTrue(manager.shouldCreateAutomaticBackup(for: doc.notebook.id, now: t0.addingTimeInterval(301)))

        // Save an identical backup (should be deduplicated in pageHistory).
        _ = try manager.createBackup(notebook: doc.notebook, subheaders: [:], reason: "Duplicate", now: t0.addingTimeInterval(10))
        // Modify page and save a new version.
        doc.notebook.pages[pageID]?.title = "Version Two"
        _ = try manager.createBackup(notebook: doc.notebook, subheaders: [pageID.uuidString.lowercased(): "V2 sub"], reason: "After edit", now: t0.addingTimeInterval(20))

        let history = manager.pageHistory(for: pageID, notebookID: doc.notebook.id)
        XCTAssertEqual(history.count, 2)
        XCTAssertEqual(history[0].page.title, "Version Two")
        XCTAssertEqual(history[0].subheader, "V2 sub")
        XCTAssertEqual(history[1].page.title, "Welcome")

        // Verify retention pruning keeps at most maxSnapshotsPerNotebook snapshots.
        for i in 1...25 {
            _ = try manager.createBackup(
                notebook: doc.notebook,
                subheaders: [:],
                reason: "Snap \(i)",
                now: t0.addingTimeInterval(Double(100 + i))
            )
        }
        let backups = manager.listBackups(for: doc.notebook.id)
        XCTAssertEqual(backups.count, NotebookBackupManager.maxSnapshotsPerNotebook)
    }
}
