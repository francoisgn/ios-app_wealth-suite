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

    @Test("cut by the flag of a history point, as the charts do")
    func historyPoints() {
        let rows = [
            observation(1, account: 1, at: "2026-12-01T08:00:00+00:00", 5),
            observation(2, account: 2, at: "2026-12-02T08:00:00+00:00", 5),
        ]
        let points =
            NetWorthSeries.daily(
                rows, through: historyInstant("2026-12-03T09:00:00+00:00"), timeZone: timeZone("UTC"))["EUR"] ?? []
        let segments = CurveSegments(points, isEstimated: \.isEstimated)
        #expect(segments.estimated.map(\.day.text) == ["2026-12-01", "2026-12-02"])
        #expect(segments.observed.map(\.day.text) == ["2026-12-02", "2026-12-03"])
    }
}
