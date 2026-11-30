import ScanCore
import SwiftUI

struct SearchControls {
    enum Scope: String {
        case entireScan = "Entire Scan"
        case thisFolder = "This Folder"
    }

    enum ModificationAge: String, CaseIterable {
        case any = "Any date"
        case olderThanMonth = "Over 30 days ago"
        case olderThanSixMonths = "Over six months ago"
        case olderThanYear = "Over a year ago"

        func cutoff(relativeTo now: Date, calendar: Calendar) -> Date? {
            let day = calendar.startOfDay(for: now)
            switch self {
            case .any: return nil
            case .olderThanMonth: return calendar.date(byAdding: .day, value: -30, to: day)
            case .olderThanSixMonths: return calendar.date(byAdding: .month, value: -6, to: day)
            case .olderThanYear: return calendar.date(byAdding: .year, value: -1, to: day)
            }
        }
    }

    var scope = Scope.entireScan
    var kind = FilenameFilters.Kind.all
    var minimumMegabytes = ""
    var category: FileCategory?
    var modificationAge = ModificationAge.any
    var sort: FilenameSort?

    var effectiveScope: Scope { category == nil ? scope : .thisFolder }
    var effectiveKind: FilenameFilters.Kind { category == nil ? kind : .files }

    func filters(in folder: UInt32, now: Date = .now, calendar: Calendar = .current) -> FilenameFilters {
        let text = minimumMegabytes.trimmingCharacters(in: .whitespaces)
        let megabytes = text.isEmpty ? 0 : (try? Double(text, format: .number)) ?? 0
        let minimum: UInt64 = effectiveKind != .folders && megabytes.isFinite && megabytes > 0
            ? UInt64(exactly: (megabytes * 1_000_000).rounded(.up)) ?? .max
            : 0
        return FilenameFilters(folder: effectiveScope == .thisFolder ? folder : nil, kind: effectiveKind,
                               minimumFileSize: minimum, category: category,
                               modifiedBefore: effectiveKind == .folders ? nil : modificationAge.cutoff(relativeTo: now, calendar: calendar))
    }
}

struct FilenameSearch: View {
    let snapshot: ScanSnapshot
    let query: String
    let filters: FilenameFilters
    let sort: FilenameSort?
    let isScanning: Bool
    let selected: Set<UInt32>
    let select: (UInt32) -> Void
    let menu: (UInt32) -> ItemContextMenu

    @ViewState private var ids: [UInt32] = []
    @ViewState private var cursor: UInt32 = 1
    @ViewState private var limit = pageSize
    @ViewState private var hasSearched = false
    @ViewState private var complete = false
    @ViewState private var failed = false

    var body: some View {
        Group {
            if failed {
                ContentUnavailableView("Search couldn’t finish", systemImage: "exclamationmark.magnifyingglass")
            } else if ids.isEmpty {
                if complete {
                    ContentUnavailableView("No matches", systemImage: "magnifyingglass")
                } else if hasSearched {
                    ContentUnavailableView("No matches yet", systemImage: "magnifyingglass",
                                           description: Text("New matches will appear as the scan continues."))
                } else {
                    ProgressView("Searching…")
                }
            } else {
                resultList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Request(limit: limit, isScanning: isScanning)) { await loadMatches() }
    }

    private var resultList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(ids.prefix(limit), id: \.self) { id in
                    let parent = snapshot.trail(to: id).dropLast().map(snapshot.name).joined(separator: " › ")
                    ItemRow(snapshot: snapshot, id: id, parent: parent, showsModified: true, alignsSearchColumns: true,
                            selected: selected.contains(id),
                            menu: menu(id), action: { select(id) })
                }
                if ids.count > limit {
                    Button("Show More Matches") { limit += pageSize }.padding(6)
                } else if isScanning {
                    ProgressView().controlSize(.small).padding(6)
                }
            }
        }
    }

    private func loadMatches() async {
        do {
            if let sort {
                if !hasSearched { try await Task.sleep(for: .milliseconds(160)) }
                try await loadSortedMatches(sort)
                return
            }
            if cursor == 1 { try await Task.sleep(for: .milliseconds(160)) }
            while !complete && ids.count <= limit {
                let page = try await snapshot.searchFilenames(query, filters: filters, from: cursor,
                                                              limit: limit + 1 - ids.count)
                try Task.checkCancellation()
                ids.append(contentsOf: page.ids)
                cursor = page.next
                complete = page.complete
                hasSearched = true
                if !complete && ids.count <= limit { try await Task.sleep(for: .milliseconds(250)) }
            }
        } catch is CancellationError {
            return
        } catch {
            failed = true
        }
    }

    private func loadSortedMatches(_ sort: FilenameSort) async throws {
        var lastProgress: ScanProgress?
        repeat {
            let progress = snapshot.progress
            if progress != lastProgress {
                let page = try await snapshot.searchFilenames(query, filters: filters, sort: sort, limit: limit + 1)
                try Task.checkCancellation()
                ids = page.ids
                hasSearched = true
                complete = page.complete
                lastProgress = progress
            }
            if !isScanning || complete { return }
            try await Task.sleep(for: .milliseconds(750))
        } while !Task.isCancelled
    }

    private struct Request: Equatable {
        let limit: Int
        let isScanning: Bool
    }
}
