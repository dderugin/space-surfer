import ScanCore

let pageSize = 128

struct PageRequest: Equatable, Sendable {
    let limit: Int
    let revision: UInt64
    let isScanning: Bool
}

/// A page is reusable only for the same size limit and scan revision. The final
/// request also runs when scanning ends without a change to the item count.
struct RankedPage: Sendable {
    let request: PageRequest
    let items: RankedItems?

    var failed: Bool { items == nil }

    static func load(_ request: PageRequest, from snapshot: ScanSnapshot,
                     folder: UInt32, mode: Ranking) async -> RankedPage? {
        do {
            let items = try await snapshot.ranked(in: folder, mode: mode, limit: request.limit)
            try Task.checkCancellation()
            return RankedPage(request: request, items: items)
        } catch is CancellationError {
            return nil
        } catch {
            return Task.isCancelled ? nil : RankedPage(request: request, items: nil)
        }
    }
}

/// Initial contents pages for the current snapshot and scan revision.
@MainActor
final class RecentFolderContents {
    private struct Entry {
        let folder: UInt32
        let page: RankedPage
    }

    private var entries: [Entry] = []

    func page(in folder: UInt32, revision: UInt64) -> RankedPage? {
        entries.first { $0.folder == folder && $0.page.request.revision == revision }?.page
    }

    func remember(_ page: RankedPage, in folder: UInt32) {
        guard !page.request.isScanning, page.request.limit == pageSize, !page.failed else { return }
        entries.removeAll { $0.folder == folder }
        entries.append(Entry(folder: folder, page: page))
        if entries.count > 16 { entries.removeFirst() }
    }
}
