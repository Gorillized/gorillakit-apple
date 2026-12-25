# gorillakit-apple

Read-only mirror of [`Gorillized/gorillakit`](https://github.com/Gorillized/gorillakit)'s Apple SDK sources.

**This repo is a publish target, not a development repo.** File issues, PRs, and feature requests on the source monorepo at https://github.com/Gorillized/gorillakit/issues.

## Add to your project

```swift
dependencies: [
    .package(url: "https://github.com/Gorillized/gorillakit-apple", from: "0.6.0"),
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

- Synced from monorepo commit `75b81edd371cbc600a73ced6116cfaaec4bde8dd` at `2026-12-25T03:06:01Z`.
- Tag: [`v0.6.0`](https://github.com/Gorillized/gorillakit-apple/releases/tag/v0.6.0)
- Publish workflow: `.github/workflows/apple-publish.yml` in the source monorepo.

## Surface

Library products exposed by this package:

- `GorillaKitSurvey` — survey SDK client.
- `GorillaKitAuth` — auth client + drop-in SwiftUI `AuthScreen`.

Platform requirements: iOS 17, macOS 14. Swift toolchain ≥ 5.9.
