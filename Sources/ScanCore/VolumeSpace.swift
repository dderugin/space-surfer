import Darwin
import Foundation

public struct VolumeSpace: Equatable, Sendable {
    public let total: UInt64
    public let free: UInt64
    public let isWholeVolume: Bool
    public let sharesAPFSSpace: Bool
    let device: String?
    let mountPath: String?
    let startupDataDevice: String?

    static let startupDataPath = "/System/Volumes/Data"

    public var used: UInt64 { total - free }

    /// Only a completed whole-volume scan can be compared with volume usage.
    public func unaccountedBytes(scannedBytes: UInt64?) -> UInt64? {
        guard isWholeVolume, let scannedBytes else { return nil }
        return used - min(used, scannedBytes)
    }

    init(total: UInt64, free: UInt64, isWholeVolume: Bool, sharesAPFSSpace: Bool,
         device: String? = nil, mountPath: String? = nil, startupDataDevice: String? = nil) {
        self.total = total
        self.free = min(total, free)
        self.isWholeVolume = isWholeVolume
        self.sharesAPFSSpace = sharesAPFSSpace
        self.device = device
        self.mountPath = mountPath
        self.startupDataDevice = startupDataDevice
    }

    public static func read(for url: URL) -> Self? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let path = canonicalPath(for: url)
        var info = statfs()
        guard statfs(path, &info) == 0, info.f_blocks > 0, info.f_bsize > 0 else { return nil }

        // APFS reports capacity against shared container space. Total minus
        // free is the occupied portion of that reported capacity.
        let (total, overflow) = info.f_blocks.multipliedReportingOverflow(by: UInt64(info.f_bsize))
        guard !overflow else { return nil }
        let free = min(info.f_blocks, info.f_bfree) * UInt64(info.f_bsize)
        let mountPath = field(&info.f_mntonname)
        let device = field(&info.f_mntfromname)
        let sharesAPFSSpace = field(&info.f_fstypename) == "apfs"
        var dataVolume = statfs()
        let dataDevice = path == "/" && sharesAPFSSpace && statfs(startupDataPath, &dataVolume) == 0
            ? field(&dataVolume.f_mntfromname) : nil
        return Self(total: total, free: free, isWholeVolume: path == mountPath,
                    sharesAPFSSpace: sharesAPFSSpace, device: device, mountPath: mountPath, startupDataDevice: dataDevice)
    }

    static func canonicalPath(for url: URL) -> String {
        // Mounted-volume URLs can keep a trailing slash that statfs omits.
        (url.resolvingSymlinksInPath().path(percentEncoded: false) as NSString).standardizingPath
    }

    private static func field<Value>(_ value: inout Value) -> String {
        withUnsafeBytes(of: &value) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }
}

extension ScanSnapshot {
    /// Reads filesystem counters without traversing the scan or taking its index lock.
    public func readVolumeSpace() -> VolumeSpace? {
        VolumeSpace.read(for: url)
    }
}
