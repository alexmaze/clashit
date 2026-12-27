# Security Policy

## Supported Versions

Security fixes are applied to the latest minor release on the `main` branch.

| Version | Supported |
| --- | --- |
| 0.6.x | Yes |
| < 0.6.0 | No |

## Reporting a Vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities.

Instead, report vulnerabilities privately through [GitHub Security Advisories](https://github.com/alexmaze/clashit/security/advisories/new). Please include:

- Affected component (e.g., `ClashitTunnel` XPC helper, encrypted profile vault, `AppUpdater`, `KernelUpdater`, system proxy management, or configuration parsing)
- Clashit version, macOS version, and CPU architecture
- Clear reproduction steps or a minimal proof of concept
- Potential impact and any suggested remediation

We aim to acknowledge reports promptly and coordinate a fix before public disclosure.

## Security Boundaries & Scope

Clashit is designed around narrow local trust boundaries:

- **Profile vault:** Stored encrypted at rest (`library.sealed`, AES-GCM) with its key in the local macOS Login Keychain.
- **TUN helper (`ClashitTunnel`):** Runs as a privilege-separated LaunchDaemon via `SMAppService`. It only allocates the `utun` descriptor and configures routes, verifies peer code-signing identity within the same app bundle and console-user ownership over XPC, and never receives subscriptions, YAML, or executable commands.
- **Updates:** Both app updates (`AppUpdater`) and managed Mihomo core updates (`KernelUpdater`) restrict downloads to GitHub HTTPS hosts, verify SHA-256 digests, validate architecture, and run code-signing/pre-flight checks before activation.
- **Local DNS & listeners:** Explicit user review and consent are required before starting a profile-declared DNS listener; wildcard binds are narrowed to loopback with diffs highlighted beforehand.

### Out of Scope

- Vulnerabilities inside upstream [Mihomo](https://github.com/MetaCubeX/mihomo) itself (please report those directly to MetaCubeX)
- Malicious or untrusted proxy subscriptions imported voluntarily by the user
- Unencrypted local traffic aggregates in `traffic.sqlite3` (intentionally documented as unencrypted hourly counters without URLs or payloads)
