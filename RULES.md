# ResetRelay — Shared Status, Timing, and Notification Rules

These canonical rules are shared across **ResetRelay Mac** (`Sources/ResetRadarCore/`), **ResetRelay Relay** (`relay/src/`), and the future **ResetRelay Mobile PWA** (V0.6-C) so all three components interpret public Codex reset data identically.

## 1. Status Precedence (Highest → Lowest)

1. **`rollingOut`** — Recent `resetPropagating` / `resetInitiated` event or authoritative signal within `4h` and newer than the last confirmed reset.
2. **`confirmed`** — Unacknowledged `resetConfirmed` regular reset within the highlight window (default `2h`).
3. **`bankedAvailable`** — Unacknowledged `bankedResetAnnounced` / `bankedResetAvailable` within `max(highlight, 12h)`.
4. **`announced`** — Active `officialAnnouncement` from **either** `events` **or** authoritative `signals` (e.g., `codex-reset.com` `official_signal` or `tibosay.com` `radar`), newer than the last confirmed reset, and not yet expired. **Always overrides statistical forecasts** (e.g., 44%/69% or 95%).
5. **`officialHint`** — Recent `officialHint` signal within `18h` and newer than the last confirmed reset.
6. **`highLikelihood`** — Primary 24h forecast ≥ threshold (default `80%`, `5%` hysteresis exit margin).
7. **`idle`** — Low reset likelihood.

If **all** enabled providers are stale/offline/invalid, surface **`stale`** without erasing cached historical events.

## 2. Forecast Scope Preservation

- `primaryForecast` (`codex-reset.com` `reset_outlook` combined global-or-new-banked model, falling back to top-level global-only if absent), `globalOnlyForecast`, and `secondaryForecasts` (`tibosay.com`) remain strictly separate.
- Provider probabilities are never averaged across different methodologies or scopes.
- Statistical forecast percentages are never presented as demonstrated accuracy or guaranteed schedules.

## 3. Announcement Timing & Countdown Rules

Relative dates (`"tomorrow"`, `"today"`) are anchored strictly to the **original post timestamp** in the provider's timezone (default `America/Los_Angeles`), never to the current wall clock.

| Announcement Pattern | `timingPrecision` | Menu Bar | Popover |
| --- | --- | --- | --- |
| `"We will reset again tomorrow"` | `dateOnly` | `Soon` | `Reset officially announced · Expected Dec 29 · Exact time unknown` |
| `"Reset tomorrow at 4 PM PT"` (future) | `exactTime` | Countdown (`4h 12m`) | `Reset scheduled · Localized time (in 4h 12m)` |
| `"Reset tomorrow at 4 PM PT"` (past, unconfirmed) | `exactTime` | `Due` | `Reset scheduled time passed · awaiting confirmation` |
| `"Reset sometime this afternoon"` | `approximateWindow` | `Soon` | `Reset officially announced · Expected Dec 29, this afternoon · Approx.` |
| `"Reset is rolling out"` | — | `Rolling out` | `Reset rollout in progress` |
| No active announcement | — | Forecast-based | Forecast-based status |

- **Never manufacture countdowns** from synthetic end-of-day / midnight provider deadlines (`23:59`, `00:00`, `"end of Tuesday"`, `"By 12:00 AM PT"`), forecast probabilities, or historical peak hours.
- Inferred expiration deadlines are stored **internally only** to expire stale announcements.

## 4. Event Classification & Notification Eligibility

- Initial sync establishes a baseline (`hasCompletedInitialSync` / `baseline_complete`) and suppresses historical alert floods.
- After baseline, events are eligible only within recency bounds (`confirmed`: `24h`, `rollingOut`: `6h`, `announced`/`bankedAvailable`: `36h`, `officialHint`: `18h`) so sleep/wake recovery delivers missed recent alerts without flooding old history.
- Deduplication keys use canonical identity (`<state>:<canonicalId>`, e.g., `x:<postID>`).
- **Mac delivery guarantee:** Only persist a dedup key into `notifiedKeys` **after** `UNUserNotificationCenter.add` succeeds without error; preserve eligibility on denied permissions or transient failures (with a short in-memory cooldown).
- **Mac persistence:** Request `.timeSensitive` interruption level for important events, detect `UNNotificationSettings.alertStyle`, and guide users to switch from **Banners** to **Alerts** in macOS System Settings for dismiss-manually persistence.
