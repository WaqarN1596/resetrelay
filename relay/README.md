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

## Controlled Cloudflare Deployment (Free Tier — Manual Setup)

Use these steps to run a real personal deployment under your own Cloudflare account (zero paid resources required; V0.6-D will automate this with **Deploy to Cloudflare**):

1. **Authenticate Wrangler** (free Cloudflare account):
   ```bash
   cd relay
   npm install
   npx wrangler login
   ```
2. **Create your D1 database**:
   ```bash
   npx wrangler d1 create resetrelay-db
   ```
   Copy the returned `database_id` into `relay/wrangler.jsonc` *(do not commit your personal `database_id` to a public fork)*.
3. **Apply schema migrations**:
   ```bash
   npx wrangler d1 migrations apply DB --remote
   ```
4. **Generate VAPID ES256 keys** (for Web Push; run locally, never commit the private key):
   ```bash
   node -e "
     const c = require('crypto').webcrypto;
     (async () => {
       const kp = await c.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign','verify']);
       const pub = Buffer.from(await c.subtle.exportKey('raw', kp.publicKey)).toString('base64url');
       const jwk = await c.subtle.exportKey('jwk', kp.privateKey);
       console.log('VAPID_PUBLIC_KEY=' + pub);
       console.log('VAPID_PRIVATE_KEY=' + jwk.d);
     })();
   "
   ```
5. **Provision Worker secrets**:
   ```bash
   openssl rand -base64 32 | npx wrangler secret put OWNER_TOKEN
   npx wrangler secret put VAPID_PUBLIC_KEY
   npx wrangler secret put VAPID_PRIVATE_KEY
   echo "mailto:you@example.com" | npx wrangler secret put VAPID_SUBJECT
   ```
   *(Optional public `ntfy` fallback: set `NTFY_SERVER_URL`, `NTFY_TOPIC`, and optionally `NTFY_BEARER_TOKEN` via `wrangler secret put`.)*
6. **Deploy**:
   ```bash
   npx wrangler deploy
   ```
7. **Verify**:
   - Check `GET https://<your-worker>.workers.dev/api/v1/health` (wait ~1 min for the first Cron run to establish baseline).
   - Check `GET https://<your-worker>.workers.dev/api/v1/snapshot` and confirm `ETag` returns `304` on `If-None-Match`.
   - Monitor real invocation CPU time in Cloudflare Dashboard → Workers & Pages → `resetrelay-relay` → Metrics (verify VAPID ES256 + RFC 8291 stays within the 10 ms free-tier CPU limit).
   - Real iPhone/Android Web Push delivery requires the V0.6-C Mobile PWA (or a manual browser subscription POST to `/api/v1/subscriptions` followed by `POST /api/v1/test-notification`).

> **Local migration testing:** `npx wrangler d1 migrations apply DB --local` validates `migrations/0001_init.sql` against real local SQLite/Miniflare without touching Cloudflare.
