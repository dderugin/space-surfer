import AppKit
import ScanCore
import SwiftUI
import UniformTypeIdentifiers

struct CompareScansView: View {
    private typealias ComparisonState<Value> = State<Value>

    enum Source {
        case live(snapshot: ScanSnapshot, folder: UInt32)
        case saved(scan: SavedScan, library: SavedScanLibrary, scans: [SavedScan], current: ScanSnapshot?)

        var path: String {
            switch self {
            case let .live(snapshot, folder): snapshot.url(for: folder).path
            case let .saved(scan, _, _, _): scan.summary.path
            }
        }

        var isSaved: Bool {
            if case .saved = self { return true }
            return false
        }
    }

    let source: Source
    @Environment(\.dismiss) private var dismiss
    @ComparisonState private var comparison: FolderComparison?
    @ComparisonState private var direction = FolderComparison.Direction.growth
    @ComparisonState private var limit = pageSize
    @ComparisonState private var status: String?
    @ComparisonState private var isBusy = false
    @ComparisonState private var canCompareCurrent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(source.isSaved ? "Saved Scan" : "Compare Scans").font(.headline)
            Text(source.path)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            HStack {
                switch source {
                case let .live(snapshot, folder):
                    Button("Save Baseline…") { saveBaseline(snapshot, folder: folder) }.disabled(isBusy)
                    Button("Open Baseline…") { openBaseline(snapshot, folder: folder) }.disabled(isBusy)
                case let .saved(scan, library, scans, current):
                    savedActions(scan, library: library, scans: scans, current: current)
                }
                if isBusy, status != nil { ProgressView().controlSize(.small) }
            }
            if let status { Text(status).font(.callout).fixedSize(horizontal: false, vertical: true) }
            if let comparison {
                results(comparison)
            } else {
                emptyComparison
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(isBusy)
            }
        }
        .padding(18)
        .frame(width: 740, height: 510)
        .interactiveDismissDisabled(isBusy)
        .task {
            guard case let .saved(scan, _, _, current?) = source else { return }
            canCompareCurrent = await Task.detached(priority: .utility) {
                scan.summary.matchesLocation(at: current.url)
            }.value
        }
    }

    private var emptyComparison: some View {
        Group {
            switch source {
            case .live:
                ContentUnavailableView("No baseline open", systemImage: "chart.bar.xaxis",
                                       description: Text("Save these results as a baseline. After scanning the same location again, open the saved file to compare."))
            case let .saved(scan, _, scans, _):
                if !canCompareCurrent && matchingScans(for: scan, in: scans).isEmpty {
                    ContentUnavailableView("No matching scans", systemImage: "chart.bar.xaxis",
                                           description: Text("Scan this location again to compare."))
                } else {
                    ContentUnavailableView("Choose a scan to compare", systemImage: "chart.bar.xaxis")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func matchingScans(for scan: SavedScan, in scans: [SavedScan]) -> [SavedScan] {
        scans.filter { $0.id != scan.id && scan.summary.matchesLocation(of: $0.summary) }
    }

    private func savedActions(_ scan: SavedScan, library: SavedScanLibrary, scans: [SavedScan],
                              current: ScanSnapshot?) -> some View {
        let matches = matchingScans(for: scan, in: scans)
        return HStack(spacing: 12) {
            Text(scan.summary.savedAt.formatted(date: .abbreviated, time: .standard))
            Text(Design.size(scan.summary.allocated))
            Menu("Compare With…") {
                if let current, canCompareCurrent {
                    Button("Current Scan") {
                        run(progress: "Comparing scans…") {
                            let baseline = try await library.open(scan)
                            let latest = try await current.makeFolderBaseline(for: ScanSnapshot.root)
                            try await compare(baseline, with: latest)
                        }
                    }
                }
                ForEach(matches) { other in
                    Button(other.summary.savedAt.formatted(date: .abbreviated, time: .standard)) {
                        run(progress: "Comparing scans…") {
                            let selected = try await library.open(scan)
                            let otherScan = try await library.open(other)
                            if selected.savedAt <= otherScan.savedAt {
                                try await compare(selected, with: otherScan)
                            } else {
                                try await compare(otherScan, with: selected)
                            }
                        }
                    }
                }
            }
            .fixedSize()
            .disabled(isBusy || (matches.isEmpty && !canCompareCurrent))
        }
    }

    private func results(_ comparison: FolderComparison) -> some View {
        let count = comparison.count(direction)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 20) {
                summary(source.isSaved ? "Before" : "Baseline", comparison.before, date: comparison.baselineDate)
                summary(source.isSaved ? "After" : "Current results", comparison.after,
                        date: source.isSaved ? comparison.currentDate : nil)
                Spacer()
            }
            if comparison.hasIncompleteCoverage || comparison.hasOmittedCoverage {
                Text(comparison.hasOmittedCoverage
                     ? "Some skip details were unavailable. The size changes may be incomplete."
                     : "Totals reflect the allocated bytes found. Folders with incomplete coverage are excluded from the ranking.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if comparison.hasUncertainHardLinkAttribution {
                Text("Older scans or scans started from different folders can attribute hard-linked space to different paths.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Picker("Folder changes", selection: $direction) {
                Text("Growth (\(comparison.count(.growth).formatted()))").tag(FolderComparison.Direction.growth)
                Text("Shrinkage (\(comparison.count(.shrinkage).formatted()))").tag(FolderComparison.Direction.shrinkage)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .onChange(of: direction) { limit = pageSize }

            if count == 0 {
                ContentUnavailableView(direction == .growth ? "No folder growth" : "No folder shrinkage",
                                       systemImage: "chart.bar.xaxis")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(comparison.changes(direction, limit: limit)) {
                    TableColumn("Folder") { change in
                        Text(change.path).lineLimit(1).truncationMode(.middle).help(change.path)
                    }
                    TableColumn(source.isSaved ? "Before" : "Baseline") { change in amount(change.before) }
                        .width(min: 90, ideal: 105)
                    TableColumn(source.isSaved ? "After" : "Current") { change in amount(change.after) }
                        .width(min: 90, ideal: 105)
                    TableColumn("Change") { change in
                        Text("\(direction == .growth ? "+" : "−")\(Design.size(change.bytes))").monospacedDigit()
                    }
                    .width(min: 90, ideal: 105)
                }
                .accessibilityLabel("Ranked folder changes")
                if count > limit {
                    Button("Show More Folders") { limit += pageSize }
                }
            }
        }
    }

    private func summary(_ title: String, _ bytes: UInt64, date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(Design.size(bytes)).font(.title3).monospacedDigit()
            if let date {
                Text(date.formatted(date: .abbreviated, time: .standard))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func amount(_ bytes: UInt64?) -> some View {
        Text(bytes.map(Design.size) ?? "Absent").monospacedDigit()
    }

    private func saveBaseline(_ snapshot: ScanSnapshot, folder: UInt32) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.propertyList]
        panel.nameFieldStringValue = "\(Design.scanName(snapshot.url(for: folder)))-baseline.plist"
        panel.prompt = "Save Baseline"
        choose(panel, progress: "Saving baseline…") { url in
            let baseline = try await snapshot.makeFolderBaseline(for: folder)
            try await Task.detached(priority: .utility) { try baseline.save(to: url) }.value
            status = "Saved \(url.lastPathComponent)."
        }
    }

    private func openBaseline(_ snapshot: ScanSnapshot, folder: UInt32) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.propertyList]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Baseline"
        choose(panel, progress: "Comparing scans…") { url in
            let baseline = try await Task.detached(priority: .utility) { try FolderBaseline.open(url) }.value
            let current = try await snapshot.makeFolderBaseline(for: folder)
            try await compare(baseline, with: current)
        }
    }

    private func compare(_ baseline: FolderBaseline, with current: FolderBaseline) async throws {
        comparison = try await Task.detached(priority: .userInitiated) {
            try FolderComparison(baseline: baseline, current: current)
        }.value
        direction = .growth
        limit = pageSize
        status = nil
    }

    private func run(progress: String, perform: @escaping @MainActor () async throws -> Void) {
        isBusy = true
        status = progress
        Task {
            defer { isBusy = false }
            do { try await perform() }
            catch { status = error.localizedDescription }
        }
    }

    private func choose(_ panel: NSSavePanel, progress: String,
                        perform: @escaping @MainActor (URL) async throws -> Void) {
        isBusy = true
        status = nil
        let completed: @MainActor @Sendable (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else {
                isBusy = false
                return
            }
            run(progress: progress) { try await perform(url) }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completed)
        } else {
            panel.begin(completionHandler: completed)
        }
    }
}
