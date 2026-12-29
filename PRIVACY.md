# Privacy Policy

ResetRelay is designed to run locally on your Mac with minimal data collection.

## What ResetRelay Collects
- **Nothing.** ResetRelay has no developer-operated backend, no analytics, no telemetry, and no crash reporting.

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
- **Optional `ntfy` Bearer token**: Stored in your **macOS Keychain** (`kSecAttrAccessibleAfterFirstUnlock`).
- **Cached events & notification ledger**: Stored locally as JSON at `~/Library/Application Support/ResetRadar/radar_state.json`.

## Accounts & Credentials
Personal Codex integration (V0.2+) is **optional and disabled by default**. When enabled, ResetRelay runs short-lived read-only `codex app-server` queries (`account/read`, `account/rateLimits/read`) using your existing local Codex CLI authentication.
- ResetRelay does **not** extract authentication tokens, read `~/.codex/auth.json`, or inspect browser cookies.
- Account identities are hashed with SHA-256 in memory; raw email addresses are neither displayed in the main popover nor stored in the local cache.
- Personal account data is **never** sent to public reset-tracking providers.
- You can disable integration or clear cached personal data at any time from **Settings → Personal Codex Integration**.
- **Optional automatic redemption (V0.4+)**: Disabled by default. When explicitly enabled for the active account, ResetRelay stores a SHA-256 account fingerprint and a bounded local redemption transaction ledger (`redemptionLedger`, max 50 entries) inside `radar_state.json`. No credentials or raw email addresses are stored or transmitted.
