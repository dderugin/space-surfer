import Darwin
import DiskWalker
import Foundation

public enum ItemKind: Sendable {
    case file, folder, symbolicLink, other
}

public enum FileCategory: UInt8, CaseIterable, Sendable {
    // Values follow SSFileCategory in DiskWalker.
    case images = 1, video, audio, documents, archives, code, other

    fileprivate var native: SSFileCategory { SSFileCategory(rawValue: rawValue) }
}

public struct FileTypeTotal: Equatable, Sendable {
    public let category: FileCategory
    public let allocated: UInt64
    public let count: UInt32
}

public struct ScanItem: Sendable {
    public let id: UInt32
    public let parent: UInt32?
    public let allocated: UInt64
    public let descendants: UInt32
    public let kind: ItemKind
    public let fileCategory: FileCategory?
}

public struct ScanProgress: Equatable, Sendable {
    public let visited: UInt64
    public let skipped: UInt64
}

public enum ScanSkipReason: Int, Sendable {
    case permissionDenied, requiresDownload, otherVolume, alreadyIncluded, itemUnavailable, readError

    fileprivate init(_ reason: SSSkipReason) {
        switch reason {
        case SSPermissionDenied: self = .permissionDenied
        case SSRequiresDownload: self = .requiresDownload
        case SSOtherVolume: self = .otherVolume
        case SSAlreadyIncluded: self = .alreadyIncluded
        case SSItemUnavailable: self = .itemUnavailable
        default: self = .readError
        }
    }
}

public struct ScanCoverage: Sendable {
    public struct Finding: Identifiable, Sendable {
        public struct ID: Hashable, Sendable {
            public let folder: UInt32
            public let reason: ScanSkipReason
            public let partial: Bool
        }

        public let id: ID
        public let path: String
        public let count: Int
    }

    public let findings: [Finding]
    public let omitted: UInt64
    public let hasPermissionDenial: Bool
}

public struct RankedItems: Sendable {
    public let ids: [UInt32]
    public let total: Int
}

public struct FilenameMatches: Sendable {
    public let ids: [UInt32]
    public let next: UInt32
    public let complete: Bool
}

public enum FilenameSort: Hashable, Sendable {
    case size(ascending: Bool)
    case modificationDate(ascending: Bool)

    fileprivate var native: SSSearchOrder {
        switch self {
        case .size(let ascending): ascending ? SSAscendingSize : SSDescendingSize
        case .modificationDate(let ascending): ascending ? SSAscendingModified : SSDescendingModified
        }
    }
}

public struct SortedFilenameMatches: Sendable {
    public let ids: [UInt32]
    public let complete: Bool
}

public enum Ranking: Sendable {
    case contents, folders, files

    fileprivate var native: SSRanking {
        switch self {
        case .contents: SSContents
        case .folders: SSFolders
        case .files: SSBiggestFiles
        }
    }
}

/// Owns the native atomic progress counters and cancellation flag.
public final class ScanControl: @unchecked Sendable {
    fileprivate let handle: OpaquePointer

    public init() throws {
        guard let handle = ss_control_create() else { throw POSIXError(.ENOMEM) }
        self.handle = handle
    }

    deinit { ss_control_destroy(handle) }

    public func cancel() { ss_cancel(handle) }

    var isCancelled: Bool { ss_is_cancelled(handle) }

    public var progress: ScanProgress {
        let progress = ss_progress(handle)
        return ScanProgress(visited: progress.visited, skipped: progress.skipped)
    }
}

/// Owns a single native scan. The index synchronizes its mutable data and
/// returns copies so Swift callers never borrow storage that the walker can move.
public final class ScanSnapshot: @unchecked Sendable {
    public static let root: UInt32 = 0
    public static let defaultWorkerCount = UInt32(SSDefaultWorkerCount)
    public static let maximumWorkerCount = UInt32(SSMaxWorkerCount)
    public let url: URL
    let removalIdentity = UUID()
    private let handle: OpaquePointer
    private let control: ScanControl

    public var progress: ScanProgress {
        ScanProgress(visited: control.progress.visited, skipped: ss_copy_skips(handle, nil, 0).omitted)
    }

    public func makeFolderBaseline(for folder: UInt32) async throws -> FolderBaseline {
        let control = try ScanControl()
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                let collection = FolderBaselineCollection()
                let captured = ss_visit_folders(self.handle, folder, { context, id, parent, name, length, allocated in
                    let folders = Unmanaged<FolderBaselineCollection>.fromOpaque(context!).takeUnretainedValue()
                    let parentIndex = folders.indices[parent] ?? -1
                    folders.indices[id] = folders.entries.count
                    folders.entries.append(.init(parent: parentIndex,
                                                 name: parentIndex < 0 ? Data() : Data(bytes: name!, count: length),
                                                 allocated: allocated, incomplete: false))
                }, Unmanaged.passUnretained(collection).toOpaque(), control.handle)
                if ss_is_cancelled(control.handle) { throw CancellationError() }
                guard captured else { throw FolderBaselineError.unavailable }
                let omitted = withUnsafeTemporaryAllocation(of: SSSkip.self, capacity: Int(SSSkipDetailLimit)) { buffer in
                    let report = ss_copy_skips(self.handle, buffer.baseAddress, buffer.count)
                    for skip in buffer.prefix(report.count) {
                        if let index = collection.indices[skip.folder] {
                            collection.entries[index].incomplete = true
                        }
                    }
                    return report.omitted > 0
                }
                let (location, attributionRoot) = self.withScanAccess {
                    let root = FolderBaseline.Location(url: self.url)
                    return (folder == Self.root ? root : FolderBaseline.Location(url: self.url(for: folder)), root)
                }
                return FolderBaseline(location: location, attributionRoot: attributionRoot,
                                      entries: collection.entries, omittedCoverage: omitted)
            }.value
        } onCancel: {
            control.cancel()
        }
    }

    /// Compares the data forks of regular files already present in the scan.
    public func duplicateFiles(in folder: UInt32) async throws -> DuplicateFileReport {
        let control = try ScanControl()
        return try await withTaskCancellationHandler {
            let report = try await Task.detached(priority: .utility) {
                let candidates = DuplicateCandidates()
                let available = ss_visit_files(self.handle, folder, { context, id, size in
                    let candidates = Unmanaged<DuplicateCandidates>.fromOpaque(context!).takeUnretainedValue()
                    candidates.bySize[size, default: []].append(id)
                }, Unmanaged.passUnretained(candidates).toOpaque(), control.handle)
                if control.isCancelled { throw CancellationError() }
                guard available else { throw CocoaError(.fileReadNoSuchFile) }
                return try self.matchDuplicateCandidates(candidates.bySize, control: control)
            }.value
            try Task.checkCancellation()
            return report
        } onCancel: {
            control.cancel()
        }
    }

    public func scanCoverage() -> ScanCoverage {
        let (counts, report) = withUnsafeTemporaryAllocation(of: SSSkip.self, capacity: Int(SSSkipDetailLimit)) { buffer in
            let report = ss_copy_skips(handle, buffer.baseAddress, buffer.count)
            var counts: [ScanCoverage.Finding.ID: Int] = [:]
            for skip in buffer.prefix(report.count) {
                let id = ScanCoverage.Finding.ID(folder: skip.folder, reason: ScanSkipReason(skip.reason), partial: skip.partial)
                counts[id, default: 0] += 1
            }
            return (counts, report)
        }
        var paths: [UInt32: String] = [:]
        let findings = counts.map { id, count in
            let path = paths[id.folder] ?? url(for: id.folder).path
            paths[id.folder] = path
            return ScanCoverage.Finding(id: id, path: path, count: count)
        }.sorted {
            if $0.path != $1.path { return $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            if $0.id.partial != $1.id.partial { return $0.id.partial }
            return $0.id.reason.rawValue < $1.id.reason.rawValue
        }
        return ScanCoverage(findings: findings, omitted: report.omitted, hasPermissionDenial: report.permission_denied)
    }

    public init(_ url: URL, control: ScanControl) throws {
        var error: Int32 = 0
        guard let handle = ss_scan_create(&error) else {
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EINVAL)
        }
        self.handle = handle
        self.url = url
        self.control = control
    }

    deinit { ss_scan_destroy(handle) }

    public static func scan(_ url: URL, control: ScanControl, useBulk: Bool = true,
                            workerCount: UInt32 = defaultWorkerCount) throws -> ScanSnapshot {
        let snapshot = try ScanSnapshot(url, control: control)
        _ = try snapshot.walk(useBulk: useBulk, workerCount: workerCount)
        return snapshot
    }

    /// Scans directories with up to `workerCount` workers. One worker uses serial traversal.
    public func walk(useBulk: Bool = true, workerCount: UInt32 = defaultWorkerCount) throws -> Duration {
        let start = ContinuousClock.now
        let error = withScanAccess {
            url.resolvingSymlinksInPath().withUnsafeFileSystemRepresentation { path in
                path.map { ss_scan_walk_with_workers(handle, $0, control.handle, useBulk, workerCount) } ?? EINVAL
            }
        }
        if error == ECANCELED { throw CancellationError() }
        if error != 0 { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
        return start.duration(to: .now)
    }

    public func item(_ id: UInt32) -> ScanItem {
        let item = ss_item(handle, id)
        let kind: ItemKind = switch item.kind {
        case SSFile: .file
        case SSDirectory: .folder
        case SSSymbolicLink: .symbolicLink
        default: .other
        }
        return ScanItem(id: id, parent: item.parent == SSNoItem ? nil : item.parent,
                        allocated: item.allocated, descendants: item.descendants, kind: kind,
                        fileCategory: FileCategory(rawValue: ss_file_category(item).rawValue))
    }

    public func name(_ id: UInt32) -> String {
        if id == Self.root { return url.lastPathComponent }
        return withName(id) { String(decoding: UnsafeRawBufferPointer($0), as: UTF8.self) }
    }

    public func modificationDate(for id: UInt32) -> Date? {
        var seconds: Int64 = 0
        guard ss_item_modified(handle, id, &seconds) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    func withName<T>(_ id: UInt32, body: (UnsafeBufferPointer<CChar>) throws -> T) rethrows -> T {
        try withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(NAME_MAX) + 1) { buffer in
            let length = ss_copy_name(handle, id, buffer.baseAddress, buffer.count)
            if length < buffer.count {
                return try body(UnsafeBufferPointer(start: buffer.baseAddress, count: length))
            }
            var full = [CChar](repeating: 0, count: length + 1)
            return try full.withUnsafeMutableBufferPointer { buffer in
                _ = ss_copy_name(handle, id, buffer.baseAddress, buffer.count)
                return try body(UnsafeBufferPointer(start: buffer.baseAddress, count: length))
            }
        }
    }

    public func trail(to id: UInt32) -> [UInt32] {
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 32) { buffer in
            let count = ss_copy_trail(handle, id, buffer.baseAddress, buffer.count)
            if count <= buffer.count {
                return Array(UnsafeBufferPointer(start: buffer.baseAddress, count: count))
            }
            // Parent IDs remain stable for the lifetime of the scan.
            var trail = [UInt32](repeating: 0, count: count)
            trail.withUnsafeMutableBufferPointer {
                _ = ss_copy_trail(handle, id, $0.baseAddress, $0.count)
            }
            return trail
        }
    }

    public func url(for id: UInt32) -> URL {
        guard id != Self.root else { return url }
        return itemURL(id, base: url)
    }

    func itemURL(_ id: UInt32, base: URL) -> URL {
        // Construct the URL from raw names so Finder can also reveal non-UTF-8 names.
        var path = base.withUnsafeFileSystemRepresentation { base in
            base.map { Array(UnsafeBufferPointer(start: $0, count: strlen($0))) } ?? []
        }
        for component in trail(to: id).dropFirst() {
            if path.last != 47 { path.append(47) }
            withName(component) { path.append(contentsOf: $0) }
        }
        path.append(0)
        return path.withUnsafeBufferPointer {
            URL(fileURLWithFileSystemRepresentation: $0.baseAddress!, isDirectory: item(id).kind == .folder, relativeTo: nil)
        }
    }

    func forgetRemovedItem(_ id: UInt32) -> Bool {
        ss_forget_removed_item(handle, id)
    }

    func indexedFolder(containing relativePath: some Sequence<String>) -> UInt32 {
        var folder = Self.root
        for component in relativePath {
            let child = component.withCString { ss_directory_child(handle, folder, $0) }
            if child == SSNoItem { break }
            folder = child
        }
        return folder
    }

    public func containsItem(_ id: UInt32) -> Bool {
        ss_item_is_attached(handle, id)
    }

    func walkFolder(_ descriptor: Int32, from original: ScanSnapshot, control: ScanControl) throws {
        try Self.checkRefresh(ss_scan_walk_folder(handle, original.handle, descriptor, control.handle))
    }

    func replaceFolder(_ id: UInt32, with replacement: ScanSnapshot, control: ScanControl) throws {
        try Self.checkRefresh(ss_replace_folder(handle, id, replacement.handle, control.handle))
    }

    private static func checkRefresh(_ code: Int32) throws {
        if code == ECANCELED { throw CancellationError() }
        if code != 0 { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
    }

    func matchesRoot(_ descriptor: Int32) -> Bool {
        ss_scan_root_matches(handle, descriptor)
    }

    func matchesItem(_ id: UInt32, _ attributes: inout stat) -> Bool {
        ss_item_matches(handle, id, &attributes)
    }

    func withScanAccess<T>(_ action: () throws -> T) rethrows -> T {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try action()
    }

    /// Queries indexed items. A cursor can resume when the live index grows.
    public func searchFilenames(_ query: String, filters: FilenameFilters = .init(),
                                from cursor: UInt32 = 1, limit: Int) async throws -> FilenameMatches {
        let control = try ScanControl()
        let nativeFilters = filters.native
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                var ids = [UInt32](repeating: 0, count: max(0, limit))
                let result = ids.withUnsafeMutableBufferPointer { buffer in
                    query.withCString { ss_search(self.handle, $0, nativeFilters, cursor, buffer.baseAddress, buffer.count, control.handle) }
                }
                if ss_is_cancelled(control.handle) { throw CancellationError() }
                ids.removeLast(ids.count - result.count)
                return FilenameMatches(ids: ids, next: result.next, complete: result.complete)
            }.value
        } onCancel: {
            control.cancel()
        }
    }

    public func ranked(in folder: UInt32, mode: Ranking, limit: Int) async throws -> RankedItems {
        let control = try ScanControl()
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                var ids = [UInt32](repeating: 0, count: max(0, limit))
                let total = ids.withUnsafeMutableBufferPointer {
                    ss_rank(self.handle, folder, mode.native, $0.baseAddress, $0.count, control.handle)
                }
                if ss_is_cancelled(control.handle) { throw CancellationError() }
                if ids.count > total { ids.removeLast(ids.count - total) }
                return RankedItems(ids: ids, total: total)
            }.value
        } onCancel: {
            control.cancel()
        }
    }

    public func searchFilenames(_ query: String, filters: FilenameFilters = .init(),
                                sort: FilenameSort, limit: Int) async throws -> SortedFilenameMatches {
        let control = try ScanControl()
        let nativeFilters = filters.native
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                let page = withUnsafeTemporaryAllocation(of: SSSortedMatch.self, capacity: max(0, limit)) { buffer in
                    let result = query.withCString {
                        ss_search_sorted(self.handle, $0, nativeFilters, sort.native, buffer.baseAddress, buffer.count, control.handle)
                    }
                    return SortedFilenameMatches(ids: buffer.prefix(result.count).map(\.id), complete: result.complete)
                }
                if ss_is_cancelled(control.handle) { throw CancellationError() }
                return page
            }.value
        } onCancel: {
            control.cancel()
        }
    }

    public func fileTypeTotals(in folder: UInt32) async throws -> [FileTypeTotal] {
        let control = try ScanControl()
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .utility) {
                var totals = [SSFileTypeTotal](repeating: .init(), count: Int(SSFileCategoryCount.rawValue))
                totals.withUnsafeMutableBufferPointer {
                    ss_file_type_totals(self.handle, folder, $0.baseAddress, control.handle)
                }
                if ss_is_cancelled(control.handle) { throw CancellationError() }
                return FileCategory.allCases.compactMap { category in
                    let total = totals[Int(category.rawValue)]
                    guard total.count > 0 else { return nil }
                    return FileTypeTotal(category: category, allocated: total.allocated, count: total.count)
                }
            }.value
        } onCancel: {
            control.cancel()
        }
    }
}

private final class DuplicateCandidates {
    var bySize: [UInt64: [UInt32]] = [:]
}

public struct FilenameFilters: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case all, files, folders
    }

    /// When set, searches the descendants of this folder.
    public let folder: UInt32?
    public let kind: Kind
    public let category: FileCategory?
    /// A positive minimum matches regular files with at least this many allocated bytes.
    public let minimumFileSize: UInt64
    public let modifiedBefore: Date?

    public init(folder: UInt32? = nil, kind: Kind = .all, minimumFileSize: UInt64 = 0,
                category: FileCategory? = nil, modifiedBefore: Date? = nil) {
        self.folder = folder
        self.kind = kind
        self.minimumFileSize = minimumFileSize
        self.category = category
        self.modifiedBefore = modifiedBefore
    }

    fileprivate var native: SSSearchFilters {
        let nativeKind: SSSearchKind = switch kind {
        case .all: SSAnySearchKind
        case .files: SSSearchFiles
        case .folders: SSSearchFolders
        }
        let seconds = modifiedBefore?.timeIntervalSince1970.rounded(.up)
        return SSSearchFilters(folder: folder ?? SSNoItem, kind: nativeKind,
                               category: category?.native ?? SSNoFileCategory, minimum_file_size: minimumFileSize,
                               filter_by_modification: seconds != nil,
                               modified_before: seconds.flatMap(Int64.init(exactly:)) ?? .max)
    }
}
