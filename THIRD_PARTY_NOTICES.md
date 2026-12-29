# Third-Party Notices & Data Provider Attribution

The ResetRelay **macOS app** has **zero third-party Swift/npm/Python runtime dependencies**. It is built solely with Apple system frameworks (`Foundation`, `SwiftUI`, `AppKit`, `UserNotifications`, `ServiceManagement`, `Security`, `CoreImage`).

The optional self-hosted **Cloudflare Worker relay** (`relay/`, V0.6-B) also has **zero runtime dependencies** (using native Workers Web Crypto and `fetch` APIs). Its development/build toolchain (`devDependencies` in `relay/package-lock.json`) uses:
- `typescript` (Apache-2.0)
- `vitest` (MIT)
- `wrangler` (Apache-2.0 / MIT)
- `@cloudflare/workers-types` (Apache-2.0 / MIT)

## Public Data Providers

ResetRelay aggregates read-only public data from independent community trackers. Their respective terms and attribution requirements apply:

| Provider | Usage in ResetRelay | Attribution / Terms |
| --- | --- | --- |
| **codex-reset.com** (`https://codex-reset.com/`) | Primary forecast (`reset_outlook` & global-only), timeline, `@thsottiaux` feed | **Required visible linked attribution** (`Data: codex-reset.com` linking to `https://codex-reset.com/`) displayed on the main popover, forecast details popover, and Settings. Polled at most once every 60 seconds with an identifying `User-Agent`. |
| **tibosay.com** (`https://tibosay.com/`) | Secondary cross-check, independent `oracle` estimate, Tibo `radar`, OpenAI status mirror | Linked in forecast details and Settings. Polled conservatively (`>= 3 min`) with `ETag` conditional requests. |
| **codex-resets.com** (`https://codex-resets.com/`) | Lightweight status & history corroboration | Linked in Settings. Polled conservatively (`>= 3 min`) with strong `ETag` conditional requests. |
| **gpt-resets.com** (`https://gpt-resets.com/rss/resets.xml`) | Optional RSS 2.0 corroboration | Linked in Settings. Polled conservatively (`>= 5 min`) with `Last-Modified` conditional requests. |

## Scale & Traffic Note

All polling respects documented provider rate limits, uses `ETag` / `Last-Modified` conditional caching, adds randomized jitter and timer tolerance, and skips full-history endpoints (`timeline` / `resets`) during routine monitoring cycles. If public adoption grows significantly, consider adding shared edge caching or a CDN relay rather than increasing direct client polling.

## Disclaimer

ResetRelay is an independent open-source project and is **not** affiliated with, endorsed by, or sponsored by OpenAI or any listed tracker.
