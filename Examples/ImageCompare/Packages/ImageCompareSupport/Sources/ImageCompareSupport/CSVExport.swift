import Foundation

public enum CSVExport {
    /// One row per set. Each candidate gets a PSNR and an LPIPS column; missing or failed scores are empty.
    public static func csv(plan: BatchPlan, cells: [[BatchCell?]]) -> String {
        var header = ["set", "group", "reference"]
        for name in plan.columnNames {
            header += ["\(name) PSNR", "\(name) LPIPS"]
        }
        var lines = [row(header)]
        for (setIndex, set) in plan.sets.enumerated() {
            var fields = [set.id, set.group ?? "", set.reference.lastPathComponent]
            for candidateIndex in set.candidates.indices {
                let scores = cells.indices.contains(setIndex) ? cells[setIndex][candidateIndex]?.scores : nil
                fields.append(scores.map { String($0.psnr) } ?? "")
                fields.append(scores?.lpips.map { String($0) } ?? "")
            }
            lines.append(row(fields))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func row(_ fields: [String]) -> String {
        fields.map(escape).joined(separator: ",")
    }

    static func escape(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else {
            return field
        }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
