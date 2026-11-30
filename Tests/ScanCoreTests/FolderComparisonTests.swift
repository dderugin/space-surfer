import Darwin
import Foundation
@testable import ScanCore
import Testing

@Test func savedBaselineRanksChangesAcrossLaterScansOfTheSameFolder() async throws {
    let files = FileManager.default
    let root = try makeTemporaryScanDirectory()
    defer { try? files.removeItem(at: root) }
    let scoped = root.appending(path: "Workspace", directoryHint: .isDirectory)
    for name in ["Grew", "Shrank", "Gone", "Unchanged"] {
        try files.createDirectory(at: scoped.appending(path: name), withIntermediateDirectories: true)
    }
    func write(_ size: Int, in folder: String) throws {
        try Data(repeating: 1, count: size).write(to: scoped.appending(path: folder).appending(path: "file"))
    }
    try write(32_000, in: "Grew")
    try write(256_000, in: "Shrank")
    try write(64_000, in: "Gone")
    try write(16_000, in: "Unchanged")

    let whole = try ScanSnapshot.scan(root, control: ScanControl())
    let matches = try await whole.searchFilenames("Workspace", filters: .init(kind: .folders), limit: 1)
    let folder = try #require(matches.ids.first)
    let captured = try await whole.makeFolderBaseline(for: folder)
    let archive = root.appending(path: "Workspace-baseline.plist")
    try captured.save(to: archive)
    let originalArchive = try Data(contentsOf: archive)

    try write(512_000, in: "Grew")
    try write(32_000, in: "Shrank")
    try files.removeItem(at: scoped.appending(path: "Gone"))
    try files.createDirectory(at: scoped.appending(path: "Added"), withIntermediateDirectories: false)
    try write(96_000, in: "Added")
    let later = try ScanSnapshot.scan(scoped, control: ScanControl())
    let current = try await later.makeFolderBaseline(for: ScanSnapshot.root)
    let baseline = try FolderBaseline.open(archive)
    let comparison = try FolderComparison(baseline: baseline, current: current)

    let grew = comparison.changes(.growth, limit: 10)
    let shrank = comparison.changes(.shrinkage, limit: 10)
    #expect(grew.map(\.path) == ["Grew", "Added"])
    #expect(shrank.map(\.path) == ["Shrank", "Gone"])
    #expect(grew.last?.before == nil)
    #expect(shrank.last?.after == nil)
    #expect(comparison.changes(.growth, limit: 1).map(\.path) == ["Grew"])
    #expect(comparison.baselineDate == captured.savedAt)
    #expect(comparison.before == whole.item(folder).allocated)
    #expect(comparison.after == later.item(ScanSnapshot.root).allocated)
    #expect(comparison.hasUncertainHardLinkAttribution)
    #expect(try Data(contentsOf: archive) == originalArchive)
}

@Test func hardLinkFolderTotalsStayStableAcrossFullAndPartialScans() async throws {
    let files = FileManager.default
    let root = try makeTemporaryScanDirectory()
    defer { try? files.removeItem(at: root) }
    let folder = root.appending(path: "A/Nested", directoryHint: .isDirectory)
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let topLevel = root.appending(path: "Z.bin")
    try Data(repeating: 1, count: 64_000).write(to: topLevel)
    try files.linkItem(at: topLevel, to: folder.appending(path: "Payload.bin"))

    let first = try ScanSnapshot.scan(root, control: ScanControl(), useBulk: false, workerCount: 1)
    let second = try ScanSnapshot.scan(root, control: ScanControl())
    let folderID = try #require(try await second.searchFilenames("Nested", limit: 1).ids.first)
    let fileID = try #require(try await second.searchFilenames("Z.bin", limit: 1).ids.first)
    let allocated = second.item(ScanSnapshot.root).allocated
    #expect(allocated >= 64_000)
    #expect(second.item(folderID).allocated == allocated)
    #expect(second.item(fileID).allocated == 0)

    let baseline = try await first.makeFolderBaseline(for: ScanSnapshot.root)
    try await second.rescanFolder(folderID)
    let current = try await second.makeFolderBaseline(for: ScanSnapshot.root)
    let comparison = try FolderComparison(baseline: baseline, current: current)
    #expect(comparison.count(.growth) == 0)
    #expect(comparison.count(.shrinkage) == 0)
    #expect(!comparison.hasUncertainHardLinkAttribution)

    let archive = root.appending(path: "legacy.plist")
    try baseline.save(to: archive)
    let reopened = try FolderBaseline.open(archive)
    let roundTrip = try FolderComparison(baseline: reopened, current: current)
    #expect(!roundTrip.hasUncertainHardLinkAttribution)
    var plist = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: archive), format: nil) as? [String: Any])
    plist.removeValue(forKey: "attributionRoot")
    try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: archive)
    let legacy = try FolderBaseline.open(archive)
    #expect(try FolderComparison(baseline: legacy, current: current).hasUncertainHardLinkAttribution)
}

@Test func comparisonExcludesUnreadableSubtreesWithoutHidingReadableSiblings() async throws {
    let files = FileManager.default
    let root = try makeTemporaryScanDirectory()
    defer { try? files.removeItem(at: root) }
    let blocked = root.appending(path: "Blocked", directoryHint: .isDirectory)
    let nested = blocked.appending(path: "Nested", directoryHint: .isDirectory)
    let readable = root.appending(path: "Readable", directoryHint: .isDirectory)
    try files.createDirectory(at: nested, withIntermediateDirectories: true)
    try files.createDirectory(at: readable, withIntermediateDirectories: false)
    try Data(repeating: 1, count: 24_000).write(to: nested.appending(path: "hidden"))
    let before = try ScanSnapshot.scan(root, control: ScanControl())
    let baseline = try await before.makeFolderBaseline(for: ScanSnapshot.root)

    try Data(repeating: 2, count: 56_000).write(to: readable.appending(path: "new"))
    let blockedPath = blocked.path
    try #require(chmod(blockedPath, 0) == 0)
    defer { _ = chmod(blockedPath, 0o700) }
    let after = try ScanSnapshot.scan(root, control: ScanControl())
    let current = try await after.makeFolderBaseline(for: ScanSnapshot.root)
    let comparison = try FolderComparison(baseline: baseline, current: current)
    #expect(comparison.hasIncompleteCoverage)
    #expect(comparison.excludedFolders == 2)
    #expect(comparison.changes(.growth, limit: 10).map(\.path) == ["Readable"])
    #expect(comparison.count(.shrinkage) == 0)
}

@Test func comparisonRejectsAnotherLocationAndMalformedBaselines() async throws {
    let first = try makeTemporaryScanDirectory()
    let second = try makeTemporaryScanDirectory()
    defer {
        try? FileManager.default.removeItem(at: first)
        try? FileManager.default.removeItem(at: second)
    }
    let scan = try ScanSnapshot.scan(first, control: ScanControl())
    let otherScan = try ScanSnapshot.scan(second, control: ScanControl())
    let baseline = try await scan.makeFolderBaseline(for: ScanSnapshot.root)
    let current = try await otherScan.makeFolderBaseline(for: ScanSnapshot.root)
    #expect(throws: FolderBaselineError.self) { try FolderComparison(baseline: baseline, current: current) }

    let archive = first.appending(path: "broken.plist")
    try baseline.save(to: archive)
    let data = try Data(contentsOf: archive)
    var plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    var entries = try #require(plist["entries"] as? [[String: Any]])
    entries.append(["parent": 1, "name": Data("loop".utf8), "allocated": 0, "incomplete": false])
    plist["entries"] = entries
    try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: archive)
    #expect(throws: FolderBaselineError.self) { try FolderBaseline.open(archive) }
}
