import QuartzCore

nonisolated extension TimingCurve {
    /// The curve of a Core Animation timing function, from its two inner control points.
    init(_ function: CAMediaTimingFunction) {
        var first: [Float] = [0, 0]
        var second: [Float] = [0, 0]
        function.getControlPoint(at: 1, values: &first)
        function.getControlPoint(at: 2, values: &second)
        self.init(x1: Double(first[0]), y1: Double(first[1]), x2: Double(second[0]), y2: Double(second[1]))
    }
}
