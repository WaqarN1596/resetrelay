# Privacy Policy

ResetRelay is designed to run locally on your Mac with minimal data collection.

## What ResetRelay Collects
- **Nothing.** ResetRelay has no developer-operated backend, no analytics, no telemetry, and no crash reporting.

> **Local-first note:** ResetRelay is fully functional locally on your Mac. The overall system is **not exclusively local** if you explicitly opt in to optional `ntfy` notifications or deploy your own self-hosted Cloudflare Worker relay (`relay/`).

## Optional Self-Hosted Cloudflare Relay (`relay/`, V0.6-B)
If you choose to deploy `relay/` under **your own Cloudflare account**:
- Stored in **your own** Cloudflare D1 database: public reset forecasts/events, provider cache metadata (`ETag`, hashes, timestamps), notification preferences, hashed device/pairing tokens, delivery deduplication keys, Web Push subscription endpoints/encryption keys (removed when a device is revoked or returns `404`/`410`), and — if you leave `VAPID_*` secrets blank — a unique auto-generated P-256 VAPID keypair (`meta.vapid_keypair`) used strictly to sign your Worker's Web Push requests. Private keys are never returned by any HTTP endpoint.
- If you additionally enable optional `ntfy` on the relay, your relay sends public alert text and optional source links to your configured HTTPS `ntfy` server.
- **Never sent to or stored in the relay:** Codex credentials, session tokens, browser cookies, email addresses, personal usage limits, banked reset IDs, or auto-redemption authorization.
- **Optional Mobile PWA (`relay/public/`, V0.6-C):** Served directly from your own Cloudflare Worker origin with zero external fonts, analytics, or third-party scripts. The Service Worker caches static assets and **only** public `GET /api/v1/snapshot` and `GET /api/v1/events` responses for offline viewing. Auth/pairing/preference/subscription endpoints are **never** cached by the Service Worker. Pairing/owner tokens are stored only in your browser's `localStorage` on explicit action and cleared on Disconnect.

## Outgoing Network Requests
ResetRelay sends read-only HTTP `GET` requests (with an identifying `User-Agent`) to the public data providers you keep enabled in Settings:
- `codex-reset.com`
- `tibosay.com`
- `codex-resets.com`
- `gpt-resets.com`

If you **explicitly enable** optional personal phone notifications via `ntfy`, ResetRelay sends HTTP `POST`/`DELETE` requests containing only the alert title, generic message text, opaque random sequence ID (for scheduled reminders), and optional source URL to your configured HTTPS `ntfy` server and topic. ResetRelay **never** sends Codex credentials, session tokens, cookies, raw account identities, email addresses, or backend banked-reset credit IDs to `ntfy`.

> **Topic privacy note:** An unlisted topic name on `ntfy.sh` reduces discoverability but is **not** equivalent to an authenticated private topic. Use a self-hosted `ntfy` server or access-controlled topic with a Keychain-stored Bearer token if you require stronger privacy.

## Local Storage
- **Preferences**: Stored in macOS `UserDefaults` (excluding tokens).
- **Optional `ntfy` Bearer token & Relay `OWNER_TOKEN`**: Stored in your **macOS Keychain** (`kSecAttrAccessibleAfterFirstUnlock`), never in `UserDefaults`, JSON caches, QR codes, or URLs.
- **Phone pairing QR codes (`#pair=<code>`)**: Place the single-use, 10-minute pairing code in the URL hash fragment so browsers never transmit it in HTTP requests or access logs. `OWNER_TOKEN` is never included in pairing URLs or QR codes.
- **Cached events & notification ledger**: Stored locally as JSON at `~/Library/Application Support/ResetRadar/radar_state.json`.

## Accounts & Credentials
Personal Codex integration (V0.2+) is **optional and disabled by default**. When enabled, ResetRelay runs short-lived read-only `codex app-server` queries (`account/read`, `account/rateLimits/read`) using your existing local Codex CLI authentication.
- ResetRelay does **not** extract authentication tokens, read `~/.codex/auth.json`, or inspect browser cookies.
- Account identities are hashed with SHA-256 in memory; raw email addresses are neither displayed in the main popover nor stored in the local cache.
- Personal account data is **never** sent to public reset-tracking providers.
- You can disable integration or clear cached personal data at any time from **Settings → Personal Codex Integration**.
- **Optional automatic redemption (V0.4+)**: Disabled by default. When explicitly enabled for the active account, ResetRelay stores a SHA-256 account fingerprint and a bounded local redemption transaction ledger (`redemptionLedger`, max 50 entries) inside `radar_state.json`. No credentials or raw email addresses are stored or transmitted.
