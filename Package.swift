// swift-tools-version: 5.9
//
// Test and tooling harness for Proxica's Foundation-only core.
//
// The app does NOT use this package: Proxica.xcodeproj compiles
// Proxica/Core directly into the app (module "Ghostty") through its
// synchronized folder group. This package compiles the same files as
// module "ProxicaCore" so they can be unit-tested with `swift test` and
// exercised with `swift run proxica-scan`, without building libghostty.
//
// Rule that keeps this working: files under Proxica/Core import only
// Foundation / system frameworks (plus SQLCipher, which the app links from
// the same package), never AppKit, SwiftUI, or Ghostty types.

import PackageDescription

let package = Package(
    name: "ProxicaCore",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "proxica-scan", targets: ["proxica-scan"]),
    ],
    dependencies: [
        // Same pin as the app (scripts/gen-xcodeproj.py, SQLCIPHER_VERSION).
        .package(url: "https://github.com/sqlcipher/SQLCipher.swift", exact: "4.19.0"),
    ],
    targets: [
        .target(
            name: "ProxicaCore",
            dependencies: [.product(name: "SQLCipher", package: "SQLCipher.swift")],
            path: "Proxica/Core"
        ),
        .executableTarget(
            name: "proxica-scan",
            dependencies: ["ProxicaCore"],
            path: "Tools/proxica-scan"
        ),
        .testTarget(
            name: "ProxicaCoreTests",
            dependencies: ["ProxicaCore"],
            path: "Tests/ProxicaCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
