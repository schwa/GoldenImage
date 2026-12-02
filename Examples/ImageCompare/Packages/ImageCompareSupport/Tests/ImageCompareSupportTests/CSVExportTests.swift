import Foundation
@testable import ImageCompareSupport
import Testing

@Test func csvHasOneRowPerSetAndTwoColumnsPerCandidate() {
    let root = URL(filePath: "/tmp/batch")
    let plan = BatchPlan(
        reference: BatchColumn(name: "ref", files: ["indoor/a, b": root.appending(path: "ref/indoor/a, b.png")]),
        candidates: [
            BatchColumn(name: "x", files: ["indoor/a, b": root.appending(path: "x/indoor/a, b.png")]),
            BatchColumn(name: "y", files: [:]),
        ]
    )
    let csv = CSVExport.csv(plan: plan, cells: [[BatchCell(scores: Scores(psnr: 41.5, lpips: 0.25)), nil]])
    #expect(csv == """
        set,group,reference,x PSNR,x LPIPS,y PSNR,y LPIPS
        "indoor/a, b",indoor,"a, b.png",41.5,0.25,,

        """)
}

@Test func csvEscapesQuotes() {
    #expect(CSVExport.escape("say \"hi\"") == "\"say \"\"hi\"\"\"")
    #expect(CSVExport.escape("plain") == "plain")
}
