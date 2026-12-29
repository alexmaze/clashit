<div align="center">

<img src="docs/assets/icon.png" alt="Clashit icon" width="112" height="112" />

# Clashit

**A native macOS Mihomo (Clash Meta) client crafted with Swift 6 & SwiftUI.**

Privilege-separated TUN · Encrypted profile vault · Managed core & auto-rollback · Live traffic monitor

<p>
  <a href="README.md"><strong>English</strong></a> ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

<p>
  <a href="https://github.com/alexmaze/clashit/actions/workflows/ci.yml"><img src="https://github.com/alexmaze/clashit/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="https://github.com/alexmaze/clashit/releases"><img src="https://img.shields.io/github/v/release/alexmaze/clashit?display_name=tag&color=205fb9" alt="Release" /></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-blue.svg" alt="License: GPL-3.0" /></a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/overview-en-dark.png" />
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/overview-en-light.png" />
  <img src="docs/assets/overview-en-light.png" alt="Clashit Overview" width="860" />
</picture>

</div>

---

Clashit is a lightweight, security-conscious macOS client for [Mihomo](https://github.com/MetaCubeX/mihomo), built natively with Swift 6, SwiftUI, AppKit, and SystemConfiguration. It manages only the Mihomo subprocess it launches—leaving any other proxy clients or standalone cores untouched.

## Highlights

- **Appearance & navigation** — Choose from 11 themes, each with light and dark variants. Follow the system appearance or choose a fixed mode. Each theme sets its own accent color. Switch between list and grid views in Proxies and between **English and 简体中文** without restarting.
- **Proxy groups** — Browse one group at a time. Two to six groups use tabs when they fit, and larger sets use a sidebar. Search across groups, clear the search to return to your previous group, or open Overview to check each selection and test all matching nodes.
- **Managed Mihomo Core & Built-in App Updater** — Ships with an offline-ready Mihomo binary (or switch to your own external binary). Checks official releases every 24h, verifies SHA-256 digests and CPU architecture, pre-flights your config, supports immediate or deferred activation, and automatically rolls back if a new core fails to start. Clashit itself also checks GitHub Releases with SHA-256, architecture, and strict code-signing verification.
- **Privilege-Separated TUN Smart Takeover** — Optional `ClashitTunnel` LaunchDaemon registered via `SMAppService`. The helper only allocates `utun` and configures routes over XPC—it never sees subscriptions, YAML, or shell commands. Excludes loopback, LAN, link-local, CGNAT, and multicast ranges by default, supports custom CIDR exclusions, and cleanly restores System Proxy on disable.
- **Per-profile routing** — Keep a complete configuration or combine its nodes with a shared, editable template. The balanced preset provides ten groups, offline rules and optional community updates. [Template and rollback guide (Chinese)](docs/Rule-Templates.md)
- **Encrypted Profile Vault & Safe Review** — Profiles, overrides, authorizations, and verification records are encrypted at rest with **AES-GCM** (`library.sealed`) using a key in your macOS Login Keychain. Changes to effective subscription settings (HTTPS only, ≤ 8 MB) are staged for review; local DNS listeners require explicit consent with wildcard binds narrowed to loopback; changes activate transactionally with automatic rollback.
- **Deep Observability & Built-in Diagnostics** — Multi-filter Request Viewer (live + 500 recent connections, batch close, sanitized CSV export), 30-day hourly traffic history (`traffic.sqlite3`) by process, policy, and domain, concurrent latency benchmarks, single-node DNS/connection checks, Exit Proof verification, and a zero-internet 1.2 MB **Loopback Self-Test**.
- **Geo Databases** — Press `⌘9` to manage GeoIP, GeoSite and ASN files for active or pending profiles. Download, verify offline, import or move files to the Trash without switching profiles.
- **Seamless macOS Integration** — Launch at Login, optional auto-start restoring your last takeover mode, Hide Dock icon when windows are closed, customizable System Proxy bypass list, sleep/wake and network-change awareness, and full keyboard navigation (`⌘K` Command Palette).

## Gallery

<div align="center">
<table>
  <tr>
    <td align="center" width="46%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/menu-en-dark.png" />
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/menu-en-light.png" />
        <img src="docs/assets/menu-en-light.png" alt="Clashit Menu Bar Popover" width="380" />
      </picture>
      <br />
      <sub><strong>Menu Bar Popover</strong> — live rate curve, core toggle, routing mode, System Proxy & TUN</sub>
    </td>
    <td align="center" width="54%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/settings-en-dark.png" />
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/settings-en-light.png" />
        <img src="docs/assets/settings-en-light.png" alt="Clashit Settings & Themes" width="440" />
      </picture>
      <br />
      <sub><strong>Settings</strong> — 11 themes with matching accents, live language switching, Launch at Login, TUN & updates</sub>
    </td>
  </tr>
</table>
</div>

## Installation

### Download from GitHub Releases (Apple Silicon)

1. Download the latest `Clashit-v*-arm64.zip` (and optional `SHA256SUMS.txt`) from [GitHub Releases](https://github.com/alexmaze/clashit/releases).
2. Unzip and move **`Clashit.app`** into `/Applications`.
3. Launch Clashit from `/Applications`.

> [!NOTE]
> **Ad-hoc signing & Intel Macs:**
> - Current GitHub Release builds target **Apple Silicon (`arm64`)** and are **ad-hoc signed** (not notarized with an Apple Developer ID). On first launch, macOS Gatekeeper may block the downloaded app—open **System Settings → Privacy & Security** and click **Open Anyway**, or right-click `Clashit.app` → **Open**.
> - After replacing an ad-hoc signed build during an update, macOS may ask you to re-approve **Login Keychain** access or re-enable the **TUN helper** in Login Items.
> - On **Intel (`x86_64`)** Macs, please [build from source](#build-from-source) (the build script automatically fetches and verifies the matching `amd64` Mihomo binary).

## Quick Start

1. **Try the built-in Loopback Self-Test (no subscription needed)** — On the Overview page, click **Loopback Test** (`回环实测`). Clashit launches its bundled Mihomo core offline, transfers ~1.2 MB bidirectionally over HTTP `CONNECT` between two loopback endpoints with byte-for-byte verification, and leaves the core running so you can inspect the traffic in **Requests** and **Diagnostics**—without touching external networks or System Proxy.
2. **Import a profile** — Drag and drop a trusted UTF-8 YAML file onto the window (`⌘O`), or open **Profiles** to add an HTTPS subscription.
3. **Review & activate** — Inspect the parsed summary, effective fields, and any local DNS consent prompts in **Profiles → Review**, then activate and press `⌘R` to start the core.
4. **Route traffic** — Configure apps manually with the mixed HTTP/SOCKS5 port (`127.0.0.1:7890`, falling back to `17890` if occupied), enable **System Proxy**, or turn on **TUN Smart Takeover**.
5. **Identify processes (optional)** — **Settings → Network & Core → Requests → Always identify processes** is off by default. Mihomo normally looks up processes only when routing rules require it. Turning this on checks each new connection and adds CPU overhead. Existing connections keep their original labels. An explicit `find-process-mode` in the profile takes precedence.

### Enabling TUN Smart Takeover

Using normal HTTP/SOCKS5 proxy or System Proxy does **not** require the TUN helper. To enable TUN:

1. Ensure `Clashit.app` is installed in `/Applications`.
2. Open **Settings → TUN Smart Takeover** (`⌘,`) and click **Register Helper Service**.
3. Allow **Clashit / ClashitTunnel** under **System Settings → General → Login Items & Extensions**.
4. Return to Clashit—once status shows **Authorized**, toggle **TUN** from the Overview page or Menu Bar.

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘K` | Open Command Palette (pages, proxy nodes, outbound mode, copy shell proxy command) |
| `⌘1` – `⌘9` | Switch sidebar pages in order |
| `⌘F` | Focus search in Requests, Proxies, Rules, or Logs (`Esc` to clear / unfocus) |
| `⌃⌘S` | Collapse or expand the sidebar |
| `⌘O` | Import a local YAML profile |
| `⌘R` | Start or stop the Mihomo core |
| `⌘,` | Open Settings |
| `⌘Q` | Restore System Proxy and quit (closing the main window keeps Clashit in the menu bar) |

## Security & Privacy Boundaries

- **Process isolation:** Only manages its own child Mihomo process; never kills or alters external Clash/Mihomo instances.
- **Encrypted profile storage:** Raw YAML, overrides, and authorizations live in AES-GCM encrypted `library.sealed` under `~/Library/Application Support/Clashit/`, keyed in the macOS Login Keychain. Temporary runtime YAML uses `0600` permissions and is deleted after startup.
- **Traffic history transparency:** `traffic.sqlite3` stores unencrypted hourly counters (process, policy, domain, bytes) for 30 calendar days—never full URLs, request paths, headers, or HTTP/TLS payloads. History can be cleared in one click from the Traffic page.
- **Non-goals:** No TLS MITM decryption, no remote controller exposure (loopback-only with random secret), no auto-loading of relative external files from untrusted YAML, and no Base64 node-list conversion.

For deep architectural details, TUN XPC verification, and acceptance checklists, see [docs/Architecture.md](docs/Architecture.md) and [SECURITY.md](SECURITY.md).

## Build from Source

Requires **macOS 14+** and the **Swift 6** toolchain (Xcode 16+ or Command Line Tools). The first build fetches the pinned [Yams](https://github.com/jpsim/Yams) package via SwiftPM, and `Scripts/build.sh` downloads and SHA-256-verifies the locked Mihomo binary specified in [`Resources/Mihomo.lock.json`](Resources/Mihomo.lock.json) (or reuses archives placed in `.build/mihomo/` / `CLASHIT_KERNEL_CACHE`).

```sh
swift test
Scripts/build.sh
open dist/Clashit.app
```

- Build a debug bundle with `Scripts/build.sh debug`.
- Override signing identity or output path via `CLASHIT_SIGN_IDENTITY` and `CLASHIT_APP`.
- You can also open `Package.swift` directly in Xcode. See [CONTRIBUTING.md](CONTRIBUTING.md) for development guidelines.

## Credits & License

- **Clashit** is licensed under the [GNU General Public License v3.0](LICENSE).
- **Mihomo** (bundled core) is developed by [MetaCubeX](https://github.com/MetaCubeX/mihomo) and contributors under [GPL-3.0](Resources/Mihomo-LICENSE). The currently pinned release is `v1.19.36` ([source archive](https://github.com/MetaCubeX/mihomo/archive/refs/tags/v1.19.36.tar.gz) · [build workflows](https://github.com/MetaCubeX/mihomo/tree/v1.19.36/.github/workflows)).
- **Yams** is developed by [JP Simard](https://github.com/jpsim/Yams) and contributors under the MIT License.
