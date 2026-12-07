// swift-tools-version: 6.0
// WealthCore: everything of the app that is not UI (backend contract, decoding, mTLS identity), so it is
// testable with `swift test` on Linux as well as on the Mac.
import PackageDescription

let package = Package(
    name: "WealthCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "WealthCore", targets: ["WealthCore"])],
    targets: [
        .target(name: "WealthCore"),
        .testTarget(name: "WealthCoreTests", dependencies: ["WealthCore"], resources: [.copy("Fixtures")]),
    ]
)
