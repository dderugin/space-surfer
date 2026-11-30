import ScanCore
import SwiftUI

struct CleanupReview: View {
    private typealias ReviewState<Value> = State<Value>

    let snapshot: ScanSnapshot
    let session: ScanSession
    @Environment(\.dismiss) private var dismiss
    @ReviewState private var selection: Set<UInt32> = []
    @ReviewState private var confirmsTrash = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cleanup Review").font(.headline)
            if let failure = session.removalFailure ?? session.failure {
                HStack(alignment: .top) {
                    ScrollView {
                        Text(failure).font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(idealHeight: 70, maxHeight: 95)
                    Button("Dismiss") {
                        session.removalFailure = nil
                        session.failure = nil
                    }
                }
            }
            if session.cleanupIDs.isEmpty {
                ContentUnavailableView("No items to review", systemImage: "checklist",
                                       description: Text("Right-click a file or folder in the map or search results and choose Add to Cleanup Review."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                table
            }
            HStack(spacing: 10) {
                Button("Remove from Review") { session.removeFromCleanup(selection) }
                    .disabled(selection.isEmpty || session.isRemoving)
                if session.isRemoving {
                    ProgressView().controlSize(.small)
                    Text("Moving items to Trash…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .disabled(session.isRemoving)
                Button("Move Selected to Trash…", systemImage: "trash") { confirmsTrash = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection.isEmpty || !session.canStartScan)
            }
        }
        .padding(18)
        .frame(width: 710, height: 420)
        .onChange(of: session.cleanupIDs) { _, ids in selection.formIntersection(ids) }
        .interactiveDismissDisabled(session.isRemoving)
        .alert("Move \(selection.count.formatted()) \(selection.count == 1 ? "item" : "items") to Trash?",
               isPresented: $confirmsTrash) {
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) { session.trashCleanupSelection(selection) }
        } message: {
            if selection.contains(where: { snapshot.item($0).kind == .folder }) {
                Text("This includes the contents of selected folders. You can restore items from the Trash.")
            } else {
                Text("You can restore these items from the Trash.")
            }
        }
    }

    private var table: some View {
        Table(rows, selection: $selection) {
            TableColumn("Path") { row in
                Label(row.path, systemImage: icon(for: row.kind))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.path)
            }
            TableColumn("Allocated size") { row in
                Text(Design.size(row.allocated)).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 95, ideal: 110)
            TableColumn("Last modified") { row in
                Text(row.modified?.formatted(date: .abbreviated, time: .omitted) ?? "—")
                    .monospacedDigit()
            }
            .width(min: 100, ideal: 120)
        }
        .accessibilityLabel("Cleanup review items")
    }

    private var rows: [Row] {
        session.cleanupIDs.map { id in
            let item = snapshot.item(id)
            return Row(id: id, path: snapshot.url(for: id).path, kind: item.kind,
                       allocated: item.allocated, modified: snapshot.modificationDate(for: id))
        }.sorted {
            let order = $0.path.localizedStandardCompare($1.path)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private struct Row: Identifiable {
        let id: UInt32
        let path: String
        let kind: ItemKind
        let allocated: UInt64
        let modified: Date?
    }
}
