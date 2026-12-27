import Foundation
import ScanCore
import Testing

@Test(arguments: [true, false])
func duplicateFilesUseContentsAndLogicalSize(useBulk: Bool) async throws {
    let root = try makeTemporaryScanDirectory()
    let files = FileManager.default
    defer { try? files.removeItem(at: root) }
    let folder = root.appending(path: "nested")
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    let size = 1_100_000
    let sparse = root.appending(path: "sparse")
    try Data().write(to: sparse)
    let handle = try FileHandle(forWritingTo: sparse)
    try handle.truncate(atOffset: UInt64(size))
    try handle.close()
    try Data(count: size).write(to: folder.appending(path: "copy"))
    var different = Data(count: size)
    different[size - 1] = 1
    try different.write(to: folder.appending(path: "different"))
    try Data().write(to: root.appending(path: "empty"))
    try Data().write(to: folder.appending(path: "empty copy"))

    let snapshot = try ScanSnapshot.scan(root, control: ScanControl(), useBulk: useBulk)
    let report = try await snapshot.duplicateFiles(in: ScanSnapshot.root)
    #expect(report.skipped == 0)
    #expect(report.groups.map(\.fileSize) == [UInt64(size), 0])
    #expect(report.groups.map { Set($0.files.map(snapshot.name)) } == [["sparse", "copy"], ["empty", "empty copy"]])

    let folders = try await snapshot.searchFilenames("nested", limit: 1)
    let folderID = try #require(folders.ids.first)
    #expect(try await snapshot.duplicateFiles(in: folderID).groups.isEmpty)
}

@Test func duplicateFilesSkipAliasesAndReplacedPaths() async throws {
    let root = try makeTemporaryScanDirectory()
    let files = FileManager.default
    defer { try? files.removeItem(at: root) }
    let original = root.appending(path: "original")
    let copy = root.appending(path: "copy")
    let content = Data([1, 2, 3])
    try content.write(to: original)
    try files.linkItem(at: original, to: root.appending(path: "hard link"))
    try files.createSymbolicLink(at: root.appending(path: "symlink"), withDestinationURL: original)
    try content.write(to: copy)

    let snapshot = try ScanSnapshot.scan(root, control: ScanControl())
    let initial = try await snapshot.duplicateFiles(in: ScanSnapshot.root)
    let group = try #require(initial.groups.first)
    #expect(initial.groups.count == 1 && group.files.count == 2 && initial.skipped == 0)
    let names = Set(group.files.map(snapshot.name))
    #expect(names.contains("copy") && names.intersection(["original", "hard link"]).count == 1)

    try files.removeItem(at: copy)
    try files.createSymbolicLink(at: copy, withDestinationURL: original)
    let updated = try await snapshot.duplicateFiles(in: ScanSnapshot.root)
    #expect(updated.groups.isEmpty && updated.skipped == 1)

    try files.removeItem(at: copy)
    try content.write(to: copy)
    try await snapshot.rescanFolder(ScanSnapshot.root)
    let refreshed = try await snapshot.duplicateFiles(in: ScanSnapshot.root)
    #expect(refreshed.groups.count == 1 && refreshed.skipped == 0)
}
