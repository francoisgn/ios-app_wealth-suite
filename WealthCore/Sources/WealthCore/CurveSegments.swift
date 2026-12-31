import Foundation

/// A curve cut in two for the chart: the estimated days, drawn dashed, then the observed ones. Both hold the first
/// observed day, so the line is not broken between them.
public struct CurveSegments<Point: Sendable>: Sendable {
    public let estimated: [Point]
    public let observed: [Point]

    /// - Parameter points: oldest first, the estimated ones before the others.
    public init(_ points: [Point], isEstimated: (Point) -> Bool) {
        let first = points.firstIndex { !isEstimated($0) } ?? points.endIndex
        estimated = first == points.startIndex ? [] : Array(points[...min(first, points.endIndex - 1)])
        observed = Array(points[first...])
    }
}
