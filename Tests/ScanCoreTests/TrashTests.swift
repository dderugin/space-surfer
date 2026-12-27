import Darwin
import Foundation
@testable import ScanCore
import Testing

enum TrashDestination: CaseIterable, Sendable {
    case outsideScan, insideScan, aliasedFolderInsideScan, newFolderInsideScan, unknown
}

@Test(arguments: TrashDestination.allCases)
func trashMoveUpdatesOnlyTheAffectedPartOfTheScan(destination: TrashDestination) async throws {
    let files = FileManager.default
    let fixture = try makeTemporaryScanDirectory()
    defer { try? files.removeItem(at: fixture) }

    let root = fixture.appending(path: "Scan", directoryHint: .isDirectory)
    let insideScan = destination != .outsideScan && destination != .unknown
    let container = insideScan ? root.appending(path: "Home") : fixture.appending(path: "Scan backup")
    let trash = container.appending(path: ".Trash", directoryHint: .isDirectory)
    let trashExists = destination != .newFolderInsideScan
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    try files.createDirectory(at: trashExists ? trash : container, withIntermediateDirectories: true)
    let payload = Data(repeating: 19, count: 8_192)
    let source = root.appending(path: "Keep recoverable.bin")
    try payload.write(to: source)
    let snapshot = try ScanSnapshot.scan(root, control: ScanControl())
    let ranked = try await snapshot.ranked(in: ScanSnapshot.root, mode: .files, limit: 1)
    let item = try snapshot.prepareRemoval(of: #require(ranked.ids.first))
    let originalAllocated = snapshot.item(item.id).allocated
    try payload.write(to: root.appending(path: "Unrelated.bin"))

    let recycled = trash.appending(path: "Recovered name.bin")
    let alias = fixture.appending(path: "Trash alias")
    if destination == .aliasedFolderInsideScan {
        try files.createSymbolicLink(at: alias, withDestinationURL: trash)
    }
    let updated = try snapshot.remove(item, using: .trash) { original in
        #expect(original.lastPathComponent == source.lastPathComponent)
        if !trashExists { try files.createDirectory(at: trash, withIntermediateDirectories: false) }
        try files.moveItem(at: original, to: recycled)
        if destination == .aliasedFolderInsideScan { return alias.appending(path: recycled.lastPathComponent) }
        return destination == .unknown ? nil : recycled
    }
    #expect(updated == (destination != .unknown))
    #expect(!files.fileExists(atPath: source.path(percentEncoded: false)))
    #expect(try Data(contentsOf: recycled) == payload)
    let expectedNames = insideScan ? ["Recovered name.bin"] : []
    let after = try await snapshot.ranked(in: ScanSnapshot.root, mode: .files, limit: 10)
    #expect(after.ids.map(snapshot.name) == expectedNames)
    #expect(!snapshot.containsItem(item.id))
    if insideScan {
        let moved = try #require(after.ids.first)
        #expect(snapshot.url(for: moved).resolvingSymlinksInPath() == recycled.resolvingSymlinksInPath())
        #expect(snapshot.item(moved).allocated == originalAllocated)
        #expect(snapshot.item(ScanSnapshot.root).allocated == originalAllocated)
    }
}

@Test(.enabled(if: geteuid() != 0))
func movingToAnUnreadableTrashPreservesScanCoverage() async throws {
    let files = FileManager.default
    let root = try makeTemporaryScanDirectory()
    defer { try? files.removeItem(at: root) }
    let trash = root.appending(path: ".Trash", directoryHint: .isDirectory)
    try files.createDirectory(at: trash, withIntermediateDirectories: false)
    let path = trash.path(percentEncoded: false)
    defer { _ = chmod(path, 0o700) }
    try #require(chmod(path, 0) == 0)
    let source = root.appending(path: "Source.bin")
    try Data([1]).write(to: source)
    let snapshot = try ScanSnapshot.scan(root, control: ScanControl())
    let before = try await snapshot.ranked(in: ScanSnapshot.root, mode: .files, limit: 1)
    let target = try snapshot.prepareRemoval(of: #require(before.ids.first))
    let coverage = snapshot.scanCoverage()
    #expect(coverage.hasPermissionDenial)

    let moved = trash.appending(path: source.lastPathComponent)
    #expect(try snapshot.remove(target, using: .trash) { original in
        try #require(chmod(path, 0o700) == 0)
        try files.moveItem(at: original, to: moved)
        try #require(chmod(path, 0) == 0)
        return moved
    })
    #expect(!snapshot.containsItem(target.id))
    #expect(snapshot.scanCoverage().findings.map(\.id) == coverage.findings.map(\.id))
    try #require(chmod(path, 0o700) == 0)
    #expect(files.fileExists(atPath: moved.path))
}

@Test func trashMoveUpdatesBothPathsWhileLeavingAWholeScanToTheUser() async throws {
    let files = FileManager.default
    let root = try makeTemporaryScanDirectory()
    defer { try? files.removeItem(at: root) }
    let trash = root.appending(path: ".Trash", directoryHint: .isDirectory)
    try files.createDirectory(at: trash, withIntermediateDirectories: false)
    let source = root.appending(path: "Source.bin")
    let alias = root.appending(path: "Alias.bin")
    try Data(repeating: 1, count: 8_192).write(to: source)
    try files.linkItem(at: source, to: alias)
    let snapshot = try ScanSnapshot.scan(root, control: ScanControl())
    let matches = try await snapshot.searchFilenames("Source.bin", limit: 1)
    let target = try snapshot.prepareRemoval(of: #require(matches.ids.first))
    let initialBytes = snapshot.item(ScanSnapshot.root).allocated
    try Data([2]).write(to: root.appending(path: "Unrelated.bin"))

    let destination = trash.appending(path: "Trashed.bin")
    let updated = try snapshot.remove(target, using: .trash) { original in
        try files.moveItem(at: original, to: destination)
        return destination
    }
    #expect(!updated)
    #expect(!snapshot.containsItem(target.id))
    let after = try await snapshot.ranked(in: ScanSnapshot.root, mode: .files, limit: 10)
    #expect(Set(after.ids.map(snapshot.name)) == ["Alias.bin", "Trashed.bin"])
    #expect(snapshot.item(ScanSnapshot.root).allocated == initialBytes)
}

@Test func refusedTrashMoveKeepsTheItemAndIndex() async throws {
    let root = try makeTemporaryScanDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let source = root.appending(path: "File.bin")
    let payload = Data([41])
    try payload.write(to: source)
    let snapshot = try ScanSnapshot.scan(root, control: ScanControl())
    let ranked = try await snapshot.ranked(in: ScanSnapshot.root, mode: .files, limit: 1)
    let item = try snapshot.prepareRemoval(of: #require(ranked.ids.first))
    #expect(throws: POSIXError(.EACCES)) {
        try snapshot.remove(item, using: .trash) { _ in throw POSIXError(.EACCES) }
    }
    #expect(try Data(contentsOf: source) == payload)
    #expect(try await snapshot.ranked(in: ScanSnapshot.root, mode: .files, limit: 1).ids == ranked.ids)
}
