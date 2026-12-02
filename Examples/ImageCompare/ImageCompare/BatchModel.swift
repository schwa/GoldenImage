import CoreGraphics
import Foundation
import ImageCompareSupport
import Observation

@Observable
final class BatchModel {
    let interpretations: [Interpretation]
    private(set) var interpretation: Interpretation
    /// Index into `interpretation.columns`.
    private(set) var referenceIndex: Int
    private(set) var hiddenColumns: Set<String> = []

    private(set) var plan: BatchPlan
    /// `cells[setIndex][candidateIndex]`; `nil` until scored.
    private(set) var cells: [[BatchCell?]] = []
    private(set) var completed = 0
    private(set) var total = 0
    /// Kept across structure changes, so switching the reference does not reload them.
    private(set) var thumbnails: [URL: CGImage] = [:]
    private(set) var phase = Phase.idle

    enum Phase {
        case idle
        case loadingThumbnails
        case scoring
    }

    nonisolated static let thumbnailPixelSize = 320

    private var runTask: Task<Void, Never>?
    /// Results from an earlier run are dropped when this has moved on.
    private var generation = 0

    var isRunning: Bool {
        runTask != nil
    }

    init(interpretations: [Interpretation]) {
        precondition(!interpretations.isEmpty)
        self.interpretations = interpretations
        interpretation = interpretations[0]
        referenceIndex = interpretations[0].referenceIndex
        plan = Self.plan(interpretations[0], referenceIndex: interpretations[0].referenceIndex, hidden: [])
    }

    func select(_ interpretation: Interpretation) {
        self.interpretation = interpretation
        referenceIndex = interpretation.referenceIndex
        hiddenColumns = []
        rebuild()
    }

    func setReference(_ index: Int) {
        referenceIndex = index
        hiddenColumns.remove(interpretation.columns[index].name)
        rebuild()
    }

    func toggleColumn(_ name: String) {
        if hiddenColumns.contains(name) {
            hiddenColumns.remove(name)
        } else {
            hiddenColumns.insert(name)
        }
        rebuild()
    }

    func run() {
        cancel()
        generation += 1
        let generation = generation
        let plan = plan
        cells = plan.sets.map { Array(repeating: nil, count: $0.candidates.count) }
        let missingThumbnails = Array(Set(plan.sets.flatMap { [$0.reference] + $0.candidates.compactMap(\.self) })).filter { thumbnails[$0] == nil }
        completed = 0
        total = missingThumbnails.count
        phase = .loadingThumbnails
        runTask = Task {
            // Thumbnails first, so the table fills in before the slower scoring starts.
            await loadThumbnails(missingThumbnails, generation: generation)
            guard self.generation == generation, !Task.isCancelled else {
                return
            }
            completed = 0
            total = plan.sets.reduce(0) { $0 + $1.candidates.compactMap(\.self).count }
            phase = .scoring
            await BatchRunner.run(plan.sets) { setIndex, candidateIndex, cell in
                await MainActor.run {
                    guard self.generation == generation else {
                        return
                    }
                    self.cells[setIndex][candidateIndex] = cell
                    self.completed += 1
                }
            }
            if self.generation == generation {
                runTask = nil
                phase = .idle
            }
        }
    }

    private func loadThumbnails(_ urls: [URL], generation: Int) async {
        await withTaskGroup(of: (URL, CGImage?).self) { group in
            var remaining = urls.makeIterator()
            func addNext() -> Bool {
                guard let url = remaining.next() else {
                    return false
                }
                group.addTask { (url, Thumbnails.thumbnail(for: url, maxPixelSize: Self.thumbnailPixelSize)) }
                return true
            }
            for _ in 0..<ProcessInfo.processInfo.activeProcessorCount where addNext() {}
            for await (url, thumbnail) in group {
                guard self.generation == generation else {
                    group.cancelAll()
                    return
                }
                thumbnails[url] = thumbnail
                completed += 1
                _ = addNext()
            }
        }
    }

    func cancel() {
        runTask?.cancel()
        runTask = nil
        phase = .idle
    }

    private func rebuild() {
        plan = Self.plan(interpretation, referenceIndex: referenceIndex, hidden: hiddenColumns)
        run()
    }

    private static func plan(_ interpretation: Interpretation, referenceIndex: Int, hidden: Set<String>) -> BatchPlan {
        let reference = interpretation.columns[referenceIndex]
        let candidates = interpretation.columns.enumerated()
            .filter { $0.offset != referenceIndex && !hidden.contains($0.element.name) }
            .map(\.element)
        return BatchPlan(reference: reference, candidates: candidates)
    }
}
