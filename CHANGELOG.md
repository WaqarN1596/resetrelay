# Changelog

All notable changes to ResetRelay will be documented in this file.

## [0.7.0-b] — 2026-12-29

### Added
- Dedicated native SwiftUI first-launch **Onboarding Window** (`OnboardingWindowController`, `OnboardingView`, `580×520`, macOS 13+ light/dark aware, accessible, keyboard shortcuts, releases window memory on close) covering Welcome, Connect Codex, Mac Notifications, Personal Phone (`ntfy`), Always-On Public Alerts (Cloudflare relay), CSPRNG **Owner Token Setup**, Connect & Pair Phone, and Summary/Finish (with Launch at login).
- `RelayOwnerTokenGenerator` (`SecRandomCopyBytes` -> 43-char URL-safe base64url token) and isolated `RelayCredentialState` (`relayPendingOwnerToken` Keychain slot separate from active `relayOwnerToken`, promoted only after verified connect so generating/regenerating a pending token never overwrites an existing connected relay's credentials).
- Non-disruptive upgrade gating: `UserPreferences.hasCompletedOnboarding` defaults to `false` on fresh installs and decodes absent keys as `true` so existing users are never forced into onboarding; onboarding step progress persists across browser switches/restarts and can be reopened anytime without losing existing data or credentials.
- Dedicated native macOS **Settings Window** (`SettingsWindowController`, `660×500`, sidebar layout) with **General**, **Notifications**, **Codex**, **Relay & Mobile** (with **Guided Relay Setup…** reusing the onboarding window), **Sources**, and **About**; menu bar popover stays focused on monitoring, account info, and History.
- Synchronized version metadata to **`0.7.0` (Build `7002`)** across `Info.plist`, `project.pbxproj`, `About`, `URLSessionHTTPClient`, and `RelayClient` User-Agents (removed legacy `0.1.0` / `1.0.0` strings).
- Automatic subscription plan inference from connected Codex account (`SubscriptionPlan.infer(fromAccountPlanType:)`) while preserving manual overrides (`subscriptionPlanManuallySet`).
- Opt-in isolated test profile support (`RESETRELAY_TEST_PROFILE`) isolating `UserDefaults`, `SnapshotStore`, and `KeychainStore` and hard-blocking automatic banked-reset redemption during end-to-end validation.
- Practical real-world verification checklist in `docs/V0.7-C_CHECKLIST.md`.

## [0.7.0-a] — 2026-12-29

### Added
- Public repository preparation (merged in PR #7): refreshed `README.md`, `docs/DEVELOPMENT.md`, `docs/icon.png`, issue templates, Dependabot, `permissions: contents: read` on CI, and repository switched to **Public**.
- **Deploy to Cloudflare** readiness: `relay/package.json` `"deploy"` script runs `wrangler d1 migrations apply DB --remote && wrangler deploy`; `relay/.env.example` requires only `OWNER_TOKEN` (VAPID keys and `ntfy` optional).
- Secure per-deployment relay initialization (`POST /api/v1/admin/initialize`, owner-only, atomic `INSERT OR IGNORE` race-safe): generates a unique P-256 VAPID keypair via Web Crypto and persists it in private D1 (`meta.vapid_keypair`) when Worker secret overrides are blank; private keys are never returned by HTTP endpoints. Added owner-only `POST /api/v1/admin/rotate-vapid` (returns `409` if managed by Worker secrets) and `relayId`/`initialized`/`vapidSource` on `GET /api/v1/capabilities`.
- `RelayClient`, `RelayURLValidator`, `RelayNoRedirectDelegate`, `RelayAlertPolicy`, and `RelaySnapshotMapper` in `ResetRadarCore` (HTTPS-only remote validation, HTTP redirect blocking so Bearer credentials never leak, API v1 compatibility check, ETag/`304` cached snapshot consumption with seamless direct-provider fallback, safe duplicate public `ntfy` suppression requiring a reachable and delivery-configured relay, single-use `#pair=` hash-fragment QR pairing, device listing, and revocation).
- **Settings → Self-Hosted Relay & Mobile** in ResetRelay Mac (reusable by V0.7-B onboarding), with `OWNER_TOKEN` stored in macOS Keychain.
- Simplified Mobile PWA Alerts Push card (`<details>` diagnostics) and safe `#pair=` hash intake (strips fragment via `history.replaceState`, never auto-claims on page load, clears `pendingPairCode` on claim, warns iOS Safari users to install to Home Screen first with a **Copy Pairing Code** button + manual paste fallback).
- Sanitized macOS popover Retina screenshots (`docs/screenshots/macos-popover-{dark,light}.png`, `macos-usage-banked-dark.png`) alongside the existing Mobile PWA screenshots in `README.md`.
- Upgraded dev dependency `vitest` to `^5.1.2` (removing `tinypool`) and added `@types/node@^22`, resolving all 5 Dependabot dev-only vulnerability alerts (`npm audit`: **0 vulnerabilities**).
- Note: Actual live Cloudflare deployment and physical iPhone/Android Web Push delivery remain unverified until V0.7-C.

## [0.6.0-c] — 2026-12-29

### Added
- Zero-dependency, native-inspired **ResetRelay Mobile PWA** under `relay/public/` (total code payload **76.9 KB raw / 21.4 KB gzip**, served directly via Cloudflare Workers static assets).
- Three tabbed sections with iOS safe-area support, light/dark system colors, accessible contrast, and keyboard arrow navigation: **Overview**, **History** (category filter chips + pagination), and **Alerts** (platform-specific install guidance, pairing/owner connection, Web Push subscribe/unsubscribe, categories, threshold slider, and test delivery diagnostics).
- Extracted PWA icons (`180`, `192`, `512`, `512` maskable) from the existing `ResetRadarApp/AppIcon.icns`, plus `manifest.webmanifest`.
- Service Worker (`sw.js`) with versioned static precaching, network-first public snapshot/events caching (`X-ResetRelay-Cached` offline indicator), strict exclusion of auth/pairing/preferences/subscriptions/test-push endpoints, Web Push display, and notification-click routing.
- Pure `helpers.js` sharing `RULES.md` presentation rules across `app.js` and 7 new Vitest unit tests (`28/28` relay+PWA tests passing, `71/71` Swift tests passing).
- Captured rendered screenshots under `relay/docs/screenshots/` and documented controlled Cloudflare Free-tier deployment + teardown steps in `relay/README.md`. No cloud resources deployed; physical-device Web Push and live Free-tier CPU remain unverified.

## [0.6.0-b] — 2026-12-29

### Added
- Self-contained, zero-runtime-dependency Cloudflare Worker relay under `relay/` for optional user-owned, always-on public Codex reset monitoring.
- Staggered public provider adapters respecting rate limits, `ETag`/`Last-Modified`, `Retry-After`, bounded UTF-8 response sizes, and identifying `User-Agent`: `codex-reset.com` (dual `reset_outlook` + global-only forecast), `tibosay.com`, `codex-resets.com`, and `gpt-resets.com` RSS (GUID UTC timestamp preference).
- D1 schema & repository (`relay/migrations/0001_init.sql`, `relay/src/db.ts`) with bounded retention (`events <= 100`, `deliveries <= 200`, `devices <= 10`, `subscriptions <= 10`), timing-precision column persistence, owner/device nullable `device_id` subscriptions, baseline-on-first-poll flood suppression, and retry-safe delivery tracking (dedup key only recorded once at least one channel succeeds).
- Native Web Crypto Web Push sender (VAPID ES256 JWT + RFC 8291 `aes128gcm`) with per-subscription error isolation and optional disabled-by-default HTTPS-only `ntfy` sender with SSRF protections.
- Single-use expiring pairing token flow, device revocation, constant-time bearer auth, push-endpoint host allowlist, UTF-8 byte-bounded 16 KB request bodies, `ETag`/`304` on `/api/v1/snapshot`, and per-source freshness on `/api/v1/health`.
- SPA hosting readiness in `relay/wrangler.jsonc` (`not_found_handling: "single-page-application"`, `run_worker_first: ["/api/*"]`) and minimal `relay/public/index.html` placeholder (V0.6-C PWA reserved) with required `Data: codex-reset.com` attribution.
- Shared canonical rules documented in `RULES.md` (status precedence, exact vs inferred announcement timing, notification eligibility) mirrored in both Mac and Relay.
- Mac reliability fixes: ad-hoc signed universal Release builds, `NSUserNotificationAlertStyle = alert`, delivery-confirmed dedup, notification diagnostics in Settings, sleep/wake recovery retries, and date-only `"Expected Dec 29 · Exact time unknown"` rendering (no fake midnight countdowns). Visible native macOS notification delivery personally confirmed by user; comprehensive sleep/wake matrix testing scheduled for V0.9.
- 71 Swift tests + 21 Vitest relay tests (including official RFC 8291 Section 5 byte-for-byte `aes128gcm` test vector, VAPID ES256 verification, independent per-destination/channel dedup & retry, atomic pairing claim, and CSP/security headers) + `tsc --noEmit` + local D1 migration apply + `wrangler deploy --dry-run` + CI job (`relay-test-and-typecheck`). No cloud resources deployed; production Free-tier CPU and physical mobile Web Push delivery remain unverified.

## [0.6.0-a] — 2026-12-28

### Added
- `ROADMAP.md` capturing the local-first three-component architecture (`ResetRelay Mac`, user-hosted `ResetRelay Relay` Cloudflare Worker V0.6-B, `ResetRelay Mobile` PWA V0.6-C, and Deploy to Cloudflare V0.6-D).
- `ScheduledPhoneReminderEngine` using verified `ntfy` delayed delivery (`X-Sequence-ID` + `X-Delay` within the `[10s, 72h]` horizon, `DELETE /<topic>/<sequenceID>` cancellation, opaque random identifiers, honest `"may expire"` copy).
- Native CoreImage `QRCodeGenerator` (`ntfy://host/topic`, never embedding secrets or tokens) and guided **Phone Notifications** Settings UI with random topic generation, copyable link, Send Test, Disconnect, personal alert toggles, and Advanced disclosure.
- HTTPS enforcement for remote `ntfy` servers (plain HTTP allowed only for loopback hosts when explicitly enabled for dev).
- Duplicate suppression: skips immediate phone expiry push when a remote advance-scheduled reminder is already queued.
- 6 new regression tests (`61/61` total passing).

## [0.4.0] — 2026-12-28

### Added
- Opt-in, disabled-by-default **Automatic Banked Reset Redemption** (`AutoRedemptionEngine`) with 8 safety gates: personal integration enabled, explicit opt-in, active account SHA-256 match, snapshot freshness (`<= 10m`), exact opaque `creditId` + `codexRateLimits` type, within `[expiry - leadTime, expiry)` window (`5/10/15/30/60` min, default `15m`), two-snapshot agreement, and durable ledger non-terminal check.
- Deterministic RFC-4122 UUID idempotency keys persisted before sending `account/rateLimitResetCredit/consume`; in-session re-verification of account identity and credit availability; fail-closed unknown outcome parsing; post-attempt reconciliation.
- Compact auto-redemption status, next trigger timestamp, cancel action, and last outcome inside the conditional **BANKED RESETS** section and **Settings → Personal Codex Integration**.
- Dedicated one-shot `redemptionDeadlineTimer` scheduled directly at `expiresAt - leadTime` (independent of ordinary polling intervals, ensuring even 5-minute lead times fire reliably).
- Pre-write re-verification of authorization/cancellation, `clearPersonalAccountData()` revoking authorization while preserving `redemptionLedger` and `canceledRedemptionCreditIDs`, and `CodexCLIClient.sanitizeDiagnostic` redacting emails/tokens from subprocess `stderr`.
- 9 new safety regression tests (`55/55` total passing). Note: live end-to-end redemption against a real banked credit remains unverified because the test account has `0` available credits.

## [0.3.0] — 2026-12-28

### Added
- Strictly read-only `BankedResetManager` analyzing credit lifecycle (`available`, `expired`, `redeemed`, `redeeming`, `unavailable`, `unknown`), sorting earliest-expiring eligible credit first, and distinguishing missing credit data (`nil`) from `0`.
- Local usage pacing calculator computing remaining percentage points per hour/day before credit expiry, detecting when a normal scheduled refill happens before expiry, and handling zero remaining allowance.
- Conditional orange **BANKED RESETS** popover section (hidden completely when disabled or when zero available credits exist) with multi-credit expansion, reminder status, and Codex usage dashboard link.
- Configurable expiration reminders (`24h`, `6h`, `1h`, `15m`) reusing native macOS and optional `ntfy` notifications with single-most-urgent wake selection, account scoping, staleness guards, and restart-safe deduplication (`sentExpiryReminderKeys`).
- 9 new regression tests (`46/46` total passing).

## [0.2.0] — 2026-12-28

### Added
- Optional, strictly read-only local Codex CLI (`codex app-server`) integration using `account/read` and `account/rateLimits/read`.
- Short-lived, on-demand `CodexCLIClient` with automatic executable discovery, custom path override, strict timeouts, and immediate child-process reaping (zero persistent background subprocesses).
- `PersonalAccountSnapshot`, `AccountRateLimitWindow`, `BankedResetCredit`, `PersonalResetEvent`, and `PersonalResetDetector` to distinguish scheduled window refills, unexpected quota refreshes, correlated global resets, banked credit drops, account switches, and plan changes.
- Compact, collapsible **YOUR CODEX USAGE** popover section (hidden when disabled; never displays raw email addresses) and **Personal Codex Integration** Settings controls with clear local data action.
- 9 new unit tests covering `account/read`, `account/rateLimits/read`, partial/malformed JSON, CLI discovery, reset classification, account switching, plan changes, and backward-compatible preferences (`35/35` total tests passing).

## [0.1.0] — 2026-12-28

### Added
- Native macOS menu bar utility (`LSUIElement`, macOS 13+, universal `arm64` + `x86_64`).
- Multi-provider aggregation: `codex-reset.com` (primary, `reset_outlook` combined + preserved global-only model), `tibosay.com` (independent secondary estimate + `radar` + status mirror), `codex-resets.com`, and `gpt-resets.com` RSS.
- Deterministic state machine with 5% forecast hysteresis, persistent unseen-reset badge, and plan-exclusion warnings.
- Compact popover with **Reset Forecast** (info popover for scope, global-only numbers, historical peak, methodology, attribution), **Latest Tibo Signal** (dynamic state pill & colors, simplified timestamps, `View post ↗`), **Last Reported Reset** (minute-level relative time, same-year timestamp formatting, `Source ↗`, expandable details), and accessible footer.
- Menu bar display modes (`Icon only`, `Probability %`, `Time since reset`, `Automatic`) and hover tooltip.
- Native macOS notifications with deduplication, category toggles, and initial-launch suppression.
- Optional `ntfy` iPhone push notifications with Keychain-stored Bearer token and test button.
- Custom 10-resolution `AppIcon.icns`.
- Performance optimizations: cached `DateFormatter`s, single tuned `URLSession`, FNV-1a unchanged-payload skip, on-demand history polling, timer tolerance, off-main-actor parsing/aggregation, and semantic equality gating.
- 26 unit tests covering parsing, dual forecast models, classification, signal badges, timestamps, deduplication, state transitions, hysteresis, plan filtering, notification suppression, and persistence.
- Open-source documentation, attribution notices, privacy/security policies, and GitHub Actions CI workflow.
