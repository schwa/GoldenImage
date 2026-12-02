import ImageCompareSupport
import SwiftUI
import UniformTypeIdentifiers

struct PairView: View {
    @State private var model: PairModel

    init(model: PairModel = PairModel()) {
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ImageWell(title: "Reference", image: model.reference) { model.load($0, into: .reference) }
                Button("Swap", systemImage: "arrow.left.arrow.right") { model.swap() }
                    .labelStyle(.iconOnly)
                    .disabled(model.reference == nil && model.candidate == nil)
                ImageWell(title: "Candidate", image: model.candidate) { model.load($0, into: .candidate) }
            }
            .padding()
            ScoresBar(model: model)
                .padding(.horizontal)
                .padding(.bottom)
            Divider()
            viewer
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var viewer: some View {
        if let reference = model.reference, let candidate = model.candidate {
            ComparisonViewer(reference: reference.image, candidate: candidate.image)
        } else {
            ContentUnavailableView("Choose Two Images", systemImage: "photo.on.rectangle", description: Text("Drop or choose a reference and a candidate image."))
        }
    }
}

private struct ScoresBar: View {
    var model: PairModel

    var body: some View {
        HStack(spacing: 24) {
            if let errorMessage = model.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            } else if model.isComparing {
                ProgressView().controlSize(.small)
            } else if let scores = model.scores {
                LabeledContent("PSNR", value: Scores.formatPSNR(scores.psnr))
                LabeledContent("LPIPS", value: Scores.formatLPIPS(scores.lpips))
            } else {
                Text("No scores yet").foregroundStyle(.secondary)
            }
            Spacer()
        }
        .monospacedDigit()
        .frame(minHeight: 22)
    }
}

private struct ImageWell: View {
    var title: String
    var image: PairModel.LoadedImage?
    var onLoad: (URL) -> Void

    @State private var isImporting = false
    @State private var isTargeted = false

    var body: some View {
        HStack {
            Group {
                if let image {
                    Image(decorative: image.image, scale: 1).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo")
                        .font(.title)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 64, height: 48)
            VStack(alignment: .leading) {
                Text(title).font(.headline)
                Text(image.map { "\($0.url.lastPathComponent) · \($0.image.width)×\($0.image.height)" } ?? "Drop an image here")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("Choose…") { isImporting = true }
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(isTargeted ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 8))
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else {
                return false
            }
            onLoad(url)
            return true
        } isTargeted: { isTargeted = $0 }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result {
                onLoad(url)
            }
        }
    }
}

#Preview {
    PairView()
}
