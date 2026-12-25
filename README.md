# gorillakit-apple

Read-only mirror of [`Gorillized/gorillakit`](https://github.com/Gorillized/gorillakit)'s Apple SDK sources.

**This repo is a publish target, not a development repo.** File issues, PRs, and feature requests on the source monorepo at https://github.com/Gorillized/gorillakit/issues.

## Add to your project

```swift
dependencies: [
    .package(url: "https://github.com/Gorillized/gorillakit-apple", from: "0.9.0"),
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

- Synced from monorepo commit `94651fee4f74d277e209864bf1ca7beab3ad5c04` at `2026-12-25T06:53:38Z`.
- Tag: [`v0.9.0`](https://github.com/Gorillized/gorillakit-apple/releases/tag/v0.9.0)
- Publish workflow: `.github/workflows/apple-publish.yml` in the source monorepo.

## Surface

Library products exposed by this package:

- `GorillaKitSurvey` — survey SDK client.
- `GorillaKitAuth` — auth client + drop-in SwiftUI `AuthScreen`.

Platform requirements: iOS 17, macOS 14. Swift toolchain ≥ 5.9.
