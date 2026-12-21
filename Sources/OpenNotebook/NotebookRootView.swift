import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
struct NotebookRootView: View {
    @ObservedObject private var appearance = AppearancePreferences.shared
    @Environment(\.colorScheme) private var colorScheme
    @Binding var notebook: Notebook
    @Binding var media: [String: StoredFile]
    @Binding var ancillary: [String: StoredFile]
    var fileURL: URL? = nil
    @KiyobumiState private var importingOne = false
    @KiyobumiState private var importBusy = false
    @KiyobumiState private var importError: ImportProblem?
    @KiyobumiState private var importReport: OneNoteImportReport?
    @KiyobumiState private var showingReport = false
    @KiyobumiState private var selectedSectionID: UUID?
    @KiyobumiState private var selectedPageID: UUID?
    @KiyobumiState private var query = ""
    @KiyobumiState private var showingFavoritesOnly = false
    @KiyobumiState private var renamingSection: UUID?
    @KiyobumiState private var sectionName = ""
    @KiyobumiState private var showingRename = false
    @KiyobumiState private var showingGroupEditor = false
    @KiyobumiState private var editingGroupID: UUID?
    @KiyobumiState private var groupNameInput = ""
    @KiyobumiState private var showingTrash = false
    @KiyobumiState private var showingBackups = false
    @KiyobumiState private var transferTarget: TransferRequest?
    @KiyobumiState private var headerError: String?
    @KiyobumiState private var pageColumnWidth: CGFloat = 180
    @KiyobumiState private var cachedHeaders = PageHeaderMetadata()
    @KiyobumiState private var cachedOrg = NotebookOrganizationMetadata()
    @KiyobumiState private var cachedTrash = NotebookTrashMetadata()
    @KiyobumiState private var cachedSearchResults: [SearchResult] = []

    private struct TransferRequest: Identifiable {
        let id = UUID()
        let pageID: UUID
        let pageTitle: String
        let moveMode: Bool
    }

    private var selectedSubtitle: String {
        guard let id = selectedPageID else { return "" }
        return cachedHeaders.text(for: id)
    }

    var body: some View {
        NavigationSplitView {
            sectionSidebar
                .background(sidebarBackground(pages: false))
                .accentColor(sidebarAccent)
                .tint(sidebarAccent)
                .navigationSplitViewColumnWidth(min: 170, ideal: 205, max: 320)
        } content: {
            pageList
                .background(sidebarBackground(pages: true))
                .accentColor(sidebarAccent)
                .tint(sidebarAccent)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: PageColumnWidthKey.self, value: geometry.size.width)
                })
                .navigationSplitViewColumnWidth(min: 180, ideal: 180, max: 360)
        } detail: { detail }
        .frame(minWidth: 820, minHeight: 520)
        .navigationTitle("")
        .withoutNotebookWindowTitle()
        .toolbarBackground(appearance.theme == .classic ? Color(nsColor: .windowBackgroundColor) :
            Color(hex: appearance.theme.sidebarHex(dark: colorScheme == .dark, pages: true)), for: .windowToolbar)
        .toolbarBackground(appearance.theme == .classic ? .automatic : .visible, for: .windowToolbar)
        .onPreferenceChange(PageColumnWidthKey.self) { width in
            if width > 0 { pageColumnWidth = width }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                PageWordCountView(page: selectedPageID.flatMap { notebook.pages[$0] },
                                  subtitle: selectedSubtitle)
                    .frame(width: max(100, pageColumnWidth - 20), alignment: .center)
            }
        }
        .fileImporter(isPresented: $importingOne, allowedContentTypes: [.data]) { result in
            switch result {
            case .failure(let error): importError = ImportProblem(error)
            case .success(let url):
                importBusy = true
                Task { @MainActor in
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() }; importBusy = false }
                    do { try merge(try await OneNoteImporter.load(url)) }
                    catch { importError = ImportProblem(error) }
                }
            }
        }
        .sheet(item: $importError) { problem in
            ImportErrorSheet(problem: problem) { importError = nil }
        }
        .background(InitialNotebookWindowSize().frame(width: 0, height: 0))
        .alert("Notebook notice", isPresented: Binding(
            get: { headerError != nil }, set: { if !$0 { headerError = nil } }
        )) { Button("OK") { headerError = nil } } message: { Text(headerError ?? "") }
        .sheet(isPresented: $showingReport) {
            VStack(alignment: .leading, spacing: 14) {
                Text("OneNote import complete").font(.title2)
                if let report = importReport {
                    Text("\(report.pages) pages · \(report.sections) sections · \(report.attachments) attachments")
                    Text("Review these conversion notes before relying on the imported copy.").foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(report.warnings.enumerated()), id: \.offset) { entry in
                                Text("• " + entry.element).textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("The report is saved inside your notebook. Keep your original OneNote files.").font(.caption)
                }
                HStack { Spacer(); Button("Done") { showingReport = false }.keyboardShortcut(.defaultAction) }
            }.padding(24).frame(width: 580, height: 410)
        }
        .sheet(isPresented: $showingRename) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Rename section").font(.headline)
                TextField("Section name", text: $sectionName)
                HStack {
                    Button("Cancel") { showingRename = false }; Spacer()
                    Button("Rename") {
                        if let i = notebook.sections.firstIndex(where: { $0.id == renamingSection }) { notebook.sections[i].name = sectionName }
                        showingRename = false
                    }.disabled(sectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width: 360)
        }
        .sheet(isPresented: $showingGroupEditor) {
            VStack(alignment: .leading, spacing: 16) {
                Text(editingGroupID == nil ? "New Section Group" : "Rename Section Group").font(.headline)
                TextField("Group name", text: $groupNameInput)
                HStack {
                    Button("Cancel") { showingGroupEditor = false }; Spacer()
                    Button(editingGroupID == nil ? "Create" : "Save") {
                        updateOrganization { org in
                            if let gid = editingGroupID {
                                org.renameGroup(gid, to: groupNameInput)
                            } else {
                                _ = org.createGroup(name: groupNameInput)
                            }
                        }
                        showingGroupEditor = false
                    }.disabled(groupNameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width: 360)
        }
        .sheet(isPresented: $showingTrash) {
            TrashBrowserSheet(
                trash: cachedTrash,
                onRestorePage: restoreDeletedPage,
                onRestoreSection: restoreDeletedSection,
                onDeletePagePermanently: permanentlyDeletePage,
                onDeleteSectionPermanently: permanentlyDeleteSection,
                onEmptyTrash: emptyTrash
            )
        }
        .sheet(isPresented: $showingBackups) {
            BackupsAndHistorySheet(
                notebook: notebook,
                subheaders: cachedHeaders.subheaders,
                selectedPageID: selectedPageID,
                onRestorePageVersion: restorePageRevision
            )
        }
        .sheet(item: $transferTarget) { req in
            TransferPageSheet(
                pageTitle: req.pageTitle,
                moveMode: req.moveMode,
                currentURL: fileURL,
                entries: NotebookCollection.shared.entries
            ) { destinationURL in
                transferPage(req, to: destinationURL)
            }
        }
        .onAppear {
            selectInitial()
            refreshAncillaryCaches()
        }
        .onReceive(NotificationCenter.default.publisher(for: .kiyobumiOpenPageLink)) { note in
            guard let targetID = note.object as? UUID,
                  let section = notebook.sections.first(where: { $0.pageIDs.contains(targetID) }) else { return }
            query = ""
            showingFavoritesOnly = false
            selectedSectionID = section.id
            selectedPageID = targetID
        }
        .onChange(of: selectedSectionID) { _ in selectFirstPage() }
        .onChange(of: ancillary[PageHeaderMetadata.fileName]) { _ in refreshAncillaryCaches() }
        .onChange(of: ancillary[NotebookOrganizationMetadata.fileName]) { _ in refreshAncillaryCaches() }
        .onChange(of: ancillary[NotebookTrashMetadata.fileName]) { _ in refreshAncillaryCaches() }
        .task(id: SearchTrigger(query: query, pageCount: notebook.pages.count, sectionCount: notebook.sections.count, headerCount: cachedHeaders.subheaders.count)) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                cachedSearchResults = []
                return
            }
            do { try await Task.sleep(nanoseconds: 120_000_000) }
            catch { return }
            let notebookSnapshot = notebook
            let headersSnapshot = cachedHeaders
            let matches = await Task.detached(priority: .userInitiated) { () -> [SearchResult] in
                var results: [SearchResult] = []
                for section in notebookSnapshot.sections {
                    for id in section.pageIDs {
                        if Task.isCancelled { return [] }
                        guard let page = notebookSnapshot.pages[id] else { continue }
                        let sub = headersSnapshot.text(for: id)
                        if page.title.localizedCaseInsensitiveContains(trimmed)
                            || (!sub.isEmpty && sub.localizedCaseInsensitiveContains(trimmed))
                            || page.searchableText.localizedCaseInsensitiveContains(trimmed) {
                            results.append(SearchResult(section: section, page: page))
                        }
                    }
                }
                return results
            }.value
            if !Task.isCancelled {
                cachedSearchResults = matches
            }
        }
    }

    private func refreshAncillaryCaches() {
        cachedHeaders = (try? PageHeaderMetadata.read(ancillary[PageHeaderMetadata.fileName])) ?? PageHeaderMetadata()
        cachedOrg = (try? NotebookOrganizationMetadata.read(ancillary[NotebookOrganizationMetadata.fileName])) ?? NotebookOrganizationMetadata()
        cachedTrash = (try? NotebookTrashMetadata.read(ancillary[NotebookTrashMetadata.fileName])) ?? NotebookTrashMetadata()
    }

    private struct SearchTrigger: Equatable {
        let query: String
        let pageCount: Int
        let sectionCount: Int
        let headerCount: Int
    }

    private var sidebarAccent: Color {
        appearance.theme == .classic ? .accentColor : Color(hex: colorScheme == .dark ? appearance.theme.highlightHex : appearance.theme.selectionHex)
    }
    private func sidebarBackground(pages: Bool) -> Color {
        appearance.theme == .classic ? .clear :
            Color(hex: appearance.theme.sidebarHex(dark: colorScheme == .dark, pages: pages))
    }

    private var ungroupedSections: [Section] {
        let grouped = Set(cachedOrg.sectionGroups.flatMap(\.sectionIDs))
        return notebook.sections.filter { !grouped.contains($0.id) }
    }

    private var sectionSidebar: some View {
        VStack(spacing: 8) {
            RetroThemeRibbon()
            NotebookNameField(name: $notebook.name).padding(.horizontal, 10)
            NotebookCollectionList(currentURL: fileURL)
            Divider()
            TextField("Search this notebook", text: $query).textFieldStyle(.roundedBorder).padding(.horizontal, 10)

            List(selection: $selectedSectionID) {
                ForEach(ungroupedSections) { section in
                    sectionRow(section, indented: false)
                }
                ForEach(cachedOrg.sectionGroups) { group in
                    HStack(spacing: 6) {
                        Button {
                            updateOrganization { $0.toggleGroupCollapsed(group.id) }
                        } label: {
                            Image(systemName: group.isCollapsed ? "chevron.right" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 12)
                        }
                        .buttonStyle(.plain)
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text(group.name).font(.callout.weight(.semibold)).lineLimit(1)
                        Spacer()
                    }
                    .listRowBackground(appearance.theme == .classic ? nil : Color.clear)
                    .contextMenu {
                        Button("Rename Group…") {
                            editingGroupID = group.id
                            groupNameInput = group.name
                            showingGroupEditor = true
                        }
                        Button("Add Section to Group") {
                            let section = Section(name: "Section \(notebook.sections.count + 1)",
                                                  colorHex: SectionTabColor.nextColor(in: notebook.sections))
                            notebook.sections.append(section)
                            updateOrganization { $0.assignSection(section.id, toGroup: group.id) }
                            selectedSectionID = section.id
                        }
                        Divider()
                        Button("Ungroup & Delete Group", role: .destructive) {
                            updateOrganization { $0.deleteGroup(group.id) }
                        }
                    }
                    if !group.isCollapsed {
                        let memberSections = group.sectionIDs.compactMap { sid in
                            notebook.sections.first(where: { $0.id == sid })
                        }
                        ForEach(memberSections) { section in
                            sectionRow(section, indented: true)
                        }
                    }
                }
            }.listStyle(.sidebar)
                .scrollContentBackground(appearance.theme == .classic ? .automatic : .hidden)

            HStack(spacing: 6) {
                Button(action: addSection) { Label("Section", systemImage: "plus") }
                Spacer()
                if importBusy { ProgressView().controlSize(.small) }
                Menu {
                    Button {
                        showingFavoritesOnly.toggle()
                        if showingFavoritesOnly { query = "" }
                    } label: {
                        let label = "Favorites (\(favoriteSearchResults.count))"
                        Label(showingFavoritesOnly ? "✓ \(label)" : label,
                              systemImage: showingFavoritesOnly ? "star.fill" : "star")
                    }
                    Button {
                        editingGroupID = nil
                        groupNameInput = "Section Group"
                        showingGroupEditor = true
                    } label: {
                        Label("New Section Group…", systemImage: "folder.badge.plus")
                    }
                    if let section = selectedSection {
                        let currentSort = cachedOrg.sortOrder(for: section.id)
                        Menu("Sort Pages") {
                            ForEach(PageSortOrder.allCases, id: \.self) { order in
                                Button(order == currentSort ? "✓ \(order.displayName)" : order.displayName) {
                                    updateOrganization { $0.setSortOrder(order, for: section.id) }
                                }
                            }
                        }
                    }
                    Divider()
                    Button { showingBackups = true } label: {
                        Label("Backups & Page History…", systemImage: "clock.arrow.circlepath")
                    }
                    Button { showingTrash = true } label: {
                        let title = cachedTrash.isEmpty ? "Recently Deleted" : "Recently Deleted (\(cachedTrash.totalCount))"
                        Label(title, systemImage: cachedTrash.isEmpty ? "trash" : "trash.fill")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13))
                        .foregroundStyle(showingFavoritesOnly ? Color.orange : Color.secondary)
                        .frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help("Notebook organization, favorites, backups and recently deleted")
                .accessibilityLabel("Notebook organization options")
            }
            .padding(10)
        }.padding(.top, 8)
    }

    @ViewBuilder
    private func sectionRow(_ section: Section, indented: Bool) -> some View {
        HStack {
            Circle().fill(Color(hex: section.colorHex)).frame(width: 9, height: 9)
            Text(section.name).lineLimit(2)
        }
        .padding(.leading, indented ? 16 : 0)
        .listRowBackground(appearance.theme == .classic ? nil : Color.clear)
        .tag(section.id)
        .contextMenu {
            Button("Rename…") { renameSection(section.id) }
            Button("Duplicate Section") { duplicateSection(section.id) }
            Menu("Section color") {
                ForEach(SectionTabColor.palette) { choice in
                    Button(choice.name) { setSectionColor(section.id, choice.hex) }
                }
            }
            Menu("Sort Pages") {
                let currentSort = cachedOrg.sortOrder(for: section.id)
                ForEach(PageSortOrder.allCases, id: \.self) { order in
                    Button(order == currentSort ? "✓ \(order.displayName)" : order.displayName) {
                        updateOrganization { $0.setSortOrder(order, for: section.id) }
                    }
                }
            }
            Menu("Section Group") {
                Button("Top Level (Ungrouped)") {
                    updateOrganization { $0.assignSection(section.id, toGroup: nil) }
                }
                if !cachedOrg.sectionGroups.isEmpty {
                    Divider()
                    ForEach(cachedOrg.sectionGroups) { group in
                        Button(group.name) {
                            updateOrganization { $0.assignSection(section.id, toGroup: group.id) }
                        }
                    }
                }
                Divider()
                Button("New Section Group…") {
                    editingGroupID = nil
                    groupNameInput = "New Group"
                    showingGroupEditor = true
                }
            }
            Divider()
            Button("Move Up") { moveSection(section.id, -1) }
            Button("Move Down") { moveSection(section.id, 1) }
            Divider()
            Button("Delete Section", role: .destructive) { deleteSection(section.id) }
        }
    }

    private var selectedSection: Section? { notebook.sections.first { $0.id == selectedSectionID } }
    private struct SearchResult: Identifiable, Sendable { var section: Section; var page: Page; var id: UUID { page.id } }

    private var favoriteSearchResults: [SearchResult] {
        notebook.sections.flatMap { section in
            section.pageIDs.compactMap { id -> SearchResult? in
                guard cachedOrg.isFavorite(id), let page = notebook.pages[id] else { return nil }
                return SearchResult(section: section, page: page)
            }
        }
    }

    @ViewBuilder private var pageList: some View {
        if !query.isEmpty {
            List {
                ForEach(cachedSearchResults) { result in
                    Button {
                        showingFavoritesOnly = false
                        selectedSectionID = result.section.id; selectedPageID = result.page.id
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(result.page.displayTitle).foregroundStyle(.primary).lineLimit(2)
                            Text(result.section.name).font(.caption).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                        .listRowBackground(appearance.theme == .classic ? nil : Color.clear)
                }
            }.scrollContentBackground(appearance.theme == .classic ? .automatic : .hidden)
             .overlay { if cachedSearchResults.isEmpty { Text("No matching pages").foregroundStyle(.secondary) } }
        } else if showingFavoritesOnly {
            VStack(spacing: 0) {
                HStack {
                    Label("Favorites", systemImage: "star.fill").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    Spacer()
                    Button("Show Section") { showingFavoritesOnly = false }.font(.caption).buttonStyle(.borderless)
                }.padding(.horizontal, 10).padding(.vertical, 6)
                Divider()
                List {
                    ForEach(favoriteSearchResults) { result in
                        Button {
                            selectedSectionID = result.section.id; selectedPageID = result.page.id
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(result.page.displayTitle).foregroundStyle(.primary).lineLimit(2)
                                Text(result.section.name).font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                            .listRowBackground(appearance.theme == .classic ? nil : Color.clear)
                            .contextMenu {
                                Button("Remove from Favorites") { updateOrganization { $0.toggleFavorite(result.page.id) } }
                            }
                    }
                }.scrollContentBackground(appearance.theme == .classic ? .automatic : .hidden)
                 .overlay { if favoriteSearchResults.isEmpty { Text("No favorite pages yet").foregroundStyle(.secondary) } }
            }
        } else if let section = selectedSection {
            let currentSort = cachedOrg.sortOrder(for: section.id)
            let orderedIDs = cachedOrg.orderedPageIDs(in: section, pages: notebook.pages)
            VStack(spacing: 0) {
                List(selection: $selectedPageID) {
                    ForEach(orderedIDs, id: \.self) { pageID in
                        if let page = notebook.pages[pageID] {
                            let isFav = cachedOrg.isFavorite(pageID)
                            HStack(spacing: 5) {
                                Text(page.displayTitle).lineLimit(2)
                                Spacer(minLength: 2)
                                if isFav {
                                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(.orange)
                                }
                            }
                            .padding(.leading, currentSort == .manual ? CGFloat(page.level) * 14 : 0)
                            .tag(pageID)
                            .listRowBackground(appearance.theme == .classic ? nil : Color.clear)
                            .contextMenu {
                                Button(isFav ? "Remove from Favorites" : "Add to Favorites") {
                                    updateOrganization { $0.toggleFavorite(pageID) }
                                }
                                Button("Duplicate Page") { duplicatePage(pageID) }
                                Button("Copy Link to Page") {
                                    let link = "kiyobumi://page/\(pageID.uuidString.lowercased())"
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(link, forType: .string)
                                }
                                Divider()
                                Button("Copy Page to Notebook…") {
                                    transferTarget = TransferRequest(pageID: pageID, pageTitle: page.displayTitle, moveMode: false)
                                }
                                Button("Move Page to Notebook…") {
                                    transferTarget = TransferRequest(pageID: pageID, pageTitle: page.displayTitle, moveMode: true)
                                }
                                Divider()
                                Button("Move Up") { movePage(pageID, by: -1) }.disabled(currentSort != .manual)
                                Button("Move Down") { movePage(pageID, by: 1) }.disabled(currentSort != .manual)
                                Button("Indent as Subpage") { notebook.pages[pageID]?.level = min(2, page.level + 1) }
                                Button("Outdent") { notebook.pages[pageID]?.level = max(0, page.level - 1) }
                                Divider()
                                Button("Page History…") { selectedPageID = pageID; showingBackups = true }
                                Menu("Sort Pages") {
                                    ForEach(PageSortOrder.allCases, id: \.self) { order in
                                        Button(order == currentSort ? "✓ \(order.displayName)" : order.displayName) {
                                            updateOrganization { $0.setSortOrder(order, for: section.id) }
                                        }
                                    }
                                }
                                Button("Delete Page", role: .destructive) { deletePage(pageID) }
                            }
                        }
                    }.onDelete(perform: deletePages)
                }
                .scrollContentBackground(appearance.theme == .classic ? .automatic : .hidden)
                HStack(spacing: 8) {
                    Button(action: addPage) { Label("New page", systemImage: "doc.badge.plus").lineLimit(1).fixedSize(horizontal: true, vertical: false) }
                    Button(action: addSubpage) { Label("Subpage", systemImage: "arrow.turn.down.right").lineLimit(1).fixedSize(horizontal: true, vertical: false) }
                        .disabled(!canAddSubpage)
                        .help("New subpage beneath the selected page (up to two indent levels)")
                        .accessibilityLabel("New subpage")
                }.font(.system(size: 12)).buttonStyle(.borderless).controlSize(.small)
                 .padding(.horizontal, 6).padding(.vertical, 10)
            }
        } else { Text("Select a section").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
    }

    @ViewBuilder private var detail: some View {
        if let pid = selectedPageID, notebook.pages[pid] != nil {
            PageEditorView(page: pageBinding(pageID: pid), media: $media,
                           subheader: subheaderBinding(pageID: pid),
                           sectionTabs: sectionTabs,
                           onImport: { importingOne = true }, importBusy: importBusy,
                           onTemplate: addTemplatePage,
                           sectionPages: {
                               let headers = try? PageHeaderMetadata.read(ancillary[PageHeaderMetadata.fileName])
                               let section = notebook.sections.first { $0.pageIDs.contains(pid) }
                               return (section?.pageIDs ?? [pid]).compactMap { id in
                                   notebook.pages[id].map { PrintPageSnapshot(page: $0, subheader: headers?.text(for: id) ?? "") }
                               }
                           },
                           notebookLinkTargets: {
                               notebook.sections.flatMap { section in
                                   section.pageIDs.compactMap { id in
                                       notebook.pages[id].map { NotebookPageLinkTarget(id: id, title: $0.displayTitle, sectionName: section.name) }
                                   }
                               }
                           }).id(pid)
        } else {
            VStack(spacing: 0) {
                sectionTabs
                VStack(spacing: 10) {
                    Image(systemName: "doc.richtext").font(.system(size: 40))
                    Text("No page selected").font(.title3)
                    Text("Choose a page or create a new one.").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var sectionTabs: SectionTabStrip {
        SectionTabStrip(sections: notebook.sections, selectedSectionID: selectedSectionID,
                        onSelect: selectSection, onAdd: addSection, onRename: renameSection,
                        onColor: setSectionColor, onMove: moveSection, onDelete: deleteSection)
    }

    private func selectSection(_ id: UUID) {
        guard notebook.sections.contains(where: { $0.id == id }) else { return }
        query = ""
        showingFavoritesOnly = false
        selectedSectionID = id
        selectFirstPage()
    }

    private func renameSection(_ id: UUID) {
        guard let section = notebook.sections.first(where: { $0.id == id }) else { return }
        renamingSection = id; sectionName = section.name; showingRename = true
    }

    private func duplicateSection(_ id: UUID) {
        var headers = (try? PageHeaderMetadata.read(ancillary[PageHeaderMetadata.fileName])) ?? PageHeaderMetadata()
        guard let cloned = NotebookOrganizationOperations.duplicateSection(id, in: &notebook, headers: &headers) else { return }
        if !headers.subheaders.isEmpty {
            ancillary[PageHeaderMetadata.fileName] = try? headers.storedFile()
        }
        if let groupID = cachedOrg.groupID(for: id) {
            updateOrganization { $0.assignSection(cloned.id, toGroup: groupID) }
        }
        selectedSectionID = cloned.id
        selectedPageID = cloned.pageIDs.first
    }

    private func setSectionColor(_ id: UUID, _ hex: String) {
        guard let i = notebook.sections.firstIndex(where: { $0.id == id }) else { return }
        notebook.sections[i].colorHex = hex
    }

    private func merge(_ result: OneNoteImportResult) throws {
        guard Set(result.document.notebook.pages.keys).isDisjoint(with: Set(notebook.pages.keys)),
              Set(result.document.media.keys).isDisjoint(with: Set(media.keys)) else {
            throw NotebookFailure.invalid("Import IDs conflict with existing contents; nothing was imported.")
        }
        notebook.sections.append(contentsOf: result.document.notebook.sections)
        notebook.pages.merge(result.document.notebook.pages) { old, _ in old }
        media.merge(result.document.media) { old, _ in old }
        ancillary["import-" + UUID().uuidString.lowercased() + ".json"] = .data(result.reportData)
        importReport = result.report; showingReport = true; query = ""
        if let section = result.document.notebook.sections.first { selectedSectionID = section.id; selectedPageID = section.pageIDs.first }
    }

    private func pageBinding(pageID: UUID) -> Binding<Page> {
        Binding(get: { notebook.pages[pageID] ?? Page() }, set: { value in
            var updated = value; updated.modifiedAt = Date(); notebook.pages[pageID] = updated
            NotebookBackupManager.shared.createAutomaticBackupIfDue(notebook: notebook, subheaders: cachedHeaders.subheaders)
        })
    }

    private func subheaderBinding(pageID: UUID) -> Binding<String> {
        Binding(get: {
            cachedHeaders.text(for: pageID)
        }, set: { text in
            if updateSubheaders({ $0.set(text, for: pageID) }) {
                notebook.pages[pageID]?.modifiedAt = Date()
            }
        })
    }

    @discardableResult
    private func updateSubheaders(_ change: (inout PageHeaderMetadata) -> Void) -> Bool {
        do {
            var headers = try PageHeaderMetadata.read(ancillary[PageHeaderMetadata.fileName])
            change(&headers)
            if headers.subheaders.isEmpty { ancillary.removeValue(forKey: PageHeaderMetadata.fileName) }
            else { ancillary[PageHeaderMetadata.fileName] = try headers.storedFile() }
            cachedHeaders = headers
            return true
        } catch { headerError = error.localizedDescription; return false }
    }

    private func updateOrganization(_ change: (inout NotebookOrganizationMetadata) -> Void) {
        do {
            var org = try NotebookOrganizationMetadata.read(ancillary[NotebookOrganizationMetadata.fileName])
            change(&org)
            org.prune(validSectionIDs: Set(notebook.sections.map(\.id)), validPageIDs: Set(notebook.pages.keys))
            if org.isEmpty { ancillary.removeValue(forKey: NotebookOrganizationMetadata.fileName) }
            else { ancillary[NotebookOrganizationMetadata.fileName] = try org.storedFile() }
            cachedOrg = org
        } catch { headerError = error.localizedDescription }
    }

    private func saveTrash(_ trash: NotebookTrashMetadata) {
        do {
            if trash.isEmpty { ancillary.removeValue(forKey: NotebookTrashMetadata.fileName) }
            else { ancillary[NotebookTrashMetadata.fileName] = try trash.storedFile() }
            cachedTrash = trash
        } catch { headerError = error.localizedDescription }
    }

    private func moveSection(_ id: UUID, _ delta: Int) {
        guard let i = notebook.sections.firstIndex(where: { $0.id == id }), notebook.sections.indices.contains(i + delta) else { return }
        notebook.sections.swapAt(i, i + delta)
    }

    private func movePage(_ id: UUID, by delta: Int) {
        guard let si = notebook.sections.firstIndex(where: { $0.pageIDs.contains(id) }),
              let i = notebook.sections[si].pageIDs.firstIndex(of: id), notebook.sections[si].pageIDs.indices.contains(i + delta) else { return }
        notebook.sections[si].pageIDs.swapAt(i, i + delta)
    }

    private func duplicatePage(_ id: UUID) {
        guard let original = notebook.pages[id], let si = notebook.sections.firstIndex(where: { $0.pageIDs.contains(id) }),
              let index = notebook.sections[si].pageIDs.firstIndex(of: id) else { return }
        var copy = NotebookOrganizationOperations.clonePageWithFreshIDs(original)
        copy.title = original.title + " (copy)"
        notebook.pages[copy.id] = copy; notebook.sections[si].pageIDs.insert(copy.id, at: index + 1); selectedPageID = copy.id
        let text = cachedHeaders.text(for: id)
        if !text.isEmpty { updateSubheaders { $0.set(text, for: copy.id) } }
    }

    private func deletePage(_ id: UUID) {
        guard let section = selectedSection, let i = section.pageIDs.firstIndex(of: id) else { return }
        deletePages(at: IndexSet(integer: i))
    }

    private func deleteSection(_ id: UUID) {
        guard let i = notebook.sections.firstIndex(where: { $0.id == id }) else { return }
        deleteSections(at: IndexSet(integer: i))
    }

    private func addSection() {
        let section = Section(name: "Section \(notebook.sections.count + 1)",
                              colorHex: SectionTabColor.nextColor(in: notebook.sections))
        notebook.sections.append(section); selectedSectionID = section.id
    }

    private func addTemplatePage(_ page: Page, _ files: [String: StoredFile], _ subtitle: String) {
        guard let sid = selectedSectionID, let index = notebook.sections.firstIndex(where: { $0.id == sid }) else { return }
        guard updateSubheaders({ $0.set(subtitle, for: page.id) }) else { return }
        media.merge(files) { _, new in new }
        notebook.pages[page.id] = page
        notebook.sections[index].pageIDs.append(page.id)
        selectedPageID = page.id
    }

    private func addPage() {
        guard let sid = selectedSectionID, let i = notebook.sections.firstIndex(where: { $0.id == sid }) else { return }
        let page = Page(); notebook.pages[page.id] = page; notebook.sections[i].pageIDs.append(page.id); selectedPageID = page.id
    }

    private var canAddSubpage: Bool {
        guard let section = selectedSection, let id = selectedPageID else { return false }
        return PageHierarchy.subpageInsertionIndex(after: id, in: section, pages: notebook.pages) != nil
    }

    private func addSubpage() {
        guard let sid = selectedSectionID, let parentID = selectedPageID,
              let parent = notebook.pages[parentID], let i = notebook.sections.firstIndex(where: { $0.id == sid }),
              let insertion = PageHierarchy.subpageInsertionIndex(after: parentID, in: notebook.sections[i], pages: notebook.pages) else { return }
        var page = Page(); page.level = parent.level + 1
        notebook.pages[page.id] = page
        notebook.sections[i].pageIDs.insert(page.id, at: insertion)
        selectedPageID = page.id
    }

    private func deleteSections(at offsets: IndexSet) {
        let ids = offsets.map { notebook.sections[$0].id }
        var headers = (try? PageHeaderMetadata.read(ancillary[PageHeaderMetadata.fileName])) ?? PageHeaderMetadata()
        var trash = (try? NotebookTrashMetadata.read(ancillary[NotebookTrashMetadata.fileName])) ?? NotebookTrashMetadata()
        for sid in ids {
            _ = NotebookOrganizationOperations.softDeleteSection(sid, in: &notebook, headers: &headers, trash: &trash)
        }
        updateSubheaders { $0 = headers }
        saveTrash(trash)
        updateOrganization { _ in }
        if ids.contains(where: { $0 == selectedSectionID }) { selectedSectionID = notebook.sections.first?.id }
    }

    private func deletePages(at offsets: IndexSet) {
        guard let sid = selectedSectionID, let i = notebook.sections.firstIndex(where: { $0.id == sid }) else { return }
        let ordered = cachedOrg.orderedPageIDs(in: notebook.sections[i], pages: notebook.pages)
        let removedIDs = offsets.compactMap { ordered.indices.contains($0) ? ordered[$0] : nil }
        var headers = (try? PageHeaderMetadata.read(ancillary[PageHeaderMetadata.fileName])) ?? PageHeaderMetadata()
        var trash = (try? NotebookTrashMetadata.read(ancillary[NotebookTrashMetadata.fileName])) ?? NotebookTrashMetadata()
        for pid in removedIDs {
            _ = NotebookOrganizationOperations.softDeletePage(pid, from: sid, in: &notebook, headers: &headers, trash: &trash)
        }
        updateSubheaders { $0 = headers }
        saveTrash(trash)
        updateOrganization { _ in }
        if let cur = selectedPageID, removedIDs.contains(cur) {
            selectedPageID = notebook.sections[i].pageIDs.first
        }
    }

    private func restoreDeletedPage(_ itemID: UUID) {
        var headers = (try? PageHeaderMetadata.read(ancillary[PageHeaderMetadata.fileName])) ?? PageHeaderMetadata()
        var trash = (try? NotebookTrashMetadata.read(ancillary[NotebookTrashMetadata.fileName])) ?? NotebookTrashMetadata()
        if let restored = NotebookOrganizationOperations.restorePage(itemID, into: &notebook, headers: &headers, trash: &trash) {
            updateSubheaders { $0 = headers }
            saveTrash(trash)
            selectedSectionID = restored.sectionID
            selectedPageID = restored.pageID
        }
    }

    private func restoreDeletedSection(_ itemID: UUID) {
        var headers = (try? PageHeaderMetadata.read(ancillary[PageHeaderMetadata.fileName])) ?? PageHeaderMetadata()
        var trash = (try? NotebookTrashMetadata.read(ancillary[NotebookTrashMetadata.fileName])) ?? NotebookTrashMetadata()
        if let section = NotebookOrganizationOperations.restoreSection(itemID, into: &notebook, headers: &headers, trash: &trash) {
            updateSubheaders { $0 = headers }
            saveTrash(trash)
            selectedSectionID = section.id
            selectedPageID = section.pageIDs.first
        }
    }

    private func permanentlyDeletePage(_ itemID: UUID) {
        var trash = (try? NotebookTrashMetadata.read(ancillary[NotebookTrashMetadata.fileName])) ?? NotebookTrashMetadata()
        trash.deletedPages.removeAll { $0.id == itemID }
        saveTrash(trash)
    }

    private func permanentlyDeleteSection(_ itemID: UUID) {
        var trash = (try? NotebookTrashMetadata.read(ancillary[NotebookTrashMetadata.fileName])) ?? NotebookTrashMetadata()
        trash.deletedSections.removeAll { $0.id == itemID }
        saveTrash(trash)
    }

    private func emptyTrash() {
        saveTrash(NotebookTrashMetadata())
    }

    private func restorePageRevision(_ versionPage: Page, subheader: String, asCopy: Bool) {
        if asCopy {
            guard let sid = selectedSectionID, let idx = notebook.sections.firstIndex(where: { $0.id == sid }) else { return }
            var copy = NotebookOrganizationOperations.clonePageWithFreshIDs(versionPage)
            copy.title = versionPage.displayTitle + " (restored)"
            notebook.pages[copy.id] = copy
            notebook.sections[idx].pageIDs.append(copy.id)
            if !subheader.isEmpty { updateSubheaders { $0.set(subheader, for: copy.id) } }
            selectedPageID = copy.id
        } else {
            guard let pid = selectedPageID, notebook.pages[pid] != nil else { return }
            var restored = versionPage
            restored.id = pid
            restored.modifiedAt = Date()
            notebook.pages[pid] = restored
            updateSubheaders { $0.set(subheader, for: pid) }
        }
    }

    private func transferPage(_ req: TransferRequest, to destinationURL: URL) {
        if let current = fileURL, current.standardizedFileURL == destinationURL.standardizedFileURL {
            headerError = "Choose a different notebook to transfer this page."
            return
        }
        if let openDoc = NSDocumentController.shared.document(for: destinationURL), openDoc.isDocumentEdited {
            headerError = "Save the destination notebook before copying or moving pages into it."
            return
        }
        var sourceDoc = NotebookDocument(notebook: notebook)
        sourceDoc.media = media
        sourceDoc.ancillary = ancillary
        do {
            _ = try NotebookOrganizationOperations.copyPageToNotebookFile(
                pageID: req.pageID,
                from: sourceDoc,
                destinationURL: destinationURL
            )
            if req.moveMode, let sid = notebook.sections.first(where: { $0.pageIDs.contains(req.pageID) })?.id {
                var headers = (try? PageHeaderMetadata.read(ancillary[PageHeaderMetadata.fileName])) ?? PageHeaderMetadata()
                var trash = (try? NotebookTrashMetadata.read(ancillary[NotebookTrashMetadata.fileName])) ?? NotebookTrashMetadata()
                _ = NotebookOrganizationOperations.softDeletePage(req.pageID, from: sid, in: &notebook, headers: &headers, trash: &trash)
                updateSubheaders { $0 = headers }
                saveTrash(trash)
                updateOrganization { _ in }
                if selectedPageID == req.pageID { selectFirstPage() }
            }
        } catch {
            headerError = error.localizedDescription
        }
    }

    private func selectInitial() {
        if selectedSectionID == nil { selectedSectionID = notebook.sections.first?.id }; selectFirstPage()
    }

    private func selectFirstPage() {
        guard let section = selectedSection else { selectedPageID = nil; return }
        if let current = selectedPageID, section.pageIDs.contains(current) { return }
        selectedPageID = cachedOrg.orderedPageIDs(in: section, pages: notebook.pages).first ?? section.pageIDs.first
    }
}

private struct PageColumnWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 180
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
