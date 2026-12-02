import CoreGraphics
import Foundation
import ImageCompareSupport
import Observation

@Observable
final class PairModel {
    enum Side {
        case reference
        case candidate
    }

    struct LoadedImage {
        var url: URL
        var image: CGImage
    }

    var reference: LoadedImage?
    var candidate: LoadedImage?
    var scores: Scores?
    var isComparing = false
    var errorMessage: String?

    convenience init(reference: URL, candidate: URL?) {
        self.init()
        do {
            self.reference = LoadedImage(url: reference, image: try PairComparison.loadImage(at: reference))
            if let candidate {
                self.candidate = LoadedImage(url: candidate, image: try PairComparison.loadImage(at: candidate))
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        compare()
    }

    func load(_ url: URL, into side: Side) {
        do {
            let loaded = LoadedImage(url: url, image: try PairComparison.loadImage(at: url))
            switch side {
            case .reference:
                reference = loaded
            case .candidate:
                candidate = loaded
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        compare()
    }

    func swap() {
        (reference, candidate) = (candidate, reference)
        compare()
    }

    private func compare() {
        scores = nil
        guard let reference, let candidate else {
            return
        }
        isComparing = true
        let lhs = reference.image
        let rhs = candidate.image
        Task {
            let result = await Task.detached { Result { try PairComparison.scores(lhs, rhs) } }.value
            guard self.reference?.image === lhs, self.candidate?.image === rhs else {
                return
            }
            isComparing = false
            switch result {
            case .success(let scores):
                self.scores = scores
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }
}
