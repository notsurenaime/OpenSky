// swift-tools-version: 6.2
// SPDX-License-Identifier: AGPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "OpenSky",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "OpenSkyCore", targets: ["OpenSkyCore"]),
        .executable(name: "OpenSky", targets: ["OpenSky"]),
        .executable(name: "opensky-cli", targets: ["opensky-cli"]),
    ],
    targets: [
        .target(name: "OpenSkyCore"),
        // AppKit, audio taps and Carbon hot keys are callback based. Swift 5 mode keeps them readable.
        .executableTarget(name: "OpenSky", dependencies: ["OpenSkyCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "opensky-cli", dependencies: ["OpenSkyCore"]),
        .testTarget(name: "OpenSkyCoreTests", dependencies: ["OpenSkyCore"]),
        .testTarget(name: "OpenSkyTests", dependencies: ["OpenSky", "OpenSkyCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
