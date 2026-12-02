import CoreGraphics
import SwiftUI

struct ComparisonViewer: View {
    enum Mode: String, CaseIterable, Identifiable {
        case sideBySide = "Side by Side"
        case slider = "Slider"

        var id: Self { self }
    }

    var reference: CGImage
    var candidate: CGImage

    @State private var mode = Mode.sideBySide
    @State private var zoom = ZoomState()
    @State private var split: CGFloat = 0.5

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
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
    private var content: some View {
        switch mode {
        case .sideBySide:
            HStack(spacing: 1) {
                ZoomableImage(image: reference, zoom: $zoom)
                ZoomableImage(image: candidate, zoom: $zoom)
            }
        case .slider:
            SliderComparison(reference: reference, candidate: candidate, zoom: $zoom, split: $split)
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
