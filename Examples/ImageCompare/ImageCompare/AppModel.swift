import Foundation
import ImageCompareSupport
import Observation

@Observable
final class AppModel {
    enum Content {
        case empty
        case pair(PairModel)
        case table(BatchModel)
    }

    var content = Content.empty
    var errorMessage: String?

    private var accessedURLs: Set<URL> = []

    /// Works out what the URLs are (one image, two images, or a table) and shows them.
    func open(_ urls: [URL]) {
        urls.forEach(access)
        do {
            switch try LayoutDetector.detect(urls) {
            case let .pair(reference, candidate):
                content = .pair(PairModel(reference: reference, candidate: candidate))
            case .table(let interpretations):
                let model = BatchModel(interpretations: interpretations)
                model.run()
                content = .table(model)
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clear() {
        if case .table(let model) = content {
            model.cancel()
        }
        content = .empty
        errorMessage = nil
    }

    private func access(_ url: URL) {
        if !accessedURLs.contains(url), url.startAccessingSecurityScopedResource() {
            accessedURLs.insert(url)
        }
    }
}
