import CryptoKit
import Darwin
import Foundation

public struct DuplicateFileReport: Sendable {
    public struct Group: Identifiable, Sendable {
        public let files: [UInt32]
        public let fileSize: UInt64
        public var id: UInt32 { files[0] }
    }

    public let groups: [Group]
    public let skipped: Int
}

private struct FileIdentity: Hashable {
    let device: dev_t
    let inode: ino_t

    init(_ attributes: stat) {
        device = attributes.st_dev
        inode = attributes.st_ino
    }
}

extension ScanSnapshot {
    func matchDuplicateCandidates(_ candidates: [UInt64: [UInt32]], control: ScanControl) throws -> DuplicateFileReport {
        // Keep cloud-only content local, including when a provider evicts a file mid-check.
        let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let previous = getiopolicy_np(policy, scope)
        let changed = previous >= 0 && previous != IOPOL_MATERIALIZE_DATALESS_FILES_OFF &&
                      setiopolicy_np(policy, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0
        defer { if changed { _ = setiopolicy_np(policy, scope, previous) } }

        return try withScanAccess {
            let base = url.resolvingSymlinksInPath()
            var groups: [DuplicateFileReport.Group] = []
            var skipped = 0
            for (size, ids) in candidates where ids.count > 1 {
                var seen: Set<FileIdentity> = []
                var matches: [SHA256.Digest: [UInt32]] = [:]
                for id in ids {
                    if control.isCancelled { throw CancellationError() }
                    do {
                        if let file = try fingerprint(id, base: base, size: size, seen: seen, control: control) {
                            seen.insert(file.identity)
                            matches[file.digest, default: []].append(id)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        skipped += 1
                    }
                }
                for files in matches.values where files.count > 1 {
                    groups.append(.init(files: files.sorted(), fileSize: size))
                }
            }
            if control.isCancelled { throw CancellationError() }
            groups.sort { $0.fileSize == $1.fileSize ? $0.id < $1.id : $0.fileSize > $1.fileSize }
            return DuplicateFileReport(groups: groups, skipped: skipped)
        }
    }

    private func fingerprint(_ id: UInt32, base: URL, size: UInt64, seen: Set<FileIdentity>,
                             control: ScanControl) throws -> (identity: FileIdentity, digest: SHA256.Digest)? {
        try withParentDirectory(of: id, base: base) { parent, name in
            let unavailable = CocoaError(.fileReadUnknown)
            var before = stat()
            guard fstatat(parent, name, &before, AT_SYMLINK_NOFOLLOW) == 0,
                  matchesItem(id, &before), before.st_size == size, before.st_flags & UInt32(SF_DATALESS) == 0 else {
                throw unavailable
            }
            let identity = FileIdentity(before)
            guard !seen.contains(identity) else { return nil }
            let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw unavailable }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            var opened = stat()
            guard fstat(fd, &opened) == 0, sameFileVersion(before, opened) else { throw unavailable }

            var hash = SHA256()
            var remaining = size
            while remaining > 0 {
                if control.isCancelled { throw CancellationError() }
                let count = Int(min(remaining, 1024 * 1024))
                guard let chunk = try file.read(upToCount: count), !chunk.isEmpty else { throw unavailable }
                hash.update(data: chunk)
                remaining -= UInt64(chunk.count)
            }

            var after = stat()
            guard fstatat(parent, name, &after, AT_SYMLINK_NOFOLLOW) == 0, sameFileVersion(opened, after) else {
                throw unavailable
            }
            return (identity, hash.finalize())
        }
    }
}

private func sameFileVersion(_ lhs: stat, _ rhs: stat) -> Bool {
    FileIdentity(lhs) == FileIdentity(rhs) &&
    lhs.st_mode == rhs.st_mode && lhs.st_size == rhs.st_size && lhs.st_flags == rhs.st_flags &&
    lhs.st_birthtimespec.tv_sec == rhs.st_birthtimespec.tv_sec &&
    lhs.st_birthtimespec.tv_nsec == rhs.st_birthtimespec.tv_nsec &&
    lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec &&
    lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
}
