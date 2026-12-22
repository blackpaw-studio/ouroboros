// swift-tools-version: 6.0
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

// Ouroboros: wrap an app's root view in `Ouroboros { … }` and let the on-device agent edit it, with every edit compiled
// into a library and loaded into the app itself.

/// The binary targets come from the release's assets. With OUROBOROS_LOCAL_BINARIES=1 they come from `Binaries/` instead,
/// which `Scripts/link-local-binaries.sh` fills: for a toolchain built here, or one not released yet. It is an environment
/// variable, not a check for the folder, because SwiftPM caches a manifest's result and would miss the folder changing.
let usesLocalBinaries = Context.environment["OUROBOROS_LOCAL_BINARIES"] == "1"
let releaseAssets = "https://github.com/blackpaw-studio/ouroboros/releases/download/0.1.0"

func binary(_ name: String, checksum: String) -> Target {
    usesLocalBinaries
        ? .binaryTarget(name: name, path: "Binaries/\(name).xcframework")
        : .binaryTarget(name: name, url: "\(releaseAssets)/\(name).xcframework.zip", checksum: checksum)
}

let agentKit: Target.Dependency = .product(name: "AgentKit", package: "agentkit-swift")
let agentKitUI: Target.Dependency = .product(name: "AgentKitUI", package: "agentkit-swift")
let agentActivityModel: Target.Dependency = .product(name: "AgentActivityModel", package: "agentkit-swift")
let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Ouroboros",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        // The app-facing product: `Ouroboros { … }` and everything under it.
        .library(name: "Ouroboros", targets: ["Ouroboros"]),
        .library(name: "OuroborosCore", targets: ["OuroborosCore"]),
        .library(name: "EditRunKit", targets: ["EditRunKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/blackpaw-studio/agentkit-swift", exact: "0.2.1"),
    ],
    targets: [
        // MARK: Binaries
        // The Swift compiler, linker and plugin server.
        binary("ToolchainKit", checksum: "6851ff17239e4e3e67936676dbff5ff6aa346dc71294cf7b17b93e38094a4b2a"),
        // zsign's crypto.
        binary("OpenSSL", checksum: "f50188506490c643715489217d32e458d06cee5579399ff616f0ce2038169fea"),

        // MARK: Ouroboros
        // SwiftUI: the `Ouroboros { … }` wrapper, its floating button and the editing sheet. iOS only, like the glue.
        .target(name: "Ouroboros", dependencies: ["OuroborosCore", "OuroborosToolchain", "EditRunKit", agentKit, agentKitUI]),
        // iOS glue: the in-process compiler, signer, loader, SDK setup and certificate import.
        .target(name: "OuroborosToolchain",
                dependencies: ["OuroborosCore", "EditRunKit", "OuroborosSign", agentKit,
                               .target(name: "ToolchainKit", condition: .when(platforms: [.iOS]))],
                linkerSettings: [.linkedLibrary("c++")]),
        // Pure logic, tested on macOS with `swift test`: no toolchain, no UIKit.
        .target(name: "OuroborosCore", dependencies: ["EditRunKit", agentKit, agentKitUI]),
        .testTarget(name: "OuroborosCoreTests", dependencies: ["OuroborosCore", agentKit, agentKitUI]),

        // MARK: Signing
        // The ObjC face of the signer, linked into the app.
        .target(name: "OuroborosSign", dependencies: ["CZsign"]),
        // zsign, vendored and built from source.
        .target(name: "CZsign", dependencies: ["OpenSSL"], exclude: ["LICENSE", "UPSTREAM.md", "patches"],
                cxxSettings: [.headerSearchPath("common"), .define("OPENSSL_SUPPRESS_DEPRECATED")],
                linkerSettings: [.linkedLibrary("c++")]),
        .testTarget(name: "OuroborosSignTests", dependencies: ["OuroborosSign"]),

        // MARK: EditRunKit
        // SDK install, certificates, the build pipeline and the runtime.
        .target(name: "EditRunKit", dependencies: [agentKit, agentActivityModel], swiftSettings: swift5),
        .testTarget(name: "EditRunKitTests", dependencies: ["EditRunKit", "GuestCapture", "GuestCaptureProbe", agentKit],
                    resources: [.copy("Fixtures")], swiftSettings: swift5),
        // Calculator version 0, the starting source the on-device agent rewrites, shipped to the phone as source and compiled
        // there. Only the engine builds here; the views are guest-only.
        .target(name: "CalculatorSeed", exclude: ["CalculatorView.swift", "CalculatorApp.swift"], swiftSettings: swift5),
        .testTarget(name: "CalculatorSeedTests", dependencies: ["CalculatorSeed"], swiftSettings: swift5),
        // Guest-side crash capture, plain C so the guest process and the macOS probe tests share it.
        .target(name: "GuestCapture"),
        // -O2 so the probe's frameless leaf is what a release guest looks like (no frame record to walk).
        .executableTarget(name: "GuestCaptureProbe", dependencies: ["GuestCapture"], cSettings: [.unsafeFlags(["-O2"])]),
        // Installs the iOS SDK from a local Range server, for the SDK end-to-end check.
        .executableTarget(name: "SDKFetchE2E", dependencies: ["EditRunKit"], swiftSettings: swift5),
    ],
    cxxLanguageStandard: .gnucxx20
)
