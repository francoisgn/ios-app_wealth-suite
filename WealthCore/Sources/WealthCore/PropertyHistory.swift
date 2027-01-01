import Foundation

/// One day of a property's curve.
public struct PropertyPoint: Equatable, Sendable, Identifiable {
    public let day: LocalDay
    /// Start of that day in the time zone the curve was computed for.
    public let date: Date
    public let amount: Decimal
    /// The balance of a credit was not observed yet that day: its first known one stands in.
    public let isEstimated: Bool
    public var id: Int { day.daysSince1970 }
}

/// A property over time (#144), from what is known only: the values the user entered and the balances the backend
/// observed (docs/DECISIONS.md › realestate.history).
public struct PropertyHistory: Equatable, Sendable {
    /// The market values entered, one point on each day a new one was: the last of the day.
    public let marketValues: [PropertyPoint]
    /// Value minus what is owed, day by day up to today. It starts on the first day both a value and the balance of a
    /// credit are known. Empty without a credit, or when one was never observed or is in another currency.
    ///
    /// The credits are those set against the property now, on every day: setting one against it later than it was
    /// entered is not a loss of that day. A credit first observed after the others counts at its first known balance
    /// until then (`isEstimated`), so that connecting a bank makes no step.
    public let equity: [PropertyPoint]

    /// - Parameters:
    ///   - changes: rows of `/api/user-data/history` in the order received, then the edits not sent yet. A change
    ///     counts from the day written in its `made_at`, read as written; a row without one is ignored, as are those
    ///     of other items and those in another currency than the property has now.
    ///   - observations: the balances the phone keeps, any account.
    ///   - scope: the shares applied are those of today, on every day.
    public init(
        _ property: Property, changes: [UserDataRow], observations: [BalanceObservation], now: Date, timeZone: TimeZone,
        scope: PropertyScope = .mine
    ) {
        let ofValue = scope.ofValue(property)
        let ofCredits = scope.ofCredits(property)
        let calendar = LocalDay.gregorian(in: timeZone)
        func point(_ day: LocalDay, _ amount: Decimal, isEstimated: Bool = false) -> PropertyPoint {
            let start = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day)) ?? now
            return PropertyPoint(
                day: day, date: calendar.startOfDay(for: start), amount: amount, isEstimated: isEstimated)
        }

        var entered: [LocalDay: Property] = [:]
        for row in changes where row.kind == "property" && row.field == "data" && row.item == .string(property.id) {
            guard let state = Property(id: property.id, value: row.value), state.currency == property.currency,
                let day = row.madeAt.flatMap({ LocalDay(iso: String($0.prefix(10))) })
            else { continue }
            entered[day] = state
        }
        let days = entered.keys.sorted()

        var values: [PropertyPoint] = []
        for day in days {
            guard let market = entered[day]?.marketValue.map({ $0 * ofValue }), market != values.last?.amount else {
                continue
            }
            values.append(point(day, market))
        }
        marketValues = values

        let today = LocalDay(now, calendar: calendar)
        let debts = property.credits.map {
            Debt(account: $0, currency: property.currency, observations: observations, calendar: calendar)
        }
        guard let firstValue = days.first, !debts.isEmpty, debts.allSatisfy({ $0 != nil }),
            let firstBalance = debts.compactMap({ $0?.first }).min()
        else {
            equity = []
            return
        }
        var known = debts.compactMap { $0 }
        var curve: [PropertyPoint] = []
        var value: Decimal = 0
        var next = days.startIndex
        var day = max(firstValue, firstBalance)
        while day <= today {
            while next < days.endIndex, days[next] <= day {
                value = entered[days[next]]?.value ?? value
                next += 1
            }
            var owed: Decimal = 0
            var isEstimated = false
            for index in known.indices {
                owed += known[index].balance(on: day)
                isEstimated = isEstimated || day < known[index].first
            }
            curve.append(point(day, value * ofValue - owed * ofCredits, isEstimated: isEstimated))
            day = day.adding(days: 1)
        }
        equity = curve
    }

    /// What is owed on one credit, day by day.
    private struct Debt {
        /// The day it was first seen with a balance.
        let first: LocalDay
        private var steps: ArraySlice<(day: LocalDay, owed: Decimal)>
        private var current: Decimal

        /// nil when it was never seen with a balance in `currency`.
        init?(account: Int, currency: String, observations: [BalanceObservation], calendar: Calendar) {
            let seen = BalanceObservation.fromFirstCounted(
                observations.lazy.filter { $0.idAccount == account }
                    .compactMap { row in BalanceObservation.date(row.observedAt).map { (date: $0, row: row) } }
                    .sorted { ($0.date, $0.row.seq) < ($1.date, $1.row.seq) })
            guard let start = seen.first, seen.allSatisfy({ $0.row.currency == currency }) else { return nil }
            var last: Decimal = 0
            let steps = seen.map { item -> (day: LocalDay, owed: Decimal) in
                // Closed: it counts for nothing any more. A balance the bank left out: the last one still holds.
                last = item.row.disabled ? 0 : item.row.balance.map { abs($0) } ?? last
                return (LocalDay(item.date, calendar: calendar), last)
            }
            first = LocalDay(start.date, calendar: calendar)
            current = steps[0].owed
            self.steps = steps[...]
        }

        /// The balance at the end of `day`; the first known one before it. Asked in the order of the days.
        mutating func balance(on day: LocalDay) -> Decimal {
            while let step = steps.first, step.day <= day {
                current = step.owed
                steps.removeFirst()
            }
            return current
        }
    }
}

extension BalanceObservation {
    /// The observations of one account, oldest first, from the first one that counts: enabled, with a balance. Powens
    /// lists a new account as disabled until the user enables it, so the rows before say nothing of its worth.
    static func fromFirstCounted(_ rows: [(date: Date, row: BalanceObservation)]) -> [(
        date: Date, row: BalanceObservation
    )] {
        Array(rows.drop { $0.row.disabled || $0.row.balance == nil })
    }
}

/// Every change of the properties, read from `GET /api/user-data/history` (backend README). In memory only: read again
/// when the app is opened.
struct PropertyChanges: Equatable, Sendable {
    static let route = "/api/user-data/history"

    private(set) var rows: [UserDataRow] = []
    private var cursor = 0

    /// Pulls the pages after the cursor. Each page is applied whole, so an error keeps what was read. When `latest` is
    /// below the cursor the backend was restored from an older copy: everything is read again.
    mutating func pull(_ fetch: (Int) async throws(APIError) -> UserDataPage) async throws(APIError) {
        for _ in 0..<UserDataMirror.maxPages {
            let page = try await fetch(cursor)
            if let latest = page.latest, latest < cursor {
                self = PropertyChanges()
                continue
            }
            let more = page.more ?? false
            guard let next = page.next, next >= cursor, next > cursor || !more else { break }
            rows += page.rows.filter { $0.kind == "property" }
            cursor = next
            if !more { return }
        }
        throw .badResponse(route: Self.route)
    }
}

extension APIClient {
    /// One page of every change of the user's own data after `after`, oldest first (backend README,
    /// `GET /api/user-data/history`).
    func userDataHistory(after: Int) async throws(APIError) -> UserDataPage {
        try await fetch(
            PropertyChanges.route, query: [URLQueryItem(name: "after", value: String(max(after, 0)))],
            as: UserDataPage.self)
    }
}
