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

If you **explicitly enable** optional iPhone notifications via `ntfy`, ResetRelay sends a single HTTP `POST` containing the alert title, summary text, and optional source URL to your configured `ntfy` server and topic when an enabled alert fires.

## Local Storage
- **Preferences**: Stored in macOS `UserDefaults` (excluding tokens).
- **Optional `ntfy` Bearer token**: Stored in your **macOS Keychain** (`kSecAttrAccessibleAfterFirstUnlock`).
- **Cached events & notification ledger**: Stored locally as JSON at `~/Library/Application Support/ResetRadar/radar_state.json`.

## Accounts & Credentials
In V0.1, ResetRelay does **not** access your OpenAI/ChatGPT account, browser cookies, or local Codex CLI credentials. Any future personal account integration (V0.2+) will remain strictly optional and use the local Codex CLI without extracting tokens or cookies.
