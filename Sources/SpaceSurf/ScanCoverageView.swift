import ScanCore
import SwiftUI

struct ScanCoverageView: View {
    private typealias ReportState = State<ScanCoverage?>

    let snapshot: ScanSnapshot
    let skipped: UInt64
    @Environment(\.dismiss) private var dismiss
    @ReportState private var report: ScanCoverage?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Scan coverage").font(.headline)
            if let report {
                if report.hasPermissionDenial { permissionGuidance }
                if !report.findings.isEmpty {
                    List(report.findings) { finding in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(finding.path)
                                .font(.callout)
                                .textSelection(.enabled)
                            Text(description(finding))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                    }
                    .listStyle(.bordered)
                    .accessibilityLabel("Folders affected by skipped items")
                } else {
                    Text("Folder details are unavailable.")
                        .foregroundStyle(.secondary)
                }
                if report.omitted > 0 {
                    Text("\(report.omitted.formatted()) additional skips without folder details.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Loading skipped items…").controlSize(.small)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 560, height: 420, alignment: .topLeading)
        .task(id: skipped) {
            let result = await Task.detached(priority: .userInitiated) { snapshot.scanCoverage() }.value
            if !Task.isCancelled { report = result }
        }
    }

    private var permissionGuidance: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Permission denied").font(.callout.weight(.semibold))
            Text("If macOS privacy settings blocked a folder you want to scan, you can enable Space Surfer in System Settings → Privacy & Security → Full Disk Access. Then relaunch Space Surfer and scan again. For folder permissions, check Sharing & Permissions in Finder.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                Link("Open Full Disk Access Settings", destination: settings)
                    .font(.callout)
            }
        }
    }

    private func description(_ finding: ScanCoverage.Finding) -> String {
        let status = finding.id.partial ? "Partially scanned" : "Skipped"
        let reason = switch finding.id.reason {
        case .permissionDenied: "Permission denied"
        case .requiresDownload: "Requires a download"
        case .otherVolume: "Another mounted volume"
        case .alreadyIncluded: "Startup Data mount excluded to avoid double counting"
        case .itemUnavailable: "Item changed or disappeared during the scan"
        case .readError: "Couldn’t read item metadata or folder contents"
        }
        return finding.count == 1 ? "\(status) · \(reason)" : "\(status) · \(reason) · \(finding.count.formatted()) skips"
    }
}
