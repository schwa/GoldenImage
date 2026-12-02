import CoreGraphics
import ImageCompareSupport
import SwiftUI

struct ComparisonViewer: View {
    enum Mode: String, CaseIterable, Identifiable {
        case sideBySide = "Side by Side"
        case slider = "Slider"
        case difference = "Difference"

        var id: Self { self }
    }

    var model: PairModel

    @State private var mode = Mode.sideBySide
    @State private var zoom = ZoomState()
    @State private var split: CGFloat = 0.5
    @State private var gainExponent = 2.0
    @State private var differenceStyle = PairComparison.DifferenceStyle.gray

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(!hasBoth)
                if hasBoth, mode == .difference {
                    differenceControls
                }
                Spacer()
                Text(zoom.scale, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button("Reset Zoom") { zoom = ZoomState() }
            }
            .padding(8)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var differenceControls: some View {
        Picker("Style", selection: $differenceStyle) {
            ForEach(PairComparison.DifferenceStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("Gray shows how much pixels differ; Color shows which channels differ")
        Slider(value: $gainExponent, in: 0...8, step: 1) {
            Text("Gain")
        }
        .frame(maxWidth: 200)
        Text("×\(Int(pow(2, gainExponent)))")
            .monospacedDigit()
            .frame(width: 44, alignment: .leading)
    }

    private var hasBoth: Bool {
        model.reference != nil && model.candidate != nil
    }

    @ViewBuilder
    private var content: some View {
        if let reference = model.reference?.image, let candidate = model.candidate?.image, mode != .sideBySide {
            comparison(reference: reference, candidate: candidate)
        } else {
            HStack(spacing: 1) {
                DropPane(title: "Reference", image: model.reference, zoom: $zoom) { model.load($0, into: .reference) }
                DropPane(title: "Candidate", image: model.candidate, zoom: $zoom) { model.load($0, into: .candidate) }
            }
        }
    }

    @ViewBuilder
    private func comparison(reference: CGImage, candidate: CGImage) -> some View {
        switch mode {
        case .sideBySide:
            EmptyView()
        case .slider:
            SliderComparison(reference: reference, candidate: candidate, zoom: $zoom, split: $split)
        case .difference:
            DifferenceView(reference: reference, candidate: candidate, gain: pow(2, gainExponent), style: differenceStyle, zoom: $zoom)
        }
    }
}

/// Reference on the left of the split line, candidate on the right.
private struct SliderComparison: View {
    var reference: CGImage
    var candidate: CGImage
    @Binding var zoom: ZoomState
    @Binding var split: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let x = proxy.size.width * split
            ZStack(alignment: .leading) {
                ZoomableImage(image: candidate, zoom: $zoom)
                ZoomableImage(image: reference, zoom: $zoom)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: x)
                    }
                    .allowsHitTesting(false)
                SplitHandle(split: $split, width: proxy.size.width)
                    .offset(x: x - 16)
            }
            .coordinateSpace(.named("slider"))
        }
        .overlay(alignment: .top) {
            HStack {
                Text("Reference")
                Spacer()
                Text("Candidate")
            }
            .font(.caption)
            .padding(6)
            .foregroundStyle(.white)
            .shadow(radius: 2)
            .allowsHitTesting(false)
        }
    }
}

extension EnvironmentValues {
    /// Opens dropped URLs as a new layout in the window.
    @Entry var openDroppedURLs: (([URL]) -> Void)?
}

/// One side of the side-by-side view. Dropping an image here replaces it.
private struct DropPane: View {
    var title: String
    var image: PairModel.LoadedImage?
    @Binding var zoom: ZoomState
    var onDrop: (URL) -> Void

    @Environment(\.openDroppedURLs)
    private var openDroppedURLs

    @State private var isTargeted = false

    var body: some View {
        Group {
            if let image {
                ZoomableImage(image: image.image, zoom: $zoom)
                    .overlay(alignment: .bottomLeading) {
                        Text("\(title): \(image.url.lastPathComponent)")
                            .font(.caption)
                            .padding(4)
                            .background(.thinMaterial, in: .rect(cornerRadius: 4))
                            .padding(6)
                    }
            } else {
                ContentUnavailableView("Drop \(title)", systemImage: "photo.badge.plus", description: Text("Drop an image here to compare."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay {
            if isTargeted {
                Rectangle().strokeBorder(.tint, lineWidth: 3)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else {
                return false
            }
            // Several items or a folder mean a new layout, so let the window handle them.
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if let openDroppedURLs, urls.count > 1 || isFolder {
                openDroppedURLs(urls)
            } else {
                onDrop(url)
            }
            return true
        } isTargeted: { isTargeted = $0 }
    }
}

private struct DifferenceView: View {
    var reference: CGImage
    var candidate: CGImage
    var gain: Double
    var style: PairComparison.DifferenceStyle
    @Binding var zoom: ZoomState

    @State private var difference: CGImage?
    @State private var errorMessage: String?
    /// Uploaded once per image pair; gain and style changes reuse it.
    @State private var prepared: PairComparison.PreparedPair?
    /// Bumped whenever `prepared` changes, so the render task reruns for a new pair.
    @State private var preparedVersion = 0

    var body: some View {
        Group {
            if let difference {
                ZoomableImage(image: difference, zoom: $zoom)
                    .colorEffect(ShaderLibrary.applyGain(.float(displayGain)))
            } else if let errorMessage {
                ContentUnavailableView("No Difference Image", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .task(id: PairKey(reference: ObjectIdentifier(reference), candidate: ObjectIdentifier(candidate))) {
            let reference = reference
            let candidate = candidate
            switch await Task.detached(operation: { Result { try PairComparison.PreparedPair(reference, candidate) } }).value {
            case .success(let pair):
                prepared = pair
                preparedVersion += 1
            case .failure(let error):
                prepared = nil
                preparedVersion += 1
                difference = nil
                errorMessage = error.localizedDescription
            }
        }
        .task(id: RenderKey(gain: computeGain, style: style, preparedVersion: preparedVersion)) {
            guard let prepared else {
                return
            }
            let gain = computeGain
            let style = style
            let result = await Task.detached { Result { try prepared.differenceImage(gain: gain, style: style) } }.value
            switch result {
            case .success(let image):
                difference = image
                errorMessage = nil
            case .failure(let error):
                difference = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    // At gain 1 the color difference is a whole number of 8-bit levels per channel, so scaling
    // the image at display time matches recomputing. Gray rounds (sqrt, truncation), so it is
    // recomputed at the requested gain instead.
    private var computeGain: Double {
        style == .color ? 1 : gain
    }

    private var displayGain: Double {
        style == .color ? gain : 1
    }

    private struct PairKey: Equatable {
        var reference: ObjectIdentifier
        var candidate: ObjectIdentifier
    }

    private struct RenderKey: Equatable {
        var gain: Double
        var style: PairComparison.DifferenceStyle
        var preparedVersion: Int
    }
}

private struct SplitHandle: View {
    @Binding var split: CGFloat
    var width: CGFloat

    var body: some View {
        Rectangle()
            .fill(.white)
            .frame(width: 2)
            .shadow(radius: 2)
            .overlay {
                Image(systemName: "arrow.left.and.right.circle.fill")
                    .font(.title)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.black, .white)
                    .accessibilityHidden(true)
            }
            .frame(width: 32)
            .contentShape(.rect)
            .highPriorityGesture(DragGesture(coordinateSpace: .named("slider")).onChanged { value in
                split = min(max(value.location.x / width, 0), 1)
            })
            .accessibilityElement()
            .accessibilityLabel("Split position")
            .accessibilityValue(Text(split, format: .percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    split = min(split + 0.05, 1)
                case .decrement:
                    split = max(split - 0.05, 0)
                @unknown default:
                    break
                }
            }
    }
}

struct ZoomState: Equatable {
    var scale: CGFloat = 1
    var offset: CGSize = .zero
}

/// Shows an image fitted to its frame, with pinch/scroll zoom and drag pan tied to a shared `ZoomState`.
struct ZoomableImage: View {
    var image: CGImage
    @Binding var zoom: ZoomState

    @GestureState private var magnification: CGFloat = 1
    @GestureState private var translation: CGSize = .zero

    var body: some View {
        let scale = zoom.scale * magnification
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(scale > 2 ? .none : .high)
            .scaledToFit()
            .scaleEffect(scale)
            .offset(x: zoom.offset.width + translation.width, y: zoom.offset.height + translation.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .clipped()
            .gesture(
                MagnifyGesture()
                    .updating($magnification) { value, state, _ in state = value.magnification }
                    .onEnded { zoom.scale = max(0.1, zoom.scale * $0.magnification) }
                    .simultaneously(with: DragGesture()
                        .updating($translation) { value, state, _ in state = value.translation }
                        .onEnded { zoom.offset.width += $0.translation.width; zoom.offset.height += $0.translation.height })
            )
            .onTapGesture(count: 2) { zoom = ZoomState() }
    }
}
