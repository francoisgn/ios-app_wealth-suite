import Foundation
import Observation

/// What the app shows first (#90). The welcome screen is shown whenever no backend is configured: at first launch, and
/// after "Forget this backend" or a certificate wipe. A later state (the demo, #89) is one more case here.
public enum FirstScreen: Equatable, Sendable {
    /// A backend address and a client certificate are set.
    case summary
    /// No backend: the choices.
    case welcome
    /// "Add my backend": the first-launch setup (address, `.p12` and its password).
    case addBackend
}

/// A choice of the welcome screen that opens a screen of the app. "Set up a backend" is a link (`WelcomeLinks`), not a
/// routed screen.
public enum WelcomeChoice: CaseIterable, Equatable, Sendable {
    case addBackend
}

public enum WelcomeLinks {
    /// Opened by "Set up a backend" until the guide bundled in the app exists (#88).
    public static let backendRepository = URL(
        string: "https://github.com/francoisgn/ios-app_wealth-suite_backend")!
}

/// Routes between the welcome screen and the flows it opens. Back always returns to the welcome screen; once a backend
/// is configured the choice is forgotten, so forgetting the backend lands on the welcome screen and not in the setup.
@MainActor
@Observable
public final class FirstScreenRouter {
    public private(set) var choice: WelcomeChoice?

    public init() {}

    public func screen(hasBackend: Bool) -> FirstScreen {
        if hasBackend { return .summary }
        switch choice {
        case .addBackend: return .addBackend
        case nil: return .welcome
        }
    }

    public func choose(_ choice: WelcomeChoice) { self.choice = choice }

    public func back() { choice = nil }

    /// Call when the address or the certificate changed. A configured backend ends the choice; a change that leaves
    /// none (failed import) keeps the user where they are.
    public func backendChanged(hasBackend: Bool) {
        if hasBackend { choice = nil }
    }
}
