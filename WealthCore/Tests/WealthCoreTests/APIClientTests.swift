import Foundation
import Testing

@testable import WealthCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

/// Records requests, answers from a script.
private final class FakeTransport: Transport, @unchecked Sendable {
    var requests: [URLRequestSpec] = []
    var reply: Result<HTTPReply, APIError>
    init(_ reply: Result<HTTPReply, APIError>) { self.reply = reply }
    func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
        requests.append(request)
        return try reply.get()
    }
}

private func ok(_ body: Data, status: Int = 200) -> Result<HTTPReply, APIError> {
    .success(HTTPReply(status: status, body: body))
}
private let base = try! BackendURL("https://wealth.example.com")

private func client(_ t: FakeTransport, identity: Bool = true) -> APIClient {
    APIClient(baseURL: base, transport: t, hasIdentity: { identity })
}

@Suite("Backend URL")
struct BackendURLTests {
    @Test("https with a host is accepted, trailing slash and path kept clean")
    func accepted() throws {
        #expect(try BackendURL("https://wealth.example.com").url.absoluteString == "https://wealth.example.com")
        #expect(try BackendURL(" https://wealth.example.com/ ").url.absoluteString == "https://wealth.example.com")
        #expect(
            try BackendURL("https://example.com:8443/wealth/").url.absoluteString == "https://example.com:8443/wealth")
    }

    @Test(
        "anything but https with a host is refused",
        arguments: [
            "http://wealth.example.com", "wealth.example.com", "", "https://", "ftp://x.y", "https://user:pw@x.y",
            "https://user@x.y",
            "https://x.y/?q=1", "https://x.y/#f",
        ])
    func refused(_ text: String) {
        #expect(throws: APIError.invalidBaseURL) { try BackendURL(text) }
    }
}

@Suite("Day date")
struct DayDateTests {
    // 2026-12-06 23:30 UTC = 2026-12-07 00:30 in Paris.
    private let instant = Date(timeIntervalSince1970: 1_796_599_800)

    @Test("Gregorian day in the given time zone")
    func gregorian() throws {
        #expect(DayDate(instant, timeZone: try #require(TimeZone(identifier: "UTC"))).text == "2026-12-06")
        #expect(DayDate(instant, timeZone: try #require(TimeZone(identifier: "Europe/Paris"))).text == "2026-12-07")
    }
}

@Suite("API client: requests")
struct RequestTests {
    @Test("each route builds its method and path")
    func routes() async throws {
        let t = FakeTransport(ok(Data("{}".utf8)))
        let c = client(t)
        _ = try? await c.summary()
        _ = try? await c.accounts()
        _ = try? await c.investments()
        _ = try? await c.webviewURL(.connect)
        _ = try? await c.webviewURL(.reconnect(connectionID: 7))
        _ = try? await c.webviewURL(.manage)
        _ = try? await c.sync()
        #expect(
            t.requests.map { "\($0.method) \($0.url.absoluteString)" } == [
                "GET https://wealth.example.com/api/summary",
                "GET https://wealth.example.com/api/accounts",
                "GET https://wealth.example.com/api/investments",
                "POST https://wealth.example.com/api/webview/connect",
                "POST https://wealth.example.com/api/webview/reconnect?connection_id=7",
                "POST https://wealth.example.com/api/webview/manage",
                "POST https://wealth.example.com/api/sync",
            ])
    }

    @Test("transactions: since as YYYY-MM-DD, account, limit clamped to 1...1000")
    func transactionsQuery() async throws {
        let t = FakeTransport(ok(Data(#"{"transactions": []}"#.utf8)))
        let c = client(t)
        _ = try await c.transactions()
        _ = try await c.transactions(since: DayDate(year: 2026, month: 1, day: 5), account: 11, limit: 5000)
        _ = try await c.transactions(limit: 0)
        #expect(
            t.requests.map(\.url.absoluteString) == [
                "https://wealth.example.com/api/transactions",
                "https://wealth.example.com/api/transactions?since=2026-01-05&account=11&limit=1000",
                "https://wealth.example.com/api/transactions?limit=1",
            ])
    }

    @Test("a base URL with a path prefix keeps it")
    func pathPrefix() async throws {
        let t = FakeTransport(ok(Data("{}".utf8)))
        let c = APIClient(baseURL: try BackendURL("https://x.example/wealth"), transport: t, hasIdentity: { true })
        _ = try? await c.summary()
        #expect(t.requests.first?.url.absoluteString == "https://x.example/wealth/api/summary")
    }
}

@Suite("API client: decoding")
struct DecodingTests {
    @Test("accounts, nullable columns, disabled flag")
    func accounts() async throws {
        let list = try await client(FakeTransport(ok(try fixture("accounts")))).accounts()
        #expect(list.map(\.id) == [11, 12, 13])
        #expect(list[0].balance == Decimal(string: "1234.57"))
        #expect(list[0].connector == "Banque Test")
        #expect(list[1].disabled && list[1].iban == nil)
        #expect(list[2].name == nil && list[2].balance == nil && list[2].idConnection == nil)
    }

    @Test("an account without the disabled field counts as enabled")
    func disabledMissing() async throws {
        let list = try await client(FakeTransport(ok(Data(#"{"accounts": [{"id": 1}]}"#.utf8)))).accounts()
        #expect(list.first?.disabled == false)
    }

    @Test("transactions and investments")
    func others() async throws {
        let tx = try await client(FakeTransport(ok(try fixture("transactions")))).transactions()
        #expect(tx.map(\.id) == [101, 100])
        #expect(tx[0].value == Decimal(string: "-42.1") && tx[0].date == "2026-12-05" && tx[0].idAccount == 11)
        #expect(tx[1].value == nil && tx[1].wording == nil)
        let inv = try await client(FakeTransport(ok(try fixture("investments")))).investments()
        #expect(inv[0].code == "FR0000000001" && inv[0].valuation == Decimal(string: "354.31"))
        #expect(inv[0].diff == Decimal(string: "-1.07") && inv[0].quantity == Decimal(string: "3.5"))
        #expect(inv[1].label == nil && inv[1].valuation == nil)
    }

    @Test("webview URL and sync ids")
    func webviewAndSync() async throws {
        let url = try await client(FakeTransport(ok(Data(#"{"url": "https://webview.example/connect?code=x"}"#.utf8))))
            .webviewURL(.connect)
        #expect(url.absoluteString == "https://webview.example/connect?code=x")
        let ids = try await client(FakeTransport(ok(Data(#"{"syncing": [7, 8]}"#.utf8), status: 202))).sync()
        #expect(ids == [7, 8])
    }
}

@Suite("API client: errors")
struct ErrorTests {
    @Test("no certificate installed: typed error, no request sent")
    func noIdentity() async {
        let t = FakeTransport(ok(Data("{}".utf8)))
        await #expect(throws: APIError.certificateRequired) { try await client(t, identity: false).summary() }
        #expect(t.requests.isEmpty)
    }

    @Test("403 means the backend refused the certificate")
    func refused() async {
        let t = FakeTransport(ok(Data(#"{"error": "client certificate required"}"#.utf8), status: 403))
        await #expect(throws: APIError.certificateRefused) { try await client(t).accounts() }
    }

    @Test("5xx and other statuses carry the route and the status, never the body")
    func serverErrors() async {
        for status in [400, 404, 500, 502] {
            let t = FakeTransport(ok(Data(#"{"error": "secret detail"}"#.utf8), status: status))
            await #expect(throws: APIError.server(route: "/api/sync", status: status)) { try await client(t).sync() }
        }
    }

    @Test("an undecodable body names the route")
    func undecodable() async {
        let t = FakeTransport(ok(Data("not json".utf8)))
        await #expect(throws: APIError.badResponse(route: "/api/summary")) { try await client(t).summary() }
        let t2 = FakeTransport(ok(Data(#"{"url": "not a url with spaces"}"#.utf8)))
        await #expect(throws: APIError.badResponse(route: "/api/webview/manage")) {
            try await client(t2).webviewURL(.manage)
        }
    }

    @Test(
        "a webview URL that is not https with a host is refused",
        arguments: [
            "http://webview.example/connect", "javascript:alert(1)", "patrimoine://powens-callback", "https:///x",
        ])
    func webviewNotHTTPS(_ url: String) async {
        let t = FakeTransport(ok(Data(#"{"url": "\#(url)"}"#.utf8)))
        await #expect(throws: APIError.badResponse(route: "/api/webview/connect")) {
            try await client(t).webviewURL(.connect)
        }
    }

    @Test(
        "transport errors pass through; unreachable and timeout are retryable",
        arguments: [
            APIError.unreachable, .timedOut, .serverCertificateInvalid, .secureConnectionFailed,
        ])
    func transport(_ error: APIError) async {
        await #expect(throws: error) { try await client(FakeTransport(.failure(error))).summary() }
    }

    @Test("retryable flag")
    func retryable() {
        #expect(APIError.unreachable.isRetryable && APIError.timedOut.isRetryable)
        #expect(APIError.server(route: "/api/sync", status: 502).isRetryable)
        #expect(!APIError.certificateRefused.isRetryable && !APIError.serverCertificateInvalid.isRetryable)
        #expect(!APIError.server(route: "/api/sync", status: 400).isRetryable)
        #expect(!APIError.cancelled.isRetryable && !APIError.protocolFailure.isRetryable)
    }
}

@Suite("Transport error mapping")
struct URLErrorMappingTests {
    @Test(
        "URLError codes map to the typed error the UI acts on",
        arguments: [
            (URLError.Code.notConnectedToInternet, APIError.unreachable),
            (.cannotFindHost, .unreachable),
            (.cannotConnectToHost, .unreachable),
            (.networkConnectionLost, .unreachable),
            (.dnsLookupFailed, .unreachable),
            (.timedOut, .timedOut),
            (.serverCertificateUntrusted, .serverCertificateInvalid),
            (.serverCertificateHasBadDate, .serverCertificateInvalid),
            (.serverCertificateHasUnknownRoot, .serverCertificateInvalid),
            (.serverCertificateNotYetValid, .serverCertificateInvalid),
            (.clientCertificateRejected, .certificateRefused),
            (.clientCertificateRequired, .certificateRefused),
            (.secureConnectionFailed, .secureConnectionFailed),
            (.badServerResponse, .protocolFailure),
            (.httpTooManyRedirects, .protocolFailure),
            (.appTransportSecurityRequiresSecureConnection, .protocolFailure),
            (.cancelled, .cancelled),
            (.unknown, .unreachable),
        ])
    func mapping(_ code: URLError.Code, _ expected: APIError) {
        #expect(APIError(URLError(code)) == expected)
    }
}
