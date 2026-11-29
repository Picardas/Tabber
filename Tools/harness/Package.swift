// swift-tools-version: 6.2
// Runs Tabber's Model unit tests without Xcode. link.sh copies this file to ${HARNESS_DIR:-<repo>/.build/harness}, with Sources and
// Tests as symlinks into a source folder (default: this repository); run `swift test` there.
import PackageDescription
let settings: [SwiftSetting] = [
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("MemberImportVisibility"),
    // What SWIFT_APPROACHABLE_CONCURRENCY = YES adds in Swift 6 mode (the other three it names are on in Swift 6).
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]
let package = Package(
    name: "TabberHarness",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "Tabber", path: "Sources/Tabber", swiftSettings: settings),
        .testTarget(name: "TabberTests", dependencies: ["Tabber"], path: "Tests/TabberTests", swiftSettings: settings),
    ]
)
