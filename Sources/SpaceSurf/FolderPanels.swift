import ScanCore
import SwiftUI

enum FileView: String, CaseIterable, Identifiable {
    case contents = "Contents"
    case outline = "Folders Outline"
    case biggest = "Biggest Files"
    case duplicates = "Duplicates"

    var id: Self { self }
}

struct FolderPanels: View {
    let snapshot: ScanSnapshot
    let folder: UInt32
    let folderName: String
    let revision: UInt64
    let isScanning: Bool
    @Binding var selected: Set<UInt32>
    @Binding var mode: FileView
    @Binding var mapMode: SpaceMapMode
    let query: String
    @Binding var searchControls: SearchControls
    let removal: UUID?
    let selectMatch: (UInt32) -> Void
    let navigate: (UInt32) -> Void
    let openParent: () -> Void
    let menu: (UInt32) -> ItemContextMenu

    @ViewState private var directPage: FolderPage?
    @ViewState private var folders: FolderPage?
    @ViewState private var biggest: FolderPage?
    @ViewState private var paging = FolderPaging(folder: ScanSnapshot.root)
    // Store only the first completed page for each recently visited folder. The
    // panel's identity changes when a scan is replaced, rescanned, or edited.
    @ViewState private var recentContents = RecentFolderContents()

    private var filters: FilenameFilters { searchControls.filters(in: folder) }
    private var showsSearch: Bool { !query.isEmpty || filters != FilenameFilters() }

    private var currentPaging: FolderPaging {
        paging.folder == folder ? paging : FolderPaging(folder: folder)
    }

    private var cachedContents: RankedPage? {
        guard !isScanning else { return nil }
        return recentContents.page(in: folder, revision: revision)
    }

    private var direct: RankedPage? { directPage?.page(in: folder) ?? cachedContents }

    private var directRequest: FolderPageRequest {
        FolderPageRequest(folder: folder, page: PageRequest(limit: currentPaging.directLimit,
                                                           revision: revision, isScanning: isScanning))
    }

    private var browserRequest: PageRequest? {
        guard !showsSearch, mode == .outline || mode == .biggest else { return nil }
        return PageRequest(limit: mode == .outline ? currentPaging.foldersLimit : currentPaging.biggestLimit,
                           revision: revision, isScanning: isScanning)
    }

    var body: some View {
        let directRequest = directRequest
        let browserRequest = BrowserRequest(folder: folder, mode: mode, page: browserRequest)
        return FolderPanelSplit(map: mapPanel, browser: browserPanel)
        .onChange(of: folder, initial: true) { _, folder in
            paging = FolderPaging(folder: folder)
            if folders?.folder != folder { folders = nil }
            if biggest?.folder != folder { biggest = nil }
        }
        .task(id: directRequest) {
            if let cached = cachedContents, cached.request == directRequest.page {
                recentContents.remember(cached, in: directRequest.folder)
                return
            }
            guard let page = await RankedPage.load(directRequest.page, from: snapshot, folder: directRequest.folder, mode: .contents),
                  !Task.isCancelled else { return }
            recentContents.remember(page, in: directRequest.folder)
            directPage = FolderPage(folder: directRequest.folder, page: page)
        }
        .task(id: browserRequest) {
            guard let request = browserRequest.page else { return }
            let outline = browserRequest.mode == .outline
            let cached = outline ? folders : biggest
            if let cached = cached?.page(in: browserRequest.folder), cached.request == request, !cached.failed { return }
            guard let page = await RankedPage.load(request, from: snapshot, folder: browserRequest.folder,
                                                   mode: outline ? .folders : .files), !Task.isCancelled else { return }
            let result = FolderPage(folder: browserRequest.folder, page: page)
            if outline { folders = result } else { biggest = result }
        }
    }

    private var mapPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("Space map", selection: $mapMode) {
                    ForEach(SpaceMapMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                if folder != ScanSnapshot.root {
                    Button(action: openParent) {
                        Label(folderName, systemImage: "arrow.up")
                            .lineLimit(1)
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Go up from \(folderName)")
                    .help("Go to the parent folder")
                }
                Spacer(minLength: 0)
            }
            .frame(height: 24)
            if direct?.failed == true {
                emptyMessage("Space map couldn’t load.")
            } else if let direct = direct?.items {
                let ids = Array(direct.ids.prefix(36))
                switch mapMode {
                case .treemap:
                    SpaceMap(snapshot: snapshot, ids: ids, selected: selected,
                             isScanning: isScanning, activate: navigate, menu: menu)
                case .sunburst:
                    SunburstMap(snapshot: snapshot, folder: folder, ids: ids, selected: selected, revision: revision,
                                isScanning: isScanning, activate: navigate, openParent: openParent, menu: menu)
                }
                if direct.total > 36 {
                    Text("Largest 36 items")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            FileTypeBreakdown(snapshot: snapshot, folder: folder, isScanning: isScanning,
                              selected: $searchControls.category)
                .id(folder)
        }
        .padding(8)
    }

    private var browserPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if !showsSearch {
                    Picker("File view", selection: $mode) {
                        ForEach(FileView.allCases) { view in Text(view.rawValue).tag(view) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                } else {
                    Text("Search Results").font(.callout.weight(.semibold))
                }
            }
            .frame(height: 24)

            if showsSearch || mode != .duplicates {
                searchFilterBar
            }
            Divider()
            if showsSearch {
                searchSortHeader
            } else if mode == .contents || mode == .biggest {
                Text("Last modified")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 6)
            }
            if showsSearch {
                FilenameSearch(snapshot: snapshot, query: query, filters: filters, sort: searchControls.sort,
                               isScanning: isScanning, selected: selected,
                               select: selectMatch, menu: menu)
                    .id(SearchIdentity(folder: folder, query: query, filters: filters,
                                       sort: searchControls.sort, removal: removal))
            } else if mode == .duplicates {
                if isScanning {
                    emptyMessage("Duplicate checking starts when the scan finishes.")
                } else {
                    DuplicatesView(snapshot: snapshot, folder: folder, selected: selected, select: selectMatch, menu: menu)
                        .id(folder)
                }
            } else {
                browserContents
            }
        }
        .padding(8)
    }

    private var searchSortHeader: some View {
        HStack(spacing: 7) {
            Spacer(minLength: 0)
            sortButton("Size", ascending: .size(ascending: true), descending: .size(ascending: false))
                .frame(width: ItemRow.sizeColumnWidth, alignment: .trailing)
                .help("Sort by allocated size")
            sortButton("Last modified", ascending: .modificationDate(ascending: true), descending: .modificationDate(ascending: false))
                .frame(width: ItemRow.modificationColumnWidth, alignment: .trailing)
                .help("Sort by last modification date")
        }
        .padding(.trailing, 6)
        .font(.caption.weight(.medium))
    }

    private func sortButton(_ title: String, ascending: FilenameSort, descending: FilenameSort) -> some View {
        let isAscending = searchControls.sort == ascending
        let isDescending = searchControls.sort == descending
        return Button {
            searchControls.sort = isDescending ? ascending : descending
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if isAscending || isDescending {
                    Image(systemName: isAscending ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(isAscending || isDescending ? .primary : .secondary)
        .accessibilityValue(isAscending ? "Ascending" : isDescending ? "Descending" : "")
    }

    private var searchFilterBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            searchFilters
            Picker("Last modified", selection: $searchControls.modificationAge) {
                ForEach(SearchControls.ModificationAge.allCases, id: \.self) { age in
                    Text(age.rawValue).tag(age)
                }
            }
            .fixedSize()
            .disabled(searchControls.effectiveKind == .folders)
            .help("Filters files by their recorded modification date. Older files can still be in use.")
        }
        .controlSize(.small)
    }

    private var searchFilters: some View {
        HStack(spacing: 6) {
            Picker("Search scope", selection: Binding(get: { searchControls.effectiveScope },
                                                      set: { searchControls.scope = $0 })) {
                Text(SearchControls.Scope.entireScan.rawValue).tag(SearchControls.Scope.entireScan)
                Text(SearchControls.Scope.thisFolder.rawValue).tag(SearchControls.Scope.thisFolder)
            }
            .fixedSize()
            .disabled(searchControls.category != nil)
            Picker("Item type", selection: Binding(get: { searchControls.effectiveKind },
                                                    set: { searchControls.kind = $0 })) {
                Text("All Items").tag(FilenameFilters.Kind.all)
                Text("Files").tag(FilenameFilters.Kind.files)
                Text("Folders").tag(FilenameFilters.Kind.folders)
            }
            .fixedSize()
            .disabled(searchControls.category != nil)
            TextField("Min size (MB)", text: $searchControls.minimumMegabytes)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 104)
                .disabled(searchControls.effectiveKind == .folders)
                .accessibilityLabel("Minimum allocated file size in megabytes")
                .help("Minimum allocated file size in decimal megabytes. Applies to files only.")
        }
        .labelsHidden()
    }

    @ViewBuilder private var browserContents: some View {
        let outline = mode == .outline
        let page = (outline ? folders : biggest)?.page(in: folder)
        if mode == .contents {
            contentsList(direct)
        } else if page?.failed == true {
            emptyMessage("Files couldn’t load.")
        } else if let items = page?.items, items.ids.isEmpty {
            if outline {
                emptyMessage(isScanning ? "Looking for folders…" : "No subfolders.")
            } else {
                emptyMessage(isScanning ? "Looking for files…" : "No files in this folder.")
            }
        } else if let items = page?.items {
            fileList(items).id(FileListIdentity(folder: folder, mode: mode))
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func contentsList(_ page: RankedPage?) -> some View {
        // Keep the previous row views mounted during a cache miss. Only the current
        // folder's page is visible and interactive.
        let visible = page?.items
        let items = visible ?? directPage?.page.items
        let ids = items?.ids ?? []
        let ready = visible?.ids.isEmpty == false
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0)
                        .id(ContentsListAnchor.top)
                        .accessibilityHidden(true)
                    // Use positions as identity so a folder change updates the
                    // existing rows instead of rebuilding every visible control.
                    ForEach(ids.indices, id: \.self) { index in
                        let id = ids[index]
                        VStack(spacing: 0) {
                            FinderNamedRow(row: ItemRow(snapshot: snapshot, id: id, showsModified: true,
                                                        selected: selected.contains(id), menu: menu(id),
                                                        action: { if ready { navigate(id) } }))
                        }
                        .id(index)
                    }
                    if let items, items.total > ids.count {
                        Button("Show More Items") { if ready { paging.directLimit += pageSize } }
                            .padding(6)
                    }
                }
            }
            .opacity(ready ? 1 : 0)
            .allowsHitTesting(ready)
            .accessibilityHidden(!ready)
            .onChange(of: ready ? folder : nil) { _, displayedFolder in
                if displayedFolder != nil { proxy.scrollTo(ContentsListAnchor.top, anchor: .top) }
            }
            .onChange(of: ContentsSelection(reveal: selected.count == 1 ? selected.first : nil,
                                            hasPage: ready), initial: true) { _, selection in
                if selection.hasPage, let id = selection.reveal, let offset = ids.firstIndex(of: id) {
                    proxy.scrollTo(offset)
                }
            }
            .overlay {
                if page?.failed == true {
                    emptyMessage("Files couldn’t load.")
                } else if page == nil {
                    ProgressView().controlSize(.small)
                } else if !ready {
                    emptyMessage(isScanning ? "Waiting for items…" : "This folder is empty.")
                }
            }
        }
    }

    private func fileList(_ page: RankedItems) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if mode == .biggest, selected.count == 1, let selected = selected.first,
                       snapshot.item(selected).kind == .file, !page.ids.contains(selected) {
                        Text("Selected file")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                        row(selected)
                    }
                    ForEach(page.ids, id: \.self) { id in
                        if mode == .outline {
                            OutlineRow(snapshot: snapshot, id: id, depth: 0, revision: revision,
                                       isScanning: isScanning, selected: $selected, expanded: $paging.expanded, menu: menu)
                                .id(id)
                        } else {
                            row(id).id(id)
                        }
                    }
                    if page.total > page.ids.count {
                        Button(mode == .outline ? "Show More Folders" : "Show More Files") {
                            if mode == .outline {
                                paging.foldersLimit += pageSize
                            } else {
                                paging.biggestLimit += pageSize
                            }
                        }
                        .padding(6)
                    }
                }
            }
            .onChange(of: selected) { _, ids in
                if ids.count == 1, let id = ids.first, page.ids.contains(id) { proxy.scrollTo(id) }
            }
            .onAppear {
                if selected.count == 1, let id = selected.first, page.ids.contains(id) { proxy.scrollTo(id) }
            }
        }
    }

    private func row(_ id: UInt32) -> some View {
        ItemRow(snapshot: snapshot, id: id, parent: mode == .biggest ? parentPath(id) : nil, showsModified: true,
                selected: selected.contains(id), menu: menu(id), action: { navigate(id) })
    }

    private func parentPath(_ id: UInt32) -> String {
        snapshot.trail(to: id).drop(while: { $0 != folder }).dropLast().map(snapshot.name).joined(separator: " › ")
    }
}

private struct FolderPanelSplit<Map: View, Browser: View>: View {
    let map: Map
    let browser: Browser
    @ViewState private var share: CGFloat = 0.5
    @ViewState private var dragOffset: CGFloat = 0
    private let minimumMap: CGFloat = 290
    private let minimumBrowser: CGFloat = 335
    private let dividerWidth: CGFloat = 7

    var body: some View {
        GeometryReader { geometry in
            let available = max(minimumMap + minimumBrowser, geometry.size.width - dividerWidth)
            let maximum = available - minimumBrowser
            let width = min(max(available * share, minimumMap), maximum)
            let displayed = min(max(width + dragOffset, minimumMap), maximum)
            HStack(spacing: 0) {
                map.frame(width: displayed)
                HorizontalResizeHandle(onDrag: { dragOffset = $0 }, onRelease: { offset in
                    resize(width + offset, available: available)
                    dragOffset = 0
                })
                .frame(width: dividerWidth)
                .overlay { Divider().allowsHitTesting(false) }
                .accessibilityElement()
                .accessibilityLabel("Space map width")
                .accessibilityValue("\(Int(displayed.rounded())) points")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: resize(width + 20, available: available)
                    case .decrement: resize(width - 20, available: available)
                    @unknown default: break
                    }
                }
                browser.frame(width: available - displayed)
            }
        }
        .frame(minWidth: minimumMap + minimumBrowser + dividerWidth)
    }

    private func resize(_ width: CGFloat, available: CGFloat) {
        share = min(max(width, minimumMap), available - minimumBrowser) / available
    }
}

enum SpaceMapMode: String, CaseIterable {
    case treemap = "Treemap"
    case sunburst = "Sunburst"
}

private struct SearchIdentity: Hashable {
    let folder: UInt32
    let query: String
    let filters: FilenameFilters
    let sort: FilenameSort?
    let removal: UUID?
}

private struct BrowserRequest: Equatable {
    let folder: UInt32
    let mode: FileView
    let page: PageRequest?
}

private struct FolderPageRequest: Equatable {
    let folder: UInt32
    let page: PageRequest
}

private struct FolderPage {
    let folder: UInt32
    let page: RankedPage

    func page(in folder: UInt32) -> RankedPage? { self.folder == folder ? page : nil }
}

private struct FolderPaging {
    let folder: UInt32
    var directLimit = pageSize
    var foldersLimit = pageSize
    var biggestLimit = pageSize
    var expanded: Set<UInt32> = []
}

private enum ContentsListAnchor: Hashable {
    case top
}

private struct ContentsSelection: Equatable {
    let reveal: UInt32?
    let hasPage: Bool
}

private struct FileListIdentity: Hashable {
    let folder: UInt32
    let mode: FileView
}

func emptyMessage(_ text: String) -> some View {
    Text(text)
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
}
