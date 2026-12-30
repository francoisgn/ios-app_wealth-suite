import Testing

@testable import WealthCore

@Suite("The dashed and the solid part of a curve")
struct CurveSegmentsTests {
    @Test(
        "both hold the first observed day",
        arguments: [
            ([Int](), 0, [Int](), [Int]()), ([1, 2, 3], 0, [], [1, 2, 3]), ([1, 2, 3], 2, [1, 2], [2, 3]),
            ([1, 2, 3], 4, [1, 2, 3], []),
        ])
    func cut(points: [Int], firstObserved: Int, estimated: [Int], observed: [Int]) {
        let segments = CurveSegments(points) { $0 < firstObserved }
        #expect(segments.estimated == estimated && segments.observed == observed)
    }
}
