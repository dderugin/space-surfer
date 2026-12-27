import AppKit
import ScanCore
import SwiftUI

struct MapMark {
    let path: Path
    let bounds: CGRect
    let color: Color
    let isSelected: Bool
}

struct SpaceMapDrawing: View {
    var track: ((CGSize) -> Path)?
    let marks: (CGSize) -> [MapMark]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let edge = dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)
        let selection = dark ? Color.white : Color.black.opacity(0.85)
        Canvas(rendersAsynchronously: true) { context, size in
            if let track {
                context.fill(track(size), with: .color(.primary.opacity(0.055)), style: FillStyle(eoFill: true))
            }
            let marks = marks(size)
            for mark in marks {
                context.fill(mark.path, with: .linearGradient(
                    Gradient(colors: [mark.color, mark.color.opacity(dark ? 0.72 : 0.81)]),
                    startPoint: CGPoint(x: mark.bounds.minX, y: mark.bounds.minY),
                    endPoint: CGPoint(x: mark.bounds.maxX, y: mark.bounds.maxY)
                ))
                context.stroke(mark.path, with: .color(edge), lineWidth: 0.75)
            }
            for mark in marks where mark.isSelected {
                var clipped = context
                clipped.clip(to: mark.path)
                clipped.stroke(mark.path, with: .color(selection), lineWidth: 4)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Place stable hit targets without rebuilding their labels or menus on every resize.
struct MapOverlayLayout: Layout {
    let frames: @Sendable (CGRect) -> [CGRect]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(bounds)) {
            view.place(at: CGPoint(x: frame.midX, y: frame.midY), anchor: .center,
                       proposal: ProposedViewSize(frame.size))
        }
    }
}

struct MapButtonStyle<Outline: Shape>: ButtonStyle {
    let outline: Outline
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(outline)
            .overlay {
                if focused || configuration.isPressed {
                    outline.fill(.primary.opacity(0.18))
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Keep chart details in the chart window so resizing does not dismiss native tooltip windows.
struct MapHoverDetails<Chart: View>: View {
    let snapshot: ScanSnapshot
    let entries: [MapEntry]
    let isScanning: Bool
    let chart: Chart
    var usesAppKitTracking = false
    var displayNames: [UInt32: String] = [:]
    let itemAtPoint: (CGPoint, CGRect) -> UInt32?
    @ViewState private var hoveredID: UInt32?

    var body: some View {
        Group {
            if usesAppKitTracking {
                chart.background { MapPointerTracker(moved: updateHover) }
            } else {
                GeometryReader { geometry in
                    chart.onContinuousHover { phase in
                        let point: CGPoint?
                        switch phase {
                        case let .active(location): point = location
                        case .ended: point = nil
                        }
                        updateHover(point, bounds: CGRect(origin: .zero, size: geometry.size))
                    }
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let entry = entries.first(where: { $0.id == hoveredID }) {
                let name = displayNames[entry.id] ?? snapshot.name(entry.id)
                let detail = [name, entry.allocationLabel(isScanning: isScanning),
                              entry.category?.title].compactMap { $0 }.joined(separator: " · ")
                Text(detail)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .padding(5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func updateHover(_ point: CGPoint?, bounds: CGRect) {
        let id = point.flatMap { itemAtPoint($0, bounds) }
        if id != hoveredID { hoveredID = id }
    }
}

private struct MapPointerTracker: NSViewRepresentable {
    let moved: (CGPoint?, CGRect) -> Void

    func makeNSView(context: Context) -> TrackingView { TrackingView() }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.moved = moved
    }

    final class TrackingView: NSView {
        var moved: ((CGPoint?, CGRect) -> Void)?
        override var isFlipped: Bool { true }

        init() {
            super.init(frame: .zero)
            setAccessibilityElement(false)
            addTrackingArea(NSTrackingArea(rect: .zero,
                                            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                            owner: self))
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseExited(with event: NSEvent) { moved?(nil, bounds) }
        override func mouseMoved(with event: NSEvent) {
            moved?(convert(event.locationInWindow, from: nil), bounds)
        }
    }
}

private let folderColors: [Color] = [
    Color(red: 0.50, green: 0.77, blue: 0.69),
    Color(red: 0.72, green: 0.83, blue: 0.52),
    Color(red: 0.93, green: 0.73, blue: 0.46),
    Color(red: 0.53, green: 0.74, blue: 0.86),
    Color(red: 0.88, green: 0.64, blue: 0.57),
    Color(red: 0.73, green: 0.68, blue: 0.86),
]

func mapEntries(_ items: [ScanItem], isScanning: Bool, inheritedColor: Color? = nil) -> [MapEntry] {
    let placeholderWeight = max(1, items.reduce(0.0) { $0 + Double($1.allocated) } / 50)
    return items.enumerated().compactMap { index, item in
        guard item.allocated > 0 || isScanning else { return nil }
        return MapEntry(id: item.id, allocated: item.allocated,
                        weight: item.allocated > 0 ? Double(item.allocated) : placeholderWeight,
                        color: inheritedColor ?? folderColors[index % folderColors.count],
                        kind: item.kind, category: item.fileCategory)
    }
}

extension MapEntry {
    func fill(in scheme: ColorScheme, outerRing: Bool = false) -> Color {
        if let category { return category.color(in: scheme) }
        return color.opacity(scheme == .dark ? (outerRing ? 0.39 : 0.48) : (outerRing ? 0.70 : 0.93))
    }

    @MainActor func allocationLabel(isScanning: Bool) -> String {
        isScanning && allocated == 0 && kind == .folder ? "Size pending" : Design.size(allocated)
    }
}
