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
- **Self-hosted Cloudflare relay (`relay/`, V0.6-B)**:
  - Single-owner deployment model; maintainers operate no shared relay.
  - Owner bearer secret (`OWNER_TOKEN`), VAPID keys, and optional `ntfy` tokens are provisioned as Worker secrets — never committed to source control or `wrangler.jsonc`.
  - Bearer comparisons use SHA-256 constant-time XOR; pairing tokens are single-use, expiring (10 min), and stored hashed.
  - Paired devices receive scoped tokens (`device` role) and cannot modify owner preferences, create pairing tokens, list/revoke devices, or trigger test notifications.
  - Outbound `ntfy` URLs block HTTP and private/loopback/link-local hosts (SSRF protection); Web Push endpoints are restricted to HTTPS on known browser push service domains.
  - Request bodies are bounded to 16 KB, upstream responses are UTF-8 byte-bounded, `Retry-After` backoff is honored, and Worker observability logs default to disabled.
  - **Mobile PWA (`relay/public/`, V0.6-C)**: Strict `Content-Security-Policy` (`default-src 'self'`, zero inline scripts/handlers), `Referrer-Policy: no-referrer`, `X-Frame-Options: DENY`, safe DOM text rendering (`textContent`), `http:`/`https:`-only external links, atomic single-use pairing claims, no admin tokens bundled in frontend assets or URLs/QR codes, and Service Worker exclusion of all authenticated/sensitive routes.

## Reporting a Vulnerability

Please **do not** open a public issue for security vulnerabilities. Instead, report privately via GitHub Security Advisories on this repository once public, or contact the repository maintainer directly.
