import ScanCore
import SwiftUI

struct SunburstMap: View {
    let snapshot: ScanSnapshot
    let folder: UInt32
    let ids: [UInt32]
    let selected: Set<UInt32>
    let revision: UInt64
    let isScanning: Bool
    let activate: (UInt32) -> Void
    let openParent: () -> Void
    let menu: (UInt32) -> ItemContextMenu

    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var children: [UInt32: [UInt32]] = [:]

    var body: some View {
        let root = snapshot.item(folder)
        let entries = mapEntries(ids.map(snapshot.item), isScanning: isScanning)
        let inner = layoutSunburst(entries, from: -90, to: 270, total: Double(root.allocated))
        let parents = inner.filter { $0.end - $0.start >= 12 && $0.entry.kind == .folder }
            .prefix(12).map(\.entry.id)
        let request = SunburstRequest(revision: revision, isScanning: isScanning, parents: parents)

        Group {
            if inner.isEmpty {
                Text(isScanning ? "Waiting for items…" : "No allocated file space in this folder.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                chart(inner, root: root)
            }
        }
        .task(id: request) { await loadChildren(for: request.parents) }
    }

    private func chart(_ inner: [SunburstSector], root: ScanItem) -> some View {
        let outer = inner.flatMap { parent -> [SunburstSector] in
            guard let ids = children[parent.id] else { return [] }
            let entries = mapEntries(ids.map(snapshot.item), isScanning: isScanning, inheritedColor: parent.entry.color)
            return layoutSunburst(entries, from: parent.start,
                                  to: parent.end, total: parent.entry.weight)
        }
        let highlighted = Set(selected.flatMap(snapshot.trail(to:)))
        let slices = makeSlices(inner, inner: 0.36, outer: 0.67, highlighted: highlighted)
            + makeSlices(outer, inner: 0.69, outer: 1, highlighted: highlighted)
        let chart = ZStack {
            SpaceMapDrawing(track: { size in
                let chart = sunburstBounds(in: CGRect(origin: .zero, size: size))
                let inset = chart.width * 0.32
                return Path { path in
                    path.addEllipse(in: chart)
                    path.addEllipse(in: chart.insetBy(dx: inset, dy: inset))
                }
            }) { size in
                let chart = sunburstBounds(in: CGRect(origin: .zero, size: size))
                return slices.map { slice in
                    let frame = slice.frame(in: chart)
                    return MapMark(path: slice.outline.path(in: frame), bounds: frame,
                                   color: slice.color, isSelected: slice.isSelected)
                }
            }
            MapOverlayLayout(frames: { bounds in
                let chart = sunburstBounds(in: bounds)
                let inset = chart.width * 0.335 + 5
                let center = chart.insetBy(dx: min(inset, chart.width / 2), dy: min(inset, chart.height / 2))
                return slices.map { $0.frame(in: chart) } + [center]
            }) {
                ForEach(slices, content: sectorButton)
                center(root)
            }
            sectorLabels(slices)
        }
        return MapHoverDetails(snapshot: snapshot, entries: slices.map(\.sector.entry),
                               isScanning: isScanning, chart: chart, usesAppKitTracking: true) { point, bounds in
            let chart = sunburstBounds(in: bounds)
            return slices.first { slice in
                let frame = slice.frame(in: chart)
                return frame.contains(point) && slice.outline.path(in: frame).contains(point)
            }?.id
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Storage sunburst")
    }

    private func makeSlices(_ sectors: [SunburstSector], inner: CGFloat, outer: CGFloat,
                            highlighted: Set<UInt32>) -> [SunburstSlice] {
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        return sectors.compactMap { sector -> SunburstSlice? in
            let path = SunburstWedge(start: sector.start, end: sector.end, inner: inner, outer: outer).path(in: bounds)
            let frame = path.boundingRect
            guard !frame.isEmpty else { return nil }
            let normalized = path.offsetBy(dx: -frame.minX, dy: -frame.minY)
                .applying(CGAffineTransform(scaleX: 1 / frame.width, y: 1 / frame.height))
            return SunburstSlice(sector: sector, outline: SectorOutline(unitPath: normalized), bounds: frame,
                                 color: sector.entry.fill(in: colorScheme, outerRing: outer == 1),
                                 isSelected: highlighted.contains(sector.id), labelRadius: (inner + outer) / 4)
        }
    }

    private func center(_ root: ScanItem) -> some View {
        VStack(spacing: 3) {
            Text(folder == ScanSnapshot.root ? Design.scanName(snapshot.url) : snapshot.name(folder))
                .font(.caption.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            Text(Design.size(root.allocated)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            if root.parent != nil {
                Button("Up one level", systemImage: "arrow.up", action: openParent)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Up one level")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func sectorButton(_ slice: SunburstSlice) -> some View {
        let entry = slice.sector.entry
        let name = snapshot.name(entry.id)
        let size = entry.allocationLabel(isScanning: isScanning)
        return Button { activate(entry.id) } label: { Color.clear }
            .buttonStyle(MapButtonStyle(outline: slice.outline))
            .contextMenu { menu(entry.id) }
            .accessibilityLabel("\(name), \(size)")
            .accessibilityHint(entry.kind == .folder ? "Focus folder" : "Select file")
    }

    private func sectorLabels(_ slices: [SunburstSlice]) -> some View {
        GeometryReader { geometry in
            let chart = sunburstBounds(in: CGRect(origin: .zero, size: geometry.size))
            if chart.width > 230 {
                ForEach(slices.compactMap { $0.label(in: chart) }) { label in
                    Text(snapshot.name(label.id))
                        .font(.caption.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.primary)
                        .frame(width: label.width).position(label.center)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func loadChildren(for parents: [UInt32]) async {
        var next: [UInt32: [UInt32]] = [:]
        for parent in parents {
            guard let page = try? await snapshot.ranked(in: parent, mode: .contents, limit: 6),
                  !Task.isCancelled else { return }
            next[parent] = page.ids
        }
        if !Task.isCancelled { children = next }
    }
}

private struct SunburstSlice: Identifiable, Sendable {
    let sector: SunburstSector
    let outline: SectorOutline
    let bounds: CGRect
    let color: Color
    let isSelected: Bool
    let labelRadius: CGFloat
    var id: UInt32 { sector.id }

    func frame(in chart: CGRect) -> CGRect {
        CGRect(x: chart.minX + bounds.minX * chart.width, y: chart.minY + bounds.minY * chart.height,
               width: bounds.width * chart.width, height: bounds.height * chart.height)
    }

    func label(in chart: CGRect) -> SunburstLabel? {
        let radius = labelRadius * chart.width
        let span = CGFloat((sector.end - sector.start) * Double.pi / 180)
        let width = min(chart.width * 0.24, radius * span - 12, bounds.width * chart.width - 8)
        guard width >= 48 else { return nil }
        let angle = (sector.start + sector.end) * Double.pi / 360
        return SunburstLabel(id: id, width: width,
                             center: CGPoint(x: chart.midX + CGFloat(cos(angle)) * radius,
                                             y: chart.midY + CGFloat(sin(angle)) * radius))
    }
}

private struct SunburstLabel: Identifiable {
    let id: UInt32
    let width: CGFloat
    let center: CGPoint
}

private struct SectorOutline: Shape, Sendable {
    let unitPath: Path

    func path(in rect: CGRect) -> Path {
        unitPath.applying(CGAffineTransform(a: rect.width, b: 0, c: 0, d: rect.height, tx: rect.minX, ty: rect.minY))
    }
}

private func sunburstBounds(in frame: CGRect) -> CGRect {
    let diameter = max(0, min(frame.width, frame.height) - 12)
    return CGRect(x: frame.midX - diameter / 2, y: frame.midY - diameter / 2, width: diameter, height: diameter)
}

private struct SunburstRequest: Equatable {
    let revision: UInt64
    let isScanning: Bool
    let parents: [UInt32]
}

struct SunburstSector: Identifiable, Sendable {
    let entry: MapEntry
    let start: Double
    let end: Double
    var id: UInt32 { entry.id }
}

func layoutSunburst(_ entries: [MapEntry], from start: Double, to end: Double, total: Double) -> [SunburstSector] {
    let denominator = max(total, entries.reduce(0) { $0 + $1.weight })
    guard denominator > 0, end > start else { return [] }
    var angle = start
    return entries.map { entry in
        let next = min(end, angle + (end - start) * entry.weight / denominator)
        let sector = SunburstSector(entry: entry, start: angle, end: next)
        angle = next
        return sector
    }
}

private struct SunburstWedge: Shape {
    let start: Double
    let end: Double
    let inner: CGFloat
    let outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let gap = min(0.7, (end - start) / 4)
        let leading = Angle.degrees(start + gap)
        let trailing = Angle.degrees(end - gap)
        return Path { path in
            path.addArc(center: center, radius: radius * outer, startAngle: leading, endAngle: trailing, clockwise: false)
            path.addArc(center: center, radius: radius * inner, startAngle: trailing, endAngle: leading, clockwise: true)
            path.closeSubpath()
        }
    }
}
