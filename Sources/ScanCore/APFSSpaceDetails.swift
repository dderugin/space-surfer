import Foundation

public struct APFSSpaceDetails: Sendable {
    public struct Volume: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let used: UInt64?
    }

    public let otherVolumes: [Volume]
    public let snapshots: Int?
    public let purgeableSnapshots: Int?
    let containerTotal: UInt64?
    let containerFree: UInt64?

    /// Use the capacity sample that also supplied the individual volume sizes.
    public func currentUsedBytes(in space: VolumeSpace) -> UInt64? {
        guard let containerTotal, containerTotal == space.total,
              let containerFree, containerFree <= containerTotal else { return nil }
        return containerTotal - containerFree
    }

    public func attributedBytes(in space: VolumeSpace, scanned: UInt64) -> UInt64? {
        guard let used = currentUsedBytes(in: space), used >= scanned else { return nil }
        let unaccounted = used - scanned
        var remaining = unaccounted
        for volume in otherVolumes {
            guard let used = volume.used, used <= remaining else { return nil }
            remaining -= used
        }
        return unaccounted - remaining
    }
}

extension VolumeSpace {
    public func readAPFSDetails() -> APFSSpaceDetails? {
        readAPFSDetails(using: diskUtility)
    }

    func readAPFSDetails(using run: ([String]) -> [String: Any]?) -> APFSSpaceDetails? {
        guard isWholeVolume, sharesAPFSSpace, let device, let mountPath,
              let containers = run(["apfs", "list", "-plist"])?["Containers"] as? [[String: Any]] else { return nil }
        for container in containers {
            guard let entries = container["Volumes"] as? [[String: Any]] else { continue }
            let volumes = entries.compactMap { entry -> APFSSpaceDetails.Volume? in
                guard let id = entry["DeviceIdentifier"] as? String else { return nil }
                return .init(id: id, name: entry["Name"] as? String ?? id, used: entry["CapacityInUse"] as? UInt64)
            }
            guard volumes.count == entries.count,
                  volumes.contains(where: { matchesDevice(device, volume: $0.id) }) else { continue }
            let scanned = volumes.filter { volume in
                matchesDevice(device, volume: volume.id) ||
                    (startupDataDevice.map { matchesDevice($0, volume: volume.id) } ?? false)
            }
            // The startup System volume may be mounted only through a snapshot.
            let snapshotPaths = startupDataDevice == nil ? [mountPath] : [mountPath, Self.startupDataPath]
            let snapshotLists = snapshotPaths.compactMap { path in
                run(["apfs", "listSnapshots", "-plist", path])?["Snapshots"] as? [[String: Any]]
            }
            let snapshots = snapshotLists.flatMap { $0 }
            let complete = snapshotLists.count == snapshotPaths.count
            let purgeableFlags = snapshots.compactMap { $0["Purgeable"] as? Bool }
            return APFSSpaceDetails(otherVolumes: volumes.filter { volume in !scanned.contains { $0.id == volume.id } },
                                    snapshots: complete ? snapshots.count : nil,
                                    purgeableSnapshots: complete && purgeableFlags.count == snapshots.count
                                        ? purgeableFlags.filter { $0 }.count : nil,
                                    containerTotal: container["CapacityCeiling"] as? UInt64,
                                    containerFree: container["CapacityFree"] as? UInt64)
        }
        return nil
    }
}

private func matchesDevice(_ device: String, volume: String) -> Bool {
    // A mounted APFS snapshot can have a device suffix, for example disk3s3s1.
    guard let identifier = device.split(separator: "/").last else { return false }
    if identifier == volume { return true }
    let prefix = volume + "s"
    return identifier.hasPrefix(prefix) && Int(identifier.dropFirst(prefix.count)) != nil
}

private func diskUtility(_ arguments: [String]) -> [String: Any]? {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(filePath: "/usr/sbin/diskutil")
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
}
