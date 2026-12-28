# Changelog

All notable changes to ResetRelay will be documented in this file.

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
