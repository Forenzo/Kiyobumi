import Foundation
import SwiftUI
import AppKit

struct NotebookBackupSnapshot: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var format = "org.kiyobumi.backup"
    var version = 1
    var notebookID: UUID
    var notebookName: String
    var createdAt = Date()
    var reason: String
    var sections: [Section]
    var pages: [UUID: Page]
    var subheaders: [String: String] = [:]
}

struct NotebookBackupSummary: Identifiable, Equatable, Sendable {
    let id: UUID
    let url: URL
    let notebookName: String
    let createdAt: Date
    let reason: String
    let pageCount: Int
    let sectionCount: Int
}

struct PageHistoryVersion: Identifiable, Equatable, Sendable {
    let id: UUID
    let snapshotID: UUID
    let createdAt: Date
    let reason: String
    let page: Page
    let subheader: String
}

/// Manages automatic local notebook backups and per-page revision history in
/// ~/Library/Application Support/Kiyobumi/Backups/<notebook-id>/.
final class NotebookBackupManager: @unchecked Sendable {
    static let shared = NotebookBackupManager()
    static let maxSnapshotsPerNotebook = 20
    static let autoBackupInterval: TimeInterval = 300 // 5 minutes between automatic snapshots

    let rootDirectory: URL
    private let lock = NSLock()
    private var lastAutoBackup: [UUID: Date] = [:]

    init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = appSupport.appendingPathComponent("Kiyobumi/Backups", isDirectory: true)
        }
    }

    func directory(for notebookID: UUID) -> URL {
        rootDirectory.appendingPathComponent(notebookID.uuidString.lowercased(), isDirectory: true)
    }

    func shouldCreateAutomaticBackup(for notebookID: UUID, now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let last = lastAutoBackup[notebookID] else { return true }
        return now.timeIntervalSince(last) >= Self.autoBackupInterval
    }

    @discardableResult
    func createBackup(
        notebook: Notebook,
        subheaders: [String: String],
        reason: String = "Manual backup",
        now: Date = Date()
    ) throws -> NotebookBackupSummary {
        let dir = directory(for: notebook.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let snapshot = NotebookBackupSnapshot(
            id: UUID(),
            notebookID: notebook.id,
            notebookName: notebook.name,
            createdAt: now,
            reason: reason,
            sections: notebook.sections,
            pages: notebook.pages,
            subheaders: subheaders
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(snapshot)

        let stamp = Int64(now.timeIntervalSince1970 * 1000)
        let filename = "backup-\(stamp)-\(snapshot.id.uuidString.lowercased()).json"
        let destination = dir.appendingPathComponent(filename)
        try data.write(to: destination, options: .atomic)

        lock.lock()
        lastAutoBackup[notebook.id] = now
        lock.unlock()

        pruneOldBackups(for: notebook.id)
        return NotebookBackupSummary(
            id: snapshot.id,
            url: destination,
            notebookName: snapshot.notebookName,
            createdAt: snapshot.createdAt,
            reason: snapshot.reason,
            pageCount: snapshot.pages.count,
            sectionCount: snapshot.sections.count
        )
    }

    func createAutomaticBackupIfDue(notebook: Notebook, subheaders: [String: String]) {
        guard shouldCreateAutomaticBackup(for: notebook.id) else { return }
        let manager = self
        Task.detached(priority: .utility) {
            _ = try? manager.createBackup(notebook: notebook, subheaders: subheaders, reason: "Automatic backup")
        }
    }

    func listBackups(for notebookID: UUID) -> [NotebookBackupSummary] {
        loadSnapshots(for: notebookID).map { pair in
            NotebookBackupSummary(
                id: pair.snapshot.id,
                url: pair.url,
                notebookName: pair.snapshot.notebookName,
                createdAt: pair.snapshot.createdAt,
                reason: pair.snapshot.reason,
                pageCount: pair.snapshot.pages.count,
                sectionCount: pair.snapshot.sections.count
            )
        }
    }

    func pageHistory(for pageID: UUID, notebookID: UUID) -> [PageHistoryVersion] {
        var versions: [PageHistoryVersion] = []
        let key = pageID.uuidString.lowercased()
        for entry in loadSnapshots(for: notebookID) {
            guard let page = entry.snapshot.pages[pageID] else { continue }
            let sub = entry.snapshot.subheaders[key] ?? ""
            // Skip duplicate consecutive snapshots where the page didn't change.
            if let last = versions.last,
               last.page.title == page.title &&
               last.page.elements == page.elements &&
               last.page.background == page.background &&
               last.page.paperDesign == page.paperDesign &&
               last.subheader == sub {
                continue
            }
            versions.append(PageHistoryVersion(
                id: UUID(),
                snapshotID: entry.snapshot.id,
                createdAt: entry.snapshot.createdAt,
                reason: entry.snapshot.reason,
                page: page,
                subheader: sub
            ))
        }
        return versions
    }

    func loadSnapshot(at url: URL) throws -> NotebookBackupSnapshot {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(NotebookBackupSnapshot.self, from: data)
        guard snapshot.format == "org.kiyobumi.backup", snapshot.version == 1 else {
            throw NotebookFailure.invalid("Unsupported backup snapshot format.")
        }
        return snapshot
    }

    func deleteBackup(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private func loadSnapshots(for notebookID: UUID) -> [(url: URL, snapshot: NotebookBackupSnapshot)] {
        let dir = directory(for: notebookID)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let jsonFiles = urls.filter { $0.pathExtension.lowercased() == "json" }
        var loaded: [(URL, NotebookBackupSnapshot)] = []
        for url in jsonFiles {
            if let snap = try? loadSnapshot(at: url) {
                loaded.append((url, snap))
            }
        }
        return loaded.sorted { $0.1.createdAt > $1.1.createdAt }
    }

    private func pruneOldBackups(for notebookID: UUID) {
        let snapshots = loadSnapshots(for: notebookID)
        guard snapshots.count > Self.maxSnapshotsPerNotebook else { return }
        for item in snapshots.dropFirst(Self.maxSnapshotsPerNotebook) {
            try? FileManager.default.removeItem(at: item.url)
        }
    }
}

// MARK: - Phase 4 Organization UI Sheets

@MainActor
struct TrashBrowserSheet: View {
    @Environment(\.dismiss) private var dismiss
    let trash: NotebookTrashMetadata
    let onRestorePage: (UUID) -> Void
    let onRestoreSection: (UUID) -> Void
    let onDeletePagePermanently: (UUID) -> Void
    let onDeleteSectionPermanently: (UUID) -> Void
    let onEmptyTrash: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Recently Deleted").font(.title2)
                Spacer()
                if !trash.isEmpty {
                    Button("Empty Trash", role: .destructive) { onEmptyTrash() }
                }
            }
            if trash.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "trash").font(.system(size: 32)).foregroundStyle(.secondary)
                    Text("No deleted pages or sections").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                List {
                    if !trash.deletedPages.isEmpty {
                        SwiftUI.Section("Deleted Pages") {
                            ForEach(trash.deletedPages) { item in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.page.displayTitle).font(.headline)
                                        Text("From \(item.originalSectionName) · \(item.deletedAt.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("Restore") { onRestorePage(item.id) }
                                    Button("Delete", role: .destructive) { onDeletePagePermanently(item.id) }
                                }
                            }
                        }
                    }
                    if !trash.deletedSections.isEmpty {
                        SwiftUI.Section("Deleted Sections") {
                            ForEach(trash.deletedSections) { item in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.section.name).font(.headline)
                                        Text("\(item.pages.count) pages · \(item.deletedAt.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("Restore") { onRestoreSection(item.id) }
                                    Button("Delete", role: .destructive) { onDeleteSectionPermanently(item.id) }
                                }
                            }
                        }
                    }
                }
                .frame(height: 300)
            }
            HStack {
                Text("Restoring a page puts it back in its original section with its content intact.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 540)
    }
}

@MainActor
struct BackupsAndHistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    let notebook: Notebook
    let subheaders: [String: String]
    let selectedPageID: UUID?
    let onRestorePageVersion: (Page, String, Bool) -> Void // page, subheader, asCopy
    @KiyobumiState private var tab = 0
    @KiyobumiState private var backups: [NotebookBackupSummary] = []
    @KiyobumiState private var pageVersions: [PageHistoryVersion] = []
    @KiyobumiState private var statusMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Backups & Page History").font(.title2)
                Spacer()
                Button("Back Up Now") {
                    do {
                        _ = try NotebookBackupManager.shared.createBackup(notebook: notebook, subheaders: subheaders, reason: "Manual backup")
                        statusMessage = "Local backup saved."
                        reload()
                    } catch {
                        statusMessage = error.localizedDescription
                    }
                }
                Button("Open Folder") {
                    let dir = NotebookBackupManager.shared.directory(for: notebook.id)
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting([dir])
                }
            }

            Picker("View", selection: $tab) {
                Text("Current Page History").tag(0)
                Text("Notebook Backups (\(backups.count))").tag(1)
            }.pickerStyle(.segmented)

            if tab == 0 {
                if let pid = selectedPageID, let current = notebook.pages[pid] {
                    Text("Page: \(current.displayTitle)").font(.callout).foregroundStyle(.secondary)
                    if pageVersions.isEmpty {
                        Text("No saved revisions for this page yet. Create a backup or wait for automatic backups as you edit.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 220)
                    } else {
                        List(pageVersions) { version in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(version.createdAt.formatted(date: .abbreviated, time: .standard)).font(.headline)
                                    Text("\(version.reason) · \(version.page.displayTitle) · \(PageWordCount.count(PageWordCount.text(page: version.page, subtitle: version.subheader))) words")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Restore Copy") {
                                    onRestorePageVersion(version.page, version.subheader, true)
                                    dismiss()
                                }
                                Button("Restore") {
                                    onRestorePageVersion(version.page, version.subheader, false)
                                    dismiss()
                                }
                            }
                        }
                        .frame(height: 260)
                    }
                } else {
                    Text("Select a page to view its revision history.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 220)
                }
            } else {
                if backups.isEmpty {
                    Text("No local backups saved yet for this notebook.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    List(backups) { backup in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(backup.createdAt.formatted(date: .abbreviated, time: .standard)).font(.headline)
                                Text("\(backup.reason) · \(backup.sectionCount) sections · \(backup.pageCount) pages")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Delete", role: .destructive) {
                                NotebookBackupManager.shared.deleteBackup(at: backup.url)
                                reload()
                            }
                        }
                    }
                    .frame(height: 260)
                }
            }

            HStack {
                if let statusMessage {
                    Text(statusMessage).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 580)
        .onAppear(perform: reload)
    }

    private func reload() {
        backups = NotebookBackupManager.shared.listBackups(for: notebook.id)
        if let pid = selectedPageID {
            pageVersions = NotebookBackupManager.shared.pageHistory(for: pid, notebookID: notebook.id)
        } else {
            pageVersions = []
        }
    }
}

@MainActor
struct TransferPageSheet: View {
    @Environment(\.dismiss) private var dismiss
    let pageTitle: String
    let moveMode: Bool
    let currentURL: URL?
    let entries: [NotebookCollectionEntry]
    let onTransfer: (URL) -> Void

    private var otherEntries: [NotebookCollectionEntry] {
        let currentPath = currentURL?.standardizedFileURL.path
        return entries.filter { $0.path != currentPath }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(moveMode ? "Move Page to Another Notebook" : "Copy Page to Another Notebook").font(.title3)
            Text("Page: \(pageTitle)").foregroundStyle(.secondary)

            if otherEntries.isEmpty {
                Text("No other notebooks in your collection yet. Choose an .onbook file below.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                List(otherEntries) { entry in
                    Button {
                        onTransfer(URL(fileURLWithPath: entry.path))
                        dismiss()
                    } label: {
                        HStack {
                            NotebookCover(color: entry.color, active: false)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name).foregroundStyle(.primary)
                                Text(entry.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(height: 200)
            }

            HStack {
                Button("Choose Notebook File…") {
                    let panel = NSOpenPanel()
                    panel.title = moveMode ? "Move Page to Notebook" : "Copy Page to Notebook"
                    panel.allowedContentTypes = [.openNotebook]
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.treatsFilePackagesAsDirectories = false
                    if panel.runModal() == .OK, let url = panel.url {
                        onTransfer(url)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 480)
    }
}
