// swift-tools-version: 5.9
//
// Umbrella SwiftPM manifest for the public gorillakit-apple mirror.
// Dropped at the mirror root by `.github/workflows/apple-publish.yml`.
//
// To add a new Apple SDK to the umbrella:
//   1) Append a line to `scripts/apple-mirror/sdks.txt`
//      (format: `<monorepo-path>:<product-name>`).
//   2) Add a matching `.library(...)` to `products` and a
//      `.target(...)` (+ optional `.testTarget(...)`) to `targets`.
// No edits to `apple-publish.yml` are needed.

import PackageDescription

let package = Package(
    name: "GorillaKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "GorillaKitSurvey", targets: ["GorillaKitSurvey"]),
        .library(name: "GorillaKitAuth",   targets: ["GorillaKitAuth"]),
    ],
    targets: [
        .target(
            name: "GorillaKitSurvey",
            path: "Sources/GorillaKitSurvey"
        ),
        .testTarget(
            name: "GorillaKitSurveyTests",
            dependencies: ["GorillaKitSurvey"],
            path: "Tests/GorillaKitSurveyTests",
            resources: [
                .copy("Fixtures"),
            ]
        ),
        // GorillaKitAuth's AuthScreenStrings.swift deliberately uses
        // `Bundle.main.localizedString` (not Bundle.module) so consumers
        // can override strings via their main bundle. The
        // `.process(...)` declaration below compiles the bundled
        // xcstrings into the SDK's resource bundle as a fallback;
        // contract documented in Sources/GorillaKitAuth/AuthScreen/AuthScreenStrings.swift.
        .target(
            name: "GorillaKitAuth",
            path: "Sources/GorillaKitAuth",
            resources: [
                .process("AuthScreen/Localization/strings.xcstrings"),
            ]
        ),
        .testTarget(
            name: "GorillaKitAuthTests",
            dependencies: ["GorillaKitAuth"],
            path: "Tests/GorillaKitAuthTests"
        ),
    ]
)
