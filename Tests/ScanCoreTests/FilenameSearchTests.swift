import Foundation
import ScanCore
import Testing

@Test func filenameSearchResumesFromLiveCursorAndPagesWithoutDuplicates() async throws {
    let root = try makeTemporaryScanDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "Reports", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    for name in ["report.txt", "REPORT final.pdf", "notes.txt"] {
        try Data([1]).write(to: folder.appending(path: name))
    }
    let live = try ScanSnapshot(root, control: ScanControl())
    let early = try await live.searchFilenames("report", limit: 1)
    #expect(early.ids.isEmpty && !early.complete)

    _ = try await Task.detached { try live.walk() }.value
    var page = try await live.searchFilenames("report", from: early.next, limit: 1)
    var found: [String] = []
    while !page.complete {
        found.append(contentsOf: page.ids.map(live.name))
        #expect(page.ids.count == 1)
        page = try await live.searchFilenames("report", from: page.next, limit: 1)
    }
    found.append(contentsOf: page.ids.map(live.name))
    #expect(found.sorted() == ["REPORT final.pdf", "Reports", "report.txt"])
}

@Test func filenameSearchHandlesUnicodeAndExcludesDetachedBranches() async throws {
    let root = try makeTemporaryScanDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "Old", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data([1]).write(to: folder.appending(path: "Cafe\u{0301}.txt"))
    let snapshot = try ScanSnapshot.scan(root, control: ScanControl())

    let found = try await snapshot.searchFilenames("CAFÉ", limit: 16)
    #expect(found.complete)
    #expect(found.ids.map(snapshot.name) == ["Café.txt"])
    let folders = try await snapshot.searchFilenames("old", limit: 16)
    let folderID = try #require(folders.ids.first)
    let target = try snapshot.prepareRemoval(of: folderID)
    #expect(try snapshot.remove(target, using: .permanent))
    #expect(try await snapshot.searchFilenames("café", limit: 16).ids.isEmpty)
}

@Test func filenameFiltersCombineScopeKindAndAllocatedSizeAcrossPages() async throws {
    let root = try makeTemporaryScanDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "Reports")
    let nested = folder.appending(path: "Report drafts")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    for file in [folder.appending(path: "report-final"), nested.appending(path: "report-draft"),
                 root.appending(path: "report-outside")] {
        try Data(repeating: 1, count: 128_000).write(to: file)
    }
    try Data([1]).write(to: folder.appending(path: "report-small"))
    let snapshot = try ScanSnapshot.scan(root, control: ScanControl())
    let folders = try await snapshot.searchFilenames("report", filters: .init(kind: .folders), limit: 8)
    #expect(Set(folders.ids.map(snapshot.name)) == ["Reports", "Report drafts"])
    let folderID = try #require(folders.ids.first { snapshot.name($0) == "Reports" })
    let scopedFolders = try await snapshot.searchFilenames("", filters: .init(folder: folderID, kind: .folders), limit: 8)
    #expect(scopedFolders.ids.map(snapshot.name) == ["Report drafts"])

    let filters = FilenameFilters(folder: folderID, kind: .files, minimumFileSize: 64_000)
    var page = try await snapshot.searchFilenames("REPORT", filters: filters, limit: 1)
    var found = page.ids.map(snapshot.name)
    while !page.complete {
        let next = page.next
        page = try await snapshot.searchFilenames("REPORT", filters: filters, from: next, limit: 1)
        try #require(next < page.next || page.complete)
        found.append(contentsOf: page.ids.map(snapshot.name))
    }
    #expect(found.sorted() == ["report-draft", "report-final"])

    let large = try await snapshot.searchFilenames("", filters: .init(minimumFileSize: 64_000), limit: 8)
    #expect(large.complete)
    #expect(Set(large.ids.map(snapshot.name)) == ["report-draft", "report-final", "report-outside"])
}

@Test func fileTypeTotalsMatchCategorySearchAndUpdateAfterRemoval() async throws {
    let root = try makeTemporaryScanDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "Projects")
    let nested = folder.appending(path: "Drafts")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    for file in [folder.appending(path: "still.PNG"), nested.appending(path: "clip.MOV"),
                 folder.appending(path: "notes"), root.appending(path: "outside.mp4")] {
        try Data(repeating: 1, count: 12_000).write(to: file)
    }
    let snapshot = try ScanSnapshot.scan(root, control: ScanControl())
    let folders = try await snapshot.searchFilenames("projects", filters: .init(kind: .folders), limit: 8)
    let folderID = try #require(folders.ids.first)
    #expect(snapshot.item(folderID).fileCategory == nil)

    let totals = try await snapshot.fileTypeTotals(in: folderID)
    #expect(Set(totals.map(\.category)) == [.images, .video, .other])
    #expect(totals.reduce(0) { $0 + $1.allocated } == snapshot.item(folderID).allocated)
    let filters = FilenameFilters(folder: folderID, category: .video)
    let videos = try await snapshot.searchFilenames("", filters: filters, limit: 8)
    #expect(videos.ids.map(snapshot.name) == ["clip.MOV"])
    let videoID = try #require(videos.ids.first)
    #expect(snapshot.item(videoID).fileCategory == .video)
    let videoTotal = try #require(totals.first { $0.category == .video })
    #expect(videoTotal.allocated == snapshot.item(videoID).allocated)
    #expect(videoTotal.count == 1)
    let target = try snapshot.prepareRemoval(of: videoID)
    #expect(try snapshot.remove(target, using: .permanent))
    #expect(try await snapshot.searchFilenames("", filters: filters, limit: 8).ids.isEmpty)
    #expect(try await snapshot.fileTypeTotals(in: folderID).map(\.category) == [.images, .other])
}

@Test func sortedSearchRanksAllFilteredMatchesBeforeLimitingResults() async throws {
    let root = try makeTemporaryScanDirectory()
    let files = FileManager.default
    defer { try? files.removeItem(at: root) }
    let folder = root.appending(path: "Reports", directoryHint: .isDirectory)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    let cutoff = Date(timeIntervalSince1970: 1_650_000_000)
    for (parent, name, size, age) in [
        (folder, "report-small.txt", 64_000, -100.0),
        (folder, "report-medium.txt", 128_000, -300.0),
        (folder, "report-large.txt", 256_000, -200.0),
        (folder, "report-tiny.txt", 1, -400.0),
        (folder, "report-recent.txt", 512_000, 100.0),
        (folder, "report-video.mov", 512_000, -500.0),
        (folder, "notes.txt", 512_000, -600.0),
        (root, "report-outside.txt", 512_000, -700.0)
    ] {
        let url = parent.appending(path: name)
        try Data(repeating: 1, count: size).write(to: url)
        try files.setAttributes([.modificationDate: cutoff.addingTimeInterval(age)], ofItemAtPath: url.path)
    }

    let snapshot = try ScanSnapshot(root, control: ScanControl())
    let early = try await snapshot.searchFilenames("report", sort: .size(ascending: false), limit: 1)
    #expect(!early.complete && early.ids.isEmpty)
    _ = try snapshot.walk()
    let scopes = try await snapshot.searchFilenames("reports", filters: .init(kind: .folders), limit: 1)
    let folderID = try #require(scopes.ids.first)
    let filters = FilenameFilters(folder: folderID, kind: .files, minimumFileSize: 64_000,
                                  category: .documents, modifiedBefore: cutoff)

    let first = try await snapshot.searchFilenames("report", filters: filters, sort: .size(ascending: false), limit: 1)
    #expect(first.complete && first.ids.map(snapshot.name) == ["report-large.txt"])
    let largerPage = try await snapshot.searchFilenames("report", filters: filters, sort: .size(ascending: false), limit: 4)
    #expect(largerPage.ids.map(snapshot.name) == ["report-large.txt", "report-medium.txt", "report-small.txt"])
    let smallestFirst = try await snapshot.searchFilenames("report", filters: filters, sort: .size(ascending: true), limit: 4)
    #expect(smallestFirst.ids == Array(largerPage.ids.reversed()))

    let newestFirst = try await snapshot.searchFilenames("report", filters: filters, sort: .modificationDate(ascending: false), limit: 4)
    #expect(newestFirst.ids.map(snapshot.name) == ["report-small.txt", "report-large.txt", "report-medium.txt"])
    let oldestFirst = try await snapshot.searchFilenames("report", filters: filters, sort: .modificationDate(ascending: true), limit: 4)
    #expect(oldestFirst.ids == Array(newestFirst.ids.reversed()))
}

@Test(arguments: [true, false])
func lastModifiedFilterCombinesWithMinimumAllocatedSize(useBulk: Bool) async throws {
    let root = try makeTemporaryScanDirectory()
    let files = FileManager.default
    defer { try? files.removeItem(at: root) }
    let cutoff = Date(timeIntervalSince1970: 1_650_000_000)
    let older = cutoff.addingTimeInterval(-86_400)
    for (name, size, modified) in [("old-large.txt", 128_000, older), ("old-small.txt", 1, older),
                                   ("new-large.txt", 128_000, cutoff), ("old-folder", 0, older)] {
        let url = root.appending(path: name)
        if size > 0 {
            try Data(repeating: 1, count: size).write(to: url)
        } else {
            try files.createDirectory(at: url, withIntermediateDirectories: false)
        }
        try files.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
    let snapshot = try ScanSnapshot.scan(root, control: ScanControl(), useBulk: useBulk)
    let matches = try await snapshot.searchFilenames("", filters: .init(minimumFileSize: 64_000, modifiedBefore: cutoff), limit: 8)
    #expect(matches.ids.map(snapshot.name) == ["old-large.txt"])
    let id = try #require(matches.ids.first)
    #expect(snapshot.modificationDate(for: id) == older)
    let allOld = try await snapshot.searchFilenames("", filters: .init(modifiedBefore: cutoff), limit: 8)
    #expect(Set(allOld.ids.map(snapshot.name)) == ["old-large.txt", "old-small.txt"])
}
