import ImageCompareSupport
import SwiftUI
import UniformTypeIdentifiers

struct BatchView: View {
    @State private var model = BatchModel()
    @State private var isChoosingReference = false
    @State private var isChoosingCandidates = false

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
            if let errorMessage = model.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        if let plan = model.plan {
            List(Array(plan.sets.enumerated()), id: \.element.id) { setIndex, set in
                HStack {
                    Text(set.id)
                    Spacer()
                    ForEach(plan.columnNames.indices, id: \.self) { candidateIndex in
                        Text(cellText(model.cells[setIndex][candidateIndex], hasFile: set.candidates[candidateIndex] != nil))
                            .monospacedDigit()
                            .frame(width: 120, alignment: .trailing)
                    }
                }
            }
        } else {
            ContentUnavailableView("Compare Folders", systemImage: "folder", description: Text("Choose a reference folder and one or more candidate folders. Images are matched by relative path."))
        }
    }

    private func cellText(_ cell: BatchCell?, hasFile: Bool) -> String {
        guard hasFile else {
            return "missing"
        }
        guard let cell else {
            return "…"
        }
        if let scores = cell.scores {
            return Scores.formatPSNR(scores.psnr)
        }
        return "error"
    }
}

#Preview {
    BatchView()
}
