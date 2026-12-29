# ResetRelay

A lightweight, native macOS menu bar application (`LSUIElement`) that passively monitors OpenAI Codex global usage-limit resets, tracks public forecasts, and delivers native macOS (and optional iPhone) notifications when meaningful events happen.

> **Disclaimer:** ResetRelay is an independent community utility and is **not** affiliated with or endorsed by OpenAI.

## Features

- **Glanceable menu bar radar**: Vector icon with distinct shapes and semantic tints for idle, high likelihood, official hint, announced, rolling out, reported reset, banked reset, and stale/offline states.
- **Display modes & tooltips**: Icon only, probability %, time since last reset, or automatic (compact during normal operation), plus hover tooltips.
- **Compact popover**: Current status, 24h/48h forecast with independent `tibosay.com` comparison, historical peak hours in your local timezone, latest `@thsottiaux` signal, last reported reset with corroboration details, and direct link to your Codex usage dashboard.
- **Optional iPhone notifications (`ntfy`)**: Free, open-source, zero-backend push notifications using a single HTTP `POST` per alert (optional Bearer token stored securely in **macOS Keychain**).
- **Persistent unseen-reset badge**: Survives app restarts and stays visible independently of the temporary highlight duration until acknowledged.
- **Ultra-lightweight**: Pure Swift/SwiftUI/AppKit (`macOS 13+`, universal `arm64` + `x86_64`), single `URLSession`, conditional `ETag`/`Last-Modified` requests, content-hash unchanged skipping, on-demand history fetching, timer tolerance for wakeup coalescing, and atomic local JSON caching. No Electron, browser, local server, or account required.

## Data Sources & Attribution

- **Primary**: `Data: codex-reset.com` — <https://codex-reset.com/> (OpenAPI 3.1, forecast, timeline, `@thsottiaux` feed; strictly polled `>= 60s` with identifying `User-Agent`).
- **Secondary**: `tibosay.com` — <https://tibosay.com/> (cross-check, independent `oracle` estimate, Tibo `radar`, OpenAI status mirror).
- **Secondary**: `codex-resets.com` — <https://codex-resets.com/> (lightweight status & history corroboration with strong `ETag`).
- **Optional Tertiary**: `gpt-resets.com` — <https://gpt-resets.com/rss/resets.xml> (RSS 2.0 corroboration).

See [RESEARCH.md](RESEARCH.md) for full provider evaluation and schema notes.

## Optional iPhone Notifications (`ntfy`)

Why `ntfy` instead of Pushover or a custom backend?
- **Free & open-source** (official iOS app on the App Store, optional self-hosting).
- **Zero polling & zero backend** — ResetRelay sends one fire-and-forget HTTP `POST` when a selected alert fires.
- **Pushover** ($5 one-time iOS app) is a solid alternative if you prefer it, but `ntfy` requires no purchase or account setup.

Setup:
1. Install **ntfy** on your iPhone and subscribe to a hard-to-guess private topic (e.g., `codex-reset-<random>`).
2. Open **ResetRelay → Settings → Phone Notifications (ntfy)**.
3. Enable the toggle, enter your server URL (default `https://ntfy.sh`) and topic, and optionally paste a Bearer token (stored in macOS Keychain).
4. Click **Send Test**.

> **Note:** Because there is no cloud backend, phone notifications require your Mac to be **awake and connected to the internet**.

## Build & Install

### Requirements
- macOS 13.0 or newer
- Xcode 15+ (Swift 5.9+)

### Run Unit Tests
```bash
swift test
```

### Build Universal Release App
Open `ResetRadar.xcodeproj` in Xcode and build the `ResetRadar` scheme, or run:

```bash
xcodebuild -project ResetRadar.xcodeproj -scheme ResetRadar -configuration Release -derivedDataPath build/DerivedData build
```

Drag `build/DerivedData/Build/Products/Release/ResetRadar.app` (displays as **ResetRelay**) into `/Applications`.

## Signing, Notarization & Distribution Notes

Local builds are ad-hoc signed (`Sign to Run Locally`). Before publishing binaries on GitHub:
1. Select your **Apple Developer Team** in Xcode.
2. Enable **Hardened Runtime** and sign with a **Developer ID Application** certificate.
3. Notarize and staple the `.app`/`.dmg` via `xcrun notarytool` and `xcrun stapler`.
4. `SMAppService` launch-at-login requires proper signing and placement in `/Applications`.

## Roadmap

- **V0.1 (Completed)**: Public reset monitoring, dual `codex-reset.com` forecasts, dynamic signal classification, native & optional `ntfy` iPhone notifications, custom icon, CI workflow.
- **V0.2 (Completed)**: Optional local Codex CLI (`app-server`) personal usage & reset verification (strictly read-only).
- **V0.3 (Completed)**: Banked reset expiration management, configurable reminders (`24h`/`6h`/`1h`/`15m`), and compact usage pacing calculator (read-only).
- **V0.4 (Completed)**: Opt-in automatic banked reset redemption with 8 safety gates, one-shot deadline timer, two-snapshot confirmation, and durable idempotency ledger (`v0.4.0`).
- **V0.5 (Completed)**: Cross-platform notification architecture research.
- **V0.6-A (Completed)**: Simplified `ntfy` personal phone notifications with native QR-code setup and advance-scheduled banked expiry reminders (`v0.6.0-a`).
- **V0.6-B (Completed)**: Optional self-hosted Cloudflare Worker relay under `relay/` (public reset monitoring, D1 storage, RFC 8291-verified Web Push, optional HTTPS `ntfy`, independent per-destination/channel retry dedup, atomic pairing, CSP/security headers — `v0.6.0-b`).
- **V0.6-C (Branch `feature/mobile-pwa`)**: Zero-dependency Mobile PWA (`Overview`, `History`, `Alerts`) served alongside the Worker via static assets (`relay/public/`), with offline snapshot caching, Home Screen install guidance, Web Push subscription management, and light/dark system appearance.
- **V0.6-D (Planned)**: One-click Deploy to Cloudflare, QR pairing wizard, and Mac relay integration. See [ROADMAP.md](ROADMAP.md).
- **V0.7–V1.0 (Planned)**: Onboarding, polish (including quiet hours), validation, signing/notarization, and public release.

## Known Limitations

- Public trackers cannot verify individual personal Codex quota resets — reports are explicitly labeled as public tracker reports.
- Existing local storage stays under `~/Library/Application Support/ResetRadar/` and bundle ID `com.resetradar.app` to preserve user preferences, cache, and notification history across the rename to **ResetRelay**.

## License

MIT — see [LICENSE](LICENSE).
