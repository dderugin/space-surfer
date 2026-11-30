import AppKit
import SwiftUI

struct ScanWindowSplit<Sidebar: View, Content: View>: View {
    private let minimumSidebarWidth: CGFloat = 185
    private let maximumSidebarWidth: CGFloat = 400
    private let minimumContentWidth: CGFloat = 680
    private let dividerWidth: CGFloat = 7

    let isSidebarVisible: Bool
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let content: () -> Content
    @AppStorage("scanSidebarWidth") private var preferredSidebarWidth = 185.0
    @ViewState private var dragOffset: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let availableWidth = max(minimumSidebarWidth, geometry.size.width - minimumContentWidth - dividerWidth)
            let limit = min(maximumSidebarWidth, availableWidth)
            let width = clampedWidth(CGFloat(preferredSidebarWidth), limit: limit)
            let displayedWidth = clampedWidth(width + dragOffset, limit: limit)
            HStack(spacing: 0) {
                if isSidebarVisible {
                    sidebar().frame(width: displayedWidth)
                    divider(width: width, displayedWidth: displayedWidth, limit: limit)
                }
                content().frame(minWidth: minimumContentWidth, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: minimumContentWidth + (isSidebarVisible ? minimumSidebarWidth + dividerWidth : 0))
    }

    private func divider(width: CGFloat, displayedWidth: CGFloat, limit: CGFloat) -> some View {
        HorizontalResizeHandle(
            onDrag: { dragOffset = $0 },
            onRelease: { offset in
                resize(width, by: offset, limit: limit)
                dragOffset = 0
            }
        )
            .frame(width: dividerWidth)
            .overlay {
                Rectangle()
                    .fill(.separator)
                    .frame(width: 1)
                    .allowsHitTesting(false)
            }
            .accessibilityElement()
            .accessibilityLabel("Sidebar width")
            .accessibilityValue("\(Int(displayedWidth.rounded())) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: resize(width, by: 20, limit: limit)
                case .decrement: resize(width, by: -20, limit: limit)
                @unknown default: break
                }
            }
    }

    private func clampedWidth(_ width: CGFloat, limit: CGFloat) -> CGFloat {
        min(max(width, minimumSidebarWidth), limit)
    }

    private func resize(_ width: CGFloat, by offset: CGFloat, limit: CGFloat) {
        let resizedWidth = clampedWidth(width + offset, limit: limit)
        if resizedWidth != width {
            preferredSidebarWidth = Double(resizedWidth)
        }
    }
}

struct HorizontalResizeHandle: NSViewRepresentable {
    let onDrag: (CGFloat) -> Void
    let onRelease: (CGFloat) -> Void

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ view: Handle, context: Context) {
        view.onDrag = onDrag
        view.onRelease = onRelease
    }

    final class Handle: NSView {
        var onDrag: ((CGFloat) -> Void)?
        var onRelease: ((CGFloat) -> Void)?
        private var startX: CGFloat = 0

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseDown(with event: NSEvent) {
            startX = event.locationInWindow.x
        }

        override func mouseDragged(with event: NSEvent) {
            onDrag?(event.locationInWindow.x - startX)
        }

        override func mouseUp(with event: NSEvent) {
            onRelease?(event.locationInWindow.x - startX)
        }
    }
}
