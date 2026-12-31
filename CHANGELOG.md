# Changelog

All notable changes to Clashit are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.10.1] - 2026-12-31

### Fixed
- Check for Clashit and Mihomo updates using their official GitHub release pages so a shared IP's REST API quota cannot block update checks. Each component makes one request when it is up to date. Download verification remains in place.
- After a failed app update check, wait an hour before retrying automatically. Manual checks remain available.

## [0.10.0] - 2026-12-31

### Added
- Manage Geo databases and rule sets in Rule Resources. Update remote rule sets individually or in batches, refresh shared templates as a group, and view the last snapshot for each profile revision while offline.
- Choose a node from any applied profile for a single manual update. An isolated Mihomo process handles downloads even when the main core is stopped. If the node fails, switch nodes and retry the remaining items. Node selection is unavailable while Clashit TUN is active.
- Stage verified rule sets and Geo databases for a restart now or the next normal start of the same profile revision. Clashit attempts to restore the previous files if activation fails.

### Changed
- Manual profile switches now run exit checks in the background after the core starts. An inconclusive check leaves the selected profile active for review.

### Fixed
- Cancel late rule snapshot requests when the core stops to prevent a crash during restarts.

## [0.9.2] - 2026-12-31

### Fixed
- Clashit now hides its Dock icon when both the main window and Settings are closed and the option is enabled. Reopening either window restores the icon. Minimizing a window or opening the menu bar panel leaves the Dock icon unchanged.

## [0.9.1] - 2026-12-30

### Changed
- Removed Back and Forward from the toolbar. Both commands remain available in the macOS menu bar.

### Fixed
- The collapsed sidebar now hides the profile switcher's arrows and centers the icon above the navigation items.

## [0.9.0] - 2026-12-30

### Changed
- Switch profiles at the top of the sidebar and manage them in Profiles. Overview now leads with traffic when the core is stopped and shows routing controls when it is running.
- Use Back and Forward to revisit pages, including with the sidebar collapsed. The toolbar shows core status across pages.
- The default theme uses blues from the app icon. The profile switcher displays the same mountain without the tile. Smaller type leaves more room in the sidebar, charts and lists.
- Requests has a collapsible filter panel. Empty results offer a way to clear the search or filters. Subscription fields flag invalid addresses before submission.

### Removed
- Removed the command palette and app-specific keyboard shortcuts. Standard macOS editing, settings and dialog shortcuts remain available.

## [0.8.1] - 2026-12-29

### Added
- Open Geo Databases with ⌘9 to download, import, verify or remove GeoIP, GeoSite and ASN files for an active or pending profile without switching profiles.

### Fixed
- Profile review reuses the revision's Geo databases during isolated validation and keeps newly downloaded files for activation.
- Wait for Mihomo to load remote rule and proxy providers before testing HTTPS connectivity. Report provider failures and timeouts separately, and restore the previous profile when a trial fails.
- Keep validation errors visible on pending profiles and report observed REALITY handshake failures for single-node configurations.

## [0.8.0] - 2026-12-29

### Added
- Choose full configuration or custom rules per subscription. Custom rules keep the subscription's nodes and supported providers while a shared template supplies groups, routing and DNS. Mihomo refreshes remote node providers.
- Create a personal copy of the balanced template, edit it visually and review a redacted YAML preview. Save exceptions to one subscription or share rules across subscriptions.
- Use built-in offline rules and optional community rule updates. Roll back a template for one subscription without changing the others.

### Changed
- Browse one proxy group at a time. Two to six groups use tabs when they fit. Larger sets and narrow windows use a sidebar. The overview, search and latency tests still cover multiple groups.
- Existing subscriptions keep their full configuration. Clashit saves an encrypted copy of the profile library before migration and remembers selections separately for each mode and template.

## [0.7.3] - 2026-12-29

### Added
- Enable **Always identify processes** in Settings → Network & Core → Requests to look up the originating process for each new connection without restarting Mihomo. The setting is off by default and persists across launches. An explicit `find-process-mode` in a profile takes precedence.

### Changed
- The built-in direct profile now follows the same preference as imported profiles. With the switch off, Mihomo looks up processes only when routing rules require it.

## [0.7.2] - 2026-12-29

### Fixed
- Closing the main window now pauses live tables, charts, timers and usage queries. Reopening it shows current data. Core monitoring and traffic history continue in the background.
- Network interface sampling stops while both the main window and menu bar panel are hidden, unless the menu bar speed display is enabled.
- The menu bar proxy picker builds a native menu on demand and releases its items after dismissal, reducing CPU and memory use with large subscriptions.

## [0.7.0] - 2026-12-29

### Added
- Choose from 11 themes, each with matching light and dark palettes and its own accent color.
- Switch between list and grid layouts in Proxies. Clashit remembers the last layout you used.

### Changed
- Refreshed the main window, Settings and menu bar popover with lighter typography, consistent toolbars and compact empty states.
- Reduced work during scrolling by reusing visible rows and skipping redundant updates when the core returns unchanged proxy data.
- Latency readings update as probes finish. When sorting by latency, results reorder once when a batch ends or is cancelled. Completed readings are retained.

### Fixed
- Aligned hover and selection backgrounds on toolbar buttons and tabs.

## [0.6.0] - 2026-12-28

### Added
- **English & Simplified Chinese localization (`ClashL10n`)**: Complete `en` and `zh-Hans` string and pluralization catalogs across `Clashit`, `ClashCore`, and `TunnelKit`.
- **Live in-app language switching**: Switch between Follow System, English, and Simplified Chinese in Settings without restarting the app, synchronized with `AppleLanguages`.
- **Localized XPC helper errors**: Structured `TunnelWireError` encoding for `ClashitTunnel` so TUN helper diagnostics localize cleanly across XPC boundaries.
- **Localization regression tests**: Full catalog parity checks (`LocalizationTests`) and bilingual UI layout verification (`LocalizationUITests`).

### Fixed
- Fixed `lipo -verify_arch` argument ordering on macOS 15 in `Scripts/prepare-mihomo.sh` and `AppUpdater`.
- Refined English layout spacing across the main window, sidebar, menu bar popover, and settings views.

## [0.5.1] - 2026-12-27

### Added
- **Built-in App Updater**: Checks GitHub Releases automatically (every 24h) or on demand, verifies SHA-256 digests, architecture, strict code signature, and Team ID, then replaces the bundle cleanly or reveals the verified archive in Finder.
- **macOS Lifecycle & Integration**: Launch at Login (`SMAppService.mainApp`), Auto-start on launch restoring the last takeover mode, Hide Dock icon when windows are closed, and customizable System Proxy bypass list.
- **Sleep/Wake & Network Change Monitoring**: `LifecycleMonitor` pauses error accounting across sleep and immediately refreshes adapter and proxy status on network changes.
- **CI & Release Workflows**: Added GitHub Actions workflows for automated testing, packaging, optional Developer ID signing/notarization, and Release publishing.

### Fixed
- Hardened Mihomo core and TUN helper lifecycle, orphaned child-process cleanup, and YAML editor ergonomics.
- Fixed macOS 15 Swift 6 compiler compatibility and release workflow `RUNNER_TEMP` handling.

## [0.5.0] - 2026-12-26

### Added
- **Native macOS 14+ Mihomo Client**: Built with Swift 6, SwiftUI, AppKit, and SystemConfiguration, managing only its own Mihomo subprocess.
- **Alpine UI & Themes**: Six opaque sidebar themes (Alpine, Jade, Violet, Amber, Rose, Graphite), independent light/dark mode, SwiftUI-drawn regional landscapes, live traffic oscilloscope (1/5/10 min), menu bar popover, and optional live rate readout.
- **Managed Mihomo Core**: Bundled offline-ready Mihomo (`v1.19.36`) with verified official updates, immediate or deferred activation, automatic crash rollback, and manual version fallback, alongside external core support.
- **Privilege-Separated TUN Smart Takeover**: `ClashitTunnel` LaunchDaemon via `SMAppService` and XPC with strict code-signing checks, private/LAN/multicast exclusions, and safe system proxy restoration.
- **Encrypted Profile Vault & Safe Review**: AES-GCM encrypted `library.sealed` (Login Keychain key), pending/active/verified revision history, isolated `mihomo -t` validation, transactional trial & rollback, and explicit consent before enabling local DNS listeners.
- **Observability & Diagnostics**: Request Viewer with multi-filter and sanitized CSV export, hourly SQLite traffic history (`traffic.sqlite3`), proxy latency benchmarks, single-node connection/DNS verification, built-in zero-internet Loopback Self-Test, and Exit Proof checks.
