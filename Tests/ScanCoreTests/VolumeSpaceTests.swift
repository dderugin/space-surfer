import Foundation
@testable import ScanCore
import Testing

@Test func otherVolumeBytesRequireMatchingCapacityAndMustFitTheGap() {
    let boot = VolumeSpace(total: 1_000, free: 250, isWholeVolume: true, sharesAPFSSpace: true)
    let details = APFSSpaceDetails(otherVolumes: [.init(id: "disk3s2", name: "Other", used: 80)],
                                   snapshots: 2, purgeableSnapshots: 1, containerTotal: 1_000, containerFree: 250)
    #expect(details.attributedBytes(in: boot, scanned: 650) == 80)
    #expect(details.attributedBytes(in: boot, scanned: 680) == nil)
    let later = VolumeSpace(total: 1_000, free: 230, isWholeVolume: true, sharesAPFSSpace: true)
    #expect(details.currentUsedBytes(in: later) == 750)
    #expect(details.attributedBytes(in: later, scanned: 650) == 80)
    let differentCapacity = VolumeSpace(total: 2_000, free: 250, isWholeVolume: true, sharesAPFSSpace: true)
    #expect(details.attributedBytes(in: differentCapacity, scanned: 650) == nil)
}

@Test func volumeSpaceComparesOnlyCompletedWholeVolumeScans() {
    let whole = VolumeSpace(total: 1_000, free: 250, isWholeVolume: true, sharesAPFSSpace: false)
    #expect(whole.used == 750)
    #expect(whole.unaccountedBytes(scannedBytes: nil) == nil)
    #expect(whole.unaccountedBytes(scannedBytes: 500) == 250)
    #expect(whole.unaccountedBytes(scannedBytes: 0) == 750)
    #expect(whole.unaccountedBytes(scannedBytes: 800) == 0)

    let folder = VolumeSpace(total: 1_000, free: 250, isWholeVolume: false, sharesAPFSSpace: false)
    #expect(folder.unaccountedBytes(scannedBytes: 500) == nil)
}

@Test func mountedStartupSnapshotAndSiblingVolumesContributeToBreakdown() throws {
    let space = VolumeSpace(total: 1_000, free: 250, isWholeVolume: true, sharesAPFSSpace: true,
                            device: "/dev/disk3s3s1", mountPath: "/", startupDataDevice: "/dev/disk3s1")
    let details = try #require(space.readAPFSDetails { arguments in
        switch arguments {
        case ["apfs", "list", "-plist"]:
            let volumes: [[String: Any]] = [
                ["DeviceIdentifier": "disk3s3", "Name": "System", "CapacityInUse": UInt64(110)],
                ["DeviceIdentifier": "disk3s1", "Name": "Data", "CapacityInUse": UInt64(510)],
                ["DeviceIdentifier": "disk3s4", "Name": "Preboot", "CapacityInUse": UInt64(80)]
            ]
            return ["Containers": [["Volumes": volumes, "CapacityCeiling": UInt64(1_000), "CapacityFree": UInt64(250)]]]
        case ["apfs", "listSnapshots", "-plist", "/"]:
            return ["Snapshots": [["Purgeable": false]]]
        case ["apfs", "listSnapshots", "-plist", "/System/Volumes/Data"]:
            return ["Snapshots": [["Purgeable": true]]]
        default:
            Issue.record("Unexpected diskutil arguments: \(arguments)")
            return nil
        }
    })
    #expect(details.snapshots == 2)
    #expect(details.purgeableSnapshots == 1)
    #expect(details.otherVolumes.map(\.name) == ["Preboot"])
    let attributed = try #require(details.attributedBytes(in: space, scanned: 600))
    #expect(space.used - 600 - attributed == 70)
}

@Test func capacityIsReadableBeforeTraversalAndDistinguishesMountRootFromFolder() throws {
    let folder = try makeTemporaryScanDirectory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let snapshot = try ScanSnapshot(folder, control: ScanControl())
    let space = try #require(snapshot.readVolumeSpace())
    #expect(!space.isWholeVolume)
    #expect(space.total > 0 && space.used + space.free == space.total)
    #expect(snapshot.progress.visited == 0)

    let startup = try #require(VolumeSpace.read(for: URL(filePath: "/", directoryHint: .isDirectory)))
    #expect(startup.isWholeVolume)
    #expect(startup.total > 0 && startup.used + startup.free == startup.total)
}

@Test func volumePathDropsDirectorySlashButPreservesRoot() {
    let volume = URL(filePath: "/Volumes/Space Surfer QA", directoryHint: .isDirectory)
    #expect(VolumeSpace.canonicalPath(for: volume) == "/Volumes/Space Surfer QA")
    #expect(VolumeSpace.canonicalPath(for: URL(filePath: "/", directoryHint: .isDirectory)) == "/")
}
