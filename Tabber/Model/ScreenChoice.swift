import CoreGraphics

/// Which screen the pointer is on, in AppKit screen coordinates (y up).
nonisolated enum ScreenChoice {
    /// Same edges as `NSMouseInRect(_:_:false)`: the pointer on the top row of
    /// a display (y == maxY) belongs to it, and x == maxX to the display on the right.
    static func contains(_ frame: CGRect, _ point: CGPoint) -> Bool {
        point.x >= frame.minX && point.x < frame.maxX && point.y > frame.minY && point.y <= frame.maxY
    }

    static func index(of point: CGPoint, in frames: [CGRect]) -> Int? {
        frames.firstIndex { contains($0, point) }
    }
}
