import Foundation
import Testing

@testable import WealthCore

private func summary(_ json: String) throws -> Summary { try Summary.decode(Data(json.utf8)) }
private let enUS = Locale(identifier: "en_US")

@Suite("Summary presentation")
struct SummaryPresentationTests {
    @Test("several currencies: known ones sorted by code, the unknown one last")
    func currencies() throws {
        let s = try summary(
            #"{"net_worth": {"USD": 10.5, "?": 3, "EUR": 1234.57}, "accounts": 4, "last_webhook_at": null, "connections": []}"#
        )
        let p = SummaryPresentation(s, locale: enUS)
        #expect(p.totals.map(\.currency) == ["EUR", "USD", "?"])
        #expect(p.totals[0].text == "€1,234.57")
        #expect(p.totals[1].text == "$10.50")
        #expect(p.totals[2].text == "3.00 (unknown currency)")
        #expect(!p.totals[2].isKnownCurrency && p.totals[0].isKnownCurrency)
        #expect(p.accounts == 4)
    }

    @Test("the amount and its unknown-currency qualifier are separate, so the screen can wrap between them only")
    func qualifier() throws {
        let s = try summary(
            #"{"net_worth": {"EUR": 1234.57, "?": -12.4}, "accounts": 1, "last_webhook_at": null, "connections": []}"#)
        let p = SummaryPresentation(s, locale: enUS)
        #expect(p.totals[0].amountText == "€1,234.57" && p.totals[0].qualifier == nil)
        #expect(p.totals[1].amountText == "-12.40" && p.totals[1].qualifier == "unknown currency")
        #expect(p.totals[1].text == "-12.40 (unknown currency)")
    }

    @Test("zero and negative totals")
    func signs() throws {
        let s = try summary(
            #"{"net_worth": {"EUR": -42.1, "GBP": 0}, "accounts": 2, "last_webhook_at": null, "connections": []}"#)
        let p = SummaryPresentation(s, locale: enUS)
        #expect(p.totals[0].text == "-€42.10" && p.totals[0].sign == .negative)
        #expect(p.totals[1].text == "£0.00" && p.totals[1].sign == .zero)
    }

    @Test("French locale puts the symbol after the amount")
    func french() throws {
        let s = try summary(
            #"{"net_worth": {"EUR": 1234.5}, "accounts": 1, "last_webhook_at": null, "connections": []}"#)
        let text = SummaryPresentation(s, locale: Locale(identifier: "fr_FR")).totals[0].text
        // ICU uses a narrow no-break space as the group separator and a no-break space before the symbol.
        #expect(text.unicodeScalars.filter { !$0.properties.isWhitespace }.map(String.init).joined() == "1234,50€")
    }

    @Test("no webhook yet: waiting for the first sync")
    func waiting() throws {
        let s = try summary(#"{"net_worth": {}, "accounts": 0, "last_webhook_at": null, "connections": []}"#)
        let p = SummaryPresentation(s, locale: enUS)
        #expect(p.isWaitingFirstSync && p.lastWebhookAt == nil && p.totals.isEmpty)
    }

    @Test("a webhook date the app cannot parse still means data has arrived")
    func unparsableDate() throws {
        let s = try summary(
            #"{"net_worth": {"EUR": 48230.17}, "accounts": 3, "last_webhook_at": "2026-12-07T15:15:16", "connections": []}"#
        )
        let p = SummaryPresentation(s, locale: enUS)
        #expect(!p.isWaitingFirstSync && p.lastWebhookAt == nil && p.totals.count == 1)
    }

    @Test("the attention list keeps only the connections that need the user, in backend order")
    func attention() throws {
        let s = try summary(
            #"""
            {"net_worth": {"EUR": 1}, "accounts": 1, "last_webhook_at": "2026-12-07T15:15:16.288195+00:00",
             "connections": [{"id": 1, "state": null, "error": null}, {"id": 2, "state": "SCARequired"},
                             {"id": 3, "error": "wrongpass"}]}
            """#)
        let p = SummaryPresentation(s, locale: enUS)
        #expect(p.attention.map(\.id) == [2, 3])
        #expect(!p.isWaitingFirstSync)
    }
}

@Suite("Backend dates and data age")
struct DataAgeTests {
    @Test(
        "Python isoformat(), with or without microseconds, with an offset",
        arguments: [
            ("2026-12-07T15:15:16.288195+00:00", 1_796_656_516.0),
            ("2026-12-07T15:15:16+00:00", 1_796_656_516.0),
            ("2026-12-07T16:15:16.5+01:00", 1_796_656_516.0),
            ("2026-12-07T15:15:16Z", 1_796_656_516.0),
        ])
    func parse(_ text: String, _ epoch: Double) throws {
        let date = try #require(BackendDate.parse(text))
        #expect(abs(date.timeIntervalSince1970 - epoch) < 1)
    }

    @Test("the fraction of a second is dropped, whatever its length")
    func fraction() {
        #expect(BackendDate.withoutFraction("2026-12-07T15:15:16.288195+00:00") == "2026-12-07T15:15:16+00:00")
        #expect(BackendDate.withoutFraction("2026-12-07T15:15:16.5Z") == "2026-12-07T15:15:16Z")
        #expect(BackendDate.withoutFraction("2026-12-07T15:15:16+00:00") == "2026-12-07T15:15:16+00:00")
        #expect(BackendDate.withoutFraction("2026-12-07T15:15:16.+00:00") == nil)
    }

    @Test("garbage is not a date", arguments: ["", "yesterday", "2026-13-40T99:00:00+00:00", "2026-12-07"])
    func garbage(_ text: String) {
        #expect(BackendDate.parse(text) == nil)
    }

    @Test("age buckets")
    func buckets() {
        let t = Date(timeIntervalSince1970: 1_796_656_516)
        #expect(DataAge(from: t, to: t.addingTimeInterval(59)) == .justNow)
        #expect(DataAge(from: t, to: t.addingTimeInterval(-30)) == .justNow)  // clock skew: never "in the future"
        #expect(DataAge(from: t, to: t.addingTimeInterval(60)) == .minutes(1))
        #expect(DataAge(from: t, to: t.addingTimeInterval(3599)) == .minutes(59))
        #expect(DataAge(from: t, to: t.addingTimeInterval(3600)) == .hours(1))
        #expect(DataAge(from: t, to: t.addingTimeInterval(86_399)) == .hours(23))
        #expect(DataAge(from: t, to: t.addingTimeInterval(86_400 * 3)) == .days(3))
    }

    @Test("age line")
    func text() {
        #expect(DataAge.justNow.text == "Updated just now")
        #expect(DataAge.minutes(5).text == "Updated 5\u{A0}min ago")
        #expect(DataAge.hours(2).text == "Updated 2\u{A0}h ago")
        #expect(DataAge.days(1).text == "Updated 1\u{A0}day ago" && DataAge.days(3).text == "Updated 3\u{A0}days ago")
    }

    @Test("stale after a day")
    func stale() {
        #expect(!DataAge.hours(23).isStale && DataAge.days(1).isStale)
    }
}
