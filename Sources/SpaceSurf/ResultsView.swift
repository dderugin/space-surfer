import AppKit
import QuickLook
import ScanCore
import SwiftUI

struct ResultsView: View {
    let snapshot: ScanSnapshot
    let revision: UInt64
    let isScanning: Bool
    let canRemove: Bool
    let removalChange: RemovalChange?
    let removeItem: (Set<UInt32>, RemovalMethod) -> Void
    let folderRefresh: UUID?
    let rescanFolder: (UInt32) -> Void
    let cleanupCount: Int
    let addToCleanup: (Set<UInt32>) -> Void
    let showCleanup: () -> Void
    let canCompare: Bool
    let compareFolder: (UInt32) -> Void
    let favoritePaths: Set<String>
    let addFavorite: (URL) -> Void
    @Binding var searchText: String
    @FocusState.Binding var searchFocused: Bool
    @ViewState private var folder = ScanSnapshot.root
    @ViewState private var selected: Set<UInt32> = []
    @ViewState private var finderError: String?
    @ViewState private var folderNames: [UInt32: String] = [:]
    @ViewState private var mode = FileView.contents
    @ViewState private var searchControls = SearchControls()
    @AppStorage("spaceMapMode") private var mapMode = SpaceMapMode.treemap
    @ViewState private var previewItem: URL?
    @ViewState private var previewItems: [URL] = []

    private var trail: [UInt32] { snapshot.trail(to: folder) }
    private var targets: Set<UInt32> { selected.isEmpty ? [folder] : selected }
    private var target: UInt32 { selected.count == 1 ? selected.first ?? folder : folder }

    var body: some View {
        let canRemoveSelection = canRemove && isRemovable(selected)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let change = folderRefresh ?? removalChange?.id
        let nameRequest = FolderNameRequest(trail: trail, refresh: folderRefresh)
        let folderName = displayName(for: folder)
        return VStack(alignment: .leading, spacing: 0) {
            header(trail: nameRequest.trail, folderName: folderName)
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            FolderPanels(snapshot: snapshot, folder: folder, folderName: folderName,
                         revision: revision, isScanning: isScanning,
                         selected: $selected, mode: $mode, mapMode: $mapMode,
                         query: query, searchControls: $searchControls, removal: change, selectMatch: selectMatch,
                         navigate: navigate, openParent: openParent,
                         menu: { menu(for: $0, canRemoveSelection: canRemoveSelection) })
                .id(change)
                .padding(.horizontal, 14)
            Divider()
            inspector
        }
        .task(id: nameRequest) {
            let names = await FinderInfo.displayNames(for: nameRequest.trail, in: snapshot)
            guard !Task.isCancelled else { return }
            folderNames = names
        }
        .background {
            PreviewShortcut {
                guard !searchFocused, !selected.isEmpty else { return false }
                if previewItem != nil { previewItem = nil } else { showPreview(selected) }
                return true
            }
        }
        .quickLookPreview($previewItem, in: previewItems)
        .onExitCommand {
            if !searchText.isEmpty || searchFocused {
                searchText = ""
                searchFocused = false
            } else if searchControls.filters(in: folder) != FilenameFilters() {
                searchControls = SearchControls()
            } else if folder != ScanSnapshot.root {
                openFolder(ScanSnapshot.root)
            } else {
                selected.removeAll()
            }
        }
        .onChange(of: removalChange) { _, change in
            guard let change else { return }
            if let parent = snapshot.trail(to: folder).compactMap({ change.removed[$0] }).first { folder = parent }
            selected = selected.filter { id in snapshot.trail(to: id).allSatisfy { change.removed[$0] == nil } }
        }
        .onChange(of: folderRefresh) { _, change in
            guard change != nil else { return }
            if !snapshot.containsItem(folder) {
                folder = snapshot.trail(to: folder).last(where: snapshot.containsItem) ?? ScanSnapshot.root
            }
            selected = selected.filter(snapshot.containsItem)
        }
        .alert("Finder action couldn’t complete", isPresented: Binding(
            get: { finderError != nil }, set: { if !$0 { finderError = nil } }
        )) {
            Button("OK") { finderError = nil }
        } message: {
            Text(finderError ?? "")
        }
    }

    private func displayName(for id: UInt32) -> String {
        folderNames[id] ?? (id == ScanSnapshot.root ? Design.scanName(snapshot.url) : snapshot.name(id))
    }

    private func header(trail: [UInt32], folderName: String) -> some View {
        let item = snapshot.item(folder)
        return HStack(alignment: .bottom, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                if folder != ScanSnapshot.root {
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(trail.dropLast(), id: \.self) { ancestor in
                                Button(ancestor == ScanSnapshot.root ? "All Folders" : displayName(for: ancestor)) {
                                    openFolder(ancestor)
                                }
                                .buttonStyle(.link)
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .font(.callout)
                }
                Text(folderName)
                    .font(.system(size: 33, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .contextMenu {
                        Button("Rescan Folder") { rescanFolder(folder) }
                            .disabled(!canRemove)
                        Button("Compare Baseline File…") { compareFolder(folder) }
                            .disabled(!canCompare)
                    }
                Text("\(item.descendants.formatted()) items")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(Design.size(item.allocated))
                    .font(.system(size: 29, weight: .semibold))
                    .monospacedDigit()
                Text("Allocated file size")
                    .foregroundStyle(.secondary)
            }
            .fixedSize()
        }
    }

    private var inspector: some View {
        let kind = snapshot.item(target).kind
        let url = snapshot.url(for: target)
        let path = url.path(percentEncoded: false)
        return HStack(spacing: 10) {
            Image(systemName: icon(for: kind))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(selected.count > 1 ? "\(selected.count) items selected" : path)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .help(selected.count > 1 ? "Selected files and folders" : path)
                .textSelection(.enabled)
            Spacer()
            Button(cleanupCount == 0 ? "Cleanup Review" : "Cleanup Review (\(cleanupCount.formatted()))",
                   systemImage: "checklist", action: showCleanup)
                .fixedSize()
            Button("Open in Finder") { reveal(targets) }
                .fixedSize()
            if isRemovable(targets) {
                Menu("Remove", systemImage: "trash") {
                    Button("Move to Trash") { removeItem(targets, .trash) }
                    Button("Delete Permanently…", role: .destructive) { removeItem(targets, .permanent) }
                }
                .fixedSize()
                .disabled(!canRemove)
                .help(isScanning ? "Stop the scan or wait for it to finish to remove items." : "Remove the selected item")
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 9)
    }

    private func isRemovable(_ items: Set<UInt32>) -> Bool {
        !items.contains(ScanSnapshot.root) && items.allSatisfy { snapshot.item($0).kind != .other }
    }

    private func menu(for id: UInt32, canRemoveSelection: Bool) -> ItemContextMenu {
        let isSelected = selected.contains(id)
        let items: Set<UInt32> = isSelected ? selected : [id]
        let canRemoveItems = isSelected ? canRemoveSelection : canRemove && isRemovable(items)
        let title = items.count == 1 ? snapshot.name(id) : "\(items.count.formatted()) Selected Items"
        let canAddToCleanup = items.contains { id in
            let kind = snapshot.item(id).kind
            return kind == .file || kind == .folder
        }
        return ItemContextMenu(title: title, canRemove: canRemoveItems,
                               reveal: { reveal(items) },
                               preview: { showPreview(items, startingAt: id) },
                               info: { finderError = FinderInfo.show(items.sorted().map(snapshot.url(for:))) },
                               copyPath: {
                                   let pasteboard = NSPasteboard.general
                                   pasteboard.clearContents()
                                   pasteboard.setString(snapshot.url(for: id).path, forType: .string)
                               },
                               addToFavorites: items.count == 1 ? favoriteAction(for: id) : nil,
                               canRescan: canRemove,
                               rescan: items.count == 1 && snapshot.item(id).kind == .folder ? { rescanFolder(id) } : nil,
                               addToCleanup: canAddToCleanup ? { addToCleanup(items) } : nil,
                               remove: { removeItem(items, $0) })
    }

    private func reveal(_ ids: Set<UInt32>) {
        finderError = FinderInfo.reveal(ids.sorted().map(snapshot.url(for:)))
    }

    private func favoriteAction(for id: UInt32) -> (() -> Void)? {
        guard snapshot.item(id).kind == .folder else { return nil }
        let url = snapshot.url(for: id)
        guard !favoritePaths.contains(url.standardizedFileURL.path(percentEncoded: false)) else { return nil }
        return { addFavorite(url) }
    }

    private func showPreview(_ ids: Set<UInt32>, startingAt id: UInt32? = nil) {
        previewItems = ids.sorted().map(snapshot.url(for:))
        previewItem = id.map(snapshot.url(for:)) ?? previewItems.first
    }

    private func selectMatch(_ id: UInt32) {
        searchFocused = false
        if isCommandClick { toggleSelection(id, in: &selected) } else { selected = [id] }
    }

    private func navigate(_ id: UInt32) {
        searchFocused = false
        if isCommandClick {
            toggleSelection(id, in: &selected)
        } else if snapshot.item(id).kind == .folder {
            openFolder(id)
        } else {
            selected = [id]
        }
    }

    private func openFolder(_ id: UInt32) {
        searchFocused = false
        folder = id
        selected.removeAll()
    }

    private func openParent() {
        if let parent = snapshot.item(folder).parent { openFolder(parent) }
    }
}

private struct FolderNameRequest: Equatable {
    let trail: [UInt32]
    let refresh: UUID?
}

@MainActor var isCommandClick: Bool { NSApp.currentEvent?.modifierFlags.contains(.command) == true }

func toggleSelection(_ id: UInt32, in selection: inout Set<UInt32>) {
    if !selection.insert(id).inserted { selection.remove(id) }
}
