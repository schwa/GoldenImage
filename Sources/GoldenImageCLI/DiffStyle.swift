import ArgumentParser
import CoreGraphics
import GoldenImage

internal enum DiffStyle: String, ExpressibleByArgument, CaseIterable {
    case color
    case gray
    case eroded

    func image(_ comparison: ImageComparison, _ lhs: CGImage, _ rhs: CGImage, gain: Double) throws -> CGImage {
        switch self {
        case .color:
            try comparison.colorDifferenceImage(lhs, rhs, gain: gain)
        case .gray:
            try comparison.differenceImage(lhs, rhs, gain: gain)
        case .eroded:
            try comparison.erodedDifferenceImage(lhs, rhs, gain: gain)
        }
    }
}
