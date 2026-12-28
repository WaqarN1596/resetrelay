# Reset Radar — Provider Research & Architecture Decisions

_Verified against live endpoints on December 28, 2026 (UTC)._

## 1. Providers Evaluated

| Provider | Endpoints Checked | Status | Data Available | Caching / Rate Limits | Decision |
| --- | --- | --- | --- | --- | --- |
| **codex-reset.com** | `/openapi.json`, `/api/forecast`, `/api/timeline`, `/api/feed`, `/api/status-history` | HTTP 200 (JSON) | Full OpenAPI 3.1 spec; 24h/48h forecast + confidence + range + backtest; canonical `latest_alert` (`confirmed`, `official_signal`, `tease_signal`); reset & banked-grant timeline with `audience`, `announcement_state`, `reset_kind`, `reason_tags`; Tibo X feed with `kind` & `tibo_lane`; mirrored OpenAI status. | `Cache-Control: public, max-age=60`; `x-published-*` freshness headers; `Retry-After` exposed; max **1 poll/min**. Free & keyless with **required attribution** (`Data: codex-reset.com` linking to `https://codex-reset.com/`) and identifying `User-Agent`. | **Selected (Primary)** |
| **tibosay.com** | `/api/codex/v1/status`, `/api/codex/v1/resets`, `/api/codex/rss` | HTTP 200 (JSON / RSS 2.0) | `latest_reset`, `scheduled_reset`, `active_watch`, `stats`, secondary `oracle` forecast (`chance6h`, `chance24h`, `mode`, `reasoningEn`, `factors`), 30-item Tibo `radar` with `aiCategory` (`chatter`, `reset_hint`, `scheduled_reset`, `regular_reset`) & `resetHintScore`, `official_status`. | `ETag` (weak) supported; `Cache-Control: public, max-age=5, stale-while-revalidate=10` (we poll politely at >= 3 min for secondary). | **Selected (Secondary — cross-check & secondary forecast)** |
| **codex-resets.com** | `/api/v1/status`, `/api/v1/resets` | HTTP 200 (JSON) | Compact status payload (~550 bytes) with `latest_reset`, `scheduled_reset`, `active_watch`, `stats`; full reset history with `reset_type` (`regular`, `banked`). | Strong `ETag` supported; `Cache-Control: public, max-age=14400, s-maxage=60, stale-while-revalidate=300`. | **Selected (Secondary — lightweight corroboration)** |
| **gpt-resets.com** | `/`, `/rss/resets.xml` | HTTP 200 (RSS 2.0) | Clean RSS 2.0 feed of recorded Codex resets (explicitly excludes limit-policy changes). | `Last-Modified` supported; `Cache-Control: public, max-age=300`. | **Optional Tertiary (RSS corroboration)** |
| **nextreset.org** | `/` | HTTP 200 (HTML) | Web tracker; no documented public JSON API found in initial probe. | N/A | Deferred (redundant with 3 live JSON APIs) |
| **codexlimit.com** | `/` | HTTP 200 (HTML) | Web tracker; no documented public JSON API found in initial probe. | N/A | Deferred (redundant) |
| **codexresettracker.com** | `/` | HTTP 200 (HTML) | Web tracker; no documented public JSON API found in initial probe. | N/A | Deferred (redundant) |
| **reset-tracker.com/codex/** | `/codex/` | HTTP 200 (HTML) | Web tracker; no documented public JSON API found in initial probe. | N/A | Deferred (redundant) |

### Why this minimal set?

The three selected JSON providers (`codex-reset.com`, `tibosay.com`, `codex-resets.com`) plus optional `gpt-resets.com` RSS already provide:

1. **Full forecast coverage**: `codex-reset.com` provides calibrated 24h/48h probabilities, confidence, uncertainty ranges, and backtest metrics (`brier: 0.116`, `sample_size: 430`). `tibosay.com` provides an independent secondary `oracle` estimate (6h/24h) and reasoning factors. We **never** blindly average the two probabilities because they use different windows and methodologies.
2. **Primary-source announcements**: Both `codex-reset.com/api/feed` and `tibosay.com` `radar` surface `@thsottiaux` posts with X status IDs, URLs, timestamps, and reset-relevance classifications.
3. **Cross-source corroboration**: All three report canonical X status IDs (e.g., `2137338978378641753`), enabling deterministic deduplication so the same tweet reported by three trackers counts as **one** piece of primary evidence.
4. **Zero scraping fragility**: Every selected provider serves documented public JSON or standard RSS 2.0 with HTTP caching (`ETag` / `Last-Modified` / `max-age`).

## 2. Evaluation of `goodnight000/api-anything`

- **Repository**: `https://github.com/goodnight000/api-anything` (MIT license, TypeScript, ~4.7k stars).
- **Purpose**: An agent/CLI tool that learns from a website's frontend network traffic and synthesizes reusable API operations, with self-healing when sites change.
- **Decision**: **Not required** for Reset Radar V1 (neither at development time nor as a runtime dependency).
  - The top three Codex reset trackers already expose clean, keyless, documented public JSON APIs (including an OpenAPI 3.1 spec on `codex-reset.com`).
  - `gpt-resets.com` provides a standard RSS 2.0 feed.
  - Avoiding `api-anything` as a runtime dependency keeps Reset Radar 100% native Swift, lightweight, self-contained, and free of Node.js/browser processes.

## 3. Compliance & Usage Conditions

- **`codex-reset.com` attribution**: The UI displays a visible `Data: codex-reset.com` link pointing to `https://codex-reset.com/` wherever its data appears (main popover, forecast section, and settings diagnostics).
- **Identifying `User-Agent`**: Every outgoing request sends `ResetRadar/1.0 (+https://github.com/reset-radar/reset-radar; macOS menu bar monitor)`.
- **Polling floor**: `codex-reset.com` is strictly capped at **>= 60 seconds** between requests (including manual refresh cooldowns). Secondary sources default to **3–5 minutes**.
- **HTTP caching**: Conditional requests use `If-None-Match` (`ETag`) and `If-Modified-Since` (`Last-Modified`) and honor `Retry-After` on HTTP 429/503 responses.
- **Account-level honesty**: None of these public trackers can verify an individual user's personal Codex quota. Reset Radar explicitly labels confirmations as *provider-reported* / *operator-observed* rather than claiming personal quota reset completion.

## 4. Known Limitations

- **No official OpenAI reset API**: All providers rely on `@thsottiaux` posts on X, operator observations, and community signals.
- **Plan granularity**: Many posts do not list excluded/included subscription plans; when `audience` is empty, Reset Radar treats the event as potentially affecting the user's selected plan (global/unspecified) rather than silently filtering it out.
- **Banked reset timing**: A banked reset announcement does not guarantee immediate redemption or refreshed personal quota; it is tracked distinctly in the **orange** state.
- **Time-of-day variance**: Providers occasionally disagree by a few minutes (e.g., `codex-reset.com` observed `00:02:32Z` vs `tibosay.com` / `codex-resets.com` tweet time `00:04:56Z` on the same Dec 28, 2026 event `2136995950824673692` / `2137338978378641753`). Reset Radar deduplicates by X post ID first, then by tight time-window + event kind clustering, and surfaces provider disagreements transparently.

## 5. Proposed Architecture

```
Data Providers (codex-reset.com, tibosay.com, codex-resets.com, gpt-resets.com RSS)
        │
        ▼  (URLSession + async/await + ETag/Last-Modified + Retry-After + backoff)
Source Adapters (conform to ResetDataProvider protocol)
        │
        ▼
Normalization Layer (UTC dates, untrusted-input sanitization, typed enums)
        │
        ▼
Event Deduplication (X post ID → canonical URL → identity/time clustering)
        │
        ▼
Reset Intelligence Engine (classification, corroboration, disagreement tracking,
                           forecast threshold hysteresis, plan applicability)
        │
        ▼
Reset State Manager (deterministic state machine, confirmed highlight timer,
                     persisted JSON snapshot & notified-event ledger)
        │
        ├──▶ Menu Bar UI (NSStatusItem + NSPopover + SwiftUI views)
        └──▶ Native Notifications (UNUserNotificationCenter, click-to-open)
```

### Core Modules

- `ResetRadarCore` (Swift Package library — platform-agnostic, 100% unit-testable with `swift test`):
  - `Models/` — `ResetEvent`, `ResetForecast`, `ResetSignal`, `SourceStatus`, `ResetSnapshot`, `ResetState`, `UserPreferences`, `EventClassification`, `SubscriptionPlan`
  - `Networking/` — `HTTPClient` (timeout, ETag/Last-Modified cache, Retry-After, identifying User-Agent, exponential backoff)
  - `Providers/` — `ResetDataProvider` protocol + `CodexResetProvider`, `TiboSayProvider`, `CodexResetsProvider`, `GPTResetsRSSProvider`
  - `Intelligence/` — `EventClassifier`, `EventDeduplicator`, `ResetIntelligenceEngine`, `ResetStateMachine`
  - `Persistence/` — `SnapshotStore` (local JSON cache + notified event ledger)
  - `Simulation/` — `SimulationFixtures` (dev-only fixtures for every menu bar state & notification)
- `ResetRadar` (Native macOS `LSUIElement` AppKit + SwiftUI app target in `ResetRadar.xcodeproj`):
  - `AppDelegate` (`NSStatusItem`, `NSPopover`, wake observer, `SMAppService` login item)
  - `RadarController` (`@MainActor ObservableObject` coordinating adaptive polling, simulation mode, notifications)
  - `NotificationManager` (`UNUserNotificationCenter` with categories, deduplication, click routing)
  - `Views/` — `PopoverView`, `HistoryView`, `SettingsView`, `RadarMenuIcon` (vector `NSImage` template + subtle state indicator)
- `ResetRadarCoreTests` (XCTest unit test suite covering all required scenarios)
