import ImageCompareSupport
import SwiftUI

enum Metric: String, CaseIterable, Identifiable {
    case psnr = "PSNR"
    case lpips = "LPIPS"

    var id: Self { self }
}

/// One table row: a set and its scores.
struct BatchRow: Identifiable {
    var id: Int
    var set: BatchSet
    var cells: [BatchCell?]
    /// Carried per row because Table only redraws cells when row values change.
    var grading: Grading
    var metric: Metric

    var name: String { self.set.name }
    var group: String { self.set.group ?? "" }

    /// The shown metric for a candidate column. Missing scores sort after real ones.
    subscript(score column: Int) -> Double {
        let scores = cells.indices.contains(column) ? cells[column]?.scores : nil
        return switch metric {
        case .psnr:
            scores?.psnr ?? .infinity
        case .lpips:
            scores?.lpips ?? .infinity
        }
    }
}

/// Reference thumbnail, then one thumbnail with scores per candidate.
struct BatchTableView: View {
    /// A set and which of its candidates to compare against the reference.
    struct PairDestination: Hashable {
        var setIndex: Int
        var candidateIndex: Int
    }

    var model: BatchModel
    var showsSummary: Bool
    var relativeGrading: Bool
    var metric: Metric

    @State private var sortOrder = [KeyPathComparator(\BatchRow.id)]
    @State private var groupFilter: String?
    @State private var destination: PairDestination?
    @State private var selectedRow: BatchRow.ID?

    private let thumbnailWidth: CGFloat = 160

    private var plan: BatchPlan { model.plan }

    private var grading: Grading {
        guard relativeGrading else {
            return .absolute
        }
        // Like the summary, wait for the final numbers so colors do not shift during a run.
        guard !model.isRunning else {
            return .pending
        }
        let scores = model.cells.joined().compactMap { $0?.scores }
        guard let psnr = Summary(scores.map(\.psnr)), let lpips = Summary(scores.compactMap(\.lpips)) else {
            return .pending
        }
        return .relative(psnr: psnr.min...psnr.max, lpips: lpips.min...lpips.max)
    }

    private var groups: [String] {
        Array(Set(plan.sets.compactMap(\.group))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var rows: [BatchRow] {
        let grading = grading
        return plan.sets.enumerated()
            .filter { groupFilter == nil || $0.element.group == groupFilter }
            .map { BatchRow(id: $0.offset, set: $0.element, cells: model.cells.indices.contains($0.offset) ? model.cells[$0.offset] : [], grading: grading, metric: metric) }
            .sorted(using: sortOrder)
    }

    var body: some View {
        let rows = rows
        VStack(alignment: .leading, spacing: 0) {
            if showsSummary {
                ScrollView(.horizontal) {
                    SummaryView(plan: plan, rows: rows, isComplete: !model.isRunning)
                        .padding(8)
                }
                Divider()
            }
            if !groups.isEmpty {
                Picker("Group", selection: $groupFilter) {
                    Text("All").tag(String?.none)
                    ForEach(groups, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .fixedSize()
                .padding(8)
            }
            table(rows)
        }
        .navigationDestination(item: $destination) { destination in
            PairDetailView(plan: plan, setIndex: destination.setIndex, candidateIndex: destination.candidateIndex)
        }
        .onChange(of: selectedRow) { _, row in
            guard let row else {
                return
            }
            selectedRow = nil
            if let candidateIndex = plan.sets[row].candidates.firstIndex(where: { $0 != nil }) {
                destination = PairDestination(setIndex: row, candidateIndex: candidateIndex)
            }
        }
    }

    private func table(_ rows: [BatchRow]) -> some View {
        Table(rows, selection: $selectedRow, sortOrder: $sortOrder) {
            TableColumn("#", value: \.id) { Text($0.id, format: .number).monospacedDigit() }
                .width(min: 30, ideal: 40, max: 60)
            TableColumn("Set", value: \.name) { Text($0.name).lineLimit(3) }
                .width(min: 80, ideal: 160)
            TableColumn("Group", value: \.group) { Text($0.group) }
                .width(min: 60, ideal: 120)
                .defaultVisibility(groups.isEmpty ? .hidden : .automatic)
            TableColumn("\(plan.referenceName) (reference)") { row in
                ThumbnailCell(image: model.thumbnails[row.set.reference], width: thumbnailWidth) {
                    // Keeps the thumbnail aligned with candidate thumbnails, which have score badges below.
                    Text(verbatim: " ").hidden()
                }
            }
            .width(thumbnailWidth + 8)
            TableColumnForEach(plan.columnNames.indices, id: \.self) { column in
                TableColumn(plan.columnNames[column], value: \BatchRow.[score: column]) { row in
                    candidateCell(row: row, column: column)
                }
                .width(thumbnailWidth + 8)
            }
        }
    }

    @ViewBuilder
    private func candidateCell(row: BatchRow, column: Int) -> some View {
        if let url = row.set.candidates[column] {
            Button {
                destination = PairDestination(setIndex: row.id, candidateIndex: column)
            } label: {
                ThumbnailCell(image: model.thumbnails[url], width: thumbnailWidth) {
                    ScoreBadges(cell: row.cells.indices.contains(column) ? row.cells[column] : nil, grading: row.grading, metric: row.metric)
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

/// Per-candidate PSNR and LPIPS statistics over the visible rows.
private struct SummaryView: View {
    var plan: BatchPlan
    var rows: [BatchRow]
    /// Statistics are hidden until scoring finishes, so the numbers do not shift while you read them.
    var isComplete: Bool

    var body: some View {
        HStack(alignment: .top) {
            ForEach(plan.columnNames.indices, id: \.self) { column in
                let scores = rows.compactMap { $0.cells.indices.contains(column) ? $0.cells[column]?.scores : nil }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Set: \(plan.columnNames[column])").bold()
                    if !isComplete {
                        Text("Scoring…").foregroundStyle(.secondary)
                    } else if scores.isEmpty {
                        Text("no scores").foregroundStyle(.secondary)
                    } else {
                        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
                            if let summary = Summary(scores.map(\.psnr)) {
                                row("PSNR", summary, fractionLength: 2, unit: " dB")
                            }
                            if let summary = Summary(scores.compactMap(\.lpips)) {
                                row("LPIPS", summary, fractionLength: 4, unit: "")
                            }
                        }
                    }
                }
                .monospacedDigit()
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary, in: .rect(cornerRadius: 6))
            }
        }
    }

    /// `PSNR  44.85 – 54.97 dB  (mean 48.26, median 47.89)`
    private func row(_ label: String, _ summary: Summary, fractionLength: Int, unit: String) -> some View {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(fractionLength))
        return GridRow {
            Text(label).foregroundStyle(.secondary)
            Text("\(summary.min.formatted(format)) – \(summary.max.formatted(format))\(unit)")
            Text("(mean \(summary.mean.formatted(format)), median \(summary.median.formatted(format)))")
                .foregroundStyle(.secondary)
        }
    }
}

enum Grading {
    /// Fixed thresholds.
    case absolute
    /// Worst score in the data is red, best is green.
    case relative(psnr: ClosedRange<Double>, lpips: ClosedRange<Double>)
    /// Relative grading before scoring finishes.
    case pending
}

private struct ScoreBadges: View {
    var cell: BatchCell?
    var grading: Grading
    var metric: Metric

    var body: some View {
        if let scores = cell?.scores {
            switch metric {
            case .psnr:
                badge(Scores.formatPSNR(scores.psnr), color: psnrColor(scores.psnr))
                    .help("PSNR (LPIPS \(Scores.formatLPIPS(scores.lpips)))")
            case .lpips:
                badge(Scores.formatLPIPS(scores.lpips), color: scores.lpips.map(lpipsColor) ?? .gray)
                    .help("LPIPS (PSNR \(Scores.formatPSNR(scores.psnr)))")
            }
        } else if let errorMessage = cell?.errorMessage {
            Label("error", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .help(errorMessage)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .monospacedDigit()
            .padding(.horizontal, 6)
            .background(color, in: .rect(cornerRadius: 4))
            .foregroundStyle(.white)
    }

    /// `quality` runs from 0 (worst) to 1 (best).
    private func gradient(_ quality: Double) -> Color {
        Color(hue: 0.33 * min(max(quality, 0), 1), saturation: 0.8, brightness: 0.75)
    }

    private func position(_ value: Double, in range: ClosedRange<Double>) -> Double {
        range.upperBound > range.lowerBound ? (value - range.lowerBound) / (range.upperBound - range.lowerBound) : 1
    }

    private func lpipsColor(_ lpips: Double) -> Color {
        switch grading {
        case .absolute:
            absoluteLPIPSColor(lpips)
        case .relative(_, let range):
            gradient(1 - position(lpips, in: range))
        case .pending:
            .gray
        }
    }

    private func psnrColor(_ psnr: Double) -> Color {
        switch grading {
        case .absolute:
            absolutePSNRColor(psnr)
        case .relative(let range, _):
            gradient(position(psnr, in: range))
        case .pending:
            .gray
        }
    }

    /// Lower is better. Rough bands: below 0.05 is hard to see, above 0.15 is obvious.
    private func absoluteLPIPSColor(_ lpips: Double) -> Color {
        switch lpips {
        case ..<0.05:
            .green
        case 0.05..<0.15:
            .orange
        default:
            .red
        }
    }

    private func absolutePSNRColor(_ psnr: Double) -> Color {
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
    var image: CGImage?
    var width: CGFloat
    @ViewBuilder var caption: Caption

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(width: width, height: width * 0.66)
            caption
        }
        .padding(.vertical, 4)
    }
}

/// The comparison view for one set, pushed in place of the table. A picker switches candidates.
private struct PairDetailView: View {
    var plan: BatchPlan
    var setIndex: Int

    @State private var candidateIndex: Int
    @State private var model: PairModel?

    init(plan: BatchPlan, setIndex: Int, candidateIndex: Int) {
        self.plan = plan
        self.setIndex = setIndex
        _candidateIndex = State(initialValue: candidateIndex)
    }

    private var set: BatchSet { plan.sets[setIndex] }

    var body: some View {
        Group {
            if let model {
                PairView(model: model)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Set: \(set.name)")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Candidate", selection: $candidateIndex) {
                    ForEach(set.candidates.indices, id: \.self) { index in
                        if set.candidates[index] != nil {
                            Text(plan.columnNames[index]).tag(index)
                        }
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .task(id: candidateIndex) {
            guard let candidate = set.candidates[candidateIndex] else {
                return
            }
            model = PairModel(reference: set.reference, candidate: candidate)
        }
    }
}
