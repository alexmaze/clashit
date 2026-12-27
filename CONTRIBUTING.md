# Contributing to Clashit

Thank you for your interest in contributing to Clashit!

## Requirements

- **macOS 14.0 (Sonoma)** or later (macOS 15+ recommended for CI parity)
- **Swift 6** toolchain (Xcode 16+ or matching Command Line Tools)
- Internet access on first build to fetch the pinned [Yams](https://github.com/jpsim/Yams) dependency and the locked [Mihomo](Resources/Mihomo.lock.json) archive (or pre-populate `.build/mihomo/` / `CLASHIT_KERNEL_CACHE`)

## Local Development

```sh
# Run unit & UI tests
swift test

# Build a release app bundle (ad-hoc signed by default)
Scripts/build.sh
open dist/Clashit.app

# Build a debug app bundle
Scripts/build.sh debug
```

You can also open `Package.swift` directly in Xcode.

### Useful Environment Variables

| Variable | Description |
| --- | --- |
| `CLASHIT_APP` | Custom `.app` output path (default: `dist/Clashit.app`) |
| `CLASHIT_SIGN_IDENTITY` | Keychain signing identity (default: `-` ad-hoc) |
| `CLASHIT_TEAM_ID` | Apple Team ID embedded into `Info.plist` for updater verification |
| `CLASHIT_KERNEL_CACHE` | Directory containing pre-downloaded Mihomo `.gz` archives matching `Resources/Mihomo.lock.json` |
| `CLASHIT_TEST_APP` | Path to a built `Clashit.app` for `swift test --filter kernelPackagedOfflineStartup` |

## Code Guidelines

- **Swift 6 concurrency:** All targets compile with `.swiftLanguageModes([.v6])`. Keep strict concurrency clean without unchecked workarounds unless properly synchronized.
- **Formatting:** Follow `.swift-format` at the repository root.
- **Localization:** User-facing strings live in `Sources/ClashL10n/Resources/en.lproj/` and `Sources/ClashL10n/Resources/zh-Hans.lproj/`. Any new or changed key must be updated in both catalogs and pass `LocalizationTests` and `LocalizationUITests`.
- **Testing:** Add or update unit tests in `Tests/ClashCoreTests` or `Tests/ClashitTests` for behavioral changes. Keep tests isolated using temporary directories and loopback ports—never depend on real user data or modify real system network settings in automated tests.
- **Privacy:** Never commit personal subscription URLs, real node endpoints, or tokens.

## Pull Requests

1. Fork the repository and create a feature branch from `main`.
2. Keep commits focused and descriptive.
3. Run `swift test` and verify formatting before pushing.
4. Open a Pull Request describing the motivation, changes, and verification steps.

## Architecture & Deep-Dive Docs

See [docs/Architecture.md](docs/Architecture.md) for module layout, security boundaries, TUN verification commands, and acceptance checklists.
