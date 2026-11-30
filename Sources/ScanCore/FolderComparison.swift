import Foundation

public struct FolderComparison: Sendable {
    public enum Direction: Hashable, Sendable {
        case growth, shrinkage
    }

    public struct Change: Identifiable, Sendable {
        public let id: Int
        public let path: String
        public let before: UInt64?
        public let after: UInt64?
        public let bytes: UInt64
    }

    public let baselineDate: Date
    public let currentDate: Date
    public let before: UInt64
    public let after: UInt64
    public let excludedFolders: Int
    public let hasIncompleteCoverage: Bool
    public let hasOmittedCoverage: Bool
    public let hasUncertainHardLinkAttribution: Bool
    private let nodes: [FolderPathKey]
    private let grew: [Delta]
    private let shrank: [Delta]

    public init(baseline: FolderBaseline, current: FolderBaseline) throws {
        guard baseline.location.matches(current.location) else { throw FolderBaselineError.locationMismatch(baseline.path) }
        baselineDate = baseline.savedAt
        currentDate = current.savedAt
        before = baseline.entries[0].allocated
        after = current.entries[0].allocated
        let oldIncomplete = baseline.incompleteSubtrees(), newIncomplete = current.incompleteSubtrees()
        hasOmittedCoverage = baseline.omittedCoverage || current.omittedCoverage
        hasIncompleteCoverage = oldIncomplete[0] || newIncomplete[0]
        if let baselineRoot = baseline.attributionRoot, let currentRoot = current.attributionRoot {
            hasUncertainHardLinkAttribution = !baselineRoot.matches(currentRoot)
        } else {
            hasUncertainHardLinkAttribution = true
        }

        var paths: [FolderPathKey: Int] = [:]
        var union = [FolderPathKey(parent: -1, name: Data())]
        var oldIndices: [Int?] = [0], newIndices: [Int?] = [0]
        for (index, entry) in baseline.entries.enumerated().dropFirst() {
            let path = FolderPathKey(parent: entry.parent, name: entry.name)
            paths[path] = union.count
            union.append(path)
            oldIndices.append(index)
            newIndices.append(nil)
        }
        var currentIDs = [0]
        for (index, entry) in current.entries.enumerated().dropFirst() {
            let path = FolderPathKey(parent: currentIDs[entry.parent], name: entry.name)
            if let id = paths[path] {
                newIndices[id] = index
                currentIDs.append(id)
            } else {
                currentIDs.append(union.count)
                union.append(path)
                oldIndices.append(nil)
                newIndices.append(index)
            }
        }

        var oldUnknown = [Bool](repeating: false, count: union.count)
        var newUnknown = oldUnknown
        var growth: [Delta] = [], shrinkage: [Delta] = []
        var excluded = 0
        for id in union.indices.dropFirst() {
            if id.isMultiple(of: 1024) { try Task.checkCancellation() }
            let parent = union[id].parent
            let old = oldIndices[id], new = newIndices[id]
            if old == nil {
                oldUnknown[id] = oldIndices[parent].map { baseline.entries[$0].incomplete } ?? oldUnknown[parent]
            }
            if new == nil {
                newUnknown[id] = newIndices[parent].map { current.entries[$0].incomplete } ?? newUnknown[parent]
            }
            // A missing path is evidence of a change only if its parent was readable.
            if oldUnknown[id] || newUnknown[id] || old.map({ oldIncomplete[$0] }) == true || new.map({ newIncomplete[$0] }) == true {
                excluded += 1
                continue
            }
            let previous = old.map { baseline.entries[$0].allocated }
            let latest = new.map { current.entries[$0].allocated }
            let from = previous ?? 0, to = latest ?? 0
            if to > from {
                growth.append(Delta(id: id, before: previous, after: latest, bytes: to - from))
            } else if from > to {
                shrinkage.append(Delta(id: id, before: previous, after: latest, bytes: from - to))
            }
        }
        nodes = union
        excludedFolders = excluded
        grew = growth.sorted(by: Delta.precedes)
        shrank = shrinkage.sorted(by: Delta.precedes)
    }

    public func count(_ direction: Direction) -> Int {
        deltas(direction).count
    }

    public func changes(_ direction: Direction, limit: Int) -> [Change] {
        deltas(direction).prefix(max(0, limit)).map { delta in
            var id = delta.id
            var components: [String] = []
            while id != 0 {
                let path = nodes[id]
                components.append(String(decoding: path.name, as: UTF8.self))
                id = path.parent
            }
            return Change(id: delta.id, path: components.reversed().joined(separator: "/"),
                          before: delta.before, after: delta.after, bytes: delta.bytes)
        }
    }

    private func deltas(_ direction: Direction) -> [Delta] {
        direction == .growth ? grew : shrank
    }

    private struct Delta: Sendable {
        let id: Int
        let before: UInt64?
        let after: UInt64?
        let bytes: UInt64

        static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
            lhs.bytes == rhs.bytes ? lhs.id < rhs.id : lhs.bytes > rhs.bytes
        }
    }
}
