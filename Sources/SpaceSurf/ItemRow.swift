import ScanCore
import SwiftUI

struct ItemContextMenu: View {
    let title: String
    let canRemove: Bool
    let reveal: () -> Void
    let preview: () -> Void
    let info: () -> Void
    let copyPath: () -> Void
    let addToFavorites: (() -> Void)?
    let canRescan: Bool
    let rescan: (() -> Void)?
    let addToCleanup: (() -> Void)?
    let remove: (RemovalMethod) -> Void

    var body: some View {
        Section(title) {
            Button("Open in Finder", action: reveal)
            Button("Quick Look", action: preview)
            Button("Get Info", action: info)
            Button("Copy Path", action: copyPath)
            if let addToFavorites {
                Button("Add to Favorites", action: addToFavorites)
            }
            if let rescan {
                Button("Rescan Folder", action: rescan)
                    .disabled(!canRescan)
            }
            if let addToCleanup {
                Button("Add to Cleanup Review", action: addToCleanup)
            }
            Divider()
            Button("Move to Trash") { remove(.trash) }
                .disabled(!canRemove)
            Button("Delete Permanently…", role: .destructive) { remove(.permanent) }
                .disabled(!canRemove)
        }
    }
}

struct ItemRow: View {
    static let sizeColumnWidth: CGFloat = 74
    static let modificationColumnWidth: CGFloat = 96

    let snapshot: ScanSnapshot
    let id: UInt32
    var displayName: String?
    var parent: String?
    var depth = 0
    var expanded: Bool?
    var showsSize = true
    var showsModified = false
    var alignsSearchColumns = false
    let selected: Bool
    let menu: ItemContextMenu
    let action: () -> Void

    var body: some View {
        let item = snapshot.item(id)
        let filename = snapshot.name(id)
        let name = displayName ?? filename
        let size = Design.size(item.allocated)
        let modified = showsModified ? snapshot.modificationDate(for: id) : nil
        let details = showsSize ? "\(name), \(size)" : name
        Button(action: action) {
            HStack(spacing: 7) {
                if let expanded {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                        .frame(width: 9)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Image(systemName: icon(for: item.kind))
                    .frame(width: 15)
                    .foregroundStyle(item.kind == .folder ? Design.accent : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).lineLimit(1).truncationMode(.middle)
                    if let parent {
                        Text(parent)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                if alignsSearchColumns && item.kind == .folder {
                    folderChevron
                }
                Spacer(minLength: 3)
                if showsSize {
                    Text(size).monospacedDigit().fixedSize()
                        .frame(width: alignsSearchColumns ? Self.sizeColumnWidth : nil, alignment: .trailing)
                }
                if !alignsSearchColumns && item.kind == .folder && expanded == nil {
                    folderChevron
                }
                if showsModified {
                    Text(modified?.formatted(.dateTime.year().month(.abbreviated).day()) ?? "—")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: Self.modificationColumnWidth, alignment: .trailing)
                }
            }
            .padding(.vertical, 6)
            .padding(.trailing, 6)
            .padding(.leading, 6 + CGFloat(min(depth, 8)) * 14)
            .frame(minHeight: 30)
            .contentShape(Rectangle())
            .background(selected ? Design.accent.opacity(0.19) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .itemContextMenu(menu, cornerRadius: 5)
        .accessibilityLabel(modified.map { "\(details), last modified \($0.formatted(date: .long, time: .omitted))" } ?? details)
        .accessibilityValue(expanded.map { $0 ? "Expanded" : "Collapsed" } ?? (selected ? "Selected" : ""))
        .help(parent.map { "\($0) › \(filename)" } ?? filename)
        Divider().padding(.leading, 6 + CGFloat(min(depth, 8)) * 14)
    }

    private var folderChevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

struct FinderNamedRow: View {
    let row: ItemRow
    @ViewState private var resolved: (id: UInt32, name: String?)?

    var body: some View {
        var namedRow = row
        // Contents reuses row views by position as the ranked item IDs change.
        namedRow.displayName = resolved?.id == row.id ? resolved?.name : nil
        return namedRow.task(id: row.id) {
            let url = row.snapshot.url(for: row.id)
            let name = await Task.detached(priority: .utility) { FinderInfo.displayName(for: url) }.value
            guard !Task.isCancelled else { return }
            resolved = (row.id, name)
        }
    }
}

func icon(for kind: ItemKind) -> String {
    switch kind {
    case .folder: "folder.fill"
    case .symbolicLink: "link"
    case .file, .other: "doc"
    }
}
