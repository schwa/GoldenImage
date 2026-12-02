import ImageCompareSupport
import SwiftUI

/// One row per set: reference thumbnail, then a thumbnail with a score badge per candidate.
struct BatchTableView: View {
    enum SortKey: Hashable {
        case index
        case name
        case group
        case candidate(Int)
    }

    struct PairSelection: Identifiable {
        var reference: URL
        var candidate: URL
        var id: URL { candidate }
    }

    var plan: BatchPlan
    var cells: [[BatchCell?]]

    @State private var sortKey = SortKey.index
    @State private var ascending = true
    @State private var groupFilter: String?
    @State private var selection: PairSelection?

    private let thumbnailWidth: CGFloat = 160

    private var groups: [String] {
        Array(Set(plan.sets.compactMap(\.group))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 12) {
                summaries
                if !groups.isEmpty {
                    Picker("Group", selection: $groupFilter) {
                        Text("All").tag(String?.none)
                        ForEach(groups, id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                    .fixedSize()
                }
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(rowIndices, id: \.self) { row($0) }
                    } header: {
                        header
                    }
                }
            }
            .padding()
        }
        .sheet(item: $selection) { selection in
            PairSheet(reference: selection.reference, candidate: selection.candidate)
        }
    }

    // MARK: - Summaries

    private var summaries: some View {
        HStack {
            ForEach(plan.columnNames.indices, id: \.self) { column in
                let values = rowIndices.compactMap { cells[$0][column]?.scores?.psnr }
                HStack(spacing: 4) {
                    Text(plan.columnNames[column]).bold()
                    if let summary = Summary(values) {
                        Text("mean \(summary.mean, format: .number.precision(.fractionLength(2))) · median \(summary.median, format: .number.precision(.fractionLength(2))) · min \(summary.min, format: .number.precision(.fractionLength(2))) · max \(summary.max, format: .number.precision(.fractionLength(2))) dB")
                    } else {
                        Text("no scores").foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary, in: .rect(cornerRadius: 6))
            }
        }
    }

    // MARK: - Rows

    private var rowIndices: [Int] {
        let filtered = plan.sets.indices.filter { groupFilter == nil || plan.sets[$0].group == groupFilter }
        let sorted = filtered.sorted { lhs, rhs in
            switch sortKey {
            case .index:
                lhs < rhs
            case .name:
                plan.sets[lhs].name.localizedStandardCompare(plan.sets[rhs].name) == .orderedAscending
            case .group:
                (plan.sets[lhs].group ?? "").localizedStandardCompare(plan.sets[rhs].group ?? "") == .orderedAscending
            case .candidate(let column):
                // Unscored rows sort last in ascending order.
                (cells[lhs][column]?.scores?.psnr ?? .infinity) < (cells[rhs][column]?.scores?.psnr ?? .infinity)
            }
        }
        return ascending ? sorted : sorted.reversed()
    }

    private var header: some View {
        HStack(spacing: 12) {
            headerButton("#", key: .index).frame(width: 40, alignment: .leading)
            headerButton("Set", key: .name).frame(width: 160, alignment: .leading)
            if !groups.isEmpty {
                headerButton("Group", key: .group).frame(width: 120, alignment: .leading)
            }
            Text("\(plan.referenceName) (reference)").frame(width: thumbnailWidth, alignment: .leading)
            ForEach(plan.columnNames.indices, id: \.self) { column in
                headerButton("\(plan.columnNames[column]) — PSNR", key: .candidate(column)).frame(width: thumbnailWidth, alignment: .leading)
            }
        }
        .font(.headline)
        .lineLimit(1)
        .padding(.vertical, 8)
        .background(.background)
    }

    private func headerButton(_ title: String, key: SortKey) -> some View {
        Button {
            if sortKey == key {
                ascending.toggle()
            } else {
                sortKey = key
                ascending = true
            }
        } label: {
            HStack(spacing: 2) {
                Text(title)
                if sortKey == key {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                        .accessibilityLabel(ascending ? "Ascending" : "Descending")
                }
            }
            .foregroundStyle(sortKey == key ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        }
        .buttonStyle(.plain)
    }

    private func row(_ index: Int) -> some View {
        let set = plan.sets[index]
        return HStack(spacing: 12) {
            Text(index, format: .number).monospacedDigit().frame(width: 40, alignment: .leading)
            Text(set.name).frame(width: 160, alignment: .leading)
            if !groups.isEmpty {
                Text(set.group ?? "").frame(width: 120, alignment: .leading)
            }
            ThumbnailCell(url: set.reference, width: thumbnailWidth) {
                Text("reference").foregroundStyle(.secondary)
            }
            ForEach(set.candidates.indices, id: \.self) { column in
                candidateCell(url: set.candidates[column], cell: cells[index][column], reference: set.reference)
            }
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder
    private func candidateCell(url: URL?, cell: BatchCell?, reference: URL) -> some View {
        if let url {
            Button {
                selection = PairSelection(reference: reference, candidate: url)
            } label: {
                ThumbnailCell(url: url, width: thumbnailWidth) {
                    ScoreBadge(cell: cell)
                }
            }
            .buttonStyle(.plain)
        } else {
            Text("missing")
                .foregroundStyle(.secondary)
                .frame(width: thumbnailWidth)
        }
    }
}

private struct ScoreBadge: View {
    var cell: BatchCell?

    var body: some View {
        if let scores = cell?.scores {
            Text(Scores.formatPSNR(scores.psnr))
                .monospacedDigit()
                .padding(.horizontal, 6)
                .background(color(scores.psnr), in: .rect(cornerRadius: 4))
                .foregroundStyle(.white)
                .help("LPIPS \(Scores.formatLPIPS(scores.lpips))")
        } else if let errorMessage = cell?.errorMessage {
            Label("error", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .help(errorMessage)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func color(_ psnr: Double) -> Color {
        switch psnr {
        case 40...:
            .green
        case 30..<40:
            .orange
        default:
            .red
        }
    }
}

private struct ThumbnailCell<Caption: View>: View {
    var url: URL
    var width: CGFloat
    @ViewBuilder var caption: Caption

    @State private var thumbnail: CGImage?

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(width: width, height: width * 0.66)
            caption
        }
        .task(id: url) {
            let url = url
            let maxPixelSize = Int(width * 2)
            thumbnail = await Task.detached { Thumbnails.thumbnail(for: url, maxPixelSize: maxPixelSize) }.value
        }
    }
}

private struct PairSheet: View {
    var reference: URL
    var candidate: URL

    @State private var model: PairModel?

    @Environment(\.dismiss)
    private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let model {
                    PairView(model: model)
                } else {
                    ProgressView()
                }
            }
            .onAppear {
                if model == nil {
                    model = PairModel(reference: reference, candidate: candidate)
                }
            }
            .navigationTitle(candidate.lastPathComponent)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 900, minHeight: 650)
        #endif
    }
}
