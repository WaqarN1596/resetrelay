# ResetRelay Relay & Mobile PWA

Optional, **self-hosted** Cloudflare Worker backend + installable **Mobile Progressive Web App (PWA)** for always-on public Codex reset monitoring and Web Push notifications — deployed together under **your own Cloudflare account**.

> **Privacy boundary:** This relay and PWA monitor **public** reset trackers only. They never receive Codex authentication credentials, browser cookies, session tokens, email addresses, personal usage, banked reset IDs, or auto-redemption permissions.

## Mobile PWA (`public/`)

Zero-dependency HTML/CSS/JS companion (**76.9 KB raw / 21.4 KB gzip** code payload) served directly alongside the Worker via Workers static assets:
- **Overview**: Authoritative status & honest timing per `RULES.md`, dual forecast (`reset_outlook` + preserved global-only), TiboSay estimate, latest `@thsottiaux` signal, last reported reset, Codex usage shortcut, relay health & attribution.
- **History**: Paginated public events with category filter chips (`All`, `Resets`, `Announcements`, `Hints`, `Banked`).
- **Alerts**: Platform-specific Home Screen install guidance (including iOS Web Push prerequisite), pairing/owner connection, Web Push subscribe/unsubscribe, categories, threshold slider, and test delivery diagnostics. Quiet hours are deferred to V0.8.

Screenshots (`520×860`, rendered locally from `relay/public/`):
- `docs/screenshots/overview-dark.png` · `docs/screenshots/overview-light.png`
- `docs/screenshots/history-dark.png` · `docs/screenshots/alerts-dark.png`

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

## Deploy to Cloudflare (Recommended)

<a href="https://deploy.workers.cloudflare.com/?url=https://github.com/WaqarN1596/resetrelay/tree/main/relay"><img src="https://deploy.workers.cloudflare.com/button" alt="Deploy to Cloudflare" /></a>

### What Cloudflare Automates vs. What You Do
| Step | Handled By |
| --- | --- |
| Cloning `relay/` into your GitHub account, installing deps, building Worker + static PWA | **Automatic** |
| Provisioning a free D1 database and replacing `database_id` | **Automatic** |
| Pre-populating the `deploy` script (`wrangler d1 migrations apply DB --remote && wrangler deploy`) | **Automatic** |
| Configuring the 1-minute Cron Trigger & `workers.dev` HTTPS URL | **Automatic** |
| Signing in to Cloudflare (free plan) and authorizing GitHub repo creation | **You (in browser)** |
| Entering a unique random `OWNER_TOKEN` (16+ chars, generated in ResetRelay Mac) | **You (in browser)** |
| Generating unique P-256 VAPID Web Push keys | **Automatic** on first authenticated **Connect Relay** (`POST /api/v1/admin/initialize`) |

> **Only `OWNER_TOKEN` is prompted during deployment:** Cloudflare treats every key listed in `.env.example` as a required prompt, so optional `VAPID_*` and `NTFY_*` overrides are intentionally omitted from `.env.example`. When you connect ResetRelay Mac, your Worker generates a unique P-256 VAPID keypair via Web Crypto and stores it in your D1 database (`meta.vapid_keypair`). Private keys are never returned by any HTTP endpoint or logged.

### Advanced Manual Configuration (Optional Secrets)
If you prefer managing Web Push keys or public `ntfy` fallback manually, add these optional secrets later in **Cloudflare Dashboard → Worker → Settings → Variables & Secrets** (or via `npx wrangler secret put <NAME>`):
- `VAPID_PUBLIC_KEY` — Base64url uncompressed 65-byte P-256 public key (overrides D1 auto-generated key).
- `VAPID_PRIVATE_KEY` — Base64url 32-byte P-256 private scalar `d`.
- `VAPID_SUBJECT` — RFC 8292 contact URI (`mailto:you@domain.com` or `https://your-site.example`). Defaults to `https://github.com/WaqarN1596/resetrelay` (never uses `.invalid`).
- `NTFY_SERVER_URL` — Optional HTTPS `ntfy` server URL (disabled unless both URL and topic are set).
- `NTFY_TOPIC` — Optional `ntfy` topic for public relay alerts.
- `NTFY_BEARER_TOKEN` — Optional Bearer token for authenticated `ntfy` servers.

### Updating Your Deployment (Preserving Data)
Cloudflare's Deploy to Cloudflare clones a **copy** of `relay/` into your own GitHub account — it does **not** automatically pull future upstream ResetRelay changes. To update while preserving D1 data, secrets, paired devices, and subscriptions:
1. Sync or copy the updated `relay/` files from `WaqarN1596/resetrelay` into your cloned repo (keep your `wrangler.jsonc` `database_id`!).
2. Push to your repo's default branch — Cloudflare Workers Builds runs `npm run deploy` (`wrangler d1 migrations apply DB --remote && npx wrangler deploy`), applying only new migrations and preserving existing tables and secrets.

### Rotating Credentials & Revoking Devices
- **Revoke a phone:** Use **ResetRelay Mac → Settings → Self-Hosted Relay → Revoke** (or `DELETE /api/v1/devices/:id` with `OWNER_TOKEN`).
- **Rotate `OWNER_TOKEN`:** Update `OWNER_TOKEN` in Cloudflare Dashboard → Worker → Settings → Variables & Secrets (or `npx wrangler secret put OWNER_TOKEN`), then reconnect in ResetRelay Mac.
- **Rotate auto-generated VAPID keys:** `POST /api/v1/admin/rotate-vapid` with `OWNER_TOKEN` (clears old push subscriptions so devices re-subscribe under the new key).

### Controlled CLI Deployment (Alternative — Manual Setup)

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
   - **Phone setup & install**: Open `https://<your-worker>.workers.dev` on your phone. On iPhone/iPad Safari, tap **Share → Add to Home Screen** first (required by iOS for Web Push). Open the installed icon, go to **Alerts**, paste a single-use pairing code (`POST /api/v1/pairing` with `OWNER_TOKEN`) or owner token, tap **Enable Push Alerts**, and tap **Send Test**.
   - **Verify while Mac is off**: Power off or disconnect your Mac and confirm a public test notification arrives on your phone. *(Not yet verified on a real deployment.)*

### Deleting a Test Deployment

```bash
cd relay
npx wrangler delete
npx wrangler d1 delete resetrelay-db
```

> **Local migration & dev testing:**
> - `npx wrangler d1 migrations apply DB --local` validates `migrations/0001_init.sql` against local SQLite/Miniflare.
> - `npm run dev` (`wrangler dev`) runs the Worker + Mobile PWA locally with zero cloud resources.
