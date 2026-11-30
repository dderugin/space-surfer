import Foundation
import ScanCore

struct SavedScan: Codable, Identifiable, Sendable {
    let id: UUID
    let summary: FolderBaseline.Summary

    var url: URL { URL(filePath: summary.path, directoryHint: .isDirectory) }
}

actor SavedScanLibrary {
    private let directory: URL

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Space Surfer/Saved Scans",
                                                                     directoryHint: .isDirectory)) {
        self.directory = directory
    }

    func list() throws -> [SavedScan] {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let records = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                    options: .skipsHiddenFiles)
        return records.compactMap { record -> SavedScan? in
            guard let id = UUID(uuidString: record.lastPathComponent),
                  let data = try? Data(contentsOf: record.appending(path: "Scan.json")),
                  let scan = try? JSONDecoder().decode(SavedScan.self, from: data),
                  scan.id == id else { return nil }
            return scan
        }.sorted { $0.summary.savedAt > $1.summary.savedAt }
    }

    func save(_ baseline: FolderBaseline) throws -> SavedScan {
        let files = FileManager.default
        let scan = SavedScan(id: UUID(), summary: baseline.summary)
        let staging = directory.appending(path: ".\(scan.id.uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: staging) }
        try baseline.save(to: archive(in: staging))
        try JSONEncoder().encode(scan).write(to: staging.appending(path: "Scan.json"))
        try files.moveItem(at: staging, to: record(for: scan))
        return scan
    }

    func open(_ scan: SavedScan) throws -> FolderBaseline {
        try FolderBaseline.open(archive(in: record(for: scan)))
    }

    func remove(_ scan: SavedScan) throws {
        let files = FileManager.default
        let discarded = directory.appending(path: ".removed-\(scan.id.uuidString)", directoryHint: .isDirectory)
        try files.moveItem(at: record(for: scan), to: discarded)
        try? files.removeItem(at: discarded)
    }

    private func record(for scan: SavedScan) -> URL {
        directory.appending(path: scan.id.uuidString, directoryHint: .isDirectory)
    }

    private func archive(in record: URL) -> URL {
        record.appending(path: "Baseline.plist")
    }
}
