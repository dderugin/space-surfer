import ScanCore
import SwiftUI

struct DuplicatesView: View {
    let snapshot: ScanSnapshot
    let folder: UInt32
    let selected: Set<UInt32>
    let select: (UInt32) -> Void
    let menu: (UInt32) -> ItemContextMenu

    @ViewState private var request: UUID? = UUID()
    @ViewState private var report: DuplicateFileReport?
    @ViewState private var failed = false

    private var isChecking: Bool { request != nil && report == nil && !failed }

    var body: some View {
        let request = request
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(folder == ScanSnapshot.root ? "Entire Scan" : "This Folder and Subfolders")
                        .font(.callout.weight(.medium))
                    if let report, report.skipped > 0 {
                        Text("Couldn’t check \(report.skipped.formatted()) matching-size files.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isChecking {
                    Button("Stop") { self.request = nil }
                } else {
                    Button(report == nil ? "Find Duplicates" : "Check Again") {
                        report = nil
                        failed = false
                        self.request = UUID()
                    }
                }
            }
            if let report, !report.groups.isEmpty {
                groups(report.groups)
            } else if isChecking {
                ProgressView("Checking file contents…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if failed {
                emptyMessage("Couldn’t check this folder for duplicates.")
            } else if report != nil {
                emptyMessage("No duplicate files found.")
            } else {
                emptyMessage("Duplicate check stopped.")
            }
        }
        .task(id: request) {
            guard let request else { return }
            do {
                let result = try await snapshot.duplicateFiles(in: folder)
                guard !Task.isCancelled, self.request == request else { return }
                report = result
            } catch {
                guard !Task.isCancelled, self.request == request else { return }
                failed = true
            }
        }
    }

    private func groups(_ groups: [DuplicateFileReport.Group]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.files, id: \.self) { id in
                            let parent = snapshot.url(for: id).deletingLastPathComponent().path(percentEncoded: false)
                            ItemRow(snapshot: snapshot, id: id, parent: parent, showsSize: false,
                                    selected: selected.contains(id), menu: menu(id), action: { select(id) })
                        }
                    } header: {
                        Text("\(group.files.count.formatted()) copies · \(Design.size(group.fileSize)) each")
                            .font(.callout.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.top, 12)
                            .padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
        }
    }
}
