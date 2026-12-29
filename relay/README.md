# ResetRelay Relay

Optional, **self-hosted** Cloudflare Worker backend for always-on public Codex reset monitoring and Web Push notifications — deployed under **your own Cloudflare account**.

> **Privacy boundary:** This relay monitors **public** reset trackers only. It never receives Codex authentication credentials, browser cookies, session tokens, email addresses, personal usage, banked reset IDs, or auto-redemption permissions.

## API Routes (`v1`)

### Public (read-only)
- `GET /api/v1/health` — relay status, version, freshness
- `GET /api/v1/capabilities` — Web Push availability, VAPID public key, categories
- `GET /api/v1/snapshot` — normalized public snapshot (dual `codex-reset.com` forecasts, TiboSay estimate, latest signal, last reset, attribution)
- `GET /api/v1/events?limit=30&offset=0` — bounded public reset history

### Protected (Owner Bearer token or paired device token)
- `POST /api/v1/pairing` *(owner)* — mint single-use 10-minute pairing token
- `POST /api/v1/pair/claim` *(pairing token)* — exchange for scoped device token
- `GET /api/v1/devices` · `DELETE /api/v1/devices/:id` *(owner)* — list & revoke devices
- `GET /api/v1/preferences` *(owner/device)* · `PUT /api/v1/preferences` *(owner)*
- `POST /api/v1/subscriptions` · `DELETE /api/v1/subscriptions/:id` *(owner/device)* — Web Push endpoints validated against known push hosts
- `POST /api/v1/test-notification` *(owner)*

## Estimated Cloudflare Free-Tier Usage (Simulated, Single-User)

Assumes 1 cron/min (`1,440`/day), staggered per-provider intervals (`codex-reset.com` 1/min, `tibosay.com` & `codex-resets.com` 1/3m, `gpt-resets.com` RSS 1/5m), and ~4–10 public alert broadcasts/month.

| Connected Devices | Daily Worker Invocations | Daily Upstream Requests | D1 Reads/Writes (est.) | Storage | Est. Monthly Cost |
| --- | --- | --- | --- | --- | --- |
| **1 device** | ~1,450 | ~2,688 | ~11k reads / ~5.5k writes | < 2 MB | **$0** (Free tier) |
| **3 devices** | ~1,460 | ~2,688 | ~12k reads / ~5.5k writes | < 2 MB | **$0** (Free tier) |
| **5 devices** | ~1,470 | ~2,688 | ~13k reads / ~5.5k writes | < 2 MB | **$0** (Free tier) |

> **Note:** These are simulated estimates, **not** production Cloudflare measurements. Free-tier limits (100k req/day, 10 ms CPU/invocation, 5M D1 reads/day, 100k D1 writes/day) are generous for a single user, though production VAPID ES256 + RFC 8291 encryption CPU time should be verified on a real free-tier deployment in V0.6-D. Cloudflare may change free-tier limits in the future.

## Local Development

```bash
cd relay
npm install
npm run typecheck
npm test
```

## Preliminary Deployment Steps (Manual — V0.6-D automates via Deploy to Cloudflare)

1. `npx wrangler d1 create resetrelay-db` and paste the returned `database_id` into `wrangler.jsonc`.
2. `npx wrangler d1 migrations apply DB --remote`
3. Provision secrets (never commit them):
   - `npx wrangler secret put OWNER_TOKEN` (32+ random bytes)
   - `npx wrangler secret put VAPID_PUBLIC_KEY`
   - `npx wrangler secret put VAPID_PRIVATE_KEY`
   - `npx wrangler secret put VAPID_SUBJECT` (e.g., `mailto:you@example.com`)
4. Optional `ntfy` public alerts: `NTFY_SERVER_URL`, `NTFY_TOPIC`, `NTFY_BEARER_TOKEN`.
5. `npx wrangler deploy`
