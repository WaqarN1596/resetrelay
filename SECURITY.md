# Security Policy

## Supported Versions

| Version | Supported |
| --- | --- |
| `0.1.x` | Yes |

## Security Practices

- Untrusted external API/RSS text is sanitized and length-bounded before display.
- XML parsing disables external entity resolution (`shouldResolveExternalEntities = false`).
- External links are restricted to `http`/`https` schemes.
- Optional `ntfy` Bearer tokens are stored in **macOS Keychain**, never in `UserDefaults` or JSON caches.
- Automatic development/simulation controls are excluded from production Release builds via `#if DEBUG`.
- **Automatic banked reset redemption (V0.4+)**: Strictly opt-in and disabled by default. Requires explicit authorization bound to the active account's SHA-256 fingerprint, two agreeing fresh snapshots, an exact opaque `creditId`, a durable pre-write deterministic `idempotencyKey`, and in-session re-verification before invoking `account/rateLimitResetCredit/consume`. Unknown outcomes fail closed without blind retry.
- **Phone notifications (`ntfy`, V0.6-A)**: Remote servers must use HTTPS (plain HTTP allowed only for loopback hosts when explicitly opted in). Bearer tokens are stored in macOS Keychain and never included in QR codes. Advance-scheduled reminders use cryptographically random opaque `X-Sequence-ID` values and never transmit account hashes or credit IDs.

## Reporting a Vulnerability

Please **do not** open a public issue for security vulnerabilities. Instead, report privately via GitHub Security Advisories on this repository once public, or contact the repository maintainer directly.
