import ImageCompareSupport
import SwiftUI
import UniformTypeIdentifiers

struct BatchView: View {
    @State private var model = BatchModel()
    @State private var isChoosingReference = false
    @State private var isChoosingCandidates = false
    @State private var exportDocument: CSVDocument?

    var body: some View {
        VStack(spacing: 0) {
            folders
                .padding()
            Divider()
            results
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .fileImporter(isPresented: $isChoosingReference, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                model.setReferenceFolder(url)
            }
        }
        .fileExporter(isPresented: Binding { exportDocument != nil } set: { if !$0 { exportDocument = nil } }, document: exportDocument, contentType: .commaSeparatedText, defaultFilename: "scores.csv") { result in
            if case .failure(let error) = result {
                model.errorMessage = error.localizedDescription
            }
        }
        .fileImporter(isPresented: $isChoosingCandidates, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                model.addCandidateFolders(urls)
            }
        }
    }

    private var folders: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                LabeledContent("Reference") {
                    Text(model.referenceFolder?.lastPathComponent ?? "None")
                }
                Button("Choose…") { isChoosingReference = true }
            }
            candidates
            runControls
        }
    }

    private var candidates: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Candidates")
            ScrollView(.horizontal) {
                HStack {
                    ForEach(model.candidateFolders, id: \.self) { url in
                        HStack(spacing: 4) {
                            Text(url.lastPathComponent)
                            Button("Remove", systemImage: "xmark.circle.fill") { model.removeCandidateFolder(url) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: .capsule)
                    }
                }
            }
            Button("Add…") { isChoosingCandidates = true }
        }
    }

    private var runControls: some View {
        HStack {
            if model.isRunning {
                ProgressView(value: Double(model.completed), total: Double(max(model.total, 1)))
                    .frame(maxWidth: 240)
                Text("\(model.completed) of \(model.total)").monospacedDigit()
                Button("Cancel") { model.cancel() }
            } else {
                Button("Compare") { model.run() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.referenceFolder == nil || model.candidateFolders.isEmpty)
            }
            Button("Export CSV…", systemImage: "square.and.arrow.up") {
                if let plan = model.plan {
                    exportDocument = CSVDocument(text: CSVExport.csv(plan: plan, cells: model.cells))
                }
            }
            .disabled(model.plan == nil || model.isRunning)
            if let errorMessage = model.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        if let plan = model.plan {
            BatchTableView(plan: plan, cells: model.cells)
        } else {
            ContentUnavailableView("Compare Folders", systemImage: "folder", description: Text("Choose a reference folder and one or more candidate folders. Images are matched by relative path."))
        }
    }
}

#Preview {
    BatchView()
}
