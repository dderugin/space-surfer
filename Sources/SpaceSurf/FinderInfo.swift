import AppKit
import ScanCore

@MainActor
enum FinderInfo {
    static func displayNames(for ids: [UInt32], in snapshot: ScanSnapshot,
                             reusing knownNames: [UInt32: String] = [:]) async -> [UInt32: String] {
        await Task.detached(priority: .utility) {
            var names: [UInt32: String] = [:]
            for id in ids {
                names[id] = knownNames[id] ?? displayName(for: snapshot.url(for: id))
            }
            return names
        }.value
    }

    nonisolated static func displayName(for url: URL) -> String? {
        // Reading a bundle's localized metadata should not download cloud-only files.
        let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let previous = getiopolicy_np(policy, scope)
        guard previous >= 0, setiopolicy_np(policy, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else { return nil }
        defer { _ = setiopolicy_np(policy, scope, previous) }

        guard let name = try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName else { return nil }
        guard url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url),
              let original = bundle.infoDictionary?["CFBundleDisplayName"] as? String,
              original == url.deletingPathExtension().lastPathComponent,
              let localized = bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String,
              !localized.isEmpty else { return name }

        // Some system lookups return the filename even when Finder uses InfoPlist.strings.
        return name.hasSuffix(".\(url.pathExtension)") ? "\(localized).\(url.pathExtension)" : localized
    }

    static func reveal(_ urls: [URL]) -> String? {
        for url in urls {
            // Check the directory entry itself so Finder can reveal dangling symbolic links.
            let isMissing = url.withUnsafeFileSystemRepresentation { path in
                guard let path else { return false }
                var metadata = stat()
                return lstat(path, &metadata) != 0 && (errno == ENOENT || errno == ENOTDIR)
            }
            if isMissing {
                return "The scanned path \(url.path(percentEncoded: false)) no longer exists. Rescan its containing folder to update the results."
            }
        }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        return nil
    }

    private static let script = NSAppleScript(source: """
        on showItemInfo(itemPaths)
            repeat with itemPath in itemPaths
                set targetItem to (POSIX file (contents of itemPath)) as alias
                tell application "/System/Library/CoreServices/Finder.app"
                    open (information window of targetItem)
                end tell
            end repeat
            tell application "/System/Library/CoreServices/Finder.app" to activate
        end showItemInfo
        """)

    static func show(_ urls: [URL]) -> String? {
        let paths = NSAppleEventDescriptor.list()
        for (index, url) in urls.enumerated() {
            paths.insert(NSAppleEventDescriptor(string: url.path(percentEncoded: false)), at: index + 1)
        }
        let arguments = NSAppleEventDescriptor.list()
        arguments.insert(paths, at: 1)
        // The ascr/psbr subroutine event passes filenames to the handler as data.
        let event = NSAppleEventDescriptor(eventClass: 0x61736372, eventID: 0x70736272,
                                           targetDescriptor: nil, returnID: -1, transactionID: 0)
        event.setParam(NSAppleEventDescriptor(string: "showiteminfo"), forKeyword: 0x736E616D)
        event.setParam(arguments, forKeyword: 0x2D2D2D2D)

        guard let script else { return "Finder’s Get Info command is unavailable." }
        var error: NSDictionary?
        _ = script.executeAppleEvent(event, error: &error)
        guard let error else { return nil }
        if (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue == -1743 {
            return "Space Surfer needs permission to open Info windows in Finder. You can also use Open in Finder and press ⌘I."
        }
        return error[NSAppleScript.errorMessage] as? String ?? "Finder’s Get Info command failed."
    }
}
