import Foundation
import Testing

@testable import WealthCore

private func connection(id: Int = 1, connector: String? = "Banque Test", state: String?, error: String? = nil)
    -> Connection
{
    Connection(id: id, connector: connector, state: state, error: error, lastUpdate: nil)
}

private let connectionWording: [(String, String)] = [
    ("SCARequired", "Needs your action. Your bank asks you to confirm your identity again."),
    ("webauthRequired", "Needs your action. Sign in to your bank again to resume the sync."),
    ("additionalInformationNeeded", "Needs your action. Your bank asks for an extra code or answer."),
    ("decoupled", "Needs your action. Confirm the sync in your bank's app or on your device."),
    ("actionNeeded", "Needs your action. Your bank wants you to do something on its website."),
    ("passwordExpired", "Needs your action. Your bank password has expired: change it at the bank."),
    ("wrongpass", "Needs your action. Your bank refused the sign-in details: enter them again."),
    ("validating", "Your confirmation is being checked. This takes a moment."),
    ("rateLimiting", "The bank limits how often it can be synced. The sync retries on its own."),
    ("websiteUnavailable", "The bank's website is unavailable. The sync retries on its own."),
    ("bug", "The sync hit an internal error."),
    ("notSupported", "The sync does not support this bank source."),
]

// States: https://docs.powens.com/api-reference/user-connections/connections.md#connectionstate-values
@Suite("Connection.status (Powens ConnectionState in words)")
struct ConnectionStatusTests {
    static let userAction = [
        "SCARequired", "webauthRequired", "additionalInformationNeeded", "decoupled", "actionNeeded",
        "passwordExpired", "wrongpass",
    ]
    static let retry = ["validating", "rateLimiting", "websiteUnavailable", "bug"]

    @Test("a documented state that needs the user says so, in words, and keeps its code apart", arguments: userAction)
    func userActionStates(state: String) throws {
        let status = try #require(connection(state: state).status)
        #expect(status.kind == .userAction)
        #expect(status.text.hasPrefix("Needs your action."))
        #expect(!status.text.contains(state))
        #expect(status.code == state)
    }

    @Test("a documented state the user cannot fix does not ask for action", arguments: retry)
    func retryStates(state: String) throws {
        let status = try #require(connection(state: state).status)
        #expect(status.kind == .retry)
        #expect(!status.text.contains("Needs your action"))
        #expect(!status.text.contains(state))
    }

    @Test("the exact wording of every documented state is pinned", arguments: connectionWording)
    func wording(state: String, text: String) throws {
        #expect(try #require(connection(state: state).status).text == text)
    }

    @Test("websiteUnavailable: the bank site is down and the sync retries on its own")
    func websiteUnavailable() throws {
        let status = try #require(connection(state: "websiteUnavailable").status)
        #expect(status.text == "The bank's website is unavailable. The sync retries on its own.")
    }

    @Test("notSupported: nothing to retry, nothing to do")
    func notSupported() throws {
        let status = try #require(connection(state: "notSupported").status)
        #expect(status.kind == .other)
        #expect(!status.text.contains("Needs your action") && !status.text.contains("retries"))
    }

    @Test("an unknown state gets the neutral text and is not a request for action")
    func unknown() throws {
        let status = try #require(connection(state: "someFutureState").status)
        #expect(status.kind == .other)
        #expect(status.text == "Sync problem at the bank.")
        #expect(status.code == "someFutureState")
    }

    @Test("null and empty mean a successful sync: no status")
    func none() {
        #expect(connection(state: nil).status == nil)
        #expect(connection(state: "", error: "").status == nil)
    }

    @Test("the deprecated `error` field is read when `state` is empty; the code is matched case-insensitively")
    func errorAndCase() throws {
        #expect(try #require(connection(state: nil, error: "wrongpass").status).kind == .userAction)
        #expect(try #require(connection(state: "wrongPass").status).kind == .userAction)
    }

    @Test("when `state` and `error` disagree, a state that needs the user wins (as needsAttention)")
    func userActionWins() throws {
        let status = try #require(connection(state: "websiteUnavailable", error: "wrongpass").status)
        #expect(status.kind == .userAction && status.code == "wrongpass")
    }

    @Test("`kind == .userAction` agrees with `needsAttention` for every documented state and an unknown one")
    func agreesWithNeedsAttention() {
        for state in Self.userAction + Self.retry + ["notSupported", "someFutureState"] {
            let c = connection(state: state)
            #expect((c.status?.kind == .userAction) == c.needsAttention, "\(state)")
        }
    }

    @Test("the VoiceOver hint carries the raw code, the text does not")
    func hint() throws {
        let status = try #require(connection(state: "websiteUnavailable").status)
        #expect(status.accessibilityHint == "Powens state: websiteUnavailable")
    }
}

@Suite("SummaryPresentation.problems")
struct ConnectionProblemsTests {
    @Test("every connection with a state is listed, in backend order; the healthy one is not")
    func problems() throws {
        let json = """
            {"net_worth": {"EUR": 1}, "accounts": 1, "last_webhook_at": "2026-12-07T15:15:16.288195+00:00",
             "connections": [{"id": 1, "state": null}, {"id": 2, "connector": "BoursoBank", "state": "websiteUnavailable"},
                             {"id": 3, "error": "wrongpass"}]}
            """
        let p = SummaryPresentation(try Summary.decode(Data(json.utf8)), locale: Locale(identifier: "en_US"))
        #expect(p.problems.map(\.id) == [2, 3])
        #expect(p.problems.map(\.name) == ["BoursoBank", "Bank #3"])
        #expect(p.problems.map(\.status.kind) == [.retry, .userAction])
        #expect(p.attention.map(\.id) == [3])
    }
}

@Suite("Connection.syncStatus (#109)")
struct SyncStatusTests {
    private func connection(lastUpdate: String?, syncing: Bool) -> Connection {
        Connection(id: 1, connector: "Bank", state: nil, error: nil, lastUpdate: lastUpdate, syncing: syncing)
    }

    @Test("not syncing: no status")
    func notSyncing() {
        #expect(connection(lastUpdate: nil, syncing: false).syncStatus == nil)
        #expect(connection(lastUpdate: "2026-12-08 09:30:00", syncing: false).syncStatus == nil)
    }

    @Test("syncing without a last update is the first sync, with one it is a refresh")
    func firstOrRefresh() {
        let first = connection(lastUpdate: nil, syncing: true).syncStatus
        #expect(first?.kind == .firstSync)
        #expect(first?.text == "First sync running…")
        #expect(connection(lastUpdate: "", syncing: true).syncStatus?.kind == .firstSync)
        let refresh = connection(lastUpdate: "2026-12-08 09:30:00", syncing: true).syncStatus
        #expect(refresh?.kind == .refresh)
        #expect(refresh?.text == "Syncing…")
    }

    @Test(
        "the summary presentation lists the syncing connections besides the problems, without hiding the ones that need attention"
    )
    func presentation() throws {
        let json = """
            {"net_worth": {}, "accounts": 0, "last_webhook_at": null, "connections": [
              {"id": 1, "connector": "New", "state": null, "last_update": null, "syncing": true},
              {"id": 2, "connector": "Old", "state": "SCARequired", "last_update": "2026-12-08 09:30:00", "syncing": true},
              {"id": 3, "connector": "Broken", "state": "wrongpass", "last_update": null}]}
            """
        let presentation = SummaryPresentation(try Summary.decode(Data(json.utf8)), locale: Locale(identifier: "en_US"))
        #expect(presentation.syncing.map(\.id) == [1, 2])
        #expect(presentation.syncing.map(\.status.kind) == [.firstSync, .refresh])
        #expect(presentation.problems.map(\.id) == [2, 3])
        #expect(presentation.attention.map(\.id) == [2, 3])
    }
}
