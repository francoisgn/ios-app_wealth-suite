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

    /// The months it covers; the longer ones end with the month in progress (`AnalysisScope.Period.lastMonths`).
    public func scope(today: LocalDay) -> AnalysisScope.Period {
        switch self {
        case .currentMonth: return .currentMonth
        case .previousMonth:
            let month = MonthKey(today).previous ?? MonthKey(today)
            return .custom(from: month, through: month)
        case .threeMonths: return .lastMonths(3)
        case .sixMonths: return .lastMonths(6)
        case .year: return .lastMonths(12)
        }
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
    /// A category, its children included.
    case category(String)
    /// The transactions put on a parent category itself, in none of its children.
    case direct(String)
}

/// What the Spending screen shows for one side and one period (#38). Texts included, no clock, no network.
public struct SpendingPresentation: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public let id: SpendingRowID
        public let title: String
        public let amountText: String
        /// Of the side's total; nil when that total is not positive.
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
    /// Largest first, "Uncategorised" included.
    public let rows: [Row]
    /// Rows with a positive amount: a net refund is listed, a donut cannot show it.
    public let slices: [Slice]
    /// Oldest first; empty when there is no transaction.
    public let bars: [Bar]
    /// Said instead of the chart and the list when the side has no transaction in the period.
    public let emptyText: String?
    /// Names the currencies left out, when their accounts moved in the period.
    public let currencyNote: String?
    /// The chart in one sentence, for VoiceOver.
    public let chartSummary: String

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
    public let shareText: String?
    public let countText: String
    public let colorSlot: Int?
    /// Empty unless the category has sub-categories in use.
    public let children: [SpendingPresentation.Row]
    public let days: [Day]
}

/// The figures of one period, both sides: computed once, presented as often as needed.
public struct SpendingAnalysis: Sendable {
    /// The currency of the figures (`?` when the banks sent none): amounts are never converted nor mixed.
    public let currency: String
    let report: CategorySpendingReport
    private let book: CategoryBook
    private let accountNames: [Int: String]
    private let leftOut: [String]

    /// - Parameters:
    ///   - transactions: every transaction on the phone (`CategorySpending.report`).
    ///   - accounts: as the backend lists them. The figures cover the enabled ones in the currency most of them have.
    public init(
        transactions: [BankTransaction], accounts: [Account], period: SpendingPeriod, book: CategoryBook,
        today: LocalDay
    ) {
        let byCurrency = Dictionary(grouping: accounts.filter { !$0.disabled }) {
            $0.currency ?? SummaryPresentation.Total.unknownCurrency
        }
        // the most accounts first, a known currency before an unknown one, then by name: a stable choice
        let ranked = byCurrency.sorted { a, b in
            let unknown = SummaryPresentation.Total.unknownCurrency
            if (a.key == unknown) != (b.key == unknown) { return b.key == unknown }
            return a.value.count != b.value.count ? a.value.count > b.value.count : a.key < b.key
        }
        currency = ranked.first?.key ?? SummaryPresentation.Total.unknownCurrency
        let scope = AnalysisScope(period: period.scope(today: today))
        let resolved = scope.resolved(accounts: ranked.first?.value ?? [], today: today)
        report = CategorySpending.report(transactions: transactions, scope: resolved, book: book, today: today)
        leftOut = ranked.dropFirst().filter { _, accounts in
            !scope.resolved(accounts: accounts, today: today).transactions(transactions).isEmpty
        }.map(\.key).sorted()
        self.book = book
        accountNames = Dictionary(
            accounts.compactMap { account in account.name.map { (account.id, $0) } }, uniquingKeysWith: { $1 })
    }

    public func presentation(side: SpendingSide, locale: Locale) -> SpendingPresentation {
        let figures = figures(side)
        let rows = figures.lines.map { row($0, id: Self.id($0), locale: locale) }
        let positive = zip(rows, figures.lines).filter { $0.1.amount > 0 }
        let drawn = positive.reduce(Decimal(0)) { $0 + $1.1.amount }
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
            rows: rows,
            slices: positive.map { .init(id: $0.0.id, fraction: Self.double($0.1.amount / drawn)) },
            bars: figures.isEmpty ? [] : bars(figures, locale: locale),
            emptyText: figures.isEmpty ? "No \(side.title.lowercased()) in this period." : nil,
            currencyNote: leftOut.isEmpty
                ? nil : "Accounts in another currency are not counted: \(leftOut.joined(separator: ", ")).",
            chartSummary: "\(side.title), \(period), \(total): "
                + rows.map { "\($0.title) \($0.shareText ?? $0.amountText)" }.joined(separator: ", "))
    }

    /// What a row opens; nil when nothing is left behind it (its last transaction went to another category).
    public func detail(_ id: SpendingRowID, side: SpendingSide, locale: Locale) -> SpendingDetail? {
        guard let line = line(id, in: figures(side)) else { return nil }
        let row = row(line, id: id, locale: locale)
        let byDay = Dictionary(grouping: line.transactions) { $0.date.flatMap(LocalDay.init(iso:)) }
        // the engine counts dated transactions only
        let days = byDay.keys.compactMap { $0 }.sorted(by: >).map { day in
            SpendingDetail.Day(
                id: day.description, title: AccountTransactionsPresentation.title(day, locale),
                rows: transactionRows(byDay[day] ?? [], locale: locale))
        }
        return SpendingDetail(
            title: row.title, periodText: periodText(locale), amountText: row.amountText, shareText: row.shareText,
            countText: row.countText, colorSlot: row.colorSlot,
            children: line.children.map { child in
                let isDirect = child.category == line.category
                return self.row(
                    child, id: isDirect ? .direct(child.category ?? "") : Self.id(child), locale: locale)
            }, days: days)
    }

    // MARK: -

    private func figures(_ side: SpendingSide) -> CategorySpendingReport.Side {
        side == .spending ? report.spending : report.income
    }

    private static func id(_ line: CategoryLine) -> SpendingRowID {
        line.category.map(SpendingRowID.category) ?? .uncategorised
    }

    private func line(_ id: SpendingRowID, in side: CategorySpendingReport.Side) -> CategoryLine? {
        switch id {
        case .uncategorised: return side.lines.first { $0.category == nil }
        case .category(let category):
            return side.lines.first { $0.category == category }
                ?? side.lines.lazy.flatMap(\.children).first { $0.category == category }
        case .direct(let parent):
            return side.lines.first { $0.category == parent }?.children.first { $0.category == parent }
        }
    }

    private func row(_ line: CategoryLine, id: SpendingRowID, locale: Locale) -> SpendingPresentation.Row {
        let name = line.category.flatMap { book.categories[$0]?.label }
        let title: String
        if case .direct = id { title = "Directly in \(name ?? "")" } else { title = name ?? Self.uncategorised }
        return SpendingPresentation.Row(
            id: id, title: title, amountText: SummaryPresentation.format(line.amount, currency, locale),
            shareText: line.share.map { PortfolioFormat(locale: locale).share(Self.double($0 / 100)) },
            count: line.count, countText: line.count == 1 ? "1 transaction" : "\(line.count) transactions",
            colorSlot: line.category.flatMap { book.topLevel(of: $0) }.map { CategoryColor.slot(of: $0.id) })
    }

    private static let uncategorised = "Uncategorised"

    private func transactionRows(_ transactions: [BankTransaction], locale: Locale) -> [SpendingDetail.TransactionRow] {
        let accounts = Dictionary(transactions.map { ($0.id, $0.idAccount) }, uniquingKeysWith: { $1 })
        return AccountTransactionsPresentation.rows(transactions, currency, locale).map { row in
            let category = book.category(of: row.id)
            return SpendingDetail.TransactionRow(
                id: row.id, wording: row.wording, amountText: row.amountText, isNegative: row.isNegative,
                isPending: row.isPending, accountName: accounts[row.id].flatMap { $0 }.flatMap { accountNames[$0] },
                categoryID: category?.id, categoryTitle: category?.label ?? Self.uncategorised)
        }
    }

    private func bars(_ side: CategorySpendingReport.Side, locale: Locale) -> [SpendingPresentation.Bar] {
        report.months.enumerated().map { index, month in
            // what is spent stacks up from zero, a net refund stacks down from it
            var top = 0.0
            var bottom = 0.0
            let segments = side.lines.compactMap { line -> SpendingPresentation.Bar.Segment? in
                let amount = Self.double(line.monthly[index])
                guard amount != 0 else { return nil }
                let start = amount > 0 ? top : bottom
                if amount > 0 { top += amount } else { bottom += amount }
                return .init(id: Self.id(line), start: start, end: start + amount)
            }
            return SpendingPresentation.Bar(
                id: month.description, title: Self.text(month, .abbreviated, year: false, locale),
                fullTitle: Self.text(month, .wide, year: true, locale),
                totalText: SummaryPresentation.format(side.monthly[index], currency, locale), segments: segments)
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
        var style = Date.FormatStyle(locale: locale, timeZone: TimeZone(secondsFromGMT: 0) ?? .gmt).month(width)
        if year { style = style.year() }
        return Date(timeIntervalSince1970: Double(day.daysSince1970) * 86_400 + 43_200).formatted(style)
    }

    private static func double(_ value: Decimal) -> Double { NSDecimalNumber(decimal: value).doubleValue }
}
