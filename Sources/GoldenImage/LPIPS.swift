import CoreGraphics
import Foundation
import Metal
import MetalPerformanceShadersGraph
import Synchronization

// MPSGraph shapes are [NSNumber].
// swiftlint:disable legacy_objc_type

// LPIPS v0.1 with the AlexNet backbone (Zhang et al. 2018), run with MPSGraph.
// Weights come from Scripts/export_lpips_weights.py.
internal final class LPIPS: Sendable {
    static let shared = Result { try LPIPS() }

    // Smallest side AlexNet's conv/pool stack accepts.
    static let minimumSize = 31

    private struct ConvLayer {
        var outputChannels: Int
        var inputChannels: Int
        var kernelSize: Int
        var stride: Int
        var padding: Int
        // Max-pool (3×3, stride 2) before this conv.
        var poolsInput: Bool
    }

    private static let layers: [ConvLayer] = [
        ConvLayer(outputChannels: 64, inputChannels: 3, kernelSize: 11, stride: 4, padding: 2, poolsInput: false),
        ConvLayer(outputChannels: 192, inputChannels: 64, kernelSize: 5, stride: 1, padding: 2, poolsInput: true),
        ConvLayer(outputChannels: 384, inputChannels: 192, kernelSize: 3, stride: 1, padding: 1, poolsInput: true),
        ConvLayer(outputChannels: 256, inputChannels: 384, kernelSize: 3, stride: 1, padding: 1, poolsInput: false),
        ConvLayer(outputChannels: 256, inputChannels: 256, kernelSize: 3, stride: 1, padding: 1, poolsInput: false)
    ]

    private static let shift: [Float] = [-0.030, -0.088, -0.188]
    private static let scale: [Float] = [0.458, 0.448, 0.450]

    private let device: MTLDevice
    struct Weights {
        var conv: [Data] = []
        var biases: [Data] = []
        var lin: [Data] = []
    }

    private let weights: Weights

    /// A built graph for one input size. Running it is serialized because MPSGraph is not documented as thread-safe.
    private final class CachedGraph: @unchecked Sendable {
        let graph: MPSGraph
        let placeholder: MPSGraphTensor
        let output: MPSGraphTensor
        let lock = NSLock()

        init(graph: MPSGraph, placeholder: MPSGraphTensor, output: MPSGraphTensor) {
            self.graph = graph
            self.placeholder = placeholder
            self.output = output
        }
    }

    private struct SizeKey: Hashable {
        var width: Int
        var height: Int
    }

    // Building and compiling the network is costly; image sizes usually repeat within a batch.
    private let graphs = Mutex<[SizeKey: CachedGraph]>([:])

    private init() throws {
        device = try unwrap(_MTLCreateSystemDefaultDevice(), LPIPSError.metalUnavailable)
        let url = try unwrap(Bundle.module.url(forResource: "lpips-alex", withExtension: "bin"), LPIPSError.missingWeights)
        weights = try Self.parseWeights(Data(contentsOf: url))
    }

    // Little-endian float16: each layer's conv weights then bias, then the five lin weights.
    static func parseWeights(_ blob: Data) throws -> Weights {
        let values: [Float] = blob.withUnsafeBytes { raw in
            raw.bindMemory(to: UInt16.self).map { Float(Float16(bitPattern: UInt16(littleEndian: $0))) }
        }
        let expected = layers.reduce(0) { $0 + $1.outputChannels * ($1.inputChannels * $1.kernelSize * $1.kernelSize + 2) }
        guard values.count == expected else {
            throw LPIPSError.malformedWeights
        }
        var offset = 0
        func take(_ count: Int) -> Data {
            defer { offset += count }
            return values[offset..<(offset + count)].withUnsafeBufferPointer { Data(buffer: $0) }
        }
        var weights = Weights()
        for layer in layers {
            weights.conv.append(take(layer.outputChannels * layer.inputChannels * layer.kernelSize * layer.kernelSize))
            weights.biases.append(take(layer.outputChannels))
        }
        for layer in layers {
            weights.lin.append(take(layer.outputChannels))
        }
        return weights
    }

    func distance(_ lhs: CGImage, _ rhs: CGImage) throws -> Double {
        guard lhs.width == rhs.width, lhs.height == rhs.height else {
            throw TextureComparisonError.dimensionMismatch
        }
        return try distance(Self.planarRGB(lhs), Self.planarRGB(rhs), width: lhs.width, height: lhs.height)
    }

    // Inputs are planar sRGB-encoded RGB in [-1, 1].
    func distance(_ lhs: [Float], _ rhs: [Float], width: Int, height: Int) throws -> Double {
        guard min(width, height) >= Self.minimumSize else {
            throw LPIPSError.imageTooSmall(width: width, height: height)
        }
        let input = lhs + rhs
        let inputShape: [NSNumber] = [2, 3, height as NSNumber, width as NSNumber]
        let cached = try cachedGraph(width: width, height: height)

        let inputData = input.withUnsafeBufferPointer { Data(buffer: $0) }
        let feed = MPSGraphTensorData(device: MPSGraphDevice(mtlDevice: device), data: inputData, shape: inputShape, dataType: .float32)
        let results = cached.lock.withLock {
            cached.graph.run(feeds: [cached.placeholder: feed], targetTensors: [cached.output], targetOperations: nil)
        }
        let result = try unwrap(results[cached.output], LPIPSError.graphFailed)
        var value: Float = 0
        result.mpsndarray().readBytes(&value, strideBytes: nil)
        return Double(value)
    }

    private func cachedGraph(width: Int, height: Int) throws -> CachedGraph {
        let key = SizeKey(width: width, height: height)
        if let cached = graphs.withLock({ $0[key] }) {
            return cached
        }
        let graph = MPSGraph()
        let placeholder = graph.placeholder(shape: [2, 3, height as NSNumber, width as NSNumber], dataType: .float32, name: nil)
        let output = try buildGraph(graph, input: placeholder)
        let cached = CachedGraph(graph: graph, placeholder: placeholder, output: output)
        // Another thread may have built the same size meanwhile; keep the first.
        return graphs.withLock { graphs in
            if let existing = graphs[key] {
                return existing
            }
            graphs[key] = cached
            return cached
        }
    }

    private func buildGraph(_ graph: MPSGraph, input: MPSGraphTensor) throws -> MPSGraphTensor {
        let shift = graph.constant(Self.shift.withUnsafeBufferPointer { Data(buffer: $0) }, shape: [1, 3, 1, 1], dataType: .float32)
        let scale = graph.constant(Self.scale.withUnsafeBufferPointer { Data(buffer: $0) }, shape: [1, 3, 1, 1], dataType: .float32)
        var features = graph.division(graph.subtraction(input, shift, name: nil), scale, name: nil)

        let pool = try unwrap(MPSGraphPooling2DOpDescriptor(kernelWidth: 3, kernelHeight: 3, strideInX: 2, strideInY: 2, paddingStyle: .explicit, dataLayout: .NCHW), LPIPSError.graphFailed)

        var layerScores: [MPSGraphTensor] = []
        for (index, layer) in Self.layers.enumerated() {
            if layer.poolsInput {
                features = graph.maxPooling2D(withSourceTensor: features, descriptor: pool, name: nil)
            }
            let weightShape: [NSNumber] = [layer.outputChannels, layer.inputChannels, layer.kernelSize, layer.kernelSize].map { $0 as NSNumber }
            let convWeights = graph.constant(weights.conv[index], shape: weightShape, dataType: .float32)
            let bias = graph.constant(weights.biases[index], shape: [1, layer.outputChannels as NSNumber, 1, 1], dataType: .float32)
            let descriptor = try unwrap(MPSGraphConvolution2DOpDescriptor(strideInX: layer.stride, strideInY: layer.stride, dilationRateInX: 1, dilationRateInY: 1, groups: 1, paddingLeft: layer.padding, paddingRight: layer.padding, paddingTop: layer.padding, paddingBottom: layer.padding, paddingStyle: .explicit, dataLayout: .NCHW, weightsLayout: .OIHW), LPIPSError.graphFailed)
            features = graph.convolution2D(features, weights: convWeights, descriptor: descriptor, name: nil)
            features = graph.reLU(with: graph.addition(features, bias, name: nil), name: nil)

            // Unit-normalize each pixel's feature vector, then weight the squared difference per channel.
            let squaredNorm = graph.reductionSum(with: graph.square(with: features, name: nil), axis: 1, name: nil)
            let norm = graph.addition(graph.squareRoot(with: squaredNorm, name: nil), graph.constant(1e-10, dataType: .float32), name: nil)
            let normalized = graph.division(features, norm, name: nil)
            let pair = graph.split(normalized, numSplits: 2, axis: 0, name: nil)
            let difference = graph.square(with: graph.subtraction(pair[0], pair[1], name: nil), name: nil)
            let lin = graph.constant(weights.lin[index], shape: [1, layer.outputChannels as NSNumber, 1, 1], dataType: .float32)
            let weighted = graph.reductionSum(with: graph.multiplication(difference, lin, name: nil), axis: 1, name: nil)
            layerScores.append(graph.mean(of: weighted, axes: [2, 3], name: nil))
        }
        let total = layerScores.dropFirst().reduce(layerScores[0]) { graph.addition($0, $1, name: nil) }
        return graph.reshape(total, shape: [1], name: nil)
    }

    // sRGB, premultiplied (composited over black), planar RGB in [-1, 1].
    private static func planarRGB(_ image: CGImage) throws -> [Float] {
        let pixels = try Pixels.rgba8(image, colorSpace: ColorSpaces.sRGB)
        let width = image.width
        let height = image.height

        let planeSize = width * height
        var planar = [Float](repeating: 0, count: planeSize * 3)
        for pixel in 0..<planeSize {
            for channel in 0..<3 {
                planar[channel * planeSize + pixel] = Float(pixels[pixel * 4 + channel]) / 127.5 - 1
            }
        }
        return planar
    }
}

public enum LPIPSError: Error, Sendable {
    case metalUnavailable
    case missingWeights
    case malformedWeights
    case imageTooSmall(width: Int, height: Int)
    case graphFailed
}
