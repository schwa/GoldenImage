import ImageCompareSupport
import SwiftUI
import UniformTypeIdentifiers

struct BatchView: View {
    var model: BatchModel
    var showsSummary: Bool
    var relativeGrading: Bool
    var metric: Metric

    @State private var exportDocument: CSVDocument?
    @State private var exportError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(model.plan.sets.count) sets")
                    .foregroundStyle(.secondary)
                if model.isRunning {
                    ProgressView(value: Double(model.completed), total: Double(max(model.total, 1)))
                        .frame(maxWidth: 200)
                    Text("\(model.phase == .loadingThumbnails ? "Loading images" : "Scoring") \(model.completed) of \(model.total)").monospacedDigit()
                    Button("Cancel") { model.cancel() }
                }
                if let exportError {
                    Label(exportError, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                Spacer()
                Button("Export CSV…", systemImage: "square.and.arrow.up") {
                    exportDocument = CSVDocument(text: CSVExport.csv(plan: model.plan, cells: model.cells))
                }
                .disabled(model.isRunning)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            Divider()
            BatchTableView(model: model, showsSummary: showsSummary, relativeGrading: relativeGrading, metric: metric)
                .id([model.plan.referenceName] + model.plan.columnNames)
        }
        .fileExporter(isPresented: Binding { exportDocument != nil } set: { if !$0 { exportDocument = nil } }, document: exportDocument, contentType: .commaSeparatedText, defaultFilename: "scores.csv") { result in
            if case .failure(let error) = result {
                exportError = error.localizedDescription
            }
        }
    }
}

/// Overrides for the detected structure: how files are read, which column is the reference, which columns show.
struct StructureMenu: View {
    var model: BatchModel

    var body: some View {
        Menu("Structure", systemImage: "tablecells") {
            if model.interpretations.count > 1 {
                Picker("Read Files As", selection: Binding { model.interpretation } set: { model.select($0) }) {
                    ForEach(model.interpretations) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            }
            Picker("Reference", selection: Binding { model.referenceIndex } set: { model.setReference($0) }) {
                ForEach(model.interpretation.columns.indices, id: \.self) { index in
                    Text(model.interpretation.columns[index].name).tag(index)
                }
            }
            .pickerStyle(.inline)
            Section("Columns") {
                ForEach(model.interpretation.columns.indices, id: \.self) { index in
                    let name = model.interpretation.columns[index].name
                    if index != model.referenceIndex {
                        Toggle(name, isOn: Binding { !model.hiddenColumns.contains(name) } set: { _ in model.toggleColumn(name) })
                    }
                }
            }
        }
    }
}
