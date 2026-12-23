import Foundation

@testable import WealthCore

/// Answers each request with the next reply of a script and records the requests.
final class HistoryTransport: Transport, @unchecked Sendable {
    @Guarded private(set) var requests: [URLRequestSpec] = []
    @Guarded private var replies: [Result<HTTPReply, APIError>]

    init(_ replies: [Result<HTTPReply, APIError>]) { self.replies = replies }

    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        requests.append(request)
        guard let reply = $replies.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw .protocolFailure }
        return try reply.get()
    }

    var queries: [String] { requests.map { $0.url.query ?? "" } }

    func client() -> APIClient {
        // swift-format-ignore: NeverUseForceTry
        APIClient(baseURL: try! BackendURL("https://wealth.example.com"), transport: self, hasIdentity: { true })
    }
}

/// One observation, with the defaults of an enabled euro checking account.
func observation(
    _ seq: Int, account: Int = 1, at observedAt: String, _ balance: Decimal?, currency: String? = "EUR",
    type: String? = "checking", disabled: Bool = false
) -> BalanceObservation {
    BalanceObservation(
        seq: seq, idAccount: account, observedAt: observedAt, balance: balance, currency: currency, type: type,
        disabled: disabled)
}

/// A `GET /api/balances/history` reply in the backend's shape.
func historyPage(_ rows: [BalanceObservation], next: Int, more: Bool = false, latest: Int? = nil)
    -> Result<HTTPReply, APIError>
{
    func text(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
    let items = rows.map { row in
        """
        {"seq": \(row.seq), "id_account": \(row.idAccount), "observed_at": "\(row.observedAt)", \
        "balance": \(row.balance.map { "\($0)" } ?? "null"), "currency": \(text(row.currency)), \
        "type": \(text(row.type)), "disabled": \(row.disabled)}
        """
    }
    let latestField = latest.map { #", "latest": \#($0)"# } ?? ""
    let body = #"{"rows": [\#(items.joined(separator: ","))], "next": \#(next), "more": \#(more)\#(latestField)}"#
    return .success(HTTPReply(status: 200, body: Data(body.utf8)))
}

func timeZone(_ identifier: String) -> TimeZone {
    TimeZone(identifier: identifier)!
}

/// An instant from its ISO 8601 text, for `now` in tests.
func historyInstant(_ text: String) -> Date {
    BalanceObservation.date(text)!
}
