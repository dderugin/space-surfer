import Darwin
import Foundation
import ScanCore
@testable import SpaceSurf
import Testing

@Test func searchControlsApplyFileSizeOnlyToFiles() {
    var controls = SearchControls(scope: .thisFolder, kind: .files, minimumMegabytes: "2")
    #expect(controls.filters(in: 42) == FilenameFilters(folder: 42, kind: .files, minimumFileSize: 2_000_000))
    controls.kind = .folders
    #expect(controls.filters(in: 42) == FilenameFilters(folder: 42, kind: .folders))
    controls.kind = .all
    controls.scope = .entireScan
    controls.minimumMegabytes = "0"
    #expect(controls.filters(in: 42) == FilenameFilters())
}

@Test func categorySearchUsesFocusedFolderAndRetainsOtherControls() {
    var controls = SearchControls(kind: .folders, minimumMegabytes: "2", category: .video)
    #expect(controls.filters(in: 42) == FilenameFilters(folder: 42, kind: .files,
                                                       minimumFileSize: 2_000_000, category: .video))
    controls.category = nil
    #expect(controls.filters(in: 42) == FilenameFilters(kind: .folders))
}

@MainActor
@Test func scanSessionKeepsConfirmationAndRemovalInSync() async throws {
    let root = try makeSessionFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "Selected.bin")
    let contents = Data([3, 1, 4])
    try contents.write(to: file)

    let session = ScanSession()
    session.scan(root)
    #expect(session.source == root)
    #expect(!session.canStartScan)
    #expect(session.isReadingVolume)
    #expect(session.completedScanBytes == nil)
    try await waitForState { session.source == nil }
    let snapshot = try #require(session.result)
    #expect(session.elapsed != nil)
    #expect(session.scanned == 1)
    let page = try await snapshot.ranked(in: ScanSnapshot.root, mode: .contents, limit: 1)
    let id = try #require(page.ids.first)
    try await waitForState { !session.isReadingVolume }
    #expect(session.completedScanBytes == snapshot.item(id).allocated)
    #expect(session.volumeSpace?.isWholeVolume == false)

    session.requestRemoval([id], using: .permanent)
    try await waitForState { !session.isRemoving }
    let dismissed = try #require(session.permanentRemoval)
    #expect(dismissed.targets.map(\.id) == [id])
    #expect(!session.canStartScan)
    session.dismissRemovalConfirmation()
    #expect(session.canStartScan)
    #expect(try Data(contentsOf: file) == contents)

    session.requestRemoval([id], using: .permanent)
    try await waitForState { !session.isRemoving }
    let current = try #require(session.permanentRemoval)
    session.confirmRemoval(dismissed)
    #expect(session.permanentRemoval?.id == current.id)
    session.confirmRemoval(current)
    try await waitForState { session.canStartScan }
    #expect(session.removalChange?.removed == [id: ScanSnapshot.root])
    #expect(snapshot.item(ScanSnapshot.root).descendants == 0)
    #expect(session.removalFailure == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
}

@MainActor
@Test func removalKeepsTheScanUntilTheUserRequestsARescan() async throws {
    let root = try makeSessionFixture()
    let files = FileManager.default
    defer { try? files.removeItem(at: root) }
    let removed = root.appending(path: "Remove.bin")
    let retained = root.appending(path: "Retain.bin")
    let folder = root.appending(path: "Other", directoryHint: .isDirectory)
    try Data(repeating: 1, count: 8_192).write(to: removed)
    try files.linkItem(at: removed, to: retained)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)

    let session = ScanSession()
    session.scan(root)
    try await waitForState { session.canStartScan }
    let snapshot = try #require(session.result)
    let initialBytes = snapshot.item(ScanSnapshot.root).allocated
    let removedIDs = try await snapshot.searchFilenames("Remove.bin", limit: 1).ids
    let removedID = try #require(removedIDs.first)
    let folderIDs = try await snapshot.searchFilenames("Other", limit: 1).ids
    let folderID = try #require(folderIDs.first)
    let newcomer = root.appending(path: "New.bin")
    try Data([2]).write(to: newcomer)

    session.requestRemoval([removedID], using: .permanent)
    try await waitForState { !session.isRemoving }
    session.confirmRemoval(try #require(session.permanentRemoval))
    try await waitForState { session.canStartScan }
    #expect(session.result === snapshot)
    #expect(session.scanNeedsRefresh)
    #expect(session.folderRefresh == nil)
    #expect(!snapshot.containsItem(removedID))
    #expect(snapshot.item(ScanSnapshot.root).allocated == initialBytes)

    session.rescanFolder(folderID)
    try await waitForState { session.canStartScan }
    #expect(session.scanNeedsRefresh)
    #expect(try await snapshot.searchFilenames("New.bin", limit: 1).ids.isEmpty)

    session.rescanFolder(ScanSnapshot.root)
    try await waitForState { session.canStartScan }
    #expect(session.result === snapshot)
    #expect(!session.scanNeedsRefresh)
    #expect(try await snapshot.searchFilenames("New.bin", limit: 1).ids.count == 1)
}

@MainActor
@Test func rescanningReleasesCompletedAndCancelledSnapshots() async throws {
    let root = try makeSessionFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([1]).write(to: root.appending(path: "Example.bin"))
    let session = ScanSession()

    session.scan(root)
    weak var completed = session.result
    try await waitForState { session.canStartScan }
    #expect(completed != nil)

    session.scan(root)
    weak var cancelled = session.result
    session.cancel()
    try await waitForState { session.canStartScan && completed == nil }
    #expect(cancelled != nil)

    session.scan(root)
    try await waitForState { session.canStartScan && cancelled == nil }
}

@MainActor
@Test func cleanupReviewDeduplicatesItemsAndPrunesRemovedEntries() async throws {
    let root = try makeSessionFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "Review Folder", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let child = folder.appending(path: "Review Child")
    let outside = root.appending(path: "Other File")
    try Data([1]).write(to: child)
    try Data([2]).write(to: outside)

    let session = ScanSession()
    session.scan(root)
    try await waitForState { session.canStartScan }
    let snapshot = try #require(session.result)
    let folderID = try #require(try await snapshot.searchFilenames("Review Folder", limit: 1).ids.first)
    let childID = try #require(try await snapshot.searchFilenames("Review Child", limit: 1).ids.first)
    let outsideID = try #require(try await snapshot.searchFilenames("Other File", limit: 1).ids.first)
    session.addToCleanup([ScanSnapshot.root, folderID, childID])
    session.addToCleanup([folderID, outsideID])
    #expect(session.cleanupIDs == [folderID, childID, outsideID])

    session.removeFromCleanup([outsideID])
    session.trashCleanupSelection([outsideID])
    #expect(session.canStartScan)
    #expect(try Data(contentsOf: outside) == Data([2]))
    #expect(session.cleanupIDs == [folderID, childID])
    session.addToCleanup([outsideID])
    try FileManager.default.removeItem(at: child)
    session.rescanFolder(folderID)
    try await waitForState { session.canStartScan }
    #expect(session.cleanupIDs == [folderID, outsideID])

    session.scan(root)
    #expect(session.cleanupIDs.isEmpty)
    try await waitForState { session.canStartScan }
}

@MainActor
@Test func stoppingScanLeavesABrowseableSnapshot() async throws {
    let root = try makeSessionFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([1]).write(to: root.appending(path: "Example.bin"))

    let session = ScanSession()
    session.scan(root)
    let snapshot = try #require(session.result)
    // Stop before the main actor can start the traversal task.
    session.cancel()
    #expect(session.isStopping)
    try await waitForState { session.canStartScan }
    #expect(session.stoppedEarly)
    #expect(session.completedScanBytes == nil)
    #expect(!session.isStopping)
    #expect(session.failure == nil)
    #expect(session.result === snapshot)
    #expect(try await snapshot.ranked(in: ScanSnapshot.root, mode: .contents, limit: 1).ids.isEmpty)
}

@MainActor
@Test func rescanningTheRootCompletesAStoppedScan() async throws {
    let root = try makeSessionFixture()
    let files = FileManager.default
    defer { try? files.removeItem(at: root) }
    let folder = root.appending(path: "Subfolder", directoryHint: .isDirectory)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    let fileCount = 8_192
    for index in 0..<fileCount {
        let file = folder.appending(path: "Entry\(index)")
        try Data().write(to: file)
    }

    let session = ScanSession()
    session.scan(root)
    let snapshot = try #require(session.result)
    let deadline = ContinuousClock.now + .seconds(5)
    while snapshot.progress.visited == 0 && session.source != nil && .now < deadline {
        await Task.yield()
    }
    try #require(snapshot.progress.visited > 0)
    session.cancel()
    try await waitForState { session.canStartScan }
    try #require(session.stoppedEarly)
    try #require(session.scanned > 0)

    session.rescanFolder(ScanSnapshot.root)
    try await waitForState { session.canStartScan }
    #expect(session.result === snapshot)
    #expect(session.folderRefresh != nil)
    #expect(!session.stoppedEarly)
    #expect(session.scanned == UInt64(fileCount + 1))
    #expect(session.completedScanBytes == snapshot.item(ScanSnapshot.root).allocated)
    let library = SavedScanLibrary(directory: root.appending(path: "Saved Scans"))
    #expect(try await session.saveScan(in: library) != nil)
}

@MainActor
@Test(.enabled(if: geteuid() != 0))
func deletingAFolderUpdatesSkipCoverageWithoutDroppingOtherSkips() async throws {
    let root = try makeSessionFixture()
    let files = FileManager.default
    let removed = root.appending(path: "Remove/Blocked", directoryHint: .isDirectory)
    let retained = root.appending(path: "Retain/Blocked", directoryHint: .isDirectory)
    defer {
        _ = chmod(removed.path, 0o700)
        _ = chmod(retained.path, 0o700)
        try? files.removeItem(at: root)
    }
    for folder in [removed, retained] {
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(chmod(folder.path, 0) == 0)
    }
    let session = ScanSession()
    session.scan(root)
    try await waitForState { session.canStartScan }
    let snapshot = try #require(session.result)
    #expect(session.skipped == 2)

    for (name, blocked, remaining) in [("Remove", removed, 1), ("Retain", retained, 0)] {
        try #require(chmod(blocked.path, 0o700) == 0)
        let matches = try await snapshot.searchFilenames(name, limit: 1)
        let id = try #require(matches.ids.first)
        session.requestRemoval([id], using: .permanent)
        try await waitForState { !session.isRemoving }
        session.confirmRemoval(try #require(session.permanentRemoval))
        try await waitForState { session.canStartScan }

        let coverage = snapshot.scanCoverage()
        #expect(!snapshot.containsItem(id))
        #expect(session.skipped == UInt64(remaining))
        #expect(coverage.findings.map(\.path) == (remaining == 1 ? [retained.path] : []))
        #expect(coverage.hasPermissionDenial == (remaining == 1))
    }
}

@MainActor
@Test func savedScansCanBeReopenedComparedAndRemoved() async throws {
    let root = try makeSessionFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "Source", directoryHint: .isDirectory)
    let folder = source.appending(path: "Workspace", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let directory = root.appending(path: "Saved Scans", directoryHint: .isDirectory)
    let library = SavedScanLibrary(directory: directory)
    let session = ScanSession()

    session.scan(source)
    #expect(try await session.saveScan(in: library) == nil)
    try await waitForState { session.canStartScan }
    let first = try #require(try await session.saveScan(in: library))
    try Data(repeating: 1, count: 32_768).write(to: folder.appending(path: "New File"))
    session.scan(source)
    try await waitForState { session.canStartScan }
    let second = try #require(try await session.saveScan(in: library))

    let reopened = SavedScanLibrary(directory: directory)
    let scans = try await reopened.list()
    #expect(scans.map(\.id) == [second.id, first.id])
    #expect(scans[0].summary.matchesLocation(of: scans[1].summary))
    #expect(scans[0].summary.matchesLocation(at: source))
    try FileManager.default.removeItem(at: source)
    let before = try await reopened.open(first)
    let after = try await reopened.open(second)
    let comparison = try FolderComparison(baseline: before, current: after)
    #expect(comparison.changes(.growth, limit: 1).first?.path == "Workspace")
    #expect(comparison.after == second.summary.allocated)

    try await reopened.remove(first)
    #expect(try await library.list().map(\.id) == [second.id])
}

@Test func rankedPageCarriesItsRequestAndDropsCancelledResults() async throws {
    let root = try makeSessionFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([1]).write(to: root.appending(path: "Example.bin"))
    let snapshot = try ScanSnapshot.scan(root, control: ScanControl())
    let request = PageRequest(limit: 1, revision: 1, isScanning: false)
    let page = try #require(await RankedPage.load(request, from: snapshot, folder: ScanSnapshot.root, mode: .files))
    #expect(page.request == request)
    #expect(page.items?.ids.map(snapshot.name) == ["Example.bin"])
    #expect(!page.failed)

    let task = Task.detached {
        withUnsafeCurrentTask { $0?.cancel() }
        return await RankedPage.load(request, from: snapshot, folder: ScanSnapshot.root, mode: .files)
    }
    #expect(await task.value == nil)
}

@MainActor
@Test func recentContentsOnlyReusesCompletedInitialPagesAtTheSameRevision() async throws {
    let root = try makeSessionFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([1]).write(to: root.appending(path: "Example.bin"))
    let snapshot = try ScanSnapshot.scan(root, control: ScanControl())
    let folder = ScanSnapshot.root
    let cache = RecentFolderContents()
    let initial = PageRequest(limit: pageSize, revision: 1, isScanning: false)
    let live = PageRequest(limit: pageSize, revision: 2, isScanning: true)
    let expanded = PageRequest(limit: pageSize * 2, revision: 2, isScanning: false)

    for request in [initial, live, expanded] {
        let page = try #require(await RankedPage.load(request, from: snapshot, folder: folder, mode: .contents))
        cache.remember(page, in: folder)
    }

    #expect(cache.page(in: folder, revision: 1)?.request == initial)
    #expect(cache.page(in: folder, revision: 2) == nil)
    #expect(cache.page(in: folder + 1, revision: 1) == nil)
}

private func makeSessionFixture() throws -> URL {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

@MainActor
private func waitForState(_ isReady: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !isReady(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(isReady(), "The session did not reach the expected state")
}
