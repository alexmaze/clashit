# Clashit Architecture & Technical Guide

This document covers Clashit's module structure, local data and security boundaries, configuration transaction pipeline, privilege-separated TUN design, and manual verification workflows.

## Module Layout

Clashit is structured as a Swift 6 SwiftPM package targeting macOS 14+:

| Target | Responsibility |
| --- | --- |
| [`ClashCore`](../Sources/ClashCore) | Mihomo subprocess lifecycle (`Engine`), HTTP controller API (`Controller`), loopback self-test (`Loopback`), system proxy backup/restore (`SystemProxy`), encrypted profile vault (`ProfileStore`, `ProfileLibrary`), runtime YAML synthesis (`RuntimePlan`, `DNSPolicy`, `Listener`), exit verification (`ExitProof`), traffic metering & SQLite history (`Traffic`, `History`), managed core updates (`KernelManager`, `KernelStore`, `KernelUpdater`), and app updates (`AppUpdater`). |
| [`Clashit`](../Sources/Clashit) | Main-actor observable SwiftUI + AppKit client (`Client`), window chrome & sidebar (`WindowChrome`), overview, themes & shared empty states (`Overview`, `EmptyState`, `Scope`, `Theme`), menu bar popover (`MenuContent`, `StatusMark`), profile review & YAML editor (`ProfileReview`, `YAMLEditor`), diagnostics & traffic history (`DiagnosticViews`, `HistoryView`), and macOS lifecycle integration (`AppIntegration`, `LifecycleMonitor`, `Tunnel`). |
| [`ClashL10n`](../Sources/ClashL10n) | Thread-safe, SwiftUI-observable localization engine (`L10n`, `Localization`) supporting live in-app switching across `en` and `zh-Hans`, synchronized with `AppleLanguages`. |
| [`ClashitTunnel`](../Sources/ClashitTunnel) | Privilege-separated LaunchDaemon helper registered via `SMAppService` that allocates `utun` interfaces and manages routes over XPC. |
| [`TunnelKit`](../Sources/TunnelKit) | Shared XPC protocol definitions and localized structured errors (`TunnelWireError`) between `Clashit` and `ClashitTunnel`. |
| [`TunDevice`](../Sources/TunDevice) | Minimal C wrapper for macOS `utun` socket allocation (`TunDevice.c`). |
| [`ProcessSupport`](../Sources/ProcessSupport) | Bounded child process execution and capture utilities (`ChildProcess.swift`). |
| [`ClashCoreTests`](../Tests/ClashCoreTests) & [`ClashitTests`](../Tests/ClashitTests) | Isolated unit, integration, localization parity, and offscreen UI tests using temporary directories, loopback ports, and injected test keys. |

## Local Storage & Security Boundaries

All application state lives under `~/Library/Application Support/Clashit/`:

- **Encrypted profile vault (`library.sealed`):** Stores raw subscription/imported YAML, user overrides, explicit authorizations (such as local DNS listener approval), pending candidates, switch records, and verification evidence using **AES-GCM**. The encryption key is stored in the local macOS Login Keychain. Ad-hoc re-signing changes the binary's code signature identity, so macOS may prompt again for Keychain access after replacing an ad-hoc build.
- **Runtime configuration synthesis ([`RuntimePlan.swift`](../Sources/ClashCore/RuntimePlan.swift)):** Unifies client-managed fields (mixed port, controller, mode, TUN), rule precedence, and DNS dependencies. The Mihomo external controller binds to a separate ephemeral loopback port with a random bearer secret. Temporary plaintext runtime configs are created with `0600` permissions and removed once the core is ready or fails; stale temporary files in known version directories are swept on launch.
- **Managed kernels (`Kernels/`):** Stores downloaded Mihomo binaries. Retains the active version, the previous working version (for one-click rollback), and the bundled offline kernel inside `Clashit.app`.
- **Traffic history (`traffic.sqlite3`):** Stores unencrypted hourly aggregates (process name, policy name, domain, byte counters) retained for today plus the previous 29 local calendar days. Never stores individual request paths, full URLs, headers, or HTTP/TLS payloads.
- **System proxy backup (`proxy-backup.plist`):** Records per-protocol proxy settings before Clashit enables System Proxy so each protocol can be restored independently without overwriting unrelated changes made by other apps.
- **Explicit non-goals:** Clashit does not perform TLS MITM decryption, expose remote control APIs, auto-import external relative-path files referenced by untrusted YAML, or convert Base64 node lists.

## Configuration Pipeline & Safety Guarantees

1. **Staging & Review:** Every subscription update (HTTPS only, max 8 MB UTF-8 YAML; auto-check intervals of 1/6/12/24 h with 15 min failure backoff) or local import enters a **Pending** queue rather than silently overwriting the active config. Each profile keeps up to 3 previously applied versions and 3 pending candidates. Metadata-only refreshes (usage/expiration with identical YAML) update in place; content changes require user review.
2. **Local DNS Consent:** If a profile declares its own DNS listener, **Profiles → Review** highlights the effective fields and requires explicit consent before Clashit will start that listener. Wildcard binds (`0.0.0.0` / `::`) are shown narrowed to loopback (`127.0.0.1` / `::1`). Authorization can be revoked anytime when the core is stopped.
3. **Transactional Activation & Rollback:** Before switching, Clashit runs `mihomo -t` in an isolated directory and writes an encrypted trial record. A reviewed version is committed with its mode and node selections once the core starts and routing settings are applied. Startup failures trigger recovery of the last committed version. Unattended template upgrades still require successful exit verification.
4. **Priority Rules:** Custom rules added from the Request Viewer or Rules page are stored in an independent override field ahead of subscription rules, so they survive subscription refreshes (active in Rule mode only).
5. **Exit Proof & Node Verification:** Actual HTTPS connectivity through both HTTP and SOCKS5 listeners (and System Proxy or TUN when enabled) is verified via [`ExitProof.swift`](../Sources/ClashCore/ExitProof.swift). Manual switches run this check in the background after activation. Failures leave the profile active and can be retried from Profiles. Rules routing the probe target to `DIRECT` are not recorded as verified proxy exits.

## Privilege-Separated TUN Smart Takeover

TUN mode is optional and requires `Clashit.app` to be installed in `/Applications`.

### Trust Boundary

- `ClashitTunnel` is registered via `SMAppService` under **System Settings → General → Login Items & Extensions**.
- The privileged helper **only** creates the `utun` virtual interface, configures its address and routing table, and passes the file descriptor over XPC to the unprivileged user-space `mihomo` process.
- The helper never receives subscription URLs, YAML configs, executable paths, or arbitrary commands.
- Both endpoints verify the peer's code signature within the same app bundle, and the helper restricts callers to the active console user.
- Default routes exclude loopback, private RFC 1918 networks, link-local, CGNAT (`100.64.0.0/10`), and multicast ranges; IPv6 captures `2000::/3`. Additional CIDR exclusions can be configured in Settings.
- Disabling TUN keeps the helper registered and restores Clashit's prior System Proxy settings if the network service and proxy state have not changed externally.

### Manual TUN CLI Verification

For developers and release verification, the installed binary exposes `--tun-service` subcommands:

```sh
# Query service registration status (read-only)
/Applications/Clashit.app/Contents/MacOS/Clashit --tun-service status

# Explicit registration / unregistration (normally managed in Settings)
/Applications/Clashit.app/Contents/MacOS/Clashit --tun-service register
/Applications/Clashit.app/Contents/MacOS/Clashit --tun-service unregister
```

Two interactive live-network verification commands temporarily modify local routes using an isolated temporary directory and the built-in direct profile to verify public routing, LAN bypass, HTTPS response codes, and teardown restoration (`verify-proxy` also tests System Proxy handoff and restoration):

```sh
/Applications/Clashit.app/Contents/MacOS/Clashit --tun-service verify
/Applications/Clashit.app/Contents/MacOS/Clashit --tun-service verify-proxy
```

> Run these only in a clean test environment with no other active VPN/proxy and after stopping Clashit's running core. Both commands abort early if an existing proxy or `utun` route is detected.

## Icon & Menu Bar Asset Verification

- The app icon and profile switcher share [`IconArtwork.swift`](../Sources/Clashit/IconArtwork.swift). [`Scripts/Icon.swift`](../Scripts/Icon.swift) exports the icon set with its porcelain background. The switcher draws the same mountain on transparency.
- The 18 × 18 pt menu bar template glyph (hollow when idle, solid when active) is drawn by [`Sources/Clashit/StatusMark.swift`](../Sources/Clashit/StatusMark.swift).

After building `dist/Clashit.app`, inspect the rendered `.icns` and 1×/2× menu bar bounds:

```sh
swiftc -swift-version 6 Sources/Clashit/StatusMark.swift Scripts/IconPreview.swift -o .build/check-icons
.build/check-icons
```

This generates `dist/Clashit-Icons.png` on a simulated menu bar background.

## Acceptance Checklists

- [Mihomo Kernel Acceptance Checklist](Kernel-Acceptance.md)
- [Configuration Handling Acceptance Notes](Configuration-Acceptance.md)
