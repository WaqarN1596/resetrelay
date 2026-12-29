# ResetRelay Roadmap & Architecture

ResetRelay is a **free, open-source, local-first** utility. Maintainers do **not** operate centralized cloud infrastructure, maintain a subscriber database, or collect user data.

## Three-Component Architecture

1. **ResetRelay Mac** *(macOS 13+, universal `arm64` + `x86_64`)*
   - Native Swift/SwiftUI/AppKit menu bar application, fully functional standalone without any cloud relay.
   - Public reset monitoring, optional local Codex CLI personal usage & reset verification, banked reset management, usage pacing, expiration reminders, opt-in auto-redemption, native notifications, and optional personal `ntfy` phone alerts.
2. **ResetRelay Relay** *(`relay/` — user-hosted Cloudflare Worker)*
   - Optional, open-source Worker deployed under **the user's own Cloudflare account** targeting Cloudflare Free (no custom domain or paid plan required).
   - Monitors public reset sources even when the Mac is asleep or off, deduplicates events, caches public forecasts, delivers Web Push / optional `ntfy`, and serves the Mobile PWA.
3. **ResetRelay Mobile** *(`relay/public/` — Mobile PWA)*
   - Lightweight, zero-dependency Progressive Web App hosted directly alongside the user's Worker.
   - Public forecasts, latest Tibo signal, last reported reset, history, scheduled countdowns, always-on push notifications, relay health, and shortcut to the official Codex usage dashboard.
   - **Never** synchronizes personal Codex usage, credentials, tokens, or account identities to the relay.

## Milestones

- **V0.1** — Foundation, branding, attribution, and GitHub setup. *(Complete — `v0.1.0`)*
- **V0.2** — Optional personal Codex integration (read-only). *(Complete — `v0.2.0`)*
- **V0.3** — Banked reset management and usage planner. *(Complete — `v0.3.0`)*
- **V0.4** — Automatic banked reset redemption (opt-in, hardened). *(Complete — `v0.4.0`)*
- **V0.5** — Cross-platform notification architecture research. *(Complete)*
- **V0.6-A** — Personal phone notifications (`ntfy`), advance-scheduled banked expiry reminders, and QR setup. *(Complete — `v0.6.0-a`)*
- **V0.6-B** — Self-hosted Cloudflare Worker relay (public alerts only). *(Complete — `v0.6.0-b`)*
- **V0.6-C** — Mobile PWA (public dashboard + Web Push). *(Complete — `v0.6.0-c`)*
- **V0.7-A** — Public repository, one-click Deploy to Cloudflare, secure initialization, Mac relay connection, and secure device pairing. *(Complete — `v0.7.0-a`)*
- **V0.7-B** — Native Mac first-launch onboarding and unified settings. *(Complete — `v0.7.0-b`)*
- **V0.7-C** — Real-world Cloudflare Free-tier deployment and physical-device testing. *(In progress)*
- **V0.8** — Mac and mobile visual polish and quality-of-life improvements (including quiet hours). *(Planned)*
- **V0.9** — Security, performance, compatibility, comprehensive sleep/wake matrix, and release validation. *(Planned)*
- **V1.0** — Stable open-source release. *(Planned)*
