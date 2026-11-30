import Foundation

public struct FolderBaseline: Sendable {
    public struct Summary: Codable, Sendable {
        public let savedAt: Date
        public let allocated: UInt64
        fileprivate let location: Location

        public var path: String { location.path }

        public func matchesLocation(of other: Self) -> Bool {
            location.matches(other.location)
        }

        public func matchesLocation(at url: URL) -> Bool {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            return location.matches(Location(url: url))
        }
    }

    struct Entry: Codable, Sendable {
        let parent: Int
        let name: Data
        let allocated: UInt64
        var incomplete: Bool
    }

    struct Location: Codable, Sendable {
        let path: String
        let volumeID: String?
        let pathOnVolume: [String]?

        init(url: URL) {
            path = VolumeSpace.canonicalPath(for: url)
            let values = try? url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLKey])
            volumeID = values?.volumeUUIDString
            let components = URL(filePath: path).pathComponents
            if let volume = values?.volume {
                let root = URL(filePath: VolumeSpace.canonicalPath(for: volume)).pathComponents
                pathOnVolume = components.starts(with: root) ? Array(components.dropFirst(root.count)) : nil
            } else {
                pathOnVolume = nil
            }
        }

        func matches(_ other: Self) -> Bool {
            if let volumeID, let otherID = other.volumeID {
                guard volumeID == otherID else { return false }
                if let pathOnVolume, let otherPath = other.pathOnVolume { return pathOnVolume == otherPath }
            }
            return path == other.path
        }
    }

    private static let maximumFileSize = 256 * 1024 * 1024
    private static let format = "Space Surfer Folder Baseline"

    private struct Archive: Codable {
        var format = FolderBaseline.format
        var version = 1
        let savedAt: Date
        let location: Location
        let attributionRoot: Location?
        let entries: [Entry]
        let omittedCoverage: Bool
    }
    public let savedAt: Date
    let location: Location
    let attributionRoot: Location?
    let entries: [Entry]
    let omittedCoverage: Bool

    public var path: String { location.path }
    public var summary: Summary { Summary(savedAt: savedAt, allocated: entries[0].allocated, location: location) }

    init(location: Location, attributionRoot: Location?, entries: [Entry], omittedCoverage: Bool, savedAt: Date = .now) {
        self.savedAt = savedAt
        self.location = location
        self.attributionRoot = attributionRoot
        self.entries = entries
        self.omittedCoverage = omittedCoverage
    }

    public func save(to url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(Archive(savedAt: savedAt, location: location, attributionRoot: attributionRoot, entries: entries,
                                              omittedCoverage: omittedCoverage))
        guard data.count <= Self.maximumFileSize else { throw FolderBaselineError.tooLarge }
        try data.write(to: url, options: .atomic)
    }

    public static func open(_ url: URL) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true else { throw FolderBaselineError.invalid }
        guard (attributes.fileSize ?? 0) <= maximumFileSize else { throw FolderBaselineError.tooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: maximumFileSize + 1) ?? Data()
        guard data.count <= maximumFileSize else { throw FolderBaselineError.tooLarge }
        guard let archive = try? PropertyListDecoder().decode(Archive.self, from: data),
              archive.format == format else { throw FolderBaselineError.invalid }
        guard archive.version == 1 else { throw FolderBaselineError.unsupported }
        let baseline = Self(location: archive.location, attributionRoot: archive.attributionRoot, entries: archive.entries,
                            omittedCoverage: archive.omittedCoverage, savedAt: archive.savedAt)
        try baseline.validate()
        return baseline
    }

    private func validate() throws {
        guard let root = entries.first, root.parent == -1, root.name.isEmpty else { throw FolderBaselineError.invalid }
        var paths: Set<FolderPathKey> = []
        for (index, entry) in entries.enumerated().dropFirst() {
            guard entry.parent >= 0, entry.parent < index,
                  !entry.name.isEmpty, entry.name.count <= Int(UInt16.max),
                  !entry.name.contains(0), !entry.name.contains(47),
                  entry.name != Data([46]), entry.name != Data([46, 46]),
                  paths.insert(FolderPathKey(parent: entry.parent, name: entry.name)).inserted else {
                throw FolderBaselineError.invalid
            }
        }
    }

    func incompleteSubtrees() -> [Bool] {
        var incomplete = entries.map(\.incomplete)
        for i in entries.indices.dropFirst().reversed() where incomplete[i] {
            incomplete[entries[i].parent] = true
        }
        return incomplete
    }
}

struct FolderPathKey: Hashable {
    let parent: Int
    let name: Data
}

final class FolderBaselineCollection {
    var indices: [UInt32: Int] = [:]
    var entries: [FolderBaseline.Entry] = []
}

enum FolderBaselineError: LocalizedError {
    case unavailable, invalid, unsupported, tooLarge, locationMismatch(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "Finish scanning this folder before creating a baseline or comparing scans."
        case .invalid: "This file is not a valid Space Surfer baseline."
        case .unsupported: "This baseline uses a format version this app can’t open."
        case .tooLarge: "This baseline exceeds the supported file size."
        case .locationMismatch(let path): "This baseline is for \(path). Scan or focus that location before comparing."
        }
    }
}
