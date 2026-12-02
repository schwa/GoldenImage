import Foundation
@testable import ImageCompareSupport
import Testing

@Test func csvHasOneRowPerSetAndTwoColumnsPerCandidate() {
    let root = URL(filePath: "/tmp/batch")
    let set = BatchSet(id: "indoor/a, b.png", name: "a, b", group: "indoor", reference: root.appending(path: "ref/indoor/a, b.png"), candidates: [root.appending(path: "x/indoor/a, b.png"), nil])
    var plan = BatchPlan.empty(referenceFolder: root.appending(path: "ref"), candidateFolders: [root.appending(path: "x"), root.appending(path: "y")])
    plan.sets = [set]
    let csv = CSVExport.csv(plan: plan, cells: [[BatchCell(scores: Scores(psnr: 41.5, lpips: 0.25)), nil]])
    #expect(csv == """
        set,group,reference,x PSNR,x LPIPS,y PSNR,y LPIPS
        "indoor/a, b.png",indoor,"a, b.png",41.5,0.25,,

        """)
}

@Test func csvEscapesQuotes() {
    #expect(CSVExport.escape("say \"hi\"") == "\"say \"\"hi\"\"\"")
    #expect(CSVExport.escape("plain") == "plain")
}
