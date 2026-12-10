import Foundation
import Testing

@testable import WealthCore

@Suite("Keychain status of the client certificate")
struct IdentityPresenceTests {
    // Security/SecBase.h (iOS 27.2 SDK): errSecSuccess = 0, errSecItemNotFound = -25300,
    // errSecInteractionNotAllowed = -25308, errSecAuthFailed = -25293, errSecNotAvailable = -25291.
    @Test("success is a certificate, item-not-found is none")
    func settled() {
        #expect(IdentityPresence(keychainStatus: 0) == .present)
        #expect(IdentityPresence(keychainStatus: -25300) == .absent)
    }

    @Test("any other status says nothing about the certificate", arguments: [-25308, -25293, -25291, -50, 1, -1])
    func unknown(_ status: Int32) {
        #expect(IdentityPresence(keychainStatus: status) == .unknown)
    }
}
