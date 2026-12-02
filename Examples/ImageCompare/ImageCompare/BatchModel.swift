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
        completed = 0
        total = plan.sets.reduce(0) { $0 + $1.candidates.compactMap(\.self).count }
        runTask = Task {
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
            }
        }
    }

    func cancel() {
        runTask?.cancel()
        runTask = nil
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
