import Foundation
@testable import ImageCompareSupport
import Testing

@Suite struct LayoutDetectorTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LayoutDetector-\(UUID().uuidString)")

    /// Creates empty files; detection only looks at names.
    @discardableResult
    func touch(_ paths: String...) throws -> [URL] {
        try paths.map { path in
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data())
            return url
        }
    }

    func interpretations(_ detection: Detection) throws -> [Interpretation] {
        guard case .table(let interpretations) = detection else {
            Issue.record("expected table, got \(detection)")
            return []
        }
        return interpretations
    }

    @Test func oneImageIsHalfAPair() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try touch("a.png")
        guard case let .pair(reference, candidate) = try LayoutDetector.detect(urls) else {
            Issue.record("expected pair")
            return
        }
        #expect(reference == urls[0])
        #expect(candidate == nil)
    }

    @Test func twoImagesPutReferenceFirst() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try touch("kitchen_fast.png", "kitchen_ref.png")
        guard case let .pair(reference, candidate) = try LayoutDetector.detect(urls) else {
            Issue.record("expected pair")
            return
        }
        #expect(reference == urls[1])
        #expect(candidate == urls[0])
    }

    @Test func folderWithSubfoldersIsATable() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try touch("set/bicubic/a.png", "set/bicubic/b.png", "set/native/a.png", "set/native/b.png", "set/metalfx/a.jpg")
        let interpretation = try #require(try interpretations(LayoutDetector.detect([root.appending(path: "set")])).first)
        #expect(interpretation.columns.map(\.name) == ["bicubic", "metalfx", "native"])
        #expect(interpretation.referenceIndex == 2)
        #expect(interpretation.columns[1].files.keys.sorted() == ["a"])
    }

    @Test func multipleDroppedFoldersAreColumns() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try touch("x/a.png", "y/a.png")
        let result = try interpretations(LayoutDetector.detect([root.appending(path: "x"), root.appending(path: "y")]))
        #expect(result.first?.columns.map(\.name) == ["x", "y"])
    }

    @Test func flatFolderSplitsBySuffix() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try touch("flat/kitchen_ref.png", "flat/kitchen_fast.png", "flat/bath_ref.png", "flat/bath_fast.png")
        let best = try #require(try interpretations(LayoutDetector.detect([root.appending(path: "flat")])).first)
        #expect(best.columns.map(\.name) == ["fast", "ref"])
        #expect(best.referenceIndex == 1)
        #expect(best.columns[0].files.keys.sorted() == ["bath", "kitchen"])
    }

    @Test func variantsMayContainOtherSeparators() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try touch("kitchen_ref.png", "kitchen_half-res.png", "bath_ref.png", "bath_half-res.png")
        let best = try #require(try interpretations(LayoutDetector.detect(urls)).first)
        #expect(best.columns.map(\.name) == ["half-res", "ref"])
        #expect(best.columns[0].files.keys.sorted() == ["bath", "kitchen"])
    }

    @Test func prefixNamingIsDetected() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try touch("gt-kitchen.png", "fast-kitchen.png", "gt-bath.png", "fast-bath.png")
        let best = try #require(try interpretations(LayoutDetector.detect(urls)).first)
        #expect(best.title.contains("prefix"))
        #expect(best.columns.map(\.name) == ["fast", "gt"])
        #expect(best.referenceIndex == 1)
    }

    @Test func untaggedFileIsTheReference() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try touch("kitchen.png", "kitchen_fast.png", "kitchen_slow.png")
        let best = try #require(try interpretations(LayoutDetector.detect(urls)).first)
        #expect(best.columns.map(\.name) == ["fast", "original", "slow"])
        #expect(best.referenceIndex == 1)
    }

    @Test func sequenceNumbersFallBackToOneRow() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try touch("IMG_0001.png", "IMG_0002.png", "IMG_0003.png")
        let result = try interpretations(LayoutDetector.detect(urls))
        #expect(result.map(\.title) == ["One row, one column per file"])
    }

    @Test func emptyDropThrows() {
        #expect(throws: LayoutDetectorError.self) {
            try LayoutDetector.detect([])
        }
    }
}
