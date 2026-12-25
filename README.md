# gorillakit-apple

Read-only mirror of [`Gorillized/gorillakit`](https://github.com/Gorillized/gorillakit)'s Apple SDK sources.

**This repo is a publish target, not a development repo.** File issues, PRs, and feature requests on the source monorepo at https://github.com/Gorillized/gorillakit/issues.

## Add to your project

```swift
dependencies: [
    .package(url: "https://github.com/Gorillized/gorillakit-apple", from: "0.10.0"),
],
targets: [
    .target(
        name: "MyApp",
        dependencies: [
            .product(name: "GorillaKitSurvey", package: "gorillakit-apple"),
            .product(name: "GorillaKitAuth",   package: "gorillakit-apple"),
        ]
    ),
]
```

## Provenance

- Synced from monorepo commit `d111de485f0103450e5769bfca126a7a5d44341d` at `2026-12-25T08:10:37Z`.
- Tag: [`v0.10.0`](https://github.com/Gorillized/gorillakit-apple/releases/tag/v0.10.0)
- Publish workflow: `.github/workflows/apple-publish.yml` in the source monorepo.

## Surface

Library products exposed by this package:

- `GorillaKitSurvey` — survey SDK client.
- `GorillaKitAuth` — auth client + drop-in SwiftUI `AuthScreen`.

Platform requirements: iOS 17, macOS 14. Swift toolchain ≥ 5.9.
