# ResetRelay Roadmap & Architecture

ResetRelay is a **free, open-source, local-first** utility. Maintainers do **not** operate centralized cloud infrastructure, maintain a subscriber database, or collect user data.

## Long-Term Three-Component Architecture

1. **ResetRelay Mac** *(current app — V0.1–V0.6-A)*
   - Native Swift/SwiftUI/AppKit menu bar application (`macOS 13+`, universal `arm64` + `x86_64`).
   - Fully functional standalone without any cloud relay.
   - Handles public reset monitoring, optional local Codex CLI personal usage & reset verification, banked reset management, usage pacing, expiration reminders, opt-in auto-redemption, native notifications, and optional personal `ntfy` phone alerts.
2. **ResetRelay Relay** *(complete in `relay/` — `v0.6.0-b`)*
   - Optional, open-source **Cloudflare Worker** deployed under **the user's own Cloudflare account** (targeting the free tier; no custom domain or mandatory billing required).
   - Monitors public reset sources centrally even when the Mac is asleep or powered off, deduplicates events, caches public forecasts, delivers Web Push / optional `ntfy`, and serves the Mobile PWA via static assets.
3. **ResetRelay Mobile** *(implemented in `relay/public/` — V0.6-C)*
   - Lightweight, responsive **Progressive Web App (PWA)** hosted alongside the user's own Cloudflare Worker.
   - Public forecasts, latest Tibo signal, last reported reset, history, scheduled countdowns, always-on push notifications, relay health, and shortcut to the official Codex usage dashboard.
   - **Never** synchronizes personal Codex usage, credentials, tokens, or account identities to the relay.
4. **Deployment & Ownership** *(planned V0.6-D)*
   - One repository, one deployment, one URL via official **Deploy to Cloudflare**, with QR-code pairing to connect the Mac app and phone.

## Milestones

- **V0.1** — Foundation, branding, attribution, and GitHub setup. *(Complete — `v0.1.0`)*
- **V0.2** — Optional personal Codex integration (read-only). *(Complete — `v0.2.0`)*
- **V0.3** — Banked reset management and usage planner. *(Complete — `v0.3.0`)*
- **V0.4** — Automatic banked reset redemption (opt-in, hardened). *(Complete — `v0.4.0`)*
- **V0.5** — Cross-platform notification architecture research. *(Complete)*
- **V0.6-A** — Personal phone notifications (`ntfy`), advance-scheduled banked expiry reminders, and guided QR-code setup. *(Complete — `v0.6.0-a`)*
- **V0.6-B** — Self-hosted Cloudflare Worker relay (public alerts only, under `relay/`). *(Complete — `v0.6.0-b`)*
- **V0.6-C** — Mobile PWA (public dashboard + Web Push, hosted alongside Worker). *(In review — PR #6)*
- **V0.6-D** — One-click Deploy to Cloudflare, secure pairing, and Mac integration. *(Planned)*
- **V0.7** — First-launch onboarding and unified settings. *(Planned)*
- **V0.8** — Product polish and quality-of-life improvements. *(Planned)*
- **V0.9** — Security, performance, compatibility, comprehensive sleep/wake matrix, and release validation. *(Planned)*
- **V1.0** — Public open-source GitHub release. *(Planned)*
