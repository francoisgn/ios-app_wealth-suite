import Foundation
import Testing

@testable import WealthCore

@Suite("First screen routing (welcome screen without a backend, #90)")
@MainActor
struct FirstScreenTests {
    @Test("no backend, nothing chosen: the welcome screen")
    func welcomeWithoutBackend() {
        let router = FirstScreenRouter()
        #expect(router.screen(hasBackend: false) == .welcome)
    }

    @Test("a configured backend opens the summary, whatever was chosen")
    func summaryWhenConfigured() {
        let router = FirstScreenRouter()
        #expect(router.screen(hasBackend: true) == .summary)
        router.choose(.addBackend)
        #expect(router.screen(hasBackend: true) == .summary)
    }

    @Test("\"Add my backend\" opens the setup flow, back returns to the welcome screen")
    func addBackendThenBack() {
        let router = FirstScreenRouter()
        router.choose(.addBackend)
        #expect(router.screen(hasBackend: false) == .addBackend)
        router.back()
        #expect(router.screen(hasBackend: false) == .welcome)
    }

    @Test("after the backend is forgotten or the certificate wiped, the welcome screen comes back, not the setup flow")
    func forgetReturnsToWelcome() {
        let router = FirstScreenRouter()
        router.choose(.addBackend)
        router.backendChanged(hasBackend: true)
        #expect(router.screen(hasBackend: true) == .summary)
        router.backendChanged(hasBackend: false)
        #expect(router.screen(hasBackend: false) == .welcome)
    }

    @Test("a change that leaves no backend (failed import) stays in the flow the user is in")
    func failedImportStays() {
        let router = FirstScreenRouter()
        router.choose(.addBackend)
        router.backendChanged(hasBackend: false)
        #expect(router.screen(hasBackend: false) == .addBackend)
    }

    @Test("\"Set up a backend\" is a link to the backend repository, not a routed screen")
    func setupGuideLink() {
        #expect(
            WelcomeLinks.backendRepository.absoluteString
                == "https://github.com/francoisgn/ios-app_wealth-suite_backend")
        #expect(WelcomeChoice.allCases == [.addBackend])
    }
}
