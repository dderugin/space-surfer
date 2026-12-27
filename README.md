# Space Surfer — Free disk space analyzer for Mac

[![Latest release](https://img.shields.io/github/v/release/dderugin/space-surfer?label=latest%20release)](https://github.com/dderugin/space-surfer/releases/latest)
[![Requires macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-blue?logo=apple)](#build-and-run-on-macos)
[![MIT License](https://img.shields.io/github/license/dderugin/space-surfer)](LICENSE)

Space Surfer is a free, open-source disk space analyzer for macOS. Scan a disk or folder, explore what takes up space, and compare saved scans to see what grew. Find large or older files, review them before moving them to Trash, and rescan the folders you’ve changed.

[Space Surfer website](https://dderugin.github.io/space-surfer/)

**[Download Space Surfer v0.3.0 for macOS (.dmg)](https://github.com/dderugin/space-surfer/releases/download/v0.3.0/Space-Surfer-v0.3.0-macOS.dmg)**

Requires macOS 14 or later on Apple silicon or Intel. Open the DMG and drag **Space Surfer.app** into **Applications**. A [ZIP download](https://github.com/dderugin/space-surfer/releases/download/v0.3.0/Space-Surfer-v0.3.0-macOS.zip) is also available.

This release is ad hoc signed and has no Apple notarization. If Gatekeeper shows a first-launch warning, see [Apple’s guidance on opening downloaded apps](https://support.apple.com/en-us/102445).

![Space Surfer for macOS showing the Studio Library treemap, a file type breakdown, and folders ranked by size](Assets/space-surfer-macos-disk-usage-treemap-v0.2.0.jpg)

*Disk usage for the Studio Library sample folder.*

## What you can do

- **Explore disk usage.** Drill into a live treemap or sunburst, browse folders, and see how space is distributed by file type.
- **Find files to review.** Search by name, filter by folder, type, size, or age, and sort by allocated size or last modified date. Preview files with Quick Look and gather cleanup candidates before moving them to Trash.
- **Track changes over time.** Save and compare scans, export folder baselines, and rescan individual folders after making changes.
- **Understand missing space.** See what the scan skipped and inspect APFS volume usage and snapshot counts where macOS provides them.
- **Keep scans local.** Space Surfer reads file metadata on your Mac and checks GitHub for signed app updates.

## Install with Homebrew

```sh
brew install --cask dderugin/tap/space-surfer
```

The [Homebrew tap](https://github.com/dderugin/homebrew-tap) also provides Space Surfer.

## Build and run on macOS

Space Surfer runs on macOS 14 or later. Building from source requires Swift 6.2 or later, the macOS 26 SDK or later from Xcode or Apple’s Command Line Tools, and Python 3.

```sh
git clone https://github.com/dderugin/space-surfer.git
cd space-surfer
bash scripts/build-app.sh
open "dist/Space Surfer.app"
```

The build script ad hoc signs the app for local use and verifies the signature. If Space Surfer is already open, relaunch it to load the new build. The script accepts additional `swift build` options such as `-Xswiftc -gnone` when a local environment restricts debug symbol generation.

## Automatic updates

Starting with v0.2.0, Space Surfer checks GitHub for signed updates and can install them automatically after you quit. Use **Space Surfer → Check for Updates…** to check immediately, or change automatic checking and installation in **Space Surfer → Settings…**. Install v0.2.0 manually if you are coming from v0.1.0.

Build a universal bundle with `bash scripts/build-app.sh --universal --build-system native`. For each release, increment both version fields in `scripts/build-app.sh`, then run Sparkle’s `generate_appcast` on a directory containing the new macOS ZIP. Use the `local.spacesurf.app` Keychain account and set `--download-url-prefix` to the new version’s GitHub release download URL. Include the generated `appcast.xml` alongside the ZIP and DMG on the same GitHub release. Keep the signing key in the Keychain and use the same key for subsequent updates.

## Explore a scan

Click **Scan Macintosh HD** to scan the startup drive, **Scan Home Folder** to scan your account’s home directory, or **Scan Folder…** to choose a folder or another mounted drive. The progress banner appears immediately, and the map and file browser update as the scanner discovers items. **Stop Scan** keeps the partial results available. Click a folder tile to focus the map and file browser on that folder. Click the up arrow beside the focused folder name to go up one level. Click **All Folders** to return to the scan root, or click a breadcrumb to jump to an ancestor.

Click a drive or favorite in the sidebar to start a scan directly. Use **Add Favorite…** in the sidebar or right-click a folder row or map item and choose **Add to Favorites**. Right-click a favorite to remove its shortcut. The sidebar button or **⌃⌘S** hides or shows the sidebar.

After making changes in Finder, right-click the scan results heading, a folder row, or a folder on the map and choose **Rescan Folder**. Space Surfer updates the folder and its ancestor totals while keeping your current filters and sort order. If the focused folder was removed and its parent was rescanned, focus moves to the nearest remaining ancestor.

Click **Save Scan** beside **Scan complete** to keep a local copy of the whole scan’s folder totals. The collapsible **Saved Scans** section keeps these records across launches. Open a saved scan and choose **Compare With…** to compare it with another saved scan or the current completed scan of the same location. Right-click a saved scan to scan the location again or remove the saved record.

To save or open a portable baseline file for the focused folder, right-click the scan results heading and choose **Compare Baseline File…**. Comparisons match folders by relative path and leave out changes where an affected folder could not be fully scanned.

The **Volume space** bar sits above the scan status and search. It shows total, used, and free space for the volume as the scan gets underway. After a whole-volume scan finishes, click **Unaccounted** to compare reported usage with the bytes found by the scan. On APFS, the breakdown lists other volumes sharing the container and snapshot counts when macOS reports them. **Unknown** is the space that remains unexplained. It can include snapshots, filesystem metadata, and protected files. Folder scans show their containing volume’s capacity. Stopped scans retain the volume totals alongside their partial results.

Click the **skipped** count to see which folders were skipped or partially scanned and why. Permission-related skips include optional Full Disk Access guidance. For entries whose metadata couldn’t be read, the list shows their containing folder.

Click a file tile to select it and show its path. **Show in Finder** reveals the selection or the focused folder. **Contents** lists immediate children by allocated size. **Folders Outline** shows a folder-only tree with expandable branches. **Biggest Files** ranks individual files throughout the current folder and displays their parent paths. All three views read the same in-memory scan. The map shows up to 36 entries. During scanning, pending sizes can appear with a placeholder tile so folders are clickable as soon as they are discovered. The lists can show more entries on demand.

Switch between **Treemap** and **Sunburst** above the space map. The Sunburst’s inner ring shows the current folder’s largest items, and its outer ring shows children of the largest visible folders. Both views update during a scan. Click a folder sector to open it, or use the arrow in the center of the Sunburst to go up one level.

![Space Surfer sunburst chart showing folder sizes and a ranked list of the largest files](Assets/space-surfer-macos-disk-usage-sunburst-v0.2.0.jpg)

Use **Search filenames** beside scan status or press **⌘F** to find files and folders anywhere in the current scan. Search matches part of a name, ignores case, and adds matches as the scan discovers them. Click the clear button or press **Esc** to return to the file browser. Select a result and press **Space** to open or close macOS Quick Look. **Quick Look** is also available in the row and map tile context menus.

Use **This Folder** to search within the focused folder and its subfolders. Choose **Files** or **Folders** to narrow the results, or enter a minimum allocated file size in MB. To review large, older files, enter a minimum size and choose **Over a year ago** under **Last modified**. You can use these filters without entering a filename. A file can still be in use years after its last modification.

In **Search Results**, click **Size** or **Last modified** to sort all matches by allocated size or modification date. Click the same column again to reverse the order. Your search scope and filters stay active.

Open **Duplicates** to find files with identical contents in the focused folder and its subfolders. Click **All Folders** to check the entire scan. Each group shows the copies, their paths, and the content size per file. The check compares the main file contents (the data fork), skips cloud-only files, and counts hard links to the same file once.

**File types** shows the allocated space used by each category in the focused folder and its subfolders. Click a category to filter the results, or click it again to clear the category. The filename and minimum-size filters still apply. File tiles and sectors use the same category colors in both maps.

Command-click files and folders to build a selection. Right-click a selected row or map tile to see **Get Info**, **Move to Trash**, and **Delete Permanently…** for the selection. **Get Info** opens Finder’s standard Info window for each item. macOS may ask for permission to control Finder on first use. The context menu names the item or shows how many selected items the actions apply to. Right-clicking an unselected item opens actions for that item. Removal is available after you finish or stop the scan. Permanent deletion asks for one confirmation and includes the contents of selected folders. Moving items to Trash frees space when the Trash is emptied. The results update after removal. If some results may be out of date, use **Rescan** to refresh the entire scanned location.

To review cleanup candidates together, right-click a file or folder in the map or search results and choose **Add to Cleanup Review**. Open **Cleanup Review** below the results to see each item’s path, allocated size, and last-modified date. Select rows and choose **Move Selected to Trash…**, or choose **Remove from Review** to take them off the list without changing them on disk. The list belongs to the current scan.

Right-click an item in the map or search results and choose **Copy Path** to copy its full filesystem path.

The scanner totals allocated bytes reported for regular files. It counts hard-linked storage once per device. Completed scans and folder rescans choose the alias using a stable ordering of path components, so comparing unchanged scans from the same root gives consistent folder totals. The scanner lists symbolic links without following them. Sizes can differ from Finder or volume capacity reports because APFS can share blocks between clones and retain snapshots. Scan threads opt out of File Provider downloads. Items whose metadata or directory contents need a download are reported as skipped, along with unreadable entries and nested mounted volumes. Startup-volume firmlinks are scanned when accessible.

## Tests

Run `swift test` to verify the scanner and app logic. If the Command Line Tools install the Swift Testing macros in a separate directory, add `--disable-xctest -Xswiftc -plugin-path -Xswiftc "$(dirname "$(xcrun --find swiftc)")/../lib/swift/host/plugins/testing"`.

Add `--enable-code-coverage` to instrument the tests. Use `swift test --show-codecov-path` to locate SwiftPM’s JSON report. To inspect the app test target separately with the Swift Build backend, run `xcrun llvm-cov report .build/debug/SpaceSurfTests.xctest/Contents/MacOS/SpaceSurfTests -instr-profile=.build/debug/codecov/default.profdata Sources/SpaceSurf/*.swift`.

The suite exercises bulk and POSIX scans, ranking, removal, the scan session, and treemap geometry. Trash tests substitute a temporary destination for the system Trash. Finder Automation and SwiftUI interaction require a native smoke test.

## Architecture

- **DiskWalker** reads directory metadata in bulk with a POSIX fallback. Up to four workers share a queue of 32 open directories. When the queue is full, workers traverse the next directory locally. Each worker publishes its progress in batches, and all workers share one hard-link table. After cancellation, the scanner joins the workers and closes pending directories before making the partial index available for removal actions. `ScanIndex.c` updates compact records and filename storage in short batches under a write lock. Ranking uses a bounded heap for the requested page. Filename search reads the existing name storage in short batches and resumes from a cursor as directories are indexed. Item IDs and ancestry stay stable for a scan, even when a removed branch has been detached from the index.
- **ScanCore** owns the native handles and provides asynchronous ranking, cancellation, and security-scoped access. `ItemRemoval` checks the scanned identities of the root, ancestor folders, and selected item during preparation and again before changing the filesystem. `RemovalBatch` collapses overlapping selections and reports partial failures. The app updates the index on removal and refreshes the affected folders when it can. A full rescan starts only when requested.
- **SpaceSurf** uses `ScanSession` to coordinate one active operation. `ScanWindow` presents the app state and dialogs. `ResultsView` owns navigation and selection, while `FolderPanels`, `FolderOutline`, and `SpaceMap` render the results. The browser reuses pages for an unchanged query and refreshes them as live progress advances or a scan completes.

## Benchmark

Space Surfer 0.2.0 on an Apple M4 Pro running macOS 27.2.1. Each result is the median of five warm, interleaved runs on an APFS fixture with 100,000 small files in 100 folders. All runs found 100,100 entries, 409,600,000 allocated bytes, and zero skips.

| Scanner | Workers | Time | Peak RSS |
| --- | ---: | ---: | ---: |
| Bulk | 1 | 0.110 s | 19.8 MiB |
| Bulk | 4 | 0.045 s | 20.4 MiB |
| POSIX fallback | 1 | 0.306 s | 18.9 MiB |
| POSIX fallback | 4 | 0.114 s | 19.4 MiB |
| Foundation totals | — | 0.358 s | 7.4 MiB |

Build with `swift build -c release --product SpaceSurfBench`. For example, run `.build/release/SpaceSurfBench bulk /path/to/fixture 4`.

## License

Space Surfer is available under the [MIT License](LICENSE).
