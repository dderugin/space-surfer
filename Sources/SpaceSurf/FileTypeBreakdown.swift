import ScanCore
import SwiftUI

struct FileTypeBreakdown: View {
    let snapshot: ScanSnapshot
    let folder: UInt32
    let isScanning: Bool
    @Binding var selected: FileCategory?
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var totals: [FileTypeTotal]?
    @ViewState private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("File types").font(.callout.weight(.semibold))
            if failed {
                Text("File types couldn’t load.").foregroundStyle(.secondary)
            } else if totals == nil || (isScanning && totals?.isEmpty == true && selected == nil) {
                ProgressView("Calculating file types…").controlSize(.small)
            } else if let totals, !totals.isEmpty || selected != nil {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 5)], spacing: 5) {
                    ForEach(totals.sorted { $0.allocated > $1.allocated }, id: \.category) { total in
                        categoryButton(total.category, allocated: total.allocated)
                    }
                    if let selected, !totals.contains(where: { $0.category == selected }) {
                        categoryButton(selected, allocated: 0)
                    }
                }
            } else {
                Text("No files").foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .task(id: isScanning) { await loadTotals() }
    }

    private func categoryButton(_ category: FileCategory, allocated: UInt64) -> some View {
        let active = selected == category
        let shape = RoundedRectangle(cornerRadius: 6)
        return Button {
            selected = active ? nil : category
        } label: {
            HStack(alignment: .top, spacing: 5) {
                Circle().fill(category.color(in: colorScheme)).frame(width: 8, height: 8)
                    .padding(.top, 3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(category.title).fontWeight(.medium).lineLimit(1)
                    Text(Design.size(allocated)).monospacedDigit().lineLimit(1)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: shape)
            .overlay { if active { shape.strokeBorder(Color.accentColor, lineWidth: 1.5) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(category.title), \(Design.size(allocated)) allocated")
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(active ? "Clear the \(category.title) filter" : "Show \(category.title) files in this folder")
    }

    private func loadTotals() async {
        failed = false
        do {
            while !Task.isCancelled {
                let latest = try await snapshot.fileTypeTotals(in: folder)
                try Task.checkCancellation()
                if totals != latest { totals = latest }
                guard isScanning else { return }
                try await Task.sleep(for: .milliseconds(500))
            }
        } catch is CancellationError {
            return
        } catch {
            failed = true
        }
    }
}
