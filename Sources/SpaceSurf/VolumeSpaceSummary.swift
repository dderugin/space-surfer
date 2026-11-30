import ScanCore
import SwiftUI

struct VolumeSpaceSummary: View {
    let space: VolumeSpace?
    let isLoading: Bool
    let completedScanBytes: UInt64?
    let skipped: UInt64
    @ViewState private var showsBreakdown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text("Volume space").font(.callout.weight(.semibold))
                if let space {
                    metric("Total", space.total)
                    metric("Used", space.used)
                    metric("Free", space.free)
                    if let completedScanBytes, let unaccounted = space.unaccountedBytes(scannedBytes: completedScanBytes) {
                        Button { showsBreakdown = true } label: {
                            HStack(spacing: 5) {
                                Text("Unaccounted")
                                Text(Design.size(unaccounted)).monospacedDigit().fontWeight(.medium)
                                Image(systemName: "info.circle").accessibilityHidden(true)
                            }
                        }
                        .buttonStyle(.link)
                        .font(.callout)
                        .fixedSize()
                        .help("See what contributes to unaccounted space")
                        .popover(isPresented: $showsBreakdown, arrowEdge: .bottom) {
                            UnaccountedSpaceDetails(space: space, scanned: completedScanBytes, skipped: skipped)
                        }
                    }
                } else {
                    Text(isLoading ? "Reading capacity…" : "Capacity unavailable")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            // Reserve this line so loading capacity or finishing a scan never moves search below it.
            let note = capacityNote
            Text(note ?? " ")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityHidden(note == nil)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.25))
    }

    private var capacityNote: String? {
        guard let space else { return nil }
        if !space.isWholeVolume { return "Capacity is for the volume containing this folder." }
        if let completedScanBytes, completedScanBytes > space.used {
            return "Scan total exceeds reported usage. Shared blocks can contribute."
        }
        return space.sharesAPFSSpace ? "APFS capacity can include space shared with other volumes." : nil
    }

    private func metric(_ label: String, _ bytes: UInt64) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(label).foregroundStyle(.secondary)
            Text(Design.size(bytes)).monospacedDigit().fontWeight(.medium)
                .textSelection(.enabled)
        }
        .font(.callout)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

private struct UnaccountedSpaceDetails: View {
    let space: VolumeSpace
    let scanned: UInt64
    let skipped: UInt64
    @ViewState private var details: APFSSpaceDetails?
    @ViewState private var isLoading = true

    var body: some View {
        let currentUsed = details?.currentUsedBytes(in: space)
        let used = currentUsed ?? space.used
        let unaccounted = used - min(used, scanned)
        let attributed = details?.attributedBytes(in: space, scanned: scanned)
        VStack(alignment: .leading, spacing: 10) {
            Text("Unaccounted space").font(.headline)
            HStack(alignment: .top, spacing: 22) {
                comparison(currentUsed == nil ? "Volume used at scan" : "Volume used now", used)
                comparison("Found by scan", scanned)
            }
            Divider()
            if space.sharesAPFSSpace {
                if isLoading {
                    ProgressView("Reading APFS details…").controlSize(.small)
                } else if let details {
                    if !details.otherVolumes.isEmpty {
                        Text("Other APFS volumes").font(.callout.weight(.semibold))
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(details.otherVolumes) { volume in
                                    breakdownRow(volume.name, volume.used.map(Design.size) ?? "Size unavailable")
                                }
                            }
                        }
                        .frame(maxHeight: 94)
                        if attributed == nil {
                            note("macOS reported these sizes separately. They couldn’t be reconciled with the scan’s capacity sample.")
                        }
                    }
                    if let snapshots = details.snapshots, snapshots > 0 {
                        let count = details.purgeableSnapshots.map { "\(snapshots.formatted()) (\($0.formatted()) purgeable)" }
                            ?? snapshots.formatted()
                        breakdownRow("APFS snapshots", count)
                        note("macOS reports snapshot counts here. Their contribution in bytes is unknown.")
                    } else if details.snapshots == nil {
                        note("APFS snapshot information is unavailable.")
                    }
                } else {
                    note("APFS volume and snapshot details are unavailable.")
                }
            }
            if skipped > 0 {
                breakdownRow("Skipped during scan", skipped.formatted())
                note("Skipped items can include protected files, cloud-only files, and other mounted volumes.")
            }
            if scanned > used {
                note("The scan found more allocated bytes than the volume reports as used. Shared storage and changes since the scan can contribute.")
            }
            breakdownRow("Unknown", Design.size(unaccounted - (attributed ?? 0)))
                .fontWeight(.semibold)
            note("Space without a measured breakdown can include filesystem metadata and protected files.")
        }
        .padding(16)
        .frame(width: 360, alignment: .leading)
        .task(id: space) {
            details = nil
            isLoading = space.sharesAPFSSpace
            guard space.sharesAPFSSpace else { return }
            let result = await Task.detached(priority: .utility) { space.readAPFSDetails() }.value
            guard !Task.isCancelled else { return }
            details = result
            isLoading = false
        }
    }

    private func comparison(_ label: String, _ bytes: UInt64) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(Design.size(bytes)).font(.title3.weight(.medium)).monospacedDigit()
        }
    }

    private func breakdownRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).lineLimit(1)
            Spacer()
            Text(value).monospacedDigit().fixedSize()
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
