import Foundation
import ImageCompareSupport
import Observation

@Observable
final class BatchModel {
    private(set) var referenceFolder: URL?
    private(set) var candidateFolders: [URL] = []
    private(set) var plan: BatchPlan?
    /// `cells[setIndex][candidateIndex]`; `nil` until scored.
    private(set) var cells: [[BatchCell?]] = []
    private(set) var completed = 0
    private(set) var total = 0
    var errorMessage: String?

    private var runTask: Task<Void, Never>?
    private var accessedFolders: Set<URL> = []

    var isRunning: Bool {
        runTask != nil
    }

    func setReferenceFolder(_ url: URL) {
        access(url)
        referenceFolder = url
        reset()
    }

    func addCandidateFolders(_ urls: [URL]) {
        urls.forEach(access)
        candidateFolders.append(contentsOf: urls.filter { !candidateFolders.contains($0) })
        reset()
    }

    func removeCandidateFolder(_ url: URL) {
        candidateFolders.removeAll { $0 == url }
        reset()
    }

    func run() {
        guard let referenceFolder, !candidateFolders.isEmpty else {
            return
        }
        cancel()
        do {
            let plan = try BatchPlan(referenceFolder: referenceFolder, candidateFolders: candidateFolders)
            self.plan = plan
            cells = plan.sets.map { Array(repeating: nil, count: $0.candidates.count) }
            completed = 0
            total = plan.sets.reduce(0) { $0 + $1.candidates.compactMap(\.self).count }
            errorMessage = plan.sets.isEmpty ? "No images found in \(referenceFolder.lastPathComponent)." : nil
            runTask = Task {
                await BatchRunner.run(plan.sets) { setIndex, candidateIndex, cell in
                    await MainActor.run {
                        self.cells[setIndex][candidateIndex] = cell
                        self.completed += 1
                    }
                }
                runTask = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancel() {
        runTask?.cancel()
        runTask = nil
    }

    private func reset() {
        cancel()
        plan = nil
        cells = []
        completed = 0
        total = 0
    }

    private func access(_ url: URL) {
        if !accessedFolders.contains(url), url.startAccessingSecurityScopedResource() {
            accessedFolders.insert(url)
        }
    }
}
