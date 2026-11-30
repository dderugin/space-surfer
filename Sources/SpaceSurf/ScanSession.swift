import AppKit
import Observation
import ScanCore

struct RemovalChange: Equatable {
    let id = UUID()
    let removed: [UInt32: UInt32]
    let method: RemovalMethod
}

@MainActor
@Observable
final class ScanSession {
    private static let startupDisk = URL(filePath: "/", directoryHint: .isDirectory)

    /// The window has one active operation. In particular, a pending deletion
    /// confirmation keeps its snapshot in place until the user decides.
    private enum Activity {
        case idle
        case choosingFolder
        case scanning(URL, ScanControl, stopping: Bool)
        case savingScan
        case refreshingFolder(String)
        case preparingRemoval
        case confirmingRemoval(RemovalBatch)
        case removing
    }

    private var activity = Activity.idle
    private(set) var result: ScanSnapshot?
    private(set) var volumeSpace: VolumeSpace?
    private(set) var isReadingVolume = false
    private var volumeRequest: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    var failure: String?
    private(set) var scanned: UInt64 = 0
    private(set) var skipped: UInt64 = 0
    private(set) var elapsed: Duration?
    private(set) var stoppedEarly = false
    var removalFailure: String?
    private(set) var removalChange: RemovalChange?
    private(set) var folderRefresh: UUID?
    private(set) var cleanupIDs: Set<UInt32> = []

    var source: URL? {
        if case let .scanning(url, _, _) = activity { return url }
        return nil
    }

    var isStopping: Bool {
        if case let .scanning(_, _, stopping) = activity { return stopping }
        return false
    }

    var isRemoving: Bool {
        switch activity {
        case .preparingRemoval, .removing: true
        default: false
        }
    }

    var refreshingFolder: String? {
        if case let .refreshingFolder(name) = activity { return name }
        return nil
    }

    var permanentRemoval: RemovalBatch? {
        if case let .confirmingRemoval(batch) = activity { return batch }
        return nil
    }

    var canStartScan: Bool {
        if case .idle = activity { return true }
        return false
    }

    var isSavingScan: Bool {
        if case .savingScan = activity { return true }
        return false
    }

    func saveScan(in library: SavedScanLibrary) async throws -> SavedScan? {
        guard canStartScan, elapsed != nil, let result else { return nil }
        activity = .savingScan
        defer { activity = .idle }
        let baseline = try await result.makeFolderBaseline(for: ScanSnapshot.root)
        return try await library.save(baseline)
    }

    var completedScanBytes: UInt64? {
        guard elapsed != nil, source == nil else { return nil }
        return result?.item(ScanSnapshot.root).allocated
    }

    func scanStartupDisk() {
        scan(Self.startupDisk)
    }

    func scanHomeFolder() {
        scan(FileManager.default.homeDirectoryForCurrentUser)
    }

    func chooseFolder() {
        chooseDirectory(prompt: "Scan", message: "Choose a folder or mounted drive to scan.") { [weak self] in
            self?.scan($0)
        }
    }

    func chooseFavorite(add: @escaping @MainActor (URL) -> Void) {
        chooseDirectory(prompt: "Add Favorite", message: "Choose a folder to add to the sidebar.", action: add)
    }

    private func chooseDirectory(prompt: String, message: String, action: @escaping @MainActor (URL) -> Void) {
        guard canStartScan else { return }
        activity = .choosingFolder
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = message
        let choose: @MainActor @Sendable (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            activity = .idle
            if response == .OK, let url = panel.url { action(url) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: choose)
        } else {
            panel.begin(completionHandler: choose)
        }
    }

    func cancel() {
        if refreshingFolder != nil {
            refreshTask?.cancel()
            return
        }
        guard case let .scanning(url, control, _) = activity else { return }
        activity = .scanning(url, control, stopping: true)
        control.cancel()
    }

    func rescanFolder(_ id: UInt32) {
        guard canStartScan, let snapshot = result, snapshot.containsItem(id),
              snapshot.item(id).kind == .folder else { return }
        if id == ScanSnapshot.root, stoppedEarly, scanned == 0 {
            scan(snapshot.url)
            return
        }
        let name = id == ScanSnapshot.root ? Design.scanName(snapshot.url) : snapshot.name(id)
        activity = .refreshingFolder(name)
        refreshTask = Task { [weak self] in
            guard let self else { return }
            defer {
                activity = .idle
                refreshTask = nil
            }
            do {
                try await refreshFolder(id, in: snapshot)
                removalChange = nil
            } catch is CancellationError {
                return
            } catch {
                failure = "Couldn’t rescan \(name). \(error.localizedDescription)"
            }
        }
    }

    private func refreshFolder(_ id: UInt32, in snapshot: ScanSnapshot) async throws {
        let start = ContinuousClock.now
        try await snapshot.rescanFolder(id)
        if id == ScanSnapshot.root {
            scanned = UInt64(snapshot.item(id).descendants)
            elapsed = start.duration(to: .now)
            stoppedEarly = false
        }
        skipped = snapshot.progress.skipped
        cleanupIDs = cleanupIDs.filter(snapshot.containsItem)
        folderRefresh = UUID()
        refreshVolumeSpace(for: snapshot)
    }

    func addToCleanup(_ ids: Set<UInt32>) {
        guard let snapshot = result else { return }
        cleanupIDs.formUnion(ids.filter { id in
            guard id != ScanSnapshot.root, snapshot.containsItem(id) else { return false }
            let kind = snapshot.item(id).kind
            return kind == .file || kind == .folder
        })
    }

    func removeFromCleanup(_ ids: Set<UInt32>) {
        cleanupIDs.subtract(ids)
    }

    func trashCleanupSelection(_ ids: Set<UInt32>) {
        requestRemoval(ids.intersection(cleanupIDs), using: .trash, fromCleanupReview: true)
    }

    func requestRemoval(_ ids: Set<UInt32>, using method: RemovalMethod) {
        requestRemoval(ids, using: method, fromCleanupReview: false)
    }

    private func requestRemoval(_ ids: Set<UInt32>, using method: RemovalMethod, fromCleanupReview: Bool) {
        guard canStartScan, let snapshot = result, !ids.isEmpty, !ids.contains(ScanSnapshot.root) else { return }
        removalFailure = nil
        activity = .preparingRemoval
        Task {
            do {
                let batch = try await Task.detached(priority: .userInitiated) { try RemovalBatch(snapshot: snapshot, ids: ids) }.value
                if method == .trash {
                    activity = .removing
                    await remove(batch, from: snapshot, using: method, keepCleanupReview: fromCleanupReview)
                } else {
                    activity = .confirmingRemoval(batch)
                }
            } catch {
                activity = .idle
                removalFailure = error.localizedDescription
            }
        }
    }

    func confirmRemoval(_ batch: RemovalBatch) {
        guard permanentRemoval?.id == batch.id, let snapshot = result else { return }
        activity = .removing
        Task { await remove(batch, from: snapshot, using: .permanent) }
    }

    func dismissRemovalConfirmation() {
        if case .confirmingRemoval = activity { activity = .idle }
    }

    private func remove(_ batch: RemovalBatch, from snapshot: ScanSnapshot, using method: RemovalMethod,
                        keepCleanupReview: Bool = false) async {
        defer { if isRemoving { activity = .idle } }
        let outcome = await Task.detached(priority: .userInitiated) { batch.run(on: snapshot, using: method) }.value
        skipped = snapshot.progress.skipped
        if !outcome.removed.isEmpty {
            cleanupIDs = cleanupIDs.filter { id in
                snapshot.trail(to: id).allSatisfy { outcome.removed[$0] == nil }
            }
            folderRefresh = nil
            removalChange = RemovalChange(removed: outcome.removed, method: method)
        }
        if outcome.needsRefresh {
            if keepCleanupReview || !cleanupIDs.isEmpty {
                do {
                    try await refreshFolder(ScanSnapshot.root, in: snapshot)
                } catch {
                    failure = "Couldn’t refresh the scan after removing items. \(error.localizedDescription)"
                }
            } else {
                activity = .idle
                scan(snapshot.url)
            }
        } else if !outcome.removed.isEmpty {
            refreshVolumeSpace(for: snapshot)
        }
        if !outcome.failures.isEmpty {
            let failures = outcome.failures.prefix(8).joined(separator: "\n")
            let extra = outcome.failures.count > 8 ? "\n\(outcome.failures.count - 8) more items couldn’t be removed." : ""
            removalFailure = "\(outcome.removed.count) removed, \(outcome.failures.count) failed.\n\n\(failures)\(extra)"
        }
    }

    func scan(_ url: URL) {
        guard canStartScan else { return }
        do {
            let control = try ScanControl()
            let snapshot = try ScanSnapshot(url, control: control)
            activity = .scanning(url, control, stopping: false)
            result = snapshot
            volumeSpace = nil
            failure = nil
            removalChange = nil
            folderRefresh = nil
            cleanupIDs.removeAll()
            scanned = 0
            skipped = 0
            elapsed = nil
            stoppedEarly = false
            refreshVolumeSpace(for: snapshot)
            Task { await walk(snapshot, control: control) }
        } catch {
            failure = error.localizedDescription
        }
    }

    private func refreshVolumeSpace(for snapshot: ScanSnapshot) {
        volumeRequest?.cancel()
        isReadingVolume = true
        let url = snapshot.url
        volumeRequest = Task { [weak self] in
            let space = await Task.detached(priority: .userInitiated) { VolumeSpace.read(for: url) }.value
            guard let self, !Task.isCancelled else { return }
            if let space { volumeSpace = space }
            isReadingVolume = false
            volumeRequest = nil
        }
    }

    private func walk(_ snapshot: ScanSnapshot, control: ScanControl) async {
        let worker = Task.detached(priority: .userInitiated) { try snapshot.walk() }
        let ticker = Task {
            while !Task.isCancelled {
                let progress = control.progress
                scanned = progress.visited
                skipped = progress.skipped
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer {
            ticker.cancel()
            let progress = control.progress
            scanned = progress.visited
            skipped = progress.skipped
            activity = .idle
        }
        do {
            elapsed = try await worker.value
            refreshVolumeSpace(for: snapshot)
        } catch is CancellationError {
            stoppedEarly = true
        } catch {
            stoppedEarly = true
            failure = "Couldn’t scan \(Design.scanName(snapshot.url)). \(error.localizedDescription)"
            if control.progress.visited == 0 {
                volumeRequest?.cancel()
                volumeRequest = nil
                isReadingVolume = false
                result = nil
            }
        }
    }
}
