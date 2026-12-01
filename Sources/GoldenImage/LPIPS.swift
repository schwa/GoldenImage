import CoreGraphics
import Foundation
import Metal
import MetalPerformanceShadersGraph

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
    private let convWeights: [Data]
    private let convBiases: [Data]
    private let linWeights: [Data]

    private init() throws {
        guard let device = _MTLCreateSystemDefaultDevice() else {
            throw LPIPSError.metalUnavailable
        }
        self.device = device

        guard let url = Bundle.module.url(forResource: "lpips-alex", withExtension: "bin") else {
            throw LPIPSError.missingWeights
        }
        let blob = try Data(contentsOf: url)
        let values: [Float] = blob.withUnsafeBytes { raw in
            raw.bindMemory(to: UInt16.self).map { Float(Float16(bitPattern: UInt16(littleEndian: $0))) }
        }

        var offset = 0
        func take(_ count: Int) throws -> Data {
            guard offset + count <= values.count else {
                throw LPIPSError.malformedWeights
            }
            defer { offset += count }
            return values[offset..<(offset + count)].withUnsafeBufferPointer { Data(buffer: $0) }
        }

        var convWeights: [Data] = []
        var convBiases: [Data] = []
        for layer in Self.layers {
            convWeights.append(try take(layer.outputChannels * layer.inputChannels * layer.kernelSize * layer.kernelSize))
            convBiases.append(try take(layer.outputChannels))
        }
        var linWeights: [Data] = []
        for layer in Self.layers {
            linWeights.append(try take(layer.outputChannels))
        }
        guard offset == values.count else {
            throw LPIPSError.malformedWeights
        }
        self.convWeights = convWeights
        self.convBiases = convBiases
        self.linWeights = linWeights
    }

    func distance(_ lhs: CGImage, _ rhs: CGImage) throws -> Double {
        guard lhs.width == rhs.width, lhs.height == rhs.height else {
            throw TextureComparisonError.dimensionMismatch
        }
        guard min(lhs.width, lhs.height) >= Self.minimumSize else {
            throw LPIPSError.imageTooSmall(width: lhs.width, height: lhs.height)
        }
        return try distance(Self.planarRGB(lhs), Self.planarRGB(rhs), width: lhs.width, height: lhs.height)
    }

    // Inputs are planar sRGB-encoded RGB in [-1, 1].
    func distance(_ lhs: [Float], _ rhs: [Float], width: Int, height: Int) throws -> Double {
        guard min(width, height) >= Self.minimumSize else {
            throw LPIPSError.imageTooSmall(width: width, height: height)
        }
        let input = lhs + rhs

        let graph = MPSGraph()
        let inputShape: [NSNumber] = [2, 3, height as NSNumber, width as NSNumber]
        let placeholder = graph.placeholder(shape: inputShape, dataType: .float32, name: nil)
        let output = buildGraph(graph, input: placeholder)

        let inputData = input.withUnsafeBufferPointer { Data(buffer: $0) }
        let feed = MPSGraphTensorData(device: MPSGraphDevice(mtlDevice: device), data: inputData, shape: inputShape, dataType: .float32)
        let results = graph.run(feeds: [placeholder: feed], targetTensors: [output], targetOperations: nil)
        guard let result = results[output] else {
            throw LPIPSError.graphFailed
        }
        var value: Float = 0
        result.mpsndarray().readBytes(&value, strideBytes: nil)
        return Double(value)
    }

    private func buildGraph(_ graph: MPSGraph, input: MPSGraphTensor) -> MPSGraphTensor {
        let shift = graph.constant(Self.shift.withUnsafeBufferPointer { Data(buffer: $0) }, shape: [1, 3, 1, 1], dataType: .float32)
        let scale = graph.constant(Self.scale.withUnsafeBufferPointer { Data(buffer: $0) }, shape: [1, 3, 1, 1], dataType: .float32)
        var features = graph.division(graph.subtraction(input, shift, name: nil), scale, name: nil)

        let pool = MPSGraphPooling2DOpDescriptor(kernelWidth: 3, kernelHeight: 3, strideInX: 2, strideInY: 2, paddingStyle: .explicit, dataLayout: .NCHW)

        var total: MPSGraphTensor?
        for (index, layer) in Self.layers.enumerated() {
            if layer.poolsInput, let pool {
                features = graph.maxPooling2D(withSourceTensor: features, descriptor: pool, name: nil)
            }
            let weightShape: [NSNumber] = [layer.outputChannels, layer.inputChannels, layer.kernelSize, layer.kernelSize].map { $0 as NSNumber }
            let weights = graph.constant(convWeights[index], shape: weightShape, dataType: .float32)
            let bias = graph.constant(convBiases[index], shape: [1, layer.outputChannels as NSNumber, 1, 1], dataType: .float32)
            let descriptor = MPSGraphConvolution2DOpDescriptor(strideInX: layer.stride, strideInY: layer.stride, dilationRateInX: 1, dilationRateInY: 1, groups: 1, paddingLeft: layer.padding, paddingRight: layer.padding, paddingTop: layer.padding, paddingBottom: layer.padding, paddingStyle: .explicit, dataLayout: .NCHW, weightsLayout: .OIHW)
            guard let descriptor else {
                fatalError("Failed to create convolution descriptor")
            }
            features = graph.convolution2D(features, weights: weights, descriptor: descriptor, name: nil)
            features = graph.reLU(with: graph.addition(features, bias, name: nil), name: nil)

            // Unit-normalize each pixel's feature vector, then weight the squared difference per channel.
            let squaredNorm = graph.reductionSum(with: graph.square(with: features, name: nil), axis: 1, name: nil)
            let norm = graph.addition(graph.squareRoot(with: squaredNorm, name: nil), graph.constant(1e-10, dataType: .float32), name: nil)
            let normalized = graph.division(features, norm, name: nil)
            let pair = graph.split(normalized, numSplits: 2, axis: 0, name: nil)
            let difference = graph.square(with: graph.subtraction(pair[0], pair[1], name: nil), name: nil)
            let lin = graph.constant(linWeights[index], shape: [1, layer.outputChannels as NSNumber, 1, 1], dataType: .float32)
            let weighted = graph.reductionSum(with: graph.multiplication(difference, lin, name: nil), axis: 1, name: nil)
            let layerScore = graph.mean(of: weighted, axes: [2, 3], name: nil)
            total = total.map { graph.addition($0, layerScore, name: nil) } ?? layerScore
        }
        guard let total else {
            fatalError("LPIPS has no layers")
        }
        return graph.reshape(total, shape: [1], name: nil)
    }

    // sRGB, premultiplied (composited over black), planar RGB in [-1, 1].
    private static func planarRGB(_ image: CGImage) throws -> [Float] {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw TextureComparisonError.failedToCreateTexture
        }
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace, bitmapInfo: bitmapInfo) else {
            throw TextureComparisonError.failedToCreateTexture
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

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
