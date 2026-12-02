import ImageCompareSupport
import SwiftUI

struct PairView: View {
    var model: PairModel

    var body: some View {
        VStack(spacing: 0) {
            ScoresBar(model: model)
                .padding(.horizontal)
                .padding(.vertical, 8)
            Divider()
            ComparisonViewer(model: model)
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
                Text(model.candidate == nil ? "Drop a second image on the right" : "No scores yet")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Swap", systemImage: "arrow.left.arrow.right") { model.swap() }
                .disabled(model.reference == nil || model.candidate == nil)
        }
        .monospacedDigit()
        .frame(minHeight: 22)
    }
}
