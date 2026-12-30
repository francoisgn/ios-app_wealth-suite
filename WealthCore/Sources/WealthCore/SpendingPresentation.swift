import Foundation

/// The period presets of the Spending screen (#38).
public enum SpendingPeriod: String, CaseIterable, Sendable, Identifiable {
    case currentMonth, previousMonth, threeMonths, sixMonths, year

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .currentMonth: "This month"
        case .previousMonth: "Last month"
        case .threeMonths: "3 months"
        case .sixMonths: "6 months"
        case .year: "1 year"
        }
    }

    /// The months it covers. The longer ones are complete months: they end with the last one, the month in progress is
    /// left out (`docs/DECISIONS.md` › spending.periods).
    public func scope(today: LocalDay) -> AnalysisScope.Period {
        switch self {
        case .currentMonth: .currentMonth
        case .previousMonth: Self.complete(1, today)
        case .threeMonths: Self.complete(3, today)
        case .sixMonths: Self.complete(6, today)
        case .year: Self.complete(12, today)
        }
    }

    /// The `count` months before the current one.
    private static func complete(_ count: Int, _ today: LocalDay) -> AnalysisScope.Period {
        let last = MonthKey(today).previous ?? MonthKey(today)
        var first = last
        for _ in 1..<max(count, 1) { first = first.previous ?? first }
        return .custom(from: first, through: last)
    }
}

/// The two tabs of the screen (`docs/DECISIONS.md` › budget.side).
public enum SpendingSide: String, CaseIterable, Sendable, Identifiable {
    case spending, income

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .spending: "Spending"
        case .income: "Income"
        }
    }
}

/// Which row: also what a tap on it opens.
public enum SpendingRowID: Hashable, Sendable {
    /// The transactions without a category.
    case uncategorised
    /// A top-level category, its children included.
    case category(String)
    /// A child category, by its whole path: a child's id alone may also be a row of its own.
    case child(String, of: String)
    /// The transactions put on a parent category itself, in none of its children.
    case direct(String)
}

/// What the Spending screen shows for one side and one period (#38). Texts included, no clock, no network.
public struct SpendingPresentation: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public let id: SpendingRowID
        public let title: String
        public let amountText: String
        /// Its part of the positive rows it is listed with, as the donut draws them: of the side, or of the parent for
        /// a sub-category. "Refund" when it is a net refund, which is no part of them; nil for a zero with nothing to
        /// be a part of.
        public let shareText: String?
        public let count: Int
        /// "3 transactions".
        public let countText: String
        /// `CategoryColor.slot` of the top-level category; nil for "Uncategorised" (neutral).
        public let colorSlot: Int?
    }

    /// A part of the donut.
    public struct Slice: Equatable, Sendable, Identifiable {
        public let id: SpendingRowID
        /// 0 to 1, of the positive rows together.
        public let fraction: Double
    }

    /// One month of the stacked bars.
    public struct Bar: Equatable, Sendable, Identifiable {
        public struct Segment: Equatable, Sendable, Identifiable {
            public let id: SpendingRowID
            public let title: String
            public let amountText: String
            public let colorSlot: Int?
            public let start: Double
            /// Below `start`, under zero, when the refunds of the month exceed its spending.
            public let end: Double
        }

        /// `YYYY-MM`.
        public let id: String
        /// "Oct".
        public let title: String
        /// "October 2026", for VoiceOver.
        public let fullTitle: String
        public let totalText: String
        /// In the order of the rows, the empty ones left out.
        public let segments: [Segment]
        /// The month in words, for VoiceOver: its total, then each category.
        public let summary: String
    }

    public let side: SpendingSide
    /// "December 2026", or "Oct 2026 – Dec 2026".
    public let periodText: String
    public let totalText: String
    /// Per month over the complete months (`docs/DECISIONS.md` › spending.average); nil on a one-month period and
    /// without any complete month.
    public let averageText: String?
    /// What the average is, or why there is none; nil on a one-month period.
    public let averageNote: String?
    /// Largest first; "Uncategorised" always there, at zero when everything has a category.
    public let rows: [Row]
    /// Rows with a positive amount: a net refund is listed, a donut cannot show it.
    public let slices: [Slice]
    /// Oldest first; empty when there is no transaction.
    public let bars: [Bar]
    /// Said instead of the chart and the list when the side has no transaction in the period.
    public let emptyText: String?
    /// Names the currencies left out, when their accounts moved in the period.
    public let currencyNote: String?
    /// Which transfers are left out, and which are not.
    public let transferNote: String
    /// How much of the figures is money moved to, or from, the user's own accounts left out; nil without any. It counts
    /// (`docs/DECISIONS.md` › balance.transfer-window), so it is said.
    public let movedNote: String?
    /// The chart in one sentence, for VoiceOver.
    public let chartSummary: String

    /// How far around the donut a point is, 0 to 1 clockwise from the top; nil in the hole or outside the ring.
    /// - Parameters: `x` and `y` from the centre, `y` pointing down.
    public static func donutPosition(x: Double, y: Double, radius: Double, hole: Double) -> Double? {
        let distance = (x * x + y * y).squareRoot()
        guard distance >= hole, distance <= radius else { return nil }
        let turn = atan2(x, -y) / (2 * .pi)
        return turn < 0 ? turn + 1 : turn
    }

    /// The slice at this distance around the donut, 0 to 1 from its top: what a tap on it means.
    public func slice(at position: Double) -> SpendingRowID? {
        guard position >= 0, position <= 1 else { return nil }
        var end = 0.0
        for slice in slices {
            end += slice.fraction
            if position < end { return slice.id }
        }
        return slices.last?.id
    }
}

/// What a row opens: its children, then its transactions, latest day first.
public struct SpendingDetail: Equatable, Sendable {
    public struct TransactionRow: Equatable, Sendable, Identifiable {
        public let id: Int
        public let wording: String
        /// Signed, as on the account.
        public let amountText: String
        public let isNegative: Bool
        public let isPending: Bool
        public let accountName: String?
        /// The category it is in, nil when uncategorised.
        public let categoryID: String?
        public let categoryTitle: String
        /// "To PEA, left out": the other leg is on an account of the user that is not counted; nil otherwise.
        public let movedText: String?
    }

    public struct Day: Equatable, Sendable, Identifiable {
        /// `YYYY-MM-DD`.
        public let id: String
        public let title: String
        public let rows: [TransactionRow]
    }

    public let title: String
    public let periodText: String
    public let amountText: String
    /// "46.7% of spending", "91.6% of Home", or "Refund".
    public let shareText: String?
    public let countText: String
    public let colorSlot: Int?
    /// Empty unless the category has sub-categories in use.
    public let children: [SpendingPresentation.Row]
    public let days: [Day]
}

/// The figures of one period and one currency, both sides: computed once, presented as often as needed.
public struct SpendingAnalysis: Sendable {
    /// The currency of the figures (`?` when the banks sent none): amounts are never converted nor mixed.
    public let currency: String
    /// The currencies of the accounts counted, the unknown one last.
    public let currencies: [String]
    let report: CategorySpendingReport
    private let book: CategoryBook
    private let accountNames: [Int: String]
    private let leftOut: [String]
    /// Whether enabled accounts are not counted.
    private let hasUncounted: Bool
    /// The accounts counted that moved money to, or got it from, an account left out: transaction id → that account.
    private let moved: [Int: Int]

    /// - Parameters:
    ///   - transactions: every transaction on the phone (`CategorySpending.report`).
    ///   - accounts: as the backend lists them.
    ///   - counted: the ids of those in the figures (nil: all), which cover the enabled ones of one currency.
    ///   - currency: the user's choice; nil, or one no account has any more, takes the currency with the most counted
    ///     transactions on the phone, whatever the period, so it does not change from one period to the next.
    public init(
        transactions: [BankTransaction], accounts: [Account], counted: Set<Int>? = nil, period: SpendingPeriod,
        book: CategoryBook, currency chosen: String? = nil, today: LocalDay
    ) {
        let enabled = accounts.filter { !$0.disabled }
        let inFigures = enabled.filter { counted?.contains($0.id) ?? true }
        let groups = Dictionary(grouping: inFigures, by: AccountsPresentation.currency)
        let books = groups.mapValues { accounts in
            let ledger = MonthlyBalance.Ledger(transactions: transactions, accounts: Set(accounts.map(\.id)))
            return (ledger: ledger, counted: ledger.counted)
        }
        currencies = NetWorthSeries.ordered(groups.keys)
        // Strictly more only: of equal currencies the first listed stays.
        var main = currencies.first
        for code in currencies {
            if let best = main, (books[code]?.counted.count ?? 0) > (books[best]?.counted.count ?? 0) { main = code }
        }
        let shown = chosen.flatMap { groups[$0] == nil ? nil : $0 } ?? main ?? NetWorthSeries.unknownCurrency
        currency = shown
        let months = period.scope(today: today).months(today: today)
        let ledger = books[shown]?.ledger ?? MonthlyBalance.Ledger(transactions: [], accounts: [])
        report = CategorySpending.report(
            ledger: ledger, counted: books[shown]?.counted ?? [], from: months.lowerBound, through: months.upperBound,
            book: book, today: today)
        leftOut = currencies.filter { code in
            code != shown && books[code]?.counted.contains { months.contains($0.month) } == true
        }
        hasUncounted = inFigures.count < enabled.count
        // The same pairing over the accounts left out too tells which counted transactions went to one of them.
        let uncounted = Set(
            enabled.filter { counted?.contains($0.id) == false && AccountsPresentation.currency($0) == shown }
                .map(\.id))
        if uncounted.isEmpty {
            moved = [:]
        } else {
            let own = Set((groups[shown] ?? []).map(\.id))
            let wide = MonthlyBalance.Ledger(transactions: transactions, accounts: own.union(uncounted))
            moved = Dictionary(
                (books[shown]?.counted ?? []).compactMap { entry in
                    wide.otherAccounts[entry.transaction.id].flatMap {
                        uncounted.contains($0) ? (entry.transaction.id, $0) : nil
                    }
                }, uniquingKeysWith: { $1 })
        }
        self.book = book
        accountNames = Dictionary(accounts.map { ($0.id, AccountsPresentation.name($0)) }, uniquingKeysWith: { $1 })
    }

    /// As the net worth history names it.
    public static func currencyName(_ code: String) -> String {
        code == NetWorthSeries.unknownCurrency ? "Unknown currency" : code
    }

    public func presentation(side: SpendingSide, locale: Locale) -> SpendingPresentation {
        let figures = figures(side)
        let rows = figures.lines.map { row($0, path: Path($0), side: side, locale: locale) }
        // Always listed, last and at zero when everything has a category; never drawn.
        let hasNone = !figures.isEmpty && !figures.lines.contains { $0.category == nil }
        let nothing = hasNone ? [emptyUncategorised(in: figures, locale: locale)] : []
        let isLong = report.months.count > 1
        let total = SummaryPresentation.format(figures.total, currency, locale)
        let period = periodText(locale)
        return SpendingPresentation(
            side: side, periodText: period, totalText: total,
            averageText: isLong
                ? figures.averagePerMonth.map { SummaryPresentation.format($0, currency, locale) } : nil,
            averageNote: !isLong
                ? nil
                : figures.averagePerMonth == nil
                    ? "No complete month in this period yet." : "Average per month, complete months only",
            rows: rows + nothing,
            slices: zip(rows, figures.lines).compactMap { row, line in
                guard line.amount > 0, let share = line.share else { return nil }
                return .init(id: row.id, fraction: Self.double(share / 100))
            },
            bars: figures.isEmpty ? [] : bars(figures, rows: rows, locale: locale),
            emptyText: figures.isEmpty ? "No \(side.title.lowercased()) in this period." : nil,
            currencyNote: currencyNote, transferNote: transferNote(side),
            movedNote: movedNote(side, figures, locale: locale),
            chartSummary: "\(side.title), \(period), \(total): "
                + zip(rows, figures.lines).map { row, line in
                    line.amount < 0
                        ? "\(row.title) \(Self.refund(side).lowercased()) \(row.amountText)"
                        : "\(row.title) \(row.shareText ?? row.amountText)"
                }.joined(separator: ", "))
    }

    /// What a row opens; nil when nothing is left behind it (its last transaction went to another category).
    public func detail(_ id: SpendingRowID, side: SpendingSide, locale: Locale) -> SpendingDetail? {
        guard let (line, path) = line(id, in: figures(side)) else { return nil }
        let row = row(line, path: path, side: side, locale: locale)
        let whole = path.parent.map { book.categories[$0]?.label ?? "" } ?? side.title.lowercased()
        let byDay = Dictionary(grouping: line.transactions) { $0.date.flatMap(LocalDay.init(iso:)) }
        // the engine counts dated transactions only
        let days = byDay.keys.compactMap { $0 }.sorted(by: >).map { day in
            SpendingDetail.Day(
                id: day.description, title: AccountTransactionsPresentation.title(day, locale),
                rows: transactionRows(byDay[day] ?? [], locale: locale))
        }
        return SpendingDetail(
            title: row.title, periodText: periodText(locale), amountText: row.amountText,
            shareText: line.share == nil ? row.shareText : row.shareText.map { "\($0) of \(whole)" },
            countText: row.countText, colorSlot: row.colorSlot,
            children: line.children.map {
                self.row($0, path: Path($0, under: line.category), side: side, locale: locale)
            }, days: days)
    }

    // MARK: -

    private func figures(_ side: SpendingSide) -> CategorySpendingReport.Side {
        side == .spending ? report.spending : report.income
    }

    /// Where a line sits: a row of the side, or one of a parent's.
    private struct Path {
        let id: SpendingRowID
        /// The top-level category it is listed under; nil for a row of the side.
        let parent: String?
        /// The category that gives its colour.
        let top: String?

        init(_ line: CategoryLine) {
            id = line.category.map(SpendingRowID.category) ?? .uncategorised
            parent = nil
            top = line.category
        }

        init(_ child: CategoryLine, under parent: String?) {
            let parent = parent ?? ""
            let category = child.category ?? parent
            id = category == parent ? .direct(parent) : .child(category, of: parent)
            self.parent = parent
            top = parent
        }
    }

    private func line(_ id: SpendingRowID, in side: CategorySpendingReport.Side) -> (CategoryLine, Path)? {
        func top(_ category: String?) -> CategoryLine? { side.lines.first { $0.category == category } }
        func child(_ category: String, of parent: String) -> (CategoryLine, Path)? {
            top(parent)?.children.first { $0.category == category }.map { ($0, Path($0, under: parent)) }
        }
        switch id {
        case .uncategorised: return top(nil).map { ($0, Path($0)) }
        case .category(let category): return top(category).map { ($0, Path($0)) }
        case .child(let category, let parent): return child(category, of: parent)
        case .direct(let parent): return child(parent, of: parent)
        }
    }

    private func row(
        _ line: CategoryLine, path: Path, side: SpendingSide, locale: Locale
    ) -> SpendingPresentation.Row {
        let name = line.category.flatMap { book.categories[$0]?.label }
        let title: String
        if case .direct = path.id { title = "Directly in \(name ?? "")" } else { title = name ?? Self.uncategorised }
        return SpendingPresentation.Row(
            id: path.id, title: title, amountText: SummaryPresentation.format(line.amount, currency, locale),
            shareText: line.share.map { PortfolioFormat(locale: locale).share(Self.double($0 / 100)) }
                ?? (line.amount < 0 ? Self.refund(side) : nil),
            count: line.count, countText: line.count == 1 ? "1 transaction" : "\(line.count) transactions",
            colorSlot: path.top.map(CategoryColor.slot))
    }

    private func emptyUncategorised(
        in side: CategorySpendingReport.Side, locale: Locale
    ) -> SpendingPresentation.Row {
        let hasParts = side.lines.contains { $0.amount > 0 }
        return SpendingPresentation.Row(
            id: .uncategorised, title: Self.uncategorised, amountText: SummaryPresentation.format(0, currency, locale),
            shareText: hasParts ? PortfolioFormat(locale: locale).share(0) : nil, count: 0,
            countText: "0 transactions", colorSlot: nil)
    }

    /// What a row is when more came back than went out, or the reverse for an income.
    private static func refund(_ side: SpendingSide) -> String { side == .spending ? "Refund" : "Paid back" }

    private var currencyNote: String? {
        guard !leftOut.isEmpty else { return nil }
        let names = leftOut.map {
            $0 == NetWorthSeries.unknownCurrency ? "accounts without a known currency" : "accounts in \($0)"
        }
        return "Not counted here: \(names.joined(separator: ", "))."
    }

    /// Both legs must be in the figures for a transfer to leave them (`balance.transfer-window`).
    private func transferNote(_ side: SpendingSide) -> String {
        let rule = "Transfers between the accounts counted here are left out."
        var others: [String] = []
        if hasUncounted { others.append("left out") }
        if currencies.count > 1 { others.append("in another currency") }
        guard !others.isEmpty else { return rule }
        let which = "an account \(others.joined(separator: " or "))"
        return side == .spending
            ? rule + " One to \(which) counts as spending." : rule + " One from \(which) counts as income."
    }

    private func movedNote(
        _ side: SpendingSide, _ figures: CategorySpendingReport.Side, locale: Locale
    ) -> String? {
        let values = figures.lines.flatMap(\.transactions).filter { moved[$0.id] != nil }.compactMap(\.value)
            .filter { side == .spending ? $0 < 0 : $0 > 0 }
        guard !values.isEmpty else { return nil }
        let amount = SummaryPresentation.format(abs(values.reduce(0, +)), currency, locale)
        let count = values.count == 1 ? "1 transfer" : "\(values.count) transfers"
        return side == .spending
            ? "Includes \(amount) moved to your accounts left out (\(count))."
            : "Includes \(amount) from your accounts left out (\(count))."
    }

    private static let uncategorised = "Uncategorised"

    private func transactionRows(_ transactions: [BankTransaction], locale: Locale) -> [SpendingDetail.TransactionRow] {
        let accounts = Dictionary(transactions.map { ($0.id, $0.idAccount) }, uniquingKeysWith: { $1 })
        return AccountTransactionsPresentation.rows(transactions, currency, locale).map { row in
            let category = book.category(of: row.id)
            return SpendingDetail.TransactionRow(
                id: row.id, wording: row.wording, amountText: row.amountText, isNegative: row.isNegative,
                isPending: row.isPending, accountName: accounts[row.id].flatMap { $0 }.flatMap { accountNames[$0] },
                categoryID: category?.id, categoryTitle: category?.label ?? Self.uncategorised,
                movedText: moved[row.id].map {
                    "\(row.isNegative ? "To" : "From") \(accountNames[$0] ?? "Account \($0)"), left out"
                })
        }
    }

    private func bars(
        _ side: CategorySpendingReport.Side, rows: [SpendingPresentation.Row], locale: Locale
    ) -> [SpendingPresentation.Bar] {
        report.months.enumerated().map { index, month in
            // what is spent stacks up from zero, a net refund stacks down from it
            var top = 0.0
            var bottom = 0.0
            let segments = zip(side.lines, rows).compactMap { line, row -> SpendingPresentation.Bar.Segment? in
                let amount = Self.double(line.monthly[index])
                guard amount != 0 else { return nil }
                let start = amount > 0 ? top : bottom
                if amount > 0 { top += amount } else { bottom += amount }
                return .init(
                    id: row.id, title: row.title,
                    amountText: SummaryPresentation.format(line.monthly[index], currency, locale),
                    colorSlot: row.colorSlot, start: start, end: start + amount)
            }
            let total = SummaryPresentation.format(side.monthly[index], currency, locale)
            return SpendingPresentation.Bar(
                id: month.description, title: Self.text(month, .abbreviated, year: false, locale),
                fullTitle: Self.text(month, .wide, year: true, locale),
                totalText: total, segments: segments,
                summary: segments.isEmpty
                    ? "Nothing"
                    : "\(total): " + segments.map { "\($0.title) \($0.amountText)" }.joined(separator: ", "))
        }
    }

    private func periodText(_ locale: Locale) -> String {
        guard let first = report.months.first, let last = report.months.last else { return "" }
        if first == last { return Self.text(first, .wide, year: true, locale) }
        return Self.text(first, .abbreviated, year: true, locale) + " – "
            + Self.text(last, .abbreviated, year: true, locale)
    }

    /// The month in words, drawn mid-month at noon UTC so no time zone moves it.
    private static func text(
        _ month: MonthKey, _ width: Date.FormatStyle.Symbol.Month, year: Bool, _ locale: Locale
    ) -> String {
        guard let day = LocalDay(year: month.year, month: month.month, day: 15) else { return month.description }
        return Date(timeIntervalSince1970: Double(day.daysSince1970) * 86_400 + 43_200)
            .formatted(monthStyle(width, year: year, locale))
    }

    static func monthStyle(
        _ width: Date.FormatStyle.Symbol.Month, year: Bool, _ locale: Locale
    ) -> Date.FormatStyle {
        // The months are Gregorian ones, as the bank's dates are, on a phone set to another calendar too.
        let style = Date.FormatStyle(
            locale: locale, calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(secondsFromGMT: 0) ?? .gmt
        ).month(width)
        return year ? style.year() : style
    }

    private static func double(_ value: Decimal) -> Double { NSDecimalNumber(decimal: value).doubleValue }
}
