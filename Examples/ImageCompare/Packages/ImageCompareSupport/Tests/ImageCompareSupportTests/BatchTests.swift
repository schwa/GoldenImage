import CoreGraphics
import Foundation
@testable import ImageCompareSupport
import ImageIO
import Testing
import UniformTypeIdentifiers

private func writePNG(_ image: CGImage, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
}

private actor Collector {
    var cells: [String: BatchCell] = [:]
    func add(_ setIndex: Int, _ candidateIndex: Int, _ cell: BatchCell) {
        cells["\(setIndex),\(candidateIndex)"] = cell
    }
}

@Suite struct BatchTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ImageCompareBatch-\(UUID().uuidString)")

    @Test func matchesByRelativePathAndScores() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let reference = root.appendingPathComponent("reference")
        let candidateA = root.appendingPathComponent("a")
        let candidateB = root.appendingPathComponent("b")
        try writePNG(solidImage(gray: 0.5), to: reference.appendingPathComponent("one.png"))
        try writePNG(solidImage(gray: 0.5), to: reference.appendingPathComponent("indoor/two.png"))
        try writePNG(solidImage(gray: 0.5), to: candidateA.appendingPathComponent("one.png"))
        try writePNG(solidImage(gray: 0.6), to: candidateA.appendingPathComponent("indoor/two.png"))
        try writePNG(solidImage(width: 32, gray: 0.5), to: candidateB.appendingPathComponent("one.png"))

        let plan = try BatchPlan(referenceFolder: reference, candidateFolders: [candidateA, candidateB])
        #expect(plan.columnNames == ["a", "b"])
        #expect(plan.sets.map(\.id) == ["indoor/two.png", "one.png"])
        #expect(plan.sets.map(\.group) == ["indoor", nil])
        #expect(plan.sets.map(\.name) == ["two", "one"])
        #expect(plan.sets[0].candidates[1] == nil)

        let collector = Collector()
        await BatchRunner.run(plan.sets, maxConcurrency: 2) { await collector.add($0, $1, $2) }
        let cells = await collector.cells
        #expect(cells.count == 3)
        #expect(try #require(cells["0,0"]?.scores?.psnr) < 40)
        #expect(cells["1,0"]?.scores?.psnr == 120)
        #expect(cells["1,1"]?.errorMessage != nil)
    }
}
