import CoreGraphics
@testable import ImageCompareSupport
import Testing

func solidImage(width: Int = 64, height: Int = 64, gray: CGFloat, colorSpaceName: CFString = CGColorSpace.sRGB) throws -> CGImage {
    let colorSpace = try #require(CGColorSpace(name: colorSpaceName))
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(colorSpace: colorSpace, components: [gray, gray, gray, 1]) ?? CGColor(gray: gray, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
}

@Test func identicalImagesScorePerfect() throws {
    let image = try solidImage(gray: 0.5)
    let scores = try PairComparison.scores(image, image)
    #expect(scores.psnr == 120)
    #expect(try #require(scores.lpips) < 0.0001)
}

@Test func differentImagesScoreLower() throws {
    let scores = try PairComparison.scores(solidImage(gray: 0.5), solidImage(gray: 0.6))
    #expect(scores.psnr < 40)
}

@Test func differentColorSpacesCompare() throws {
    let scores = try PairComparison.scores(solidImage(gray: 0.5), solidImage(gray: 0.5, colorSpaceName: CGColorSpace.displayP3))
    #expect(scores.psnr > 40)
}

@Test func differenceImageMatchesInputSize() throws {
    let difference = try PairComparison.differenceImage(solidImage(width: 40, height: 32, gray: 0.5), solidImage(width: 40, height: 32, gray: 0.7), gain: 4)
    #expect(difference.width == 40)
    #expect(difference.height == 32)
}

@Test func colorDifferenceImageMatchesInputSize() throws {
    let difference = try PairComparison.differenceImage(solidImage(width: 40, height: 32, gray: 0.5), solidImage(width: 40, height: 32, gray: 0.7), gain: 4, style: .color)
    #expect(difference.width == 40)
    #expect(difference.height == 32)
}

@Test func sizeMismatchThrows() throws {
    #expect(throws: ImageCompareError.self) {
        try PairComparison.scores(solidImage(width: 64, gray: 0.5), solidImage(width: 32, gray: 0.5))
    }
}
