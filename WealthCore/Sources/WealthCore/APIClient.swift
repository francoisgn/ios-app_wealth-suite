import Foundation

/// What the client asks the transport to send. Only `POST /api/edits` has a body; every other `/api/*` route takes
/// its parameters in the path or the query (backend README, "Endpoints").
public struct URLRequestSpec: Equatable, Sendable {
    public let method: String
    public let url: URL
    /// JSON, or nil for none. It holds the user's own data: never logged.
    public let body: Data?

    init(method: String, url: URL, body: Data? = nil) {
        self.method = method
        self.url = url
        self.body = body
    }
}

/// Status and body of a response, nothing else: headers are not needed and the body is never logged.
public struct HTTPReply: Equatable, Sendable {
    public let status: Int
    public let body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }
}

/// Sends one request over mTLS. `URLSessionTransport` on iOS; a fake in tests.
public protocol Transport: Sendable {
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply
}

/// Every way a call to the backend can fail, typed so the UI can say what to do. Never carries a response body,
/// a token or a URL with a query: these can hold bank data.
public enum APIError: Error, Equatable, Sendable {
    /// No client certificate installed: nothing was sent. The user imports the `.p12` first.
    case certificateRequired
    /// The backend or the TLS layer refused the client certificate (HTTP 403 from Caddy/`server.py`).
    case certificateRefused
    /// No network, host not found, connection lost.
    case unreachable
    case timedOut
    /// The backend's server certificate did not pass the system trust evaluation.
    case serverCertificateInvalid
    /// The TLS handshake failed for another reason.
    case secureConnectionFailed
    /// The caller cancelled (screen left, refresh replaced): show nothing, do not retry.
    case cancelled
    /// The exchange broke the HTTP rules (bad response, redirect loop, ATS refusal): a setup problem, not a
    /// network one, so not retried.
    case protocolFailure
    /// Any non-2xx status but 403, with the route (path only) it came from.
    case server(route: String, status: Int)
    /// A 2xx whose body is not the expected JSON.
    case badResponse(route: String)
    /// The backend address is not an `https://` URL with a host and nothing else.
    case invalidBaseURL

    /// Worth an automatic retry (pull to refresh, back-off); the others need the user or the operator.
    public var isRetryable: Bool {
        switch self {
        case .unreachable, .timedOut: true
        case .server(_, let status): status >= 500
        default: false
        }
    }

    /// The backend refused the request itself, so the same one never passes: a 4xx, but those that depend on the
    /// certificate (401; 403 is `certificateRefused`), on the backend's version (404, 405) or on the moment (408, 425,
    /// 429).
    var refusesTheBatch: Bool {
        guard case .server(_, let status) = self else { return false }
        return (400..<500).contains(status) && ![401, 403, 404, 405, 408, 425, 429].contains(status)
    }

    /// Maps a URLSession error. Pure, so it is tested on Linux; `URLSessionTransport` calls it on iOS.
    public init(_ error: URLError) {
        switch error.code {
        case .timedOut:
            self = .timedOut
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
            .serverCertificateNotYetValid:
            self = .serverCertificateInvalid
        case .clientCertificateRejected, .clientCertificateRequired:
            self = .certificateRefused
        case .secureConnectionFailed:
            self = .secureConnectionFailed
        case .cancelled:
            self = .cancelled
        case .badServerResponse, .httpTooManyRedirects, .redirectToNonExistentLocation,
            .appTransportSecurityRequiresSecureConnection, .unsupportedURL, .badURL,
            .cannotDecodeRawData, .cannotDecodeContentData, .cannotParseResponse:
            self = .protocolFailure
        default:
            self = .unreachable
        }
    }
}

/// The backend address the user entered: `https` only, a host, an optional port and path prefix; no credentials,
/// query or fragment. Trailing slashes are dropped so routes join cleanly.
public struct BackendURL: Equatable, Sendable {
    public let url: URL

    public init(_ text: String) throws(APIError) {
        guard var parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
            parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
        else { throw .invalidBaseURL }
        parts.scheme = "https"
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let url = parts.url else { throw .invalidBaseURL }
        self.url = url
    }

    /// The same text for the same backend however it was typed (case of the host, default port): what the edit queue
    /// is bound to. Not to be shown nor logged.
    var identity: String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        parts.host = parts.host?.lowercased()
        if parts.port == 443 { parts.port = nil }
        return parts.string ?? url.absoluteString
    }
}

/// A calendar day as the backend's `since` filter takes it (`YYYY-MM-DD`).
public struct DayDate: Equatable, Sendable {
    public let year: Int, month: Int, day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The day of `date` in `timeZone`, always in the Gregorian calendar the backend stores (`YYYY-MM-DD`),
    /// whatever calendar the device uses (Buddhist, Japanese… would send another year).
    public init(_ date: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    var text: String { String(format: "%04d-%02d-%02d", year, month, day) }
}

/// The Powens webview flows the backend prepares (`POST /api/webview/{flow}`).
public enum WebviewFlow: Equatable, Sendable {
    case connect
    case reconnect(connectionID: Int)
    case manage
}

/// Client of the backend `/api/*` (ios-app_wealth-suite_backend README, "API"; `server.py`).
public struct APIClient: Sendable {
    public let baseURL: BackendURL
    private let transport: any Transport
    private let hasIdentity: @Sendable () -> Bool

    /// - Parameter hasIdentity: whether a client certificate is installed; checked before every call so a
    ///   request is never sent without one.
    public init(baseURL: BackendURL, transport: any Transport, hasIdentity: @escaping @Sendable () -> Bool) {
        self.baseURL = baseURL
        self.transport = transport
        self.hasIdentity = hasIdentity
    }

    public func summary() async throws(APIError) -> Summary {
        try await get("/api/summary", as: Summary.self)
    }

    public func accounts() async throws(APIError) -> [Account] {
        try await get("/api/accounts", as: AccountList.self).accounts
    }

    /// - Parameter limit: clamped to the backend's 1...1000; nil lets the backend apply its default (200).
    public func transactions(since: DayDate? = nil, account: Int? = nil, limit: Int? = nil)
        async throws(APIError) -> [BankTransaction]
    {
        var query: [URLQueryItem] = []
        if let since { query.append(URLQueryItem(name: "since", value: since.text)) }
        if let account { query.append(URLQueryItem(name: "account", value: String(account))) }
        if let limit { query.append(URLQueryItem(name: "limit", value: String(min(max(limit, 1), 1000)))) }
        return try await get("/api/transactions", query: query, as: TransactionList.self).transactions
    }

    public func investments() async throws(APIError) -> [Investment] {
        try await get("/api/investments", as: InvestmentList.self).investments
    }

    /// One page of the balance observations above `after`, oldest first (backend README, "Endpoints");
    /// `BalanceHistorySync` follows the pages.
    /// - Parameters:
    ///   - after: the cursor of the previous page, 0 for the start; a negative value is sent as 0.
    ///   - limit: clamped to the backend's 1...5000.
    public func balanceHistory(after: Int, limit: Int) async throws(APIError) -> BalanceHistoryPage {
        let query = [
            URLQueryItem(name: "after", value: String(max(after, 0))),
            URLQueryItem(name: "limit", value: String(min(max(limit, 1), 5000))),
        ]
        return try await get(BalanceHistorySync.route, query: query, as: BalanceHistoryPage.self)
    }

    /// URL of the Powens webview to open. Only an `https` URL with a host is accepted.
    public func webviewURL(_ flow: WebviewFlow) async throws(APIError) -> URL {
        let route: String
        var query: [URLQueryItem] = []
        switch flow {
        case .connect: route = "/api/webview/connect"
        case .manage: route = "/api/webview/manage"
        case .reconnect(let id):
            route = "/api/webview/reconnect"
            query.append(URLQueryItem(name: "connection_id", value: String(id)))
        }
        let reply = try await call("POST", route, query: query, as: WebviewReply.self)
        guard let url = URL(string: reply.url), url.scheme?.lowercased() == "https", url.host?.isEmpty == false
        else { throw .badResponse(route: route) }
        return url
    }

    /// Asks the backend to refresh every connection; returns the connection ids it started.
    public func sync() async throws(APIError) -> [Int] {
        try await call("POST", "/api/sync", as: SyncReply.self).syncing
    }

    // MARK: - Plumbing

    /// `GET` for the routes defined in other files of the module.
    func fetch<T: Decodable>(_ route: String, query: [URLQueryItem] = [], as type: T.Type)
        async throws(APIError) -> T
    {
        try await get(route, query: query, as: type)
    }

    /// `POST` with a JSON body, for the routes defined in other files of the module.
    func post<T: Decodable>(_ route: String, body: Data, as type: T.Type) async throws(APIError) -> T {
        try await call("POST", route, body: body, as: type)
    }

    private func get<T: Decodable>(_ route: String, query: [URLQueryItem] = [], as type: T.Type)
        async throws(APIError) -> T
    {
        try await call("GET", route, query: query, as: type)
    }

    private func call<T: Decodable>(
        _ method: String, _ route: String, query: [URLQueryItem] = [], body: Data? = nil, as _: T.Type
    ) async throws(APIError) -> T {
        guard hasIdentity() else { throw .certificateRequired }
        guard var parts = URLComponents(url: baseURL.url, resolvingAgainstBaseURL: false) else {
            throw .invalidBaseURL
        }
        parts.path += route
        parts.queryItems = query.isEmpty ? nil : query
        guard let url = parts.url else { throw .invalidBaseURL }
        let reply = try await transport.send(URLRequestSpec(method: method, url: url, body: body))
        switch reply.status {
        case 200..<300: break
        case 403: throw .certificateRefused
        default: throw .server(route: route, status: reply.status)
        }
        do {
            return try JSONDecoder().decode(T.self, from: reply.body)
        } catch {
            throw .badResponse(route: route)
        }
    }
}

private struct AccountList: Decodable { let accounts: [Account] }
private struct TransactionList: Decodable { let transactions: [BankTransaction] }
private struct InvestmentList: Decodable { let investments: [Investment] }
private struct WebviewReply: Decodable { let url: String }
private struct SyncReply: Decodable { let syncing: [Int] }
