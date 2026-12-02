@testable import ImageCompareSupport
import Testing

@Test func summaryOfOddCount() throws {
    let summary = try #require(Summary([3, 1, 2]))
    #expect(summary.count == 3)
    #expect(summary.mean == 2)
    #expect(summary.median == 2)
    #expect(summary.min == 1)
    #expect(summary.max == 3)
}

@Test func summaryOfEvenCount() throws {
    let summary = try #require(Summary([4, 1, 2, 3]))
    #expect(summary.median == 2.5)
}

@Test func summaryOfEmptyIsNil() {
    #expect(Summary([]) == nil)
}
