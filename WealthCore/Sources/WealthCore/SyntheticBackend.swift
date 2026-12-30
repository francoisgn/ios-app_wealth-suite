import Foundation

/// A synthetic household served in the backend's JSON shapes (#53), for building, testing and screenshotting the
/// screens without bank data or the host. Invented values only: no real person, bank, employer, IBAN or product code.
///
/// Deterministic: the same `today`, `months` and `seed` give the same bytes. Answers the `GET` routes the backend
/// serves (`/api/summary`, `/api/accounts`, `/api/transactions`, `/api/investments`, `/api/balances/history`) with
/// the backend's defaults, limits and 400 messages (ios-app_wealth-suite_backend `server.py`, `store.py`), and the
/// user's own data (`GET /api/user-data` and its `/history`, `POST /api/edits`: `SyntheticUserData`), empty at first. The edits applied
/// are kept as long as the value lives and shared by its copies; everything else never changes.
public struct SyntheticBackend: Sendable {
    public struct Reply: Equatable, Sendable {
        public let status: Int
        public let body: Data
    }

    /// Transactions, latest first (the backend's order: date, then id, descending).
    let transactions: [BankTransaction]
    /// Ids of the legs of the internal transfers between the household's accounts.
    let internalTransferIDs: Set<Int>
    let accountIDs: [Int]

    private let accounts: [AccountRow]
    private let history: [HistoryRow]
    private let investments: [InvestmentRow]
    private let summary: SummaryBody
    private let userData: SyntheticUserData

    /// - Parameters:
    ///   - today: the last day of data; the generated period starts on the first day of the month `months` earlier.
    ///   - connectionNeedingAttention: the broker connection reports `SCARequired`.
    ///   - untypedCredits: two more credits whose type the bank does not give (#143).
    public init(
        today: LocalDay, months: Int = 24, seed: UInt64 = 1, connectionNeedingAttention: Bool = false,
        untypedCredits: Bool = false
    ) {
        let household = Household.accounts + (untypedCredits ? Household.untypedCredits : [])
        var generator = Generator(household: household, today: today, months: months, seed: seed)
        generator.run()
        transactions = generator.transactions.sorted { ($0.date!, $0.id) > ($1.date!, $1.id) }
        internalTransferIDs = generator.transferIDs
        accountIDs = household.map(\.id)
        userData = SyntheticUserData(
            accountTypes: Dictionary(uniqueKeysWithValues: household.map { ($0.id, $0.type) }),
            transactions: Set(transactions.map(\.id)))
        let stamp = "\(today) 00:00:00"
        accounts = household.map { spec in
            AccountRow(
                id: spec.id, idConnection: spec.connection, name: spec.name, type: spec.type,
                balance: Self.money(generator.balance[spec.id]!), currency: "EUR", iban: spec.iban, disabled: false,
                lastUpdate: stamp, connector: Household.connectors[spec.connection], loanType: spec.loanType,
                borrowed: spec.borrowedCents.map(Self.money))
        }
        .sorted { ($0.type, $0.name) < ($1.type, $1.name) }  // store.py: ORDER BY a.type, a.name
        history = generator.history
        investments = Self.positions(generator.balance)
        let total = generator.balance.values.reduce(0, +)
        summary = SummaryBody(
            netWorth: ["EUR": Self.money(total)], accounts: accounts.count, lastWebhookAt: "\(today)T00:00:00+00:00",
            connections: Household.connectors.keys.sorted().map { id in
                ConnectionRow(
                    id: id, connector: Household.connectors[id]!,
                    state: connectionNeedingAttention && id == 2 ? "SCARequired" : nil, error: nil, lastUpdate: stamp)
            })
    }

    /// The backend's answer to a request of `APIClient`: `POST /api/edits`, and the `GET` routes.
    public func reply(to request: URLRequestSpec) -> HTTPReply {
        let path = request.url.path
        let reply: Reply
        if path == "/api/edits" {
            reply = request.method == "POST" ? userData.apply(request.body ?? Data()) : Reply(status: 405, body: Data())
        } else {
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
            reply = self.reply(path: path, query: query)
        }
        return HTTPReply(status: reply.status, body: reply.body)
    }

    /// The backend's answer to `GET path?query`; 404 for a route it does not serve.
    public func reply(path: String, query: [String: String]) -> Reply {
        switch path {
        case "/api/summary": return Self.ok(summary)
        case "/api/accounts": return Self.ok(["accounts": accounts])
        case "/api/investments": return Self.ok(["investments": investments])
        case "/api/transactions": return transactionsReply(query)
        case "/api/balances/history": return historyReply(query)
        case "/api/transactions/feed": return feedReply(query)
        case "/api/user-data": return userDataReply(query, userData.page)
        case "/api/user-data/history": return userDataReply(query, userData.historyPage)
        default: return Reply(status: 404, body: Data())
        }
    }

    // MARK: - Routes

    private func transactionsReply(_ query: [String: String]) -> Reply {
        // server.py: limit = min(max(int(limit or 200), 1), 1000); account int; since YYYY-MM-DD
        guard let limit = Self.pythonInt(query["limit"] ?? "200"),
            query["account"].map({ Self.pythonInt($0) != nil }) ?? true
        else { return Self.error("limit and account must be integers") }
        let since = query["since"].flatMap { $0.isEmpty ? nil : $0 }  // `if since and …`: empty means none
        if let since, !Self.isDay(since) { return Self.error("since must be YYYY-MM-DD") }
        let account = query["account"].flatMap { Self.pythonInt($0) }
        let rows = transactions.lazy
            .filter { since == nil || $0.date! >= since! }
            .filter { account == nil || $0.idAccount == account }
            .prefix(min(max(limit, 1), 1000))
            .map {
                TransactionRow(
                    id: $0.id, idAccount: $0.idAccount!, date: $0.date!, value: $0.value!, wording: $0.wording!)
            }
        return Self.ok(["transactions": Array(rows)])
    }

    private func historyReply(_ query: [String: String]) -> Reply {
        // server.py `_cursor`: after [0-9]{1,18}, limit [0-9]{1,4} in 1...5000, defaults 0 and 1000
        let afterText = query["after"] ?? "0"
        let limitText = query["limit"] ?? "1000"
        guard Self.digits(afterText, 1...18), Self.digits(limitText, 1...4), let after = Int(afterText),
            let limit = Int(limitText), (1...5000).contains(limit)
        else { return Self.error("after must be 0 or more, limit 1 to 5000") }
        let got = history.filter { $0.seq > after }.prefix(limit + 1)
        let rows = Array(got.prefix(limit))
        return Self.ok(
            HistoryBody(rows: rows, next: rows.last?.seq ?? after, more: got.count > limit, latest: history.count))
    }

    /// Every transaction once, oldest first (`seq` 1…n): a backend whose transactions never changed after insert.
    private func feedReply(_ query: [String: String]) -> Reply {
        let afterText = query["after"] ?? "0"
        let limitText = query["limit"] ?? "1000"
        guard Self.digits(afterText, 1...18), Self.digits(limitText, 1...4), let after = Int(afterText),
            let limit = Int(limitText), (1...5000).contains(limit)
        else { return Self.error("after must be 0 or more, limit 1 to 5000") }
        let all = transactions.reversed().enumerated().map { index, t in
            FeedRow(
                seq: index + 1, id: t.id, idAccount: t.idAccount!, date: t.date!, value: t.value!, wording: t.wording!,
                deleted: false)
        }
        let got = all.filter { $0.seq > after }.prefix(limit + 1)
        let rows = Array(got.prefix(limit))
        return Self.ok(FeedBody(rows: rows, next: rows.last?.seq ?? after, more: got.count > limit, latest: all.count))
    }

    private func userDataReply(_ query: [String: String], _ page: (_ after: Int, _ limit: Int) -> Reply) -> Reply {
        let afterText = query["after"] ?? "0"
        let limitText = query["limit"] ?? "1000"
        guard Self.digits(afterText, 1...18), Self.digits(limitText, 1...4), let after = Int(afterText),
            let limit = Int(limitText), (1...5000).contains(limit)
        else { return Self.error("after must be 0 or more, limit 1 to 5000") }
        return page(after, limit)
    }

    // MARK: - JSON

    static func ok(_ value: some Encodable) -> Reply {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // swift-format-ignore: NeverUseForceTry (plain value types, always encodable)
        return Reply(status: 200, body: try! encoder.encode(value))
    }

    static func error(_ message: String, status: Int = 400) -> Reply {
        Reply(status: status, body: ok(["error": message]).body)
    }

    /// Python's `int()` on a query value: surrounding whitespace allowed, a sign, ASCII digits, any size (clamped to
    /// the Int range here, which the callers clamp further).
    private static func pythonInt(_ text: String) -> Int? {
        var body = Substring(text.trimmingCharacters(in: .whitespaces))
        var negative = false
        if let sign = body.first, sign == "+" || sign == "-" {
            negative = sign == "-"
            body = body.dropFirst()
        }
        guard !body.isEmpty, body.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        guard let value = Int(body) else { return negative ? Int.min : Int.max }
        return negative ? -value : value
    }

    private static func isDay(_ text: String) -> Bool {
        let b = Array(text.utf8)
        return b.count == 10 && b[4] == 45 && b[7] == 45
            && b.enumerated().allSatisfy { [4, 7].contains($0.offset) || (48...57).contains($0.element) }
    }

    private static func digits(_ text: String, _ length: ClosedRange<Int>) -> Bool {
        length.contains(text.utf8.count) && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func money(_ cents: Int) -> Decimal {
        Decimal(cents) / 100
    }

    /// Splits each investment account's balance into positions whose valuations add up to it exactly.
    private static func positions(_ balance: [Int: Int]) -> [InvestmentRow] {
        var rows: [InvestmentRow] = []
        var id = 1
        for (account, lines) in Household.positions {
            let total = balance[account]!
            var left = total
            for (index, line) in lines.enumerated() {
                let cents = index == lines.count - 1 ? left : total * line.percent / 100
                left -= cents
                let unit = line.unitCents
                let quantity = Decimal(cents) / Decimal(unit)
                rows.append(
                    InvestmentRow(
                        id: id, idAccount: account, label: line.label, code: line.code,
                        quantity: Self.rounded(quantity, 4), unitvalue: money(unit), valuation: money(cents),
                        diff: money(cents / 12)))
                id += 1
            }
        }
        return rows.sorted { $0.valuation > $1.valuation }
    }

    private static func rounded(_ value: Decimal, _ scale: Int) -> Decimal {
        var input = value
        var output = Decimal()
        NSDecimalRound(&output, &input, scale, .plain)
        return output
    }
}

// MARK: - The household

private enum Household {
    struct Spec {
        let id: Int
        let connection: Int
        let name: String
        let type: String
        let iban: String?
        let startCents: Int
        /// `loan.type` of a loan account, as the backend passes the Powens Loan object on (#132).
        var loanType: String? = nil
        /// `loan.total_amount`, the capital borrowed (#144).
        var borrowedCents: Int? = nil
    }

    struct Line {
        let label: String
        let code: String
        let percent: Int
        let unitCents: Int
    }

    static let connectors = [1: "Banque Exemple", 2: "Courtier Test", 3: "Epargne Salariale Test"]

    static let current = 101
    static let joint = 102
    static let livretA = 103
    static let ldds = 104
    static let pea = 105
    static let lifeInsurance = 106
    static let employeeSavings = 107
    static let mortgage = 108

    static let accounts = [
        Spec(
            id: current, connection: 1, name: "Compte courant", type: "checking", iban: "FR7600000000000000000000101",
            startCents: 800_000),
        Spec(
            id: joint, connection: 1, name: "Compte joint", type: "checking", iban: "FR7600000000000000000000102",
            startCents: 250_000),
        Spec(id: livretA, connection: 1, name: "Livret A", type: "livret_a", iban: nil, startCents: 1_200_000),
        Spec(id: ldds, connection: 1, name: "LDDS", type: "ldds", iban: nil, startCents: 600_000),
        Spec(id: pea, connection: 2, name: "PEA", type: "pea", iban: nil, startCents: 2_500_000),
        Spec(
            id: lifeInsurance, connection: 2, name: "Assurance vie", type: "lifeinsurance", iban: nil,
            startCents: 3_800_000),
        Spec(
            id: employeeSavings, connection: 3, name: "Plan d'epargne entreprise", type: "pee", iban: nil,
            startCents: 900_000),
        Spec(
            id: mortgage, connection: 1, name: "Pret immobilier", type: "loan", iban: nil, startCents: -18_500_000,
            loanType: "mortgage", borrowedCents: 22_000_000),
    ]

    /// No loan type, and the generic one: a deducted credit that could be a mortgage.
    static let untypedCredits = [
        Spec(id: 109, connection: 1, name: "Pret travaux", type: "loan", iban: nil, startCents: -1_200_000),
        Spec(
            id: 110, connection: 1, name: "Pret auto", type: "loan", iban: nil, startCents: -850_000, loanType: "loan"),
    ]

    /// Codes are invented (`XX` prefix): they match no real product.
    static let positions: [(Int, [Line])] = [
        (
            pea,
            [
                Line(label: "Fonds actions monde exemple", code: "XX0000000001", percent: 60, unitCents: 31_250),
                Line(label: "Fonds actions europe exemple", code: "XX0000000002", percent: 30, unitCents: 2_480),
                Line(label: "Liquidites", code: "XX0000000003", percent: 10, unitCents: 100),
            ]
        ),
        (
            lifeInsurance,
            [
                Line(label: "Fonds en euros exemple", code: "XX0000000004", percent: 55, unitCents: 100),
                Line(label: "SCPI exemple", code: "XX0000000005", percent: 20, unitCents: 20_400),
                Line(label: "Fonds obligations exemple", code: "XX0000000006", percent: 25, unitCents: 11_075),
            ]
        ),
        (
            employeeSavings,
            [Line(label: "Fonds actions entreprise exemple", code: "XX0000000007", percent: 100, unitCents: 4_210)]
        ),
    ]
}

// MARK: - Generation

/// SplitMix64: small, fast and the same on every platform.
private struct SplitMix64 {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in `range`.
    mutating func int(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.upperBound - range.lowerBound + 1))
    }
}

private struct Generator {
    let household: [Household.Spec]
    let today: LocalDay
    let start: LocalDay
    var random: SplitMix64
    var balance: [Int: Int] = [:]
    var transactions: [BankTransaction] = []
    var transferIDs: Set<Int> = []
    var history: [HistoryRow] = []
    private var nextID = 1
    private var lastRecorded: [Int: Int] = [:]

    init(household: [Household.Spec], today: LocalDay, months: Int, seed: UInt64) {
        self.household = household
        self.today = today
        let back = today.adding(months: -max(months, 0))
        start = LocalDay(year: back.year, month: back.month, day: 1)!
        random = SplitMix64(state: seed)
        for spec in household { balance[spec.id] = spec.startCents }
    }

    mutating func run() {
        var day = start
        while day <= today {
            spend(on: day)
            record(day)
            day = day.adding(days: 1)
        }
    }

    private mutating func spend(on day: LocalDay) {
        let isMonthEnd = day.adding(days: 1).day == 1
        // market moves and loan principal: balances only, no transaction (as Powens reports them)
        if day.day == 1 {
            for account in [Household.pea, Household.lifeInsurance, Household.employeeSavings] {
                let basisPoints = random.int(-250...350)
                balance[account]! += balance[account]! * basisPoints / 10_000
            }
        }
        if day.day == 5 { balance[Household.mortgage]! += 61_500 + random.int(0...900) }

        // the household's month
        switch day.day {
        case 1:
            transfer(from: Household.current, to: Household.joint, cents: 150_000, day, wording: "VIR COMPTE JOINT")
        case 2:
            post(Household.joint, day, cents: 130_000, "VIR PARTENAIRE PARTICIPATION")
            transfer(
                from: Household.current, to: Household.livretA, cents: 30_000, day, wording: "VIR LIVRET A",
                lag: 1)
        case 5:
            post(Household.joint, day, cents: -115_000, "ECHEANCE PRET IMMOBILIER")
            post(Household.current, day, cents: -1_299, "PRLV PLATEFORME VIDEO")
        case 8: post(Household.current, day, cents: -3_999, "PRLV OPERATEUR MOBILE")
        case 10:
            transfer(from: Household.current, to: Household.pea, cents: 20_000, day, wording: "VIR PEA", lag: 2)
        case 12: post(Household.joint, day, cents: -(9_000 + random.int(0...2_500)), "PRLV FOURNISSEUR ENERGIE")
        case 15:
            post(Household.joint, day, cents: -4_812, "PRLV ASSURANCE HABITATION")
            if day.month % 3 == 0 {
                transfer(from: Household.current, to: Household.ldds, cents: 25_000, day, wording: "VIR LDDS")
                transfer(
                    from: Household.current, to: Household.lifeInsurance, cents: 50_000, day,
                    wording: "VERSEMENT ASSURANCE VIE", lag: 3)
            }
        case 28: post(Household.current, day, cents: 340_000 + random.int(0...12_000), "VIR SALAIRE EMPLOYEUR EXEMPLE")
        default: break
        }
        if day.month % 3 == 1 && day.day == 20 {
            post(Household.employeeSavings, day, cents: 60_000 + random.int(1...90_000) | 1, "INTERESSEMENT")
        }
        if day.month == 12 && isMonthEnd {
            post(Household.livretA, day, cents: balance[Household.livretA]! * 3 / 100 | 1, "INTERETS ANNUELS")
        }
        // card payments, groceries and the occasional large purchase
        for _ in 0..<random.int(0...2) {
            post(Household.current, day, cents: -random.int(450...6_500), "CB COMMERCE \(random.int(1...40))")
        }
        if day.weekday == 6 { post(Household.joint, day, cents: -random.int(6_000...18_000), "CB SUPERMARCHE EXEMPLE") }
        if day.day == 18 && random.int(0...3) == 0 {
            post(Household.current, day, cents: -(random.int(400...1_200) * 100 + random.int(1...99)), "CB GRAND ACHAT")
        }
    }

    @discardableResult
    private mutating func post(_ account: Int, _ day: LocalDay, cents: Int, _ wording: String) -> Int {
        let id = nextID
        nextID += 1
        balance[account]! += cents
        transactions.append(
            BankTransaction(
                id: id, idAccount: account, date: day.description, value: SyntheticBackend.money(cents),
                wording: wording))
        return id
    }

    /// Both legs, the credit `lag` days after the debit (never after today: then on the same day).
    private mutating func transfer(from: Int, to: Int, cents: Int, _ day: LocalDay, wording: String, lag: Int = 0) {
        let debit = post(from, day, cents: -cents, wording)
        let creditDay = day.adding(days: lag) <= today ? day.adding(days: lag) : day
        pending.append((to, creditDay, cents, wording, debit))
        flushPending(upTo: day)
    }

    private var pending: [(account: Int, day: LocalDay, cents: Int, wording: String, debit: Int)] = []

    private mutating func flushPending(upTo day: LocalDay) {
        let due = pending.filter { $0.day <= day }
        pending.removeAll { $0.day <= day }
        for leg in due {
            let credit = post(leg.account, leg.day, cents: leg.cents, leg.wording)
            transferIDs.formUnion([leg.debit, credit])
        }
    }

    /// One history row per account whose balance changed today (and every account on the first day).
    private mutating func record(_ day: LocalDay) {
        flushPending(upTo: day)
        for spec in household {
            let now = balance[spec.id]!
            guard lastRecorded[spec.id] != now else { continue }
            lastRecorded[spec.id] = now
            history.append(
                HistoryRow(
                    seq: history.count + 1, idAccount: spec.id, observedAt: "\(day)T00:00:00+00:00",
                    balance: SyntheticBackend.money(now), currency: "EUR", type: spec.type, disabled: false))
        }
    }
}

extension LocalDay {
    /// 0 = Thursday 1970-01-01 … 6 = Wednesday; here only "one day a week" matters.
    fileprivate var weekday: Int { ((daysSince1970 % 7) + 7) % 7 }
}

// MARK: - Rows, in the backend's JSON shapes

private struct AccountRow: Encodable, Sendable {
    let id: Int
    let idConnection: Int
    let name: String
    let type: String
    let balance: Decimal
    let currency: String
    let iban: String?
    let disabled: Bool
    let lastUpdate: String
    let connector: String?
    let loanType: String?
    let borrowed: Decimal?

    enum CodingKeys: String, CodingKey {
        case id, name, type, balance, currency, iban, disabled, connector, loan
        case idConnection = "id_connection"
        case lastUpdate = "last_update"
    }

    private enum LoanKeys: String, CodingKey {
        case type
        case totalAmount = "total_amount"
    }
    /// The backend writes null, not an absent key.
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(idConnection, forKey: .idConnection)
        try c.encode(name, forKey: .name)
        try c.encode(type, forKey: .type)
        try c.encode(balance, forKey: .balance)
        try c.encode(currency, forKey: .currency)
        try c.encode(iban, forKey: .iban)
        try c.encode(disabled, forKey: .disabled)
        try c.encode(lastUpdate, forKey: .lastUpdate)
        try c.encode(connector, forKey: .connector)
        // The backend sends the Loan object of a loan account and null for the others (only its type and total amount here).
        if let loanType {
            var loan = c.nestedContainer(keyedBy: LoanKeys.self, forKey: .loan)
            try loan.encode(loanType, forKey: .type)
            try loan.encode(borrowed, forKey: .totalAmount)
        } else {
            try c.encodeNil(forKey: .loan)
        }
    }
}

private struct TransactionRow: Encodable, Sendable {
    let id: Int
    let idAccount: Int
    let date: String
    let value: Decimal
    let wording: String

    enum CodingKeys: String, CodingKey {
        case id, date, value, wording
        case idAccount = "id_account"
    }
}

private struct InvestmentRow: Encodable, Sendable {
    let id: Int
    let idAccount: Int
    let label: String
    let code: String
    let quantity: Decimal
    let unitvalue: Decimal
    let valuation: Decimal
    let diff: Decimal

    enum CodingKeys: String, CodingKey {
        case id, label, code, quantity, unitvalue, valuation, diff
        case idAccount = "id_account"
    }
}

private struct HistoryRow: Encodable, Sendable {
    let seq: Int
    let idAccount: Int
    let observedAt: String
    let balance: Decimal
    let currency: String
    let type: String
    let disabled: Bool

    enum CodingKeys: String, CodingKey {
        case seq, balance, currency, type, disabled
        case idAccount = "id_account"
        case observedAt = "observed_at"
    }
}

private struct FeedRow: Encodable, Sendable {
    let seq: Int
    let id: Int
    let idAccount: Int
    let date: String
    let value: Decimal
    let wording: String
    let deleted: Bool

    enum CodingKeys: String, CodingKey {
        case seq, id, date, value, wording, deleted
        case idAccount = "id_account"
    }
}

private struct FeedBody: Encodable, Sendable {
    let rows: [FeedRow]
    let next: Int
    let more: Bool
    let latest: Int
}

private struct HistoryBody: Encodable, Sendable {
    let rows: [HistoryRow]
    let next: Int
    let more: Bool
    let latest: Int
}

private struct ConnectionRow: Encodable, Sendable {
    let id: Int
    let connector: String
    let state: String?
    let error: String?
    let lastUpdate: String

    enum CodingKeys: String, CodingKey {
        case id, connector, state, error
        case lastUpdate = "last_update"
    }
    /// The backend writes null, not an absent key.
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(connector, forKey: .connector)
        try c.encode(state, forKey: .state)
        try c.encode(error, forKey: .error)
        try c.encode(lastUpdate, forKey: .lastUpdate)
    }
}

private struct SummaryBody: Encodable, Sendable {
    let netWorth: [String: Decimal]
    let accounts: Int
    let lastWebhookAt: String
    let connections: [ConnectionRow]

    enum CodingKeys: String, CodingKey {
        case accounts, connections
        case netWorth = "net_worth"
        case lastWebhookAt = "last_webhook_at"
    }
}
