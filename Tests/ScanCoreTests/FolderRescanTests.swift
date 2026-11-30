import Foundation
import ScanCore
import Testing

@Test func folderRescanUpdatesOnlyTheSubtreeAndKeepsSurvivingIDs() async throws {
    let files = FileManager.default
    let root = try makeTemporaryScanDirectory()
    defer { try? files.removeItem(at: root) }
    let parent = root.appending(path: "Parent", directoryHint: .isDirectory)
    let work = parent.appending(path: "Work", directoryHint: .isDirectory)
    let elsewhere = root.appending(path: "Elsewhere", directoryHint: .isDirectory)
    try files.createDirectory(at: work, withIntermediateDirectories: true)
    try files.createDirectory(at: elsewhere, withIntermediateDirectories: false)
    let deleted = work.appending(path: "delete.txt")
    let retained = work.appending(path: "keep.txt")
    let outside = elsewhere.appending(path: "outside.txt")
    for url in [deleted, retained, outside] { try Data(repeating: 1, count: 8_000).write(to: url) }
    let scan = try ScanSnapshot.scan(root, control: ScanControl())
    let workID = try #require(try await scan.searchFilenames("Work", limit: 1).ids.first)
    let parentID = try #require(scan.item(workID).parent)
    let deletedID = try #require(try await scan.searchFilenames("delete", limit: 1).ids.first)
    let retainedID = try #require(try await scan.searchFilenames("keep", limit: 1).ids.first)
    let outsideID = try #require(try await scan.searchFilenames("outside", limit: 1).ids.first)
    let outsideSize = scan.item(outsideID).allocated

    try files.removeItem(at: deleted)
    try files.removeItem(at: outside)
    try Data(repeating: 2, count: 160_000).write(to: work.appending(path: "new.txt"))
    try Data(repeating: 3, count: 96_000).write(to: retained)
    try await scan.rescanFolder(workID)

    #expect(scan.containsItem(workID))
    #expect(scan.containsItem(retainedID))
    #expect(!scan.containsItem(deletedID))
    #expect(scan.item(retainedID).allocated >= 96_000)
    #expect(scan.item(outsideID).allocated == outsideSize)
    let filtered = try await scan.searchFilenames(".txt", filters: .init(folder: workID, minimumFileSize: 64_000),
                                                  sort: .size(ascending: false), limit: 8)
    #expect(filtered.ids.map(scan.name) == ["new.txt", "keep.txt"])
    let total = filtered.ids.reduce(0) { $0 + scan.item($1).allocated }
    #expect(scan.item(workID).descendants == 2)
    #expect(scan.item(parentID).descendants == 3)
    #expect(scan.item(ScanSnapshot.root).descendants == 6)
    #expect(scan.item(workID).allocated == total)
    #expect(scan.item(parentID).allocated == total)
    #expect(scan.item(ScanSnapshot.root).allocated == total + outsideSize)
    try await scan.rescanFolder(workID)
    let repeated = try await scan.searchFilenames(".txt", filters: .init(folder: workID), sort: .size(ascending: false), limit: 8)
    #expect(repeated.ids == filtered.ids)
}

@Test func folderRescanReconcilesHardLinksAcrossTheSubtreeBoundary() async throws {
    let files = FileManager.default
    let root = try makeTemporaryScanDirectory()
    defer { try? files.removeItem(at: root) }
    let work = root.appending(path: "Work", directoryHint: .isDirectory)
    try files.createDirectory(at: work, withIntermediateDirectories: true)
    let outside = root.appending(path: "original")
    let alias = work.appending(path: "alias")
    try Data(repeating: 1, count: 24_000).write(to: outside)
    let scan = try ScanSnapshot.scan(root, control: ScanControl())
    let workID = try #require(try await scan.searchFilenames("Work", limit: 1).ids.first)
    let outsideID = try #require(try await scan.searchFilenames("original", limit: 1).ids.first)
    let initialSize = scan.item(outsideID).allocated

    try files.linkItem(at: outside, to: alias)
    try await scan.rescanFolder(workID)
    #expect(scan.item(ScanSnapshot.root).allocated == initialSize)
    let aliasID = try #require(try await scan.searchFilenames("alias", limit: 1).ids.first)
    #expect(scan.item(outsideID).allocated + scan.item(aliasID).allocated == initialSize)

    let handle = try FileHandle(forWritingTo: alias)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(repeating: 2, count: 80_000))
    try handle.close()
    try await scan.rescanFolder(workID)
    let updatedSize = scan.item(ScanSnapshot.root).allocated
    #expect(updatedSize >= 104_000)
    #expect(scan.item(outsideID).allocated + scan.item(aliasID).allocated == updatedSize)

    try files.removeItem(at: alias)
    try await scan.rescanFolder(workID)
    #expect(scan.item(workID).allocated == 0)
    #expect(scan.item(outsideID).allocated == updatedSize)
    #expect(scan.item(ScanSnapshot.root).allocated == updatedSize)
}

@Test func rescanningAnInaccessibleFolderLeavesThePriorIndexIntact() async throws {
    let files = FileManager.default
    let root = try makeTemporaryScanDirectory()
    defer { try? files.removeItem(at: root) }
    let work = root.appending(path: "Work", directoryHint: .isDirectory)
    try files.createDirectory(at: work, withIntermediateDirectories: true)
    try Data([1]).write(to: work.appending(path: "file"))
    let scan = try ScanSnapshot.scan(root, control: ScanControl())
    let workID = try #require(try await scan.searchFilenames("Work", limit: 1).ids.first)
    let previous = scan.item(ScanSnapshot.root).allocated
    try files.moveItem(at: work, to: root.appending(path: "Moved"))
    await #expect(throws: RemovalError.self) { try await scan.rescanFolder(workID) }
    #expect(scan.containsItem(workID))
    #expect(scan.item(ScanSnapshot.root).allocated == previous)
    try await scan.rescanFolder(ScanSnapshot.root)
    #expect(!scan.containsItem(workID))
    #expect(try await scan.searchFilenames("Moved", limit: 1).ids.count == 1)
}
