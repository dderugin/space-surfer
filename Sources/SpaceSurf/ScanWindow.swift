import ScanCore
import SwiftUI

struct ScanWindow: View {
    private typealias ComparisonFolderState = State<UInt32?>

    @ViewState private var session = ScanSession()
    @ViewState private var searchText = ""
    @ViewState private var showsScanCoverage = false
    @ViewState private var showsCleanupReview = false
    @ViewState private var library = SavedScanLibrary()
    @ViewState private var savedScans: [SavedScan] = []
    @ViewState private var selectedSavedScan: SavedScan?
    @ViewState private var savedScanToRemove: SavedScan?
    @ViewState private var savedScanError: String?
    @ViewState private var isLoadingSavedScans = true
    @ComparisonFolderState private var comparisonFolder: UInt32?
    @AppStorage("showsScanSources") private var showsSidebar = true
    @AppStorage("showsSavedScans") private var showsSavedScans = true
    @AppStorage("favoriteFolderPaths") private var favoriteData = Data()
    @FocusState private var searchFocused: Bool

    private var favorites: [String] {
        (try? JSONDecoder().decode([String].self, from: favoriteData)) ?? []
    }

    var body: some View {
        ScanWindowSplit(isSidebarVisible: showsSidebar) {
            ScanSourcesSidebar(session: session, favorites: favorites, addFavorite: addFavorite,
                               removeFavorite: { path in saveFavorites(favorites.filter { $0 != path }) },
                               savedScans: savedScans, showsSavedScans: $showsSavedScans,
                               openSavedScan: { selectedSavedScan = $0 },
                               removeSavedScan: { savedScanToRemove = $0 })
        } content: {
            scanContent
        }
        .focusedSceneValue(\.chooseScanFolder, chooseScanFolder)
        .focusedSceneValue(\.focusFilenameSearch, session.result == nil ? nil : { searchFocused = true })
        .onDisappear(perform: session.cancel)
        .task {
            guard isLoadingSavedScans else { return }
            defer { isLoadingSavedScans = false }
            do { savedScans = try await library.list() }
            catch { savedScanError = error.localizedDescription }
        }
        .onChange(of: session.result.map(ObjectIdentifier.init)) {
            searchText = ""
            searchFocused = false
            showsScanCoverage = false
            showsCleanupReview = false
            comparisonFolder = nil
        }
        .sheet(isPresented: $showsScanCoverage) {
            if let snapshot = session.result {
                ScanCoverageView(snapshot: snapshot, skipped: session.skipped)
            }
        }
        .sheet(isPresented: $showsCleanupReview) {
            if let snapshot = session.result {
                CleanupReview(snapshot: snapshot, session: session)
            }
        }
        .sheet(isPresented: Binding(get: { comparisonFolder != nil }, set: { if !$0 { comparisonFolder = nil } })) {
            if let snapshot = session.result, let folder = comparisonFolder {
                CompareScansView(source: .live(snapshot: snapshot, folder: folder))
            }
        }
        .sheet(item: $selectedSavedScan) { scan in
            let current = session.canStartScan && session.elapsed != nil ? session.result : nil
            CompareScansView(source: .saved(scan: scan, library: library, scans: savedScans, current: current))
        }
        .alert("Couldn’t manage saved scans", isPresented: Binding(
            get: { savedScanError != nil }, set: { if !$0 { savedScanError = nil } }
        )) {
            Button("OK") { savedScanError = nil }
        } message: {
            Text(savedScanError ?? "")
        }
        .alert("Remove saved scan?", isPresented: Binding(
            get: { savedScanToRemove != nil }, set: { if !$0 { savedScanToRemove = nil } }
        ), presenting: savedScanToRemove) { scan in
            Button("Cancel", role: .cancel) { savedScanToRemove = nil }
            Button("Remove Saved Scan", role: .destructive) { removeSavedScan(scan) }
        } message: { scan in
            Text("Remove the saved scan of \(scan.summary.path) from \(scan.summary.savedAt.formatted())?")
        }
        .toolbar { scanToolbar }
        .scanAlerts(for: session, showsCleanupReview: showsCleanupReview)
    }

    private var chooseScanFolder: (() -> Void)? {
        session.canStartScan ? { session.chooseFolder() } : nil
    }

    @ToolbarContentBuilder private var scanToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(showsSidebar ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left") {
                showsSidebar.toggle()
            }
            .labelStyle(.iconOnly)
            .help(showsSidebar ? "Hide Sidebar" : "Show Sidebar")
            .keyboardShortcut("s", modifiers: [.command, .control])
        }
        if session.result != nil {
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.flexible, placement: .primaryAction)
            }
            scanToolbarItem(scanStartupButton)
            scanToolbarItem(scanHomeButton)
            scanToolbarItem(scanFolderButton)
        }
    }

    @ToolbarContentBuilder private func scanToolbarItem<ButtonContent: View>(_ button: ButtonContent) -> some ToolbarContent {
        let item = ToolbarItem(placement: .primaryAction) {
            button.disabled(!session.canStartScan)
        }
        if #available(macOS 26.0, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }

    private var scanContent: some View {
        VStack(spacing: 0) {
            if let result = session.result {
                VolumeSpaceSummary(space: session.volumeSpace, isLoading: session.isReadingVolume,
                                   completedScanBytes: session.completedScanBytes, skipped: session.skipped)
                scanControls(skipped: session.skipped)
                ResultsView(snapshot: result, revision: session.scanned, isScanning: session.source != nil,
                            canRemove: session.canStartScan,
                            removalChange: session.removalChange, removeItem: session.requestRemoval,
                            folderRefresh: session.folderRefresh, rescanFolder: session.rescanFolder,
                            cleanupCount: session.cleanupIDs.count, addToCleanup: session.addToCleanup,
                            showCleanup: { showsCleanupReview = true },
                            canCompare: session.canStartScan && session.elapsed != nil,
                            compareFolder: { comparisonFolder = $0 },
                            favoritePaths: Set(favorites), addFavorite: addFavorite,
                            searchText: $searchText, searchFocused: $searchFocused)
                    .id(ObjectIdentifier(result))
            } else {
                emptyState
            }
        }
    }

    private func addFavorite(_ url: URL) {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        let current = favorites
        guard !current.contains(path) else { return }
        saveFavorites(current + [path])
    }

    private func saveFavorites(_ paths: [String]) {
        if let data = try? JSONEncoder().encode(paths) { favoriteData = data }
    }

    private func saveScan() {
        Task {
            do {
                guard let scan = try await session.saveScan(in: library) else { return }
                savedScans.insert(scan, at: 0)
                showsSidebar = true
                showsSavedScans = true
            } catch {
                savedScanError = error.localizedDescription
            }
        }
    }

    private func removeSavedScan(_ scan: SavedScan) {
        Task {
            do {
                try await library.remove(scan)
                savedScans.removeAll { $0.id == scan.id }
            } catch {
                savedScanError = error.localizedDescription
            }
        }
    }
}

private extension View {
    @MainActor func scanAlerts(for session: ScanSession, showsCleanupReview: Bool) -> some View {
        self
        .alert("Scan couldn’t finish", isPresented: Binding(
            get: { !showsCleanupReview && session.failure != nil },
            set: { if !$0 { session.failure = nil } }
        )) {
            Button("OK") { session.failure = nil }
        } message: {
            Text(session.failure ?? "")
        }
        .alert("Delete permanently?", isPresented: Binding(
            get: { session.permanentRemoval != nil },
            set: { if !$0 { session.dismissRemovalConfirmation() } }
        ), presenting: session.permanentRemoval) { batch in
            Button("Cancel", role: .cancel, action: session.dismissRemovalConfirmation)
            Button("Delete Permanently", role: .destructive) { session.confirmRemoval(batch) }
        } message: { batch in
            if let target = batch.targets.first, batch.targets.count == 1 {
                let item = target.kind == .folder ? "“\(target.name)” and all its contents" : "“\(target.name)”"
                Text("Permanently delete \(item)?\n\n\(target.url.path(percentEncoded: false))")
            } else {
                let names = batch.targets.prefix(5).map(\.name).joined(separator: "\n")
                let more = batch.targets.count > 5 ? "\nAnd \(batch.targets.count - 5) more" : ""
                Text("Permanently delete \(batch.targets.count) items, including the contents of selected folders?\n\n\(names)\(more)")
            }
        }
        .alert("Couldn’t remove item", isPresented: Binding(
            get: { !showsCleanupReview && session.removalFailure != nil },
            set: { if !$0 { session.removalFailure = nil } }
        )) {
            Button("OK") { session.removalFailure = nil }
        } message: {
            Text(session.removalFailure ?? "")
        }
    }
}

private extension ScanWindow {
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(Design.accent)
                .accessibilityHidden(true)
            Text("See what takes up space")
                .font(.largeTitle.weight(.semibold))
            Text("Scan the startup drive, your home folder, or a folder you choose.")
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                scanStartupButton
                scanHomeButton
                scanFolderButton
            }
            .disabled(!session.canStartScan)
            .controlSize(.large)
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var scanStartupButton: some View {
        Button("Scan Macintosh HD", systemImage: "internaldrive", action: session.scanStartupDisk)
            .buttonStyle(ScanSourceButtonStyle(prominent: true))
    }

    private var scanHomeButton: some View {
        Button("Scan Home Folder", systemImage: "house", action: session.scanHomeFolder)
            .buttonStyle(ScanSourceButtonStyle())
    }

    private var scanFolderButton: some View {
        Button("Scan Folder…", systemImage: "folder", action: session.chooseFolder)
            .buttonStyle(ScanSourceButtonStyle())
    }

    private func scanControls(skipped: UInt64) -> some View {
        HStack(spacing: 10) {
            if let source = session.source {
                scanProgress(source, skipped: skipped)
            } else {
                scanSummary(skipped: skipped)
                if session.scanNeedsRefresh {
                    Button("Rescan") { session.rescanFolder(ScanSnapshot.root) }
                        .buttonStyle(.link)
                        .fixedSize()
                        .disabled(!session.canStartScan)
                        .accessibilityLabel("Rescan entire location")
                        .help("Some scan results may be out of date. Rescan the entire location to update them.")
                }
                if session.elapsed != nil && (session.canStartScan || session.isSavingScan) {
                    if session.isSavingScan {
                        ProgressView().controlSize(.small).accessibilityLabel("Saving scan")
                    }
                    Button("Save Scan", systemImage: "tray.and.arrow.down", action: saveScan)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(session.isSavingScan || isLoadingSavedScans)
                        .help("Save the whole scan for comparison")
                }
            }
            Spacer(minLength: 10)
            searchField
        }
        .padding(.horizontal, 22)
        .frame(height: 44)
        .background(session.source == nil ? Color.clear : Design.accent.opacity(0.10))
    }

    @ViewBuilder private func scanProgress(_ source: URL, skipped: UInt64) -> some View {
        ProgressView().controlSize(.small).accessibilityLabel("Reading file metadata")
        Text(session.isStopping ? "Stopping scan" : "Scanning \(Design.scanName(source))")
            .fontWeight(.medium)
            .lineLimit(1)
        ViewThatFits(in: .horizontal) {
            scanCounts(skipped: skipped)
            if skipped > 0 { skippedCount(skipped) }
        }
        Button("Stop Scan", action: session.cancel)
            .fixedSize()
            .disabled(session.isStopping)
    }

    private func scanCounts(skipped: UInt64) -> some View {
        HStack(spacing: 7) {
            Text("\(session.scanned.formatted()) items scanned")
            if skipped > 0 {
                Text("·").accessibilityHidden(true)
                skippedCount(skipped)
            }
        }
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .fixedSize()
    }

    @ViewBuilder private func scanSummary(skipped: UInt64) -> some View {
        Group {
            if let name = session.refreshingFolder {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Rescanning \(name)…").lineLimit(1)
                    Button("Cancel", action: session.cancel).controlSize(.small)
                }
            } else if session.isRemoving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Working…")
                }
            } else if session.scanNeedsRefresh {
                Label("Results may be out of date", systemImage: "exclamationmark.circle")
            } else if let change = session.removalChange {
                Label(change.method == .trash ? "Moved to Trash" : "Deleted permanently", systemImage: "checkmark.circle")
            } else if session.folderRefresh != nil {
                Label("Folder rescanned", systemImage: "checkmark.circle")
            } else if session.stoppedEarly {
                Label("Scan stopped · Partial results", systemImage: "stop.circle")
            } else {
                Label("Scan complete", systemImage: "checkmark.circle")
            }
        }
        .fontWeight(.medium)
        .lineLimit(1)
        if skipped > 0 { skippedCount(skipped).lineLimit(1) }
        if session.folderRefresh == nil, session.refreshingFolder == nil, let elapsed = session.elapsed {
            Text(elapsed.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2))))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
    }

    private func skippedCount(_ skipped: UInt64) -> some View {
        Button("\(skipped.formatted()) skipped") { showsScanCoverage = true }
            .buttonStyle(.link)
            .fixedSize()
            .help("See which folders the scan skipped or only partially scanned")
    }

    private var searchField: some View {
        let isEmpty = searchText.isEmpty
        let shape = RoundedRectangle(cornerRadius: 7)
        return HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search filenames", text: $searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onExitCommand {
                    searchText = ""
                    searchFocused = false
                }
            Button("Clear Search", systemImage: "xmark.circle.fill") {
                searchText = ""
                searchFocused = true
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(isEmpty ? 0 : 1)
            .disabled(isEmpty)
            .accessibilityHidden(isEmpty)
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .frame(width: 230, height: 28)
        .background(.background, in: shape)
        .overlay {
            shape.strokeBorder(searchFocused ? Color.accentColor : Color.primary.opacity(0.14),
                               lineWidth: searchFocused ? 2 : 1)
                .allowsHitTesting(false)
        }
        .help("Search filenames in the current scan (⌘F)")
    }
}
