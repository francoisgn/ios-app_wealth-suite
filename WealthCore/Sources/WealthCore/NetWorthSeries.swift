import Foundation

/// Which side of the net worth an account sits on, from its Powens account type name.
///
/// Source of the names: docs.powens.com, "Bank account types" › AccountTypeName values, 29 values read on
/// 2026-12-08 (https://docs.powens.com/api-reference/products/data-aggregation/bank-account-types#accounttypename-values).
/// The page lists the names with a one-line description and says nothing of assets, liabilities or liquidity: the
/// liquid types and the rule for loans are the operator's (docs/DECISIONS.md › networth.liquid,
/// networth.liabilities), each name placed explicitly. The investments screen (issue #25) maps the same names to
/// envelopes: the two tables agree (its "Debts" are the liabilities here, its "Current" and "To classify" are assets
/// here), but this one ignores the envelope a user may give an account there. One table for both screens, driven by
/// that envelope, is issue #33.
public enum AccountKind: Equatable, Sendable {
    /// Money owed.
    case liability
    /// An asset that can be spent or moved within days.
    case liquid
    /// Any other asset: invested, locked or of unknown nature.
    case invested

    /// Loans and credits: "Loan.", "Consumer credit account or personal loan.", "Revolving credit account / line of
    /// credit" (the "Debts" envelope of issue #25).
    static let liabilityTypes: Set<String> = ["loan", "consumercredit", "revolvingcredit"]

    /// The ten types of docs/DECISIONS.md › networth.liquid: current and deposit accounts, savings books, and the
    /// home savings and term accounts (`cel`, `pel`, `cat`). In the envelopes of issue #25: "Passbook savings", and
    /// "Current accounts" without the card.
    static let liquidTypes: Set<String> = [
        "checking", "deposit", "savings", "livret_a", "livret_b", "ldds", "csl", "cel", "pel", "cat",
    ]

    /// Securities, insurance and retirement contracts, employee savings, real estate, crowdlending; what is still to
    /// classify: Powens' own "Unknown account type." and the deprecated "Joint account.", which says who holds the
    /// account and not what it is (issue #25 puts both under "To classify"); and the card ("Card."), which the
    /// operator's decision leaves out of the liquid accounts and issue #25 puts in the "Current" envelope: its
    /// balance counts with its sign, so spending not yet debited (a balance below zero) lowers the assets
    /// (docs/DECISIONS.md › networth.card).
    static let investedTypes: Set<String> = [
        "market", "pea", "lifeinsurance", "capitalisation", "per", "perp", "perco", "pee", "rsp", "madelin",
        "article83", "real_estate", "crowdlending", "joint", "unknown", "card",
    ]

    /// The name is read as issue #25 reads it (`Envelope(powensType:)`): surrounding spaces and case do not count.
    /// No type, or a name Powens adds after this list was read, counts as an asset that is not liquid: it stays in
    /// the net worth without inflating the liquid part.
    public init(powensType: String?) {
        let name = (powensType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if Self.liabilityTypes.contains(name) {
            self = .liability
        } else if Self.liquidTypes.contains(name) {
            self = .liquid
        } else {
            self = .invested
        }
    }
}

/// The totals of one currency at the end of one local day.
public struct NetWorthPoint: Equatable, Sendable, Identifiable {
    public let day: DayDate
    /// Start of that day in the time zone the series was computed for.
    public let date: Date
    /// Sum of the balances of the accounts that are not liabilities (an overdrawn account or a card with spending
    /// not yet debited lowers it).
    public let assets: Decimal
    /// Debt as a positive figure: the sum of the absolute values of the balances of the liability accounts
    /// (docs/DECISIONS.md › networth.liabilities). The Powens documentation does not give the sign of a loan's
    /// `balance`, so the sign is not trusted.
    public let liabilities: Decimal
    /// The part of `assets` held in liquid accounts (`AccountKind.liquid`).
    public let liquidAssets: Decimal
    /// An account of this currency was not seen yet that day: its first known balance stands in (#170).
    public let isEstimated: Bool

    public var id: Date { date }
    /// Assets minus liabilities. With every loan reported below zero this is the plain sum of the balances, the
    /// `net_worth` of `GET /api/summary`; a loan reported above zero is still subtracted here and added there, so
    /// the two figures then differ (one definition for both screens: issue #33).
    public var netWorth: Decimal { assets - liabilities }
    /// The liquid assets alone: no debt is subtracted (docs/DECISIONS.md › networth.liquid-net-worth).
    public var liquidNetWorth: Decimal { liquidAssets }
    /// Liabilities over assets; nil without assets to compare to.
    public var debtToAssets: Decimal? { assets > 0 ? liabilities / assets : nil }
}

/// Turns balance observations into one point per local day (local-first: the backend sends raw observations and
/// the phone computes, issue #16).
public enum NetWorthSeries {
    /// Key of the accounts without a currency, the one the backend's summary uses.
    public static let unknownCurrency = "?"

    /// One series per currency, from the day of the first balance known to the day of `now` (or of the last
    /// observation if the phone's clock is behind it). The value of a day is the state at its end: each account
    /// counts with its last observation so far (carried forward), unless that observation says it is disabled or
    /// has no balance. Days are those of `timeZone`, so a day lasts 23 or 25 hours when the clocks change.
    /// A row whose `observed_at` cannot be read is left out.
    /// - Parameter carryingFirstBalanceBack: before it was first seen, an account counts at its first known balance and
    ///   the day is marked as estimated (docs/DECISIONS.md › networth.first-seen, #170): connecting a bank is not a
    ///   gain nor a loss. False: it counts for nothing until then.
    public static func daily(
        _ rows: [BalanceObservation], through now: Date, timeZone: TimeZone, carryingFirstBalanceBack: Bool = true
    )
        -> [String: [NetWorthPoint]]
    {
        let dated =
            rows
            .compactMap { row in BalanceObservation.date(row.observedAt).map { (date: $0, row: row) } }
            .sorted { ($0.date, $0.row.seq) < ($1.date, $1.row.seq) }
        /// Each account from its first balance that counts; what was observed before says nothing of its worth.
        let counted = Dictionary(grouping: dated, by: \.row.idAccount).values
            .map(BalanceObservation.fromFirstCounted)
        let steps = counted.joined().sorted { ($0.date, $0.row.seq) < ($1.date, $1.row.seq) }
        guard let first = steps.first, let last = dated.last else { return [:] }
        let firstSeen = Dictionary(
            uniqueKeysWithValues: counted.compactMap(\.first).map { ($0.row.idAccount, $0.date) })
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let firstDay = calendar.startOfDay(for: first.date)
        let end = max(now, last.date)

        var series: [String: [NetWorthPoint]] = [:]
        var accounts: [Int: BalanceObservation] = [:]
        if carryingFirstBalanceBack {
            for start in counted.compactMap(\.first) { accounts[start.row.idAccount] = start.row }
        }
        var next = steps.startIndex
        var offset = 0
        var day = firstDay
        while day <= end {
            // Each boundary is recomputed from the first day: adding a day to the previous boundary would keep
            // the shifted hour of a day that has no midnight.
            offset += 1
            guard let following = calendar.date(byAdding: .day, value: offset, to: firstDay).map(calendar.startOfDay)
            else { break }
            while next < steps.endIndex, steps[next].date < following {
                accounts[steps[next].row.idAccount] = steps[next].row
                next += 1
            }
            var totals: [String: Totals] = [:]
            for (id, account) in accounts where !account.disabled {
                guard let balance = account.balance else { continue }
                totals[account.currency ?? unknownCurrency, default: Totals()].add(
                    balance, account.type, isEstimated: firstSeen[id].map { $0 >= following } ?? false)
            }
            // A currency keeps its series once seen, at zero when no account holds it any more.
            for currency in Set(series.keys).union(totals.keys) {
                let total = totals[currency] ?? Totals()
                series[currency, default: []].append(
                    NetWorthPoint(
                        day: DayDate(day, timeZone: timeZone), date: day, assets: total.assets,
                        liabilities: total.liabilities, liquidAssets: total.liquid,
                        isEstimated: total.isEstimated))
            }
            day = following
        }
        return series
    }

    private struct Totals {
        var assets: Decimal = 0
        var liabilities: Decimal = 0
        var liquid: Decimal = 0
        var isEstimated = false

        mutating func add(_ balance: Decimal, _ type: String?, isEstimated: Bool) {
            self.isEstimated = self.isEstimated || isEstimated
            switch AccountKind(powensType: type) {
            case .liability: liabilities += abs(balance)
            case .liquid:
                assets += balance
                liquid += balance
            case .invested: assets += balance
            }
        }
    }

    /// Currency codes in the order the app lists them: alphabetical, the unknown currency last.
    public static func ordered(_ currencies: some Sequence<String>) -> [String] {
        currencies.sorted { ($0 == unknownCurrency ? 1 : 0, $0) < ($1 == unknownCurrency ? 1 : 0, $1) }
    }
}

/// The span of the chart.
public enum HistoryRange: String, CaseIterable, Sendable, Identifiable {
    case month, quarter, year, all

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .month: "1M"
        case .quarter: "3M"
        case .year: "1Y"
        case .all: "All"
        }
    }

    /// What the change line says after the figures.
    public var caption: String {
        switch self {
        case .month: "in 1 month"
        case .quarter: "in 3 months"
        case .year: "in 1 year"
        case .all: "since the start"
        }
    }

    /// The first day of the range ending on the day of `now`: the same day one, three or twelve calendar months
    /// earlier (itself included); nil for the whole history.
    func start(now: Date, calendar: Calendar) -> Date? {
        let months: Int
        switch self {
        case .month: months = 1
        case .quarter: months = 3
        case .year: months = 12
        case .all: return nil
        }
        return calendar.date(byAdding: .month, value: -months, to: calendar.startOfDay(for: now))
    }
}

/// What the screen shows for one currency over one range.
public struct NetWorthHistory: Equatable, Sendable {
    public let currency: String
    public let range: HistoryRange
    /// The days of the range, oldest first. A range that starts before the history starts at the first day known.
    public let points: [NetWorthPoint]
    /// What the x axis spans: the whole range, even when the history is shorter (the days without data stay empty);
    /// for `all`, the history itself.
    public let domain: ClosedRange<Date>
    /// What the change line says after the figures: the range, or the day the change is counted from when the history
    /// is shorter than the range (a change over two months is not a change "in 1 year").
    public let changeCaption: String
    /// Why the first days are drawn dashed; nil when every day shown was observed.
    public let estimatedNotice: String?

    /// - Parameter series: the daily points of `currency` (`NetWorthSeries.daily`), computed for `timeZone`.
    public init(
        currency: String, series: [NetWorthPoint], range: HistoryRange, now: Date, timeZone: TimeZone,
        locale: Locale = .current
    ) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.currency = currency
        self.range = range
        let start = range.start(now: now, calendar: calendar)
        let shown = start.map { start in series.filter { $0.date >= start } } ?? series
        points = shown
        func text(_ date: Date) -> String {
            date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone))
        }
        let today = calendar.startOfDay(for: now)
        let end = max(today, shown.last?.date ?? today)
        domain = min(start ?? shown.first?.date ?? end, end)...end
        if let start, let first = series.first, first.date > start {
            changeCaption = "since \(text(first.date))"
        } else {
            changeCaption = range.caption
        }
        estimatedNotice =
            shown.first?.isEstimated == true
            ? shown.first { !$0.isEstimated }.map {
                "Dashed until \(text($0.date)): an account first seen later counts at its first known balance."
            } : nil
    }

    /// Today's totals.
    public var latest: NetWorthPoint? { points.last }

    /// A line needs two days: under that the screen says the history starts today (issue #16).
    public var hasChart: Bool { points.count >= 2 }

    /// Net worth today minus net worth on the first day of the range; nil without two days to compare.
    public var change: Decimal? {
        guard hasChart, let first = points.first, let last = points.last else { return nil }
        return last.netWorth - first.netWorth
    }

    /// `change` as a share of the size of the starting net worth (so going from -1000 to -500 is +50 %); nil when
    /// it started at zero.
    public var changeFraction: Decimal? {
        guard let change, let first = points.first, first.netWorth != 0 else { return nil }
        return change / abs(first.netWorth)
    }
}

/// Amounts and percentages as the history screen writes them.
public enum HistoryFormat {
    /// An amount in its currency; the unknown currency is written as a plain number with two decimals.
    public static func amount(_ value: Decimal, currency: String, locale: Locale = .current) -> String {
        guard currency != NetWorthSeries.unknownCurrency else {
            return value.formatted(.number.precision(.fractionLength(2)).locale(locale))
        }
        return value.formatted(.currency(code: currency).locale(locale))
    }

    /// An amount that always carries its sign.
    public static func change(_ value: Decimal, currency: String, locale: Locale = .current) -> String {
        guard currency != NetWorthSeries.unknownCurrency else {
            return value.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always()).locale(locale))
        }
        return value.formatted(.currency(code: currency).sign(strategy: .always()).locale(locale))
    }

    /// A fraction as a percentage with one decimal (0.5 is "50.0%").
    public static func percent(_ fraction: Decimal, signed: Bool, locale: Locale = .current) -> String {
        let style = Decimal.FormatStyle.Percent.percent.precision(.fractionLength(1)).locale(locale)
        return fraction.formatted(signed ? style.sign(strategy: .always()) : style)
    }
}
