public struct Summary: Hashable, Sendable {
    public var count: Int
    public var mean: Double
    public var median: Double
    public var min: Double
    public var max: Double

    /// `nil` for an empty list.
    public init?(_ values: [Double]) {
        guard !values.isEmpty else {
            return nil
        }
        let sorted = values.sorted()
        count = sorted.count
        mean = sorted.reduce(0, +) / Double(sorted.count)
        let middle = sorted.count / 2
        median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        min = sorted[0]
        max = sorted[sorted.count - 1]
    }
}
