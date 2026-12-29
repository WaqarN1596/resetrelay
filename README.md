<div align="center">
  <img src="docs/icon.png" alt="ResetRelay icon" width="88" height="88" />
  <h1>ResetRelay</h1>
  <p>A lightweight, native macOS menu bar utility for tracking and managing Codex resets, with optional phone notifications and a self-hosted mobile companion.</p>
  <p>
    <a href="https://github.com/WaqarN1596/resetrelay/actions/workflows/ci.yml"><img src="https://github.com/WaqarN1596/resetrelay/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
    <img src="https://img.shields.io/badge/macOS-13%2B-000000?logo=apple" alt="macOS 13+" />
    <img src="https://img.shields.io/badge/arch-Apple%20Silicon%20%26%20Intel-555555" alt="Apple Silicon and Intel" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License" /></a>
  </p>
  <p>
    <a href="#installation">Install</a> ·
    <a href="#phone-notifications">Phone Notifications</a> ·
    <a href="#architecture">Architecture</a> ·
    <a href="relay/README.md">Relay Guide</a> ·
    <a href="docs/DEVELOPMENT.md">Development</a>
  </p>
  <p>
    <a href="https://deploy.workers.cloudflare.com/?url=https://github.com/WaqarN1596/resetrelay/tree/main/relay"><img src="https://deploy.workers.cloudflare.com/button" alt="Deploy to Cloudflare" /></a>
  </p>
</div>

> **Independent project:** ResetRelay is an open-source community utility and is **not** affiliated with, endorsed by, or sponsored by OpenAI.

---

## Screenshots

### macOS Menu Bar App
<p align="center">
  <img src="docs/screenshots/macos-popover-dark.png" alt="ResetRelay macOS Popover (Dark)" width="250" />
  &nbsp;&nbsp;
  <img src="docs/screenshots/macos-popover-light.png" alt="ResetRelay macOS Popover (Light)" width="250" />
  &nbsp;&nbsp;
  <img src="docs/screenshots/macos-usage-banked-dark.png" alt="ResetRelay macOS Personal Usage and Banked Resets (Demo Data)" width="250" />
</p>
<p align="center"><sub>Native SwiftUI macOS popover rendered offscreen: public status (dark &amp; light) and optional Personal Codex Usage + Banked Resets using sanitized <strong>demonstration data</strong>.</sub></p>

### Self-Hosted Mobile PWA
<p align="center">
  <img src="relay/docs/screenshots/overview-dark.png" alt="ResetRelay Mobile PWA Overview (Dark)" width="205" />
  &nbsp;&nbsp;
  <img src="relay/docs/screenshots/overview-light.png" alt="ResetRelay Mobile PWA Overview (Light)" width="205" />
  &nbsp;&nbsp;
  <img src="relay/docs/screenshots/history-dark.png" alt="ResetRelay Mobile PWA History" width="205" />
  &nbsp;&nbsp;
  <img src="relay/docs/screenshots/alerts-dark.png" alt="ResetRelay Mobile PWA Alerts" width="205" />
</p>
<p align="center"><sub>Mobile PWA rendered locally (dark/light Overview, History, and Alerts). All sample data is public tracker output or clearly labeled demo data.</sub></p>

## Features

### Available Now
- **Public reset forecasts** — Displays `codex-reset.com`'s combined global-or-new-banked outlook alongside its global-only model and `tibosay.com`'s independent estimate (never averaged together).
- **Official announcements & Tibo signals** — Active announcements and rollouts always override statistical forecasts across Mac, relay, and mobile ([RULES.md](RULES.md)).
- **Honest announcement timing** — Countdowns appear only for explicit clock times; date-only posts (e.g., *"We will reset again tomorrow"*) show `Expected Dec 29 · Exact time unknown` and `Soon` in the menu bar — never synthetic midnight countdowns.
- **Persistent unread indicator** — Unseen reset badge survives restarts until acknowledged.
- **Native macOS notifications** — Ad-hoc signed universal builds with `Alerts` style support, delivery-confirmed deduplication, permission/alert-style diagnostics, test button, and sleep/wake recovery retries. *(Visible macOS alert delivery verified.)*
- **Optional local Codex CLI integration** — Uses your existing local `codex app-server` auth (never reads `~/.codex/auth.json` or browser cookies) to monitor 5-hour/weekly usage limits and detect personal resets.
- **Banked reset management & usage planner** — Conditional UI showing expiring credits, remaining allowance pacing (`pts/hr` or `pts/day`), scheduled-refill implications, and configurable expiration reminders (`24h` / `6h` / `1h` / `15m`).
- **Optional automatic banked reset redemption** — **Disabled by default**; requires explicit per-account opt-in, two agreeing fresh snapshots, exact credit matching, and durable idempotency ledger. *(Not yet tested against a real banked credit.)*
- **Personal phone notifications (`ntfy`)** — Cross-platform iPhone/Android delivery with Keychain-stored Bearer token, native QR code setup, and advance-scheduled banked expiry reminders.
- **Self-hosted Cloudflare relay & Mobile PWA (`relay/`)** — Zero-runtime-dependency Worker + D1 + RFC 8291-verified Web Push + installable PWA (`Overview`, `History`, `Alerts`) under your own Cloudflare account.

### Awaiting Real-World Verification / Planned
- **Real-world Cloudflare Free-tier deployment & physical phone Web Push** (V0.7-C) — Implemented and unit-tested locally, including the official RFC 8291 Section 5 test vector; live CPU usage and physical iPhone/Android delivery while the Mac is off remain to be verified on a real deployment.
- **Native Mac first-launch onboarding** (V0.7-B) and **quiet hours / further visual polish** (V0.8). See [ROADMAP.md](ROADMAP.md).

## Installation

Pre-built notarized binaries are not published yet. Build from source on **Apple Silicon** or **Intel** Macs running **macOS 13.0+** (Xcode 15+):

```bash
git clone https://github.com/WaqarN1596/resetrelay.git
cd resetrelay

# Run unit tests
swift test

# Build universal Release app (ad-hoc signed locally)
xcodebuild \
  -project ResetRadar.xcodeproj \
  -scheme ResetRadar \
  -configuration Release \
  -derivedDataPath build/DerivedData \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_ALLOWED=YES \
  build
```

Copy `build/DerivedData/Build/Products/Release/ResetRadar.app` (displayed as **ResetRelay**) into `/Applications` and launch it.

> Detailed signing, notarization, and developer instructions live in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Phone Notifications

ResetRelay offers two independent ways to get phone alerts (iPhone & Android):

1. **Personal phone notifications via `ntfy`** *(originating from your Mac)*
   - Works on iPhone and Android with no ResetRelay backend.
   - Live personal alerts (e.g., verified personal resets or auto-redemption outcomes) require your Mac to be **awake and online**.
   - Pre-scheduled banked-reset expiration reminders (`X-Delay`) can arrive while your Mac is asleep, though they may become outdated if account activity happens elsewhere while your Mac is offline.
   - Note: A randomly generated topic name on `ntfy.sh` is **unlisted**, not an authenticated private topic. Use a self-hosted `ntfy` server or access-controlled topic with a Keychain-stored Bearer token for stronger privacy.

2. **Always-on public alerts via your own Cloudflare relay & Mobile PWA** *(independent of your Mac)*
   - Click **Deploy to Cloudflare** above to host one Worker + D1 database + Mobile PWA under **your own Cloudflare account** (targeting Cloudflare Free; no custom domain or paid plan required).
   - Monitors public reset sources even when your Mac is asleep or powered off and delivers Web Push directly to paired phones.
   - Production Free-tier CPU consumption and physical-device Web Push delivery remain subject to real-world verification. See [relay/README.md](relay/README.md) for setup, update, and removal steps.

## Architecture

```text
┌──────────────────────────┐        optional HTTPS         ┌─────────────────┐
│     ResetRelay Mac       │ ────────────────────────────► │      ntfy       │
│  (Swift/SwiftUI, local)  │    personal & expiry alerts   │ (iOS / Android) │
│  • Public monitoring     │                               └─────────────────┘
│  • Local codex app-server│        optional cached read
│  • Banked reset planner  │ ◄────────────────────────────┐
│  • Opt-in auto-redeem    │                              │
└──────────────────────────┘                              ▼
                                            ┌─────────────────────────────┐
   Public trackers                          │   Your Cloudflare Worker    │
   (codex-reset.com, tibosay.com,  ───────► │   • D1 public event cache   │
    codex-resets.com, gpt-resets.com)       │   • Mobile PWA (static)     │
                                            │   • Web Push (VAPID/RFC8291)│
                                            └──────────────┬──────────────┘
                                                           ▼
                                                Paired Phone / Browser
```

- Maintainers operate **no** centralized servers or subscriber databases.
- ResetRelay Mac works fully standalone without Cloudflare or any ResetRelay account.
- Personal Codex credentials, usage, banked credit IDs, and auto-redemption stay strictly local on your Mac.

## Data Sources & Attribution

- **Primary:** [Data: codex-reset.com](https://codex-reset.com/) — Combined & global-only forecasts, timeline, and `@thsottiaux` feed (`>= 60s` polling, identifying `User-Agent`).
- **Secondary:** [tibosay.com](https://tibosay.com/) — Independent `oracle` estimate, Tibo `radar`, and status mirror.
- **Secondary:** [codex-resets.com](https://codex-resets.com/) — Lightweight status and history corroboration.
- **Optional:** [gpt-resets.com](https://gpt-resets.com/rss/resets.xml) — RSS 2.0 corroboration.

See [RESEARCH.md](RESEARCH.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for provider details and terms.

## Performance & Privacy

- **Lightweight native app:** Pure Swift, SwiftUI, and AppKit — no Electron, no embedded browser, no persistent local server, and zero third-party Swift runtime dependencies. Uses conditional `ETag`/`Last-Modified` requests, unchanged-payload skipping, timer tolerance, and off-main-actor parsing.
- **Privacy:** No analytics, telemetry, or developer-operated backend. Details in [PRIVACY.md](PRIVACY.md) and [SECURITY.md](SECURITY.md).

## Development Status & Limitations

ResetRelay is under **active development**. Useful links: [ROADMAP.md](ROADMAP.md) · [CHANGELOG.md](CHANGELOG.md) · [CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md) · [PRIVACY.md](PRIVACY.md) · [relay/README.md](relay/README.md).

Known limitations:
- Public tracker reports do not verify that your individual account has reset.
- Forecast probabilities are statistical estimates, not official schedules or demonstrated accuracy rates.
- Live personal monitoring, personal reset notifications, and automatic redemption require your Mac to be awake and online.
- Advance-scheduled personal reminders cannot reflect account changes made elsewhere while your Mac is offline.
- Cloudflare Free-tier CPU usage and physical-device Web Push delivery have not yet been verified on a live deployment.
- Automatic banked reset redemption remains untested against a real banked credit.

## License

MIT — see [LICENSE](LICENSE).
