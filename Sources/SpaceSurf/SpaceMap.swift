import ScanCore
import SwiftUI

struct SpaceMap: View {
    let snapshot: ScanSnapshot
    let ids: [UInt32]
    let selected: Set<UInt32>
    let isScanning: Bool
    let activate: (UInt32) -> Void
    let menu: (UInt32) -> ItemContextMenu
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var displayNames: [UInt32: String] = [:]

    var body: some View {
        let entries = mapEntries(ids.map(snapshot.item), isScanning: isScanning)
        if entries.isEmpty {
            Text(isScanning ? "Waiting for items…" : "No allocated file space in this folder.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let visibleIDs = Set(ids)
            let highlighted = Set(selected.compactMap { id in
                snapshot.trail(to: id).first(where: visibleIDs.contains)
            })
            let scheme = colorScheme
            let chart = ZStack {
                SpaceMapDrawing { size in
                    layoutTreemap(entries[...], in: CGRect(origin: .zero, size: size)).map { tile in
                        let frame = tile.drawingFrame
                        return MapMark(path: TileOutline().path(in: frame),
                                       bounds: frame, color: tile.entry.fill(in: scheme),
                                       isSelected: highlighted.contains(tile.entry.id))
                    }
                }
                MapOverlayLayout(frames: { bounds in
                    layoutTreemap(entries[...], in: bounds).map(\.drawingFrame)
                }) {
                    ForEach(entries, id: \.id, content: tileView)
                }
            }
            MapHoverDetails(snapshot: snapshot, entries: entries, isScanning: isScanning, chart: chart,
                            displayNames: displayNames) { point, bounds in
                layoutTreemap(entries[...], in: bounds).first { $0.drawingFrame.contains(point) }?.entry.id
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Storage treemap")
            .task(id: Set(entries.map(\.id))) { await loadDisplayNames(for: entries) }
        }
    }

    private func loadDisplayNames(for entries: [MapEntry]) async {
        let names = await FinderInfo.displayNames(for: entries.map(\.id), in: snapshot, reusing: displayNames)
        guard !Task.isCancelled else { return }
        displayNames = names
    }

    private func tileView(_ entry: MapEntry) -> some View {
        let name = displayNames[entry.id] ?? snapshot.name(entry.id)
        let allocation = entry.allocationLabel(isScanning: isScanning)
        return Button {
            activate(entry.id)
        } label: {
            GeometryReader { geometry in
                let size = geometry.size
                VStack(alignment: .leading, spacing: 3) {
                    if size.width >= 105 && size.height >= 86 {
                        Image(systemName: icon(for: entry.kind))
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Spacer(minLength: 0)
                    }
                    if size.width >= 52 && size.height >= 25 {
                        Text(name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    }
                    if size.width >= 70 && size.height >= 45 {
                        Text(allocation).font(.caption).lineLimit(1).monospacedDigit()
                    }
                }
                .padding(min(12, size.width / 9, size.height / 9))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            .foregroundStyle(.primary)
        }
        .buttonStyle(MapButtonStyle(outline: TileOutline()))
        .itemContextMenu(menu(entry.id), cornerRadius: 8)
        .accessibilityLabel("\(name), \(allocation)")
        .accessibilityHint(entry.kind == .folder ? "Focus folder" : "Select file")
    }
}

struct MapEntry: Sendable {
    let id: UInt32
    let allocated: UInt64
    let weight: Double
    let color: Color
    var kind: ItemKind = .other
    var category: FileCategory? = nil
}

struct MapTile {
    let entry: MapEntry
    let frame: CGRect

    var drawingFrame: CGRect {
        let inset = min(2, frame.width / 6, frame.height / 6)
        return frame.insetBy(dx: inset, dy: inset)
    }
}

private struct TileOutline: Shape {
    func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: min(8, rect.width / 4, rect.height / 4))
    }
}

func layoutTreemap(_ entries: ArraySlice<MapEntry>, in frame: CGRect) -> [MapTile] {
    guard let first = entries.first else { return [] }
    guard entries.count > 1 else { return [MapTile(entry: first, frame: frame)] }

    let total = entries.reduce(0.0) { $0 + $1.weight }
    var firstTotal = first.weight
    var split = entries.startIndex + 1
    while split < entries.endIndex - 1 && firstTotal + entries[split].weight / 2 < total / 2 {
        firstTotal += entries[split].weight
        split += 1
    }
    let axis: CGRectEdge = frame.width >= frame.height ? .minXEdge : .minYEdge
    let extent = axis == .minXEdge ? frame.width : frame.height
    let (left, right) = frame.divided(atDistance: extent * (firstTotal / total), from: axis)
    return layoutTreemap(entries[..<split], in: left) + layoutTreemap(entries[split...], in: right)
}
