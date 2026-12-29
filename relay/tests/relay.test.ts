import { afterEach, describe, expect, it, vi } from "vitest";
import { buildSnapshot, deduplicateEvents, evaluateState, notificationForState } from "../src/engine";
import worker, { runScheduledPoll } from "../src/index";
import { sendRelayNtfy } from "../src/notifications/ntfy";
import { createVapidAuthHeader, encryptWebPushPayload } from "../src/notifications/webpush";
import { classifyText, parseCodexResetForecast, parseGptResetsRss, parseRetryAfterMs, parseTiboSayStatus } from "../src/providers";
import { base64UrlDecode, base64UrlEncode, isAllowedPushEndpoint, isSafeRemoteHttpsUrl, readBoundedText, timingSafeEqual } from "../src/security";
import { DEFAULT_PREFERENCES, type Env, type ResetEvent } from "../src/types";

afterEach(() => {
  vi.unstubAllGlobals();
});

/** Minimal pure-TS in-memory D1Database mock supporting the exact SQL queries used by src/db.ts. */
function createMockD1() {
  const meta = new Map<string, { value: string; updated_at: string }>();
  const providerState = new Map<string, Record<string, any>>();
  const events = new Map<string, Record<string, any>>();
  const deliveries = new Map<string, Record<string, any>>();
  const devices = new Map<string, Record<string, any>>();
  const pairingTokens = new Map<string, Record<string, any>>();
  const subscriptions = new Map<string, Record<string, any>>(); // keyed by id

  function exec(sqlRaw: string, args: any[]) {
    const sql = sqlRaw.replace(/\s+/g, " ").trim();
    const runFirst = () => {
      if (sql.startsWith("SELECT value FROM meta WHERE key = ?")) {
        const r = meta.get(args[0]);
        return r ? { value: r.value } : null;
      }
      if (sql.startsWith("SELECT 1 FROM deliveries WHERE dedup_key = ?")) {
        return deliveries.has(args[0]) ? { "1": 1 } : null;
      }
      if (sql.startsWith("SELECT label, expires_at, used_at FROM pairing_tokens WHERE token_hash = ?")) {
        const r = pairingTokens.get(args[0]);
        return r ? { label: r.label, expires_at: r.expires_at, used_at: r.used_at } : null;
      }
      if (sql.startsWith("SELECT COUNT(*) as c FROM devices WHERE revoked_at IS NULL")) {
        return { c: [...devices.values()].filter((d) => !d.revoked_at).length };
      }
      if (sql.startsWith("SELECT device_id, label FROM devices WHERE token_hash = ? AND revoked_at IS NULL")) {
        const d = [...devices.values()].find((x) => x.token_hash === args[0] && !x.revoked_at);
        return d ? { device_id: d.device_id, label: d.label } : null;
      }
      if (sql.startsWith("SELECT COUNT(*) as c FROM subscriptions")) {
        return { c: subscriptions.size };
      }
      if (sql.startsWith("SELECT id FROM subscriptions WHERE endpoint = ?")) {
        const s = [...subscriptions.values()].find((x) => x.endpoint === args[0]);
        return s ? { id: s.id } : null;
      }
      if (sql.startsWith("UPDATE pairing_tokens SET used_at = ? WHERE token_hash = ? AND used_at IS NULL AND expires_at > ? RETURNING label")) {
        const [usedAt, tokenHash, nowIso] = args;
        const r = pairingTokens.get(tokenHash);
        if (!r || r.used_at || Date.parse(r.expires_at) <= Date.parse(nowIso)) return null;
        r.used_at = usedAt;
        return { label: r.label };
      }
      return null;
    };

    const runAll = () => {
      if (sql.startsWith("SELECT * FROM provider_state")) {
        return { results: [...providerState.values()] };
      }
      if (sql.startsWith("SELECT * FROM events ORDER BY event_timestamp DESC")) {
        const [limit, offset] = args;
        const sorted = [...events.values()].sort((a, b) => Date.parse(b.event_timestamp) - Date.parse(a.event_timestamp));
        return { results: sorted.slice(offset, offset + limit) };
      }
      if (sql.startsWith("SELECT device_id, label, created_at, revoked_at FROM devices")) {
        return { results: [...devices.values()].sort((a, b) => Date.parse(b.created_at) - Date.parse(a.created_at)) };
      }
      if (sql.includes("FROM subscriptions s LEFT JOIN devices d")) {
        const active = [...subscriptions.values()].filter((s) => {
          if (s.device_id === null) return true;
          const d = devices.get(s.device_id);
          return Boolean(d && !d.revoked_at);
        });
        return { results: active };
      }
      return { results: [] };
    };

    const runWrite = () => {
      if (sql.startsWith("INSERT OR IGNORE INTO meta")) {
        if (!meta.has(args[0])) {
          meta.set(args[0], { value: args[1], updated_at: args[2] });
          return { meta: { changes: 1 } };
        }
        return { meta: { changes: 0 } };
      }
      if (sql.startsWith("INSERT INTO meta")) {
        meta.set(args[0], { value: args[1], updated_at: args[2] });
        return { meta: { changes: 1 } };
      }
      if (sql.startsWith("INSERT INTO provider_state")) {
        const [provider, etag, last_modified, content_hash, last_attempt_at, last_success_at, last_content_updated_at, last_http_status, last_error, consecutive_failures, retry_after_until, provider_reported_stale, schema_valid] = args;
        providerState.set(provider, { provider, etag, last_modified, content_hash, last_attempt_at, last_success_at, last_content_updated_at, last_http_status, last_error, consecutive_failures, retry_after_until, provider_reported_stale, schema_valid });
        return { meta: { changes: 1 } };
      }
      if (sql.startsWith("INSERT INTO events")) {
        const [canonical_id, original_post_id, source_url, provider, corroborating_providers, event_timestamp, classification, reset_type, announcement_status, summary, author, expected_deadline, timing_precision, scheduled_time, expected_date_label, expected_window_label, banked_expiration, disagreement, fetched_at] = args;
        const prev = events.get(canonical_id);
        events.set(canonical_id, {
          canonical_id, original_post_id, source_url, provider, corroborating_providers,
          event_timestamp, classification, reset_type, announcement_status, summary, author,
          expected_deadline: expected_deadline ?? prev?.expected_deadline ?? null,
          timing_precision: timing_precision ?? prev?.timing_precision ?? null,
          scheduled_time: scheduled_time ?? prev?.scheduled_time ?? null,
          expected_date_label: expected_date_label ?? prev?.expected_date_label ?? null,
          expected_window_label: expected_window_label ?? prev?.expected_window_label ?? null,
          banked_expiration, disagreement, fetched_at,
        });
        return { meta: { changes: 1 } };
      }
      if (sql.startsWith("DELETE FROM events WHERE canonical_id NOT IN")) {
        const limit = args[0];
        const sorted = [...events.values()].sort((a, b) => Date.parse(b.event_timestamp) - Date.parse(a.event_timestamp));
        for (const old of sorted.slice(limit)) events.delete(old.canonical_id);
        return { meta: { changes: 0 } };
      }
      if (sql.startsWith("INSERT OR IGNORE INTO deliveries")) {
        if (!deliveries.has(args[0])) {
          deliveries.set(args[0], { dedup_key: args[0], category: args[1], delivered_at: args[2], status: args[3], channel: args[4] });
          return { meta: { changes: 1 } };
        }
        return { meta: { changes: 0 } };
      }
      if (sql.startsWith("DELETE FROM deliveries WHERE dedup_key NOT IN")) {
        return { meta: { changes: 0 } };
      }
      if (sql.startsWith("INSERT INTO pairing_tokens")) {
        pairingTokens.set(args[0], { token_hash: args[0], label: args[1], expires_at: args[2], used_at: null, created_at: args[3] });
        return { meta: { changes: 1 } };
      }
      if (sql.startsWith("UPDATE pairing_tokens SET used_at = ? WHERE token_hash = ? AND used_at IS NULL")) {
        const r = pairingTokens.get(args[1]);
        if (!r || r.used_at) return { meta: { changes: 0 } };
        r.used_at = args[0];
        return { meta: { changes: 1 } };
      }
      if (sql.startsWith("INSERT INTO devices")) {
        devices.set(args[0], { device_id: args[0], label: args[1], token_hash: args[2], scope: "device", created_at: args[3], revoked_at: null });
        return { meta: { changes: 1 } };
      }
      if (sql.startsWith("UPDATE devices SET revoked_at = ? WHERE device_id = ?")) {
        const d = devices.get(args[1]);
        if (d) d.revoked_at = args[0];
        return { meta: { changes: d ? 1 : 0 } };
      }
      if (sql === "DELETE FROM subscriptions") {
        const removed = subscriptions.size;
        subscriptions.clear();
        return { meta: { changes: removed } };
      }
      if (sql.startsWith("DELETE FROM subscriptions WHERE device_id = ?")) {
        let removed = 0;
        for (const [k, s] of subscriptions.entries()) {
          if (s.device_id === args[0]) { subscriptions.delete(k); removed++; }
        }
        return { meta: { changes: removed } };
      }
      if (sql.startsWith("INSERT INTO subscriptions")) {
        const [id, device_id, endpoint, p256dh, auth, categories_json, created_at] = args;
        const existing = [...subscriptions.entries()].find(([, s]) => s.endpoint === endpoint);
        if (existing) {
          subscriptions.set(existing[0], { ...existing[1], device_id, p256dh, auth, categories_json });
        } else {
          subscriptions.set(id, { id, device_id, endpoint, p256dh, auth, categories_json, created_at });
        }
        return { meta: { changes: 1 } };
      }
      if (sql.startsWith("DELETE FROM subscriptions WHERE (id = ? OR endpoint = ?) AND device_id IS NULL")) {
        for (const [k, s] of subscriptions.entries()) {
          if (s.device_id === null && (s.id === args[0] || s.endpoint === args[1])) subscriptions.delete(k);
        }
        return { meta: { changes: 1 } };
      }
      if (sql.startsWith("DELETE FROM subscriptions WHERE (id = ? OR endpoint = ?) AND device_id = ?")) {
        for (const [k, s] of subscriptions.entries()) {
          if (s.device_id === args[2] && (s.id === args[0] || s.endpoint === args[1])) subscriptions.delete(k);
        }
        return { meta: { changes: 1 } };
      }
      if (sql.startsWith("DELETE FROM subscriptions WHERE id = ?")) {
        subscriptions.delete(args[0]);
        return { meta: { changes: 1 } };
      }
      throw new Error(`Unhandled mock SQL: ${sql}`);
    };

    return {
      first: async () => runFirst(),
      all: async () => runAll(),
      run: async () => runWrite(),
    };
  }

  const db = {
    prepare(sql: string) {
      return {
        ...exec(sql, []),
        bind: (...args: any[]) => exec(sql, args),
      };
    },
    async batch(stmts: Array<{ run: () => Promise<any> }>) {
      const out = [];
      for (const s of stmts) out.push(await s.run());
      return out;
    },
    _stores: { meta, providerState, events, deliveries, devices, pairingTokens, subscriptions },
  };
  return db as unknown as D1Database & { _stores: typeof db._stores };
}

function makeEnv(db: D1Database, overrides: Partial<Env> = {}): Env {
  return {
    DB: db,
    RELAY_VERSION: "0.6.0-b",
    USER_AGENT: "ResetRelay-Relay-Test/0.6.0-b",
    OWNER_TOKEN: "owner-secret-token-0123456789abcdef",
    ...overrides,
  };
}

describe("codex-reset.com dual forecast parsing", () => {
  it("uses reset_outlook as primary and keeps global-only separate without mixing", () => {
    const sample = {
      updated_at: "2026-12-28T15:54:49Z",
      confidence: "medium",
      probabilities: { rounded_24h: 11, rounded_48h: 20 },
      time_window: { label: "8 PM - 11 PM" },
      reset_outlook: {
        version: "reset-opportunity-v1",
        scope: "global_or_new_banked",
        updated_at: "2026-12-28T15:54:49Z",
        confidence: "low",
        probabilities: { rounded_24h: 26, rounded_48h: 45 },
        time_window: { label: "4 AM - 7 AM" },
      },
    };
    const parsed = parseCodexResetForecast(sample, "2026-12-28T16:00:00Z");
    expect(parsed.primary?.scope).toBe("global_or_new_banked");
    expect(parsed.primary?.probability24h).toBeCloseTo(0.26);
    expect(parsed.primary?.probability48h).toBeCloseTo(0.45);
    expect(parsed.primary?.confidence).toBe("low");

    expect(parsed.globalOnly?.scope).toBe("global_only");
    expect(parsed.globalOnly?.probability24h).toBeCloseTo(0.11);
    expect(parsed.globalOnly?.probability48h).toBeCloseTo(0.20);
    expect(parsed.globalOnly?.confidence).toBe("medium");
  });

  it("falls back to global-only when reset_outlook is absent", () => {
    const parsed = parseCodexResetForecast(
      { updated_at: "2026-12-28T15:54:49Z", confidence: "medium", probabilities: { rounded_24h: 11, rounded_48h: 20 } },
      "2026-12-28T16:00:00Z"
    );
    expect(parsed.primary?.scope).toBe("global_only");
    expect(parsed.primary?.probability24h).toBeCloseTo(0.11);
  });
});

describe("classification & deduplication", () => {
  it("distinguishes hints, announcements, rollouts, confirmed, banked, and unrelated", () => {
    expect(classifyText("Nice weather in SF")).toBe("unrelated");
    expect(classifyText("Might have a holiday reset surprise soon")).toBe("officialHint");
    expect(classifyText("Tomorrow there is another reset. Lands by 4pm PST.")).toBe("officialAnnouncement");
    expect(classifyText("Reset is rolling out, 10-15 minutes")).toBe("resetPropagating");
    expect(classifyText("Reset got stuck, but done now.")).toBe("resetConfirmed");
    expect(classifyText("Banked reset is online")).toBe("bankedResetAvailable");
    expect(classifyText("Permanent 2x limits")).toBe("permanentLimitChange");
  });

  it("merges duplicate X posts across providers and flags status disagreements", () => {
    const now = "2026-12-28T16:00:00Z";
    const e1: ResetEvent = {
      canonicalId: "x:2137338978378641753",
      originalPostId: "2137338978378641753",
      sourceUrl: "https://x.com/thsottiaux/status/2137338978378641753",
      provider: "codex-reset.com",
      corroboratingProviders: ["codex-reset.com"],
      eventTimestamp: now,
      fetchedAt: now,
      classification: "resetPropagating",
      resetType: "regular",
      announcementStatus: "rolling_out",
      summary: "Rolling out",
      author: "@thsottiaux",
      expectedDeadline: null,
      bankedExpiration: null,
      disagreement: null,
    };
    const e2: ResetEvent = { ...e1, provider: "tibosay.com", corroboratingProviders: ["tibosay.com"], classification: "resetConfirmed" };
    const res = deduplicateEvents([e1, e2]);
    expect(res.events).toHaveLength(1);
    expect(res.events[0].corroboratingProviders.sort()).toEqual(["codex-reset.com", "tibosay.com"]);
    expect(res.disagreements).toHaveLength(1);
  });
});

describe("state machine, hysteresis & stale detection", () => {
  it("applies 5% hysteresis around high-likelihood threshold", () => {
    const nowMs = Date.parse("2026-12-28T16:00:00Z");
    const makeF = (p: number) => ({
      provider: "codex-reset.com" as const,
      scope: "global_or_new_banked" as const,
      modelVersion: "v1",
      updatedAt: "2026-12-28T16:00:00Z",
      probability24h: p,
      probability48h: null,
      probability6h: null,
      confidence: "medium",
      timeWindowLabel: null,
    });
    expect(evaluateState({ nowMs, previousState: "idle", allStale: false, primaryForecast: makeF(0.81), events: [], thresholdPercent: 80 }).state).toBe("highLikelihood");
    expect(evaluateState({ nowMs, previousState: "highLikelihood", allStale: false, primaryForecast: makeF(0.77), events: [], thresholdPercent: 80 }).state).toBe("highLikelihood");
    expect(evaluateState({ nowMs, previousState: "idle", allStale: false, primaryForecast: makeF(0.77), events: [], thresholdPercent: 80 }).state).toBe("idle");
    expect(evaluateState({ nowMs, previousState: "highLikelihood", allStale: false, primaryForecast: makeF(0.74), events: [], thresholdPercent: 80 }).state).toBe("idle");
  });

  it("produces stale snapshot and suppresses alerts when all providers are stale", () => {
    const snap = buildSnapshot({
      relayVersion: "0.6.0-b",
      nowIso: "2026-12-28T16:00:00Z",
      previousState: "idle",
      primaryForecast: null,
      globalOnlyForecast: null,
      secondaryForecasts: [],
      events: [],
      sources: [
        {
          provider: "codex-reset.com",
          etag: null,
          lastModified: null,
          contentHash: null,
          lastAttemptAt: "2026-12-28T16:00:00Z",
          lastSuccessAt: "2026-12-28T14:00:00Z",
          lastContentUpdatedAt: null,
          lastHttpStatus: 200,
          lastError: null,
          consecutiveFailures: 0,
          retryAfterUntil: null,
          providerReportedStale: false,
          schemaValid: true,
        },
      ],
      prefs: DEFAULT_PREFERENCES,
    });
    expect(snap.stale).toBe(true);
    expect(snap.state).toBe("stale");
    expect(notificationForState(snap, DEFAULT_PREFERENCES)).toBeNull();
  });

  it("parses TiboSay status and ignores chatter", () => {
    const out = parseTiboSayStatus(
      {
        data: {
          oracle: { chance6h: 5, chance24h: 22, updatedAt: "2026-12-28T15:56:00Z" },
          radar: [{ id: "1", postedAt: "2026-12-28T15:00:00Z", tweetText: "Hello!", aiCategory: "chatter" }],
        },
      },
      "2026-12-28T16:00:00Z"
    );
    expect(out.forecast?.probability24h).toBeCloseTo(0.22);
    expect(out.signals).toHaveLength(0);
  });
});

describe("security, SSRF, and Web Push crypto", () => {
  it("blocks private/loopback/HTTP URLs and restricts push endpoints", () => {
    expect(isSafeRemoteHttpsUrl("https://ntfy.sh")).toBe(true);
    expect(isSafeRemoteHttpsUrl("http://ntfy.sh")).toBe(false);
    expect(isSafeRemoteHttpsUrl("https://127.0.0.1/secret")).toBe(false);
    expect(isSafeRemoteHttpsUrl("https://169.254.169.254/latest/meta-data")).toBe(false);

    expect(isAllowedPushEndpoint("https://web.push.apple.com/abc")).toBe(true);
    expect(isAllowedPushEndpoint("https://fcm.googleapis.com/fcm/send/xyz")).toBe(true);
    expect(isAllowedPushEndpoint("https://evil.example.com/hook")).toBe(false);
  });

  it("compares secrets in constant time", async () => {
    expect(await timingSafeEqual("secret-token-1234", "secret-token-1234")).toBe(true);
    expect(await timingSafeEqual("secret-token-1234", "secret-token-9999")).toBe(false);
  });

  it("generates valid VAPID ES256 JWT header and RFC 8291 aes128gcm encrypted payload", async () => {
    // Generate ephemeral P-256 keypair for VAPID
    const vapidPair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
    const vapidPubRaw = new Uint8Array((await crypto.subtle.exportKey("raw", vapidPair.publicKey)) as ArrayBuffer);
    const vapidJwk = (await crypto.subtle.exportKey("jwk", vapidPair.privateKey)) as JsonWebKey;
    const authHeader = await createVapidAuthHeader("https://web.push.apple.com/test", {
      publicKey: base64UrlEncode(vapidPubRaw),
      privateKey: vapidJwk.d!,
      subject: "mailto:test@example.com",
    });
    expect(authHeader.startsWith("vapid t=")).toBe(true);
    expect(authHeader.includes(", k=")).toBe(true);

    // Generate ephemeral P-256 UA keypair for subscription
    const uaPair = (await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"])) as CryptoKeyPair;
    const uaPubRaw = new Uint8Array((await crypto.subtle.exportKey("raw", uaPair.publicKey)) as ArrayBuffer);
    const authSecret = crypto.getRandomValues(new Uint8Array(16));
    const encrypted = await encryptWebPushPayload(
      { endpoint: "https://web.push.apple.com/test", p256dh: base64UrlEncode(uaPubRaw), auth: base64UrlEncode(authSecret) },
      JSON.stringify({ title: "Test", body: "Hello Web Push" })
    );
    // 16 salt + 4 rs + 1 idlen + 65 as_pub + ciphertext + 16 GCM tag
    expect(encrypted.length).toBeGreaterThan(86 + 16);
    expect(encrypted[20]).toBe(65);
  });

  it("blocks insecure or private ntfy URLs without making outbound requests", async () => {
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);
    expect((await sendRelayNtfy({ serverUrl: "http://ntfy.sh", topic: "t", title: "x", body: "y", userAgent: "ua" })).ok).toBe(false);
    expect((await sendRelayNtfy({ serverUrl: "https://127.0.0.1", topic: "t", title: "x", body: "y", userAgent: "ua" })).ok).toBe(false);
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("enforces UTF-8 byte limits and parses Retry-After headers", async () => {
    await expect(readBoundedText(new Response("éééé"), 4)).rejects.toThrow(/max size/);
    await expect(readBoundedText(new Response("ok", { headers: { "content-length": "999" } }), 10)).rejects.toThrow(/max size/);
    expect(parseRetryAfterMs("120")).toBe(120_000);
    expect(parseRetryAfterMs("999999")).toBe(3_600_000);
    expect(parseRetryAfterMs("invalid")).toBeNull();
  });
});

describe("gpt-resets.com RSS parsing", () => {
  it("prefers embedded GUID UTC timestamp, decodes entities, and classifies banked resets", () => {
    const xml = `<?xml version="1.0"?>
      <rss version="2.0"><channel>
        <item>
          <title>Codex reset &amp; roll out</title>
          <link>https://x.com/thsottiaux/status/2137338978378641753</link>
          <description><![CDATA[Global limits reset complete]]></description>
          <guid>landed-codex-20261227T042500Z</guid>
          <pubDate>Sun, 27 Dec 2026 06:00:00 GMT</pubDate>
        </item>
        <item>
          <title>Banked reset granted</title>
          <link>javascript:alert(1)</link>
          <description>Banked reset credit issued</description>
          <guid>banked-codex-20261226T120000Z</guid>
        </item>
      </channel></rss>`;
    const events = parseGptResetsRss(xml, "2026-12-28T16:00:00Z");
    expect(events).toHaveLength(2);
    expect(events[0].eventTimestamp).toBe("2026-12-27T04:25:00Z");
    expect(events[0].canonicalId).toBe("x:2137338978378641753");
    expect(events[0].resetType).toBe("regular");
    expect(events[1].resetType).toBe("banked");
    expect(events[1].sourceUrl).toBeNull();
  });
});

describe("pairing, auth, subscriptions, and baseline poll suppression", () => {
  it("enforces owner auth, single-use pairing, replay/expiry rejection, and device revocation", async () => {
    const db = createMockD1();
    const env = makeEnv(db);
    const ownerAuth = { Authorization: `Bearer ${env.OWNER_TOKEN}` };

    // Unauthorized access blocked
    expect((await worker.fetch(new Request("https://relay.example/api/v1/pairing", { method: "POST" }), env)).status).toBe(401);
    expect((await worker.fetch(new Request("https://relay.example/api/v1/devices"), env)).status).toBe(401);

    // Owner mints pairing token
    const pairRes = await worker.fetch(new Request("https://relay.example/api/v1/pairing", {
      method: "POST",
      headers: { ...ownerAuth, "Content-Type": "application/json" },
      body: JSON.stringify({ label: "iPhone" }),
    }), env);
    expect(pairRes.status).toBe(201);
    const { pairingToken } = (await pairRes.json()) as { pairingToken: string };

    // Claim succeeds once
    const claim1 = await worker.fetch(new Request("https://relay.example/api/v1/pair/claim", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ pairingToken }),
    }), env);
    expect(claim1.status).toBe(201);
    const { deviceId, deviceToken } = (await claim1.json()) as { deviceId: string; deviceToken: string };

    // Replay rejected
    const claim2 = await worker.fetch(new Request("https://relay.example/api/v1/pair/claim", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ pairingToken }),
    }), env);
    expect(claim2.status).toBe(401);

    // Expired token rejected
    const expPair = await worker.fetch(new Request("https://relay.example/api/v1/pairing", {
      method: "POST",
      headers: { ...ownerAuth, "Content-Type": "application/json" },
      body: JSON.stringify({ label: "Old" }),
    }), env);
    const { pairingToken: oldToken } = (await expPair.json()) as { pairingToken: string };
    for (const row of db._stores.pairingTokens.values()) {
      if (!row.used_at) row.expires_at = "2020-01-01T00:00:00Z";
    }
    const expClaim = await worker.fetch(new Request("https://relay.example/api/v1/pair/claim", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ pairingToken: oldToken }),
    }), env);
    expect(expClaim.status).toBe(401);

    // Device can read preferences but cannot modify them (403)
    const devAuth = { Authorization: `Bearer ${deviceToken}` };
    expect((await worker.fetch(new Request("https://relay.example/api/v1/preferences", { headers: devAuth }), env)).status).toBe(200);
    expect((await worker.fetch(new Request("https://relay.example/api/v1/preferences", {
      method: "PUT",
      headers: { ...devAuth, "Content-Type": "application/json" },
      body: JSON.stringify({ highLikelihoodThresholdPercent: 60 }),
    }), env)).status).toBe(403);

    // Invalid push endpoint rejected (400)
    expect((await worker.fetch(new Request("https://relay.example/api/v1/subscriptions", {
      method: "POST",
      headers: { ...devAuth, "Content-Type": "application/json" },
      body: JSON.stringify({ endpoint: "https://evil.example/hook", p256dh: "a", auth: "b" }),
    }), env)).status).toBe(400);

    // Oversized body rejected (400)
    expect((await worker.fetch(new Request("https://relay.example/api/v1/subscriptions", {
      method: "POST",
      headers: { ...ownerAuth, "Content-Type": "application/json" },
      body: JSON.stringify({ pad: "x".repeat(20_000) }),
    }), env)).status).toBe(400);

    // Both owner and device can register valid push subscriptions
    const ownerSub = await worker.fetch(new Request("https://relay.example/api/v1/subscriptions", {
      method: "POST",
      headers: { ...ownerAuth, "Content-Type": "application/json" },
      body: JSON.stringify({ endpoint: "https://web.push.apple.com/owner", p256dh: "p", auth: "a" }),
    }), env);
    expect(ownerSub.status).toBe(201);
    const devSub = await worker.fetch(new Request("https://relay.example/api/v1/subscriptions", {
      method: "POST",
      headers: { ...devAuth, "Content-Type": "application/json" },
      body: JSON.stringify({ endpoint: "https://fcm.googleapis.com/fcm/send/dev", p256dh: "p", auth: "a" }),
    }), env);
    expect(devSub.status).toBe(201);
    expect(db._stores.subscriptions.size).toBe(2);

    // Revoking device removes its subscription and blocks future auth, leaving owner sub intact
    expect((await worker.fetch(new Request(`https://relay.example/api/v1/devices/${deviceId}`, { method: "DELETE", headers: ownerAuth }), env)).status).toBe(200);
    expect((await worker.fetch(new Request("https://relay.example/api/v1/preferences", { headers: devAuth }), env)).status).toBe(401);
    expect(db._stores.subscriptions.size).toBe(1);
    expect([...db._stores.subscriptions.values()][0].device_id).toBeNull();
  });

  it("suppresses historical alerts on baseline poll, notifies once on new event, and deduplicates repeats", async () => {
    const db = createMockD1();
    const env = makeEnv(db, { NTFY_SERVER_URL: "https://ntfy.sh", NTFY_TOPIC: "test-topic" });
    await worker.fetch(new Request("https://relay.example/api/v1/preferences", {
      method: "PUT",
      headers: { Authorization: `Bearer ${env.OWNER_TOKEN}`, "Content-Type": "application/json" },
      body: JSON.stringify({ ntfyEnabled: true }),
    }), env);

    const ntfyCalls: string[] = [];
    let alertId = "2137000000000000001";
    let alertTime = "2026-12-28T15:30:00Z";

    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith("https://ntfy.sh/")) {
        ntfyCalls.push(url);
        return new Response("ok", { status: 200 });
      }
      if (url.includes("codex-reset.com/api/forecast")) {
        return new Response(JSON.stringify({
          updated_at: alertTime,
          confidence: "low",
          probabilities: { rounded_24h: 11, rounded_48h: 20 },
          reset_outlook: { scope: "global_or_new_banked", updated_at: alertTime, confidence: "low", probabilities: { rounded_24h: 26, rounded_48h: 45 } },
          latest_alert: { id: alertId, state: "confirmed", kind: "regular", observed_at: alertTime, observation_message: "Reset confirmed" },
        }), { status: 200 });
      }
      if (url.includes("tibosay.com")) return new Response(JSON.stringify({ data: { oracle: { chance24h: 22, updatedAt: alertTime } } }), { status: 200 });
      if (url.includes("codex-resets.com")) return new Response(JSON.stringify({ data: {} }), { status: 200 });
      if (url.includes("gpt-resets.com")) return new Response("<rss><channel></channel></rss>", { status: 200 });
      return new Response("not found", { status: 404 });
    }));

    // 1. Baseline poll establishes state without notifying
    const r1 = await runScheduledPoll(env, new Date("2026-12-28T16:00:00Z"));
    expect(r1.polled).toContain("codex-reset.com");
    expect(r1.polled).toContain("gpt-resets.com");
    expect(r1.notified).toBe(false);
    expect(ntfyCalls).toHaveLength(0);

    // 2. New event triggers exactly one notification
    alertId = "2137000000000000002";
    alertTime = "2026-12-28T16:01:00Z";
    const r2 = await runScheduledPoll(env, new Date("2026-12-28T16:02:00Z"));
    expect(r2.notified).toBe(true);
    expect(ntfyCalls).toHaveLength(1);

    // 3. Repeated poll with same event does NOT duplicate notification
    const r3 = await runScheduledPoll(env, new Date("2026-12-28T16:04:00Z"));
    expect(r3.notified).toBe(false);
    expect(ntfyCalls).toHaveLength(1);
  });

  it("matches Mac rules: official_signal overrides forecast with dateOnly timing (no midnight countdown)", () => {
    const sample = {
      mode: "announced",
      updated_at: "2026-12-29T04:24:49Z",
      confidence: "medium",
      probabilities: { rounded_24h: 11, rounded_48h: 21 },
      reset_outlook: {
        scope: "global_or_new_banked",
        updated_at: "2026-12-29T04:24:49Z",
        confidence: "medium",
        probabilities: { rounded_24h: 44, rounded_48h: 69 },
      },
      official_signal: {
        tweet_id: "2137714741552595054",
        summary: "We will reset again tomorrow",
        at: "2026-12-29T00:58:05Z",
        url: "https://x.com/thsottiaux/status/2137714741552595054",
        signal_type: "dated_commitment",
        window: { label: "end of Tuesday", end_at: "2026-12-30T07:59:59Z", time_zone: "America/Los_Angeles", target_at: "2026-12-30T07:59:59Z" },
      },
    };
    const parsed = parseCodexResetForecast(sample, "2026-12-29T04:25:00Z");
    expect(parsed.officialSignalEvent?.timingPrecision).toBe("dateOnly");
    expect(parsed.officialSignalEvent?.scheduledTime).toBeNull();
    expect(parsed.officialSignalEvent?.expectedDateLabel).toBe("Dec 29");
    const snap = buildSnapshot({
      relayVersion: "0.6.0-b",
      nowIso: "2026-12-29T04:25:00Z",
      previousState: "idle",
      primaryForecast: parsed.primary,
      globalOnlyForecast: parsed.globalOnly,
      secondaryForecasts: [],
      events: parsed.officialSignalEvent ? [parsed.officialSignalEvent] : [],
      sources: [],
      prefs: DEFAULT_PREFERENCES,
    });
    expect(snap.state).toBe("announced");
    expect(snap.primaryForecast?.probability24h).toBeCloseTo(0.44);
    expect(snap.primaryForecast?.probability48h).toBeCloseTo(0.69);
    const notif = notificationForState(snap, DEFAULT_PREFERENCES);
    expect(notif?.body).toContain("Expected Dec 29 · Exact time unknown");
  });

  it("supports snapshot ETag 304 caching, detailed health freshness, and timing-field persistence", async () => {
    const db = createMockD1();
    const env = makeEnv(db);
    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes("codex-reset.com/api/forecast")) {
        return new Response(JSON.stringify({
          mode: "announced",
          updated_at: "2026-12-29T04:24:49Z",
          probabilities: { rounded_24h: 11, rounded_48h: 21 },
          reset_outlook: { scope: "global_or_new_banked", updated_at: "2026-12-29T04:24:49Z", confidence: "medium", probabilities: { rounded_24h: 44, rounded_48h: 69 } },
          official_signal: {
            tweet_id: "2137714741552595054",
            summary: "We will reset again tomorrow",
            at: "2026-12-29T00:58:05Z",
            url: "https://x.com/thsottiaux/status/2137714741552595054",
            signal_type: "dated_commitment",
            window: { label: "end of Tuesday", end_at: "2026-12-30T07:59:59Z", time_zone: "America/Los_Angeles", target_at: "2026-12-30T07:59:59Z" },
          },
        }), { status: 200 });
      }
      if (url.includes("tibosay.com")) return new Response(JSON.stringify({ data: {} }), { status: 200 });
      if (url.includes("codex-resets.com")) return new Response(JSON.stringify({ data: {} }), { status: 200 });
      if (url.includes("gpt-resets.com")) return new Response("<rss><channel></channel></rss>", { status: 200 });
      return new Response("not found", { status: 404 });
    }));

    const freshNow = new Date();
    await runScheduledPoll(env, freshNow);
    const healthRes = await worker.fetch(new Request("https://relay.example/api/v1/health"), env);
    expect(healthRes.status).toBe(200);
    const health = (await healthRes.json()) as any;
    expect(health.baselineComplete).toBe(true);
    expect(Array.isArray(health.sources)).toBe(true);
    expect(health.sources.some((s: any) => s.provider === "codex-reset.com" && s.fresh)).toBe(true);

    const snap1 = await worker.fetch(new Request("https://relay.example/api/v1/snapshot"), env);
    expect(snap1.status).toBe(200);
    const etag = snap1.headers.get("etag");
    expect(etag).toBeTruthy();
    const body = (await snap1.json()) as any;
    expect(body.activeEvent?.timingPrecision).toBe("dateOnly");
    expect(body.activeEvent?.expectedDateLabel).toBe("Dec 29");

    const snap304 = await worker.fetch(new Request("https://relay.example/api/v1/snapshot", { headers: { "If-None-Match": etag! } }), env);
    expect(snap304.status).toBe(304);
  });

  it("preserves retry eligibility when all notification channels fail and isolates per-channel failures", async () => {
    const db = createMockD1();
    const env = makeEnv(db, { NTFY_SERVER_URL: "https://ntfy.sh", NTFY_TOPIC: "test-topic" });
    await worker.fetch(new Request("https://relay.example/api/v1/preferences", {
      method: "PUT",
      headers: { Authorization: `Bearer ${env.OWNER_TOKEN}`, "Content-Type": "application/json" },
      body: JSON.stringify({ ntfyEnabled: true }),
    }), env);

    let alertId = "2137000000000000010";
    let alertTime = "2026-12-28T15:30:00Z";
    let ntfyStatus = 503;

    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith("https://ntfy.sh/")) {
        return new Response(ntfyStatus === 200 ? "ok" : "err", { status: ntfyStatus });
      }
      if (url.includes("codex-reset.com/api/forecast")) {
        return new Response(JSON.stringify({
          updated_at: alertTime,
          confidence: "low",
          probabilities: { rounded_24h: 11, rounded_48h: 20 },
          latest_alert: { id: alertId, state: "confirmed", kind: "regular", observed_at: alertTime, observation_message: "Reset confirmed" },
        }), { status: 200 });
      }
      if (url.includes("tibosay.com")) return new Response(JSON.stringify({ data: {} }), { status: 200 });
      if (url.includes("codex-resets.com")) return new Response(JSON.stringify({ data: {} }), { status: 200 });
      if (url.includes("gpt-resets.com")) return new Response("<rss><channel></channel></rss>", { status: 200 });
      return new Response("not found", { status: 404 });
    }));

    // Baseline
    await runScheduledPoll(env, new Date("2026-12-28T16:00:00Z"));

    // New event arrives while ntfy returns 503 -> must NOT burn dedupKey
    alertId = "2137000000000000011";
    alertTime = "2026-12-28T16:01:00Z";
    const failRun = await runScheduledPoll(env, new Date("2026-12-28T16:02:00Z"));
    expect(failRun.notified).toBe(false);
    expect(db._stores.deliveries.size).toBe(0);

    // Next poll after recovery succeeds and records dedupKey once
    ntfyStatus = 200;
    const retryRun = await runScheduledPoll(env, new Date("2026-12-28T16:04:00Z"));
    expect(retryRun.notified).toBe(true);
    expect(db._stores.deliveries.size).toBe(1);
  });

  it("matches RFC 8291 Section 5 official aes128gcm test vector byte-for-byte and verifies VAPID ES256 signature", async () => {
    // Official constants from https://www.rfc-editor.org/rfc/rfc8291.txt Section 5
    const salt = base64UrlDecode("DGv6ra1nlYgDCS1FRnbzlw");
    const authSecret = "BTBZMqHH6r4Tts7J_aSIgg";
    const uaPublic = "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4";
    const asPublicBytes = base64UrlDecode("BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8");
    const asPrivateD = "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw";
    const expectedBody =
      "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27ml" +
      "mlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPT" +
      "pK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN";

    const senderPub = await crypto.subtle.importKey("raw", asPublicBytes, { name: "ECDH", namedCurve: "P-256" }, true, []);
    const senderPriv = await crypto.subtle.importKey(
      "jwk",
      {
        kty: "EC",
        crv: "P-256",
        x: base64UrlEncode(asPublicBytes.slice(1, 33)),
        y: base64UrlEncode(asPublicBytes.slice(33, 65)),
        d: asPrivateD,
        ext: true,
      },
      { name: "ECDH", namedCurve: "P-256" },
      true,
      ["deriveBits"]
    );
    const encrypted = await encryptWebPushPayload(
      { endpoint: "https://push.example.net/push/test", p256dh: uaPublic, auth: authSecret },
      "When I grow up, I want to be a watermelon",
      { salt, senderKeyPair: { publicKey: senderPub, privateKey: senderPriv } }
    );
    expect(base64UrlEncode(encrypted)).toBe(expectedBody);

    // Verify VAPID ES256 JWT signature cryptographically using public key
    const vapidPair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
    const vapidPubRaw = new Uint8Array((await crypto.subtle.exportKey("raw", vapidPair.publicKey)) as ArrayBuffer);
    const vapidJwk = (await crypto.subtle.exportKey("jwk", vapidPair.privateKey)) as JsonWebKey;
    const header = await createVapidAuthHeader("https://web.push.apple.com/abc", {
      publicKey: base64UrlEncode(vapidPubRaw),
      privateKey: vapidJwk.d!,
      subject: "mailto:test@example.com",
    }, 1798500000);
    const jwt = header.match(/^vapid t=([^,]+), k=(.+)$/)![1];
    const [h, p, s] = jwt.split(".");
    const claims = JSON.parse(new TextDecoder().decode(base64UrlDecode(p)));
    expect(claims).toEqual({ aud: "https://web.push.apple.com", exp: 1798500000 + 43200, sub: "mailto:test@example.com" });
    const sigValid = await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      vapidPair.publicKey,
      base64UrlDecode(s),
      new TextEncoder().encode(`${h}.${p}`)
    );
    expect(sigValid).toBe(true);
  });

  it("tracks delivery & retries independently per destination and channel, and cleans up 410 endpoints", async () => {
    const db = createMockD1();
    const vapidPair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
    const vapidPubRaw = new Uint8Array((await crypto.subtle.exportKey("raw", vapidPair.publicKey)) as ArrayBuffer);
    const vapidJwk = (await crypto.subtle.exportKey("jwk", vapidPair.privateKey)) as JsonWebKey;
    const env = makeEnv(db, {
      VAPID_PUBLIC_KEY: base64UrlEncode(vapidPubRaw),
      VAPID_PRIVATE_KEY: vapidJwk.d!,
      VAPID_SUBJECT: "mailto:test@example.com",
      NTFY_SERVER_URL: "https://ntfy.sh",
      NTFY_TOPIC: "test-topic",
    });

    await worker.fetch(new Request("https://relay.example/api/v1/preferences", {
      method: "PUT",
      headers: { Authorization: `Bearer ${env.OWNER_TOKEN}`, "Content-Type": "application/json" },
      body: JSON.stringify({ ntfyEnabled: true }),
    }), env);

    // Register 3 subscriptions: A (succeeds), B (500 then 200), C (410 expired -> removed)
    const uaPair = (await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"])) as CryptoKeyPair;
    const p256dh = base64UrlEncode(new Uint8Array((await crypto.subtle.exportKey("raw", uaPair.publicKey)) as ArrayBuffer));
    const auth = base64UrlEncode(crypto.getRandomValues(new Uint8Array(16)));
    for (const ep of [
      "https://web.push.apple.com/devA",
      "https://web.push.apple.com/devB",
      "https://web.push.apple.com/devC-expired",
    ]) {
      await worker.fetch(new Request("https://relay.example/api/v1/subscriptions", {
        method: "POST",
        headers: { Authorization: `Bearer ${env.OWNER_TOKEN}`, "Content-Type": "application/json" },
        body: JSON.stringify({ endpoint: ep, p256dh, auth }),
      }), env);
    }

    const counts: Record<string, number> = { A: 0, B: 0, C: 0, ntfy: 0 };
    let bStatus = 500;
    let ntfyStatus = 503;
    let alertId = "2137000000000000020";
    let alertTime = "2026-12-28T15:30:00Z";

    vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.endsWith("/devA")) { counts.A += 1; return new Response("", { status: 201 }); }
      if (url.endsWith("/devB")) { counts.B += 1; return new Response("", { status: bStatus }); }
      if (url.endsWith("/devC-expired")) { counts.C += 1; return new Response("", { status: 410 }); }
      if (url.startsWith("https://ntfy.sh/")) { counts.ntfy += 1; return new Response("", { status: ntfyStatus }); }
      if (url.includes("codex-reset.com/api/forecast")) {
        return new Response(JSON.stringify({
          updated_at: alertTime,
          confidence: "low",
          probabilities: { rounded_24h: 11, rounded_48h: 20 },
          latest_alert: { id: alertId, state: "confirmed", kind: "regular", observed_at: alertTime, observation_message: "Reset confirmed" },
        }), { status: 200 });
      }
      if (url.includes("tibosay.com")) return new Response(JSON.stringify({ data: {} }), { status: 200 });
      if (url.includes("codex-resets.com")) return new Response(JSON.stringify({ data: {} }), { status: 200 });
      if (url.includes("gpt-resets.com")) return new Response("<rss><channel></channel></rss>", { status: 200 });
      return new Response("not found", { status: 404 });
    }));

    // Baseline
    await runScheduledPoll(env, new Date("2026-12-28T16:00:00Z"));

    // Poll 1: A succeeds, B fails (500), C returns 410 (removed), ntfy fails (503)
    alertId = "2137000000000000021";
    alertTime = "2026-12-28T16:01:00Z";
    const p1 = await runScheduledPoll(env, new Date("2026-12-28T16:02:00Z"));
    expect(p1.notified).toBe(true); // A succeeded
    expect(counts).toEqual({ A: 1, B: 1, C: 1, ntfy: 1 });
    expect(db._stores.subscriptions.size).toBe(2); // C removed

    // Poll 2: B & ntfy recover -> MUST retry ONLY B & ntfy, NEVER duplicate A or C!
    bStatus = 201;
    ntfyStatus = 200;
    const p2 = await runScheduledPoll(env, new Date("2026-12-28T16:04:00Z"));
    expect(p2.notified).toBe(true);
    expect(counts).toEqual({ A: 1, B: 2, C: 1, ntfy: 2 });

    // Poll 3: All succeeded -> zero duplicate sends
    const p3 = await runScheduledPoll(env, new Date("2026-12-28T16:06:00Z"));
    expect(p3.notified).toBe(false);
    expect(counts).toEqual({ A: 1, B: 2, C: 1, ntfy: 2 });
  });

  it("enforces atomic pairing claims, scoped subscription listing, device test push, CSP, and API 404", async () => {
    const db = createMockD1();
    const env = makeEnv(db, {
      ASSETS: {
        fetch: async () => new Response("<!doctype html><title>ResetRelay</title>", { headers: { "Content-Type": "text/html" } }),
      } as unknown as Fetcher,
    });
    const ownerAuth = { Authorization: `Bearer ${env.OWNER_TOKEN}` };

    // Security headers & CSP on static HTML
    const htmlRes = await worker.fetch(new Request("https://relay.example/"), env);
    expect(htmlRes.headers.get("content-security-policy")).toContain("default-src 'self'");
    expect(htmlRes.headers.get("x-frame-options")).toBe("DENY");
    expect(htmlRes.headers.get("cache-control")).toBe("no-cache");

    // Unknown /api/* returns JSON 404 (never SPA HTML)
    const api404 = await worker.fetch(new Request("https://relay.example/api/v1/nope"), env);
    expect(api404.status).toBe(404);
    expect(api404.headers.get("content-type")).toContain("application/json");

    // Concurrent double-claim allows exactly one winner
    const mintRes = await worker.fetch(new Request("https://relay.example/api/v1/pairing", {
      method: "POST",
      headers: { ...ownerAuth, "Content-Type": "application/json" },
      body: JSON.stringify({ label: "Phone" }),
    }), env);
    const { pairingToken } = (await mintRes.json()) as { pairingToken: string };
    const [c1, c2] = await Promise.all([
      worker.fetch(new Request("https://relay.example/api/v1/pair/claim", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ pairingToken }),
      }), env),
      worker.fetch(new Request("https://relay.example/api/v1/pair/claim", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ pairingToken }),
      }), env),
    ]);
    const statuses = [c1.status, c2.status].sort();
    expect(statuses).toEqual([201, 401]);
    const devToken = ((c1.status === 201 ? await c1.json() : await c2.json()) as { deviceToken: string }).deviceToken;

    // GET /api/v1/subscriptions hides raw endpoints and scopes strictly to caller
    await worker.fetch(new Request("https://relay.example/api/v1/subscriptions", {
      method: "POST",
      headers: { Authorization: `Bearer ${devToken}`, "Content-Type": "application/json" },
      body: JSON.stringify({ endpoint: "https://web.push.apple.com/private-secret", p256dh: "p", auth: "a" }),
    }), env);
    const listRes = await worker.fetch(new Request("https://relay.example/api/v1/subscriptions", {
      headers: { Authorization: `Bearer ${devToken}` },
    }), env);
    expect(listRes.status).toBe(200);
    const listText = await listRes.text();
    expect(listText).not.toContain("private-secret");
    expect(JSON.parse(listText).subscriptions).toHaveLength(1);

    // Owner sees 0 owner subscriptions (isolated from paired device)
    const ownerList = (await (await worker.fetch(new Request("https://relay.example/api/v1/subscriptions", { headers: ownerAuth }), env)).json()) as any;
    expect(ownerList.subscriptions).toHaveLength(0);

    // Paired device can call POST /api/v1/test-notification (scoped to itself)
    const testRes = await worker.fetch(new Request("https://relay.example/api/v1/test-notification", {
      method: "POST",
      headers: { Authorization: `Bearer ${devToken}` },
    }), env);
    expect(testRes.status).toBe(200);
  });

  it("initializes and rotates per-deployment VAPID keys via owner-only endpoints without leaking private keys", async () => {
    const db = createMockD1();
    const env = makeEnv(db); // No VAPID_* secrets provided
    const ownerAuth = { Authorization: `Bearer ${env.OWNER_TOKEN}` };

    // Initially uninitialized
    const cap0 = (await (await worker.fetch(new Request("https://relay.example/api/v1/capabilities"), env)).json()) as any;
    expect(cap0.relayId).toBe("resetrelay-relay");
    expect(cap0.initialized).toBe(false);
    expect(cap0.vapidSource).toBeNull();
    expect(cap0.webPushEnabled).toBe(false);

    // Unauthenticated & device tokens cannot initialize
    expect((await worker.fetch(new Request("https://relay.example/api/v1/admin/initialize", { method: "POST" }), env)).status).toBe(401);
    const mintRes = await worker.fetch(new Request("https://relay.example/api/v1/pairing", {
      method: "POST",
      headers: { ...ownerAuth, "Content-Type": "application/json" },
      body: JSON.stringify({ label: "Phone" }),
    }), env);
    const { pairingToken } = (await mintRes.json()) as { pairingToken: string };
    const { deviceToken } = (await (await worker.fetch(new Request("https://relay.example/api/v1/pair/claim", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ pairingToken }),
    }), env)).json()) as { deviceToken: string };
    expect((await worker.fetch(new Request("https://relay.example/api/v1/admin/initialize", {
      method: "POST",
      headers: { Authorization: `Bearer ${deviceToken}` },
    }), env)).status).toBe(401);

    // First owner initialize creates unique D1 P-256 keypair once and never returns private key
    const init1Res = await worker.fetch(new Request("https://relay.example/api/v1/admin/initialize", {
      method: "POST",
      headers: ownerAuth,
    }), env);
    expect(init1Res.status).toBe(201);
    const init1Text = await init1Res.text();
    expect(init1Text).not.toContain("privateKey");
    const init1 = JSON.parse(init1Text);
    expect(init1.initialized).toBe(true);
    expect(init1.created).toBe(true);
    expect(init1.vapidSource).toBe("d1");
    expect(typeof init1.vapidPublicKey).toBe("string");
    expect(init1.vapidPublicKey.length).toBeGreaterThan(80);

    // Second owner initialize is idempotent
    const init2Res = await worker.fetch(new Request("https://relay.example/api/v1/admin/initialize", {
      method: "POST",
      headers: ownerAuth,
    }), env);
    expect(init2Res.status).toBe(200);
    const init2 = (await init2Res.json()) as any;
    expect(init2.created).toBe(false);
    expect(init2.vapidPublicKey).toBe(init1.vapidPublicKey);

    // Capabilities now report initialized D1 VAPID key & optional ntfy stays disabled cleanly
    const cap1 = (await (await worker.fetch(new Request("https://relay.example/api/v1/capabilities"), env)).json()) as any;
    expect(cap1.initialized).toBe(true);
    expect(cap1.vapidSource).toBe("d1");
    expect(cap1.webPushEnabled).toBe(true);
    expect(cap1.ntfyConfigured).toBe(false);
    expect(cap1.vapidPublicKey).toBe(init1.vapidPublicKey);

    // Stored VAPID subject uses RFC 8292-compliant HTTPS URI (never reserved .invalid TLD)
    const storedRaw = JSON.parse(db._stores.meta.get("vapid_keypair")!.value);
    expect(storedRaw.subject.startsWith("https://")).toBe(true);
    expect(storedRaw.subject).not.toContain(".invalid");

    // Register a subscription, then rotate VAPID -> new key & stale subscriptions cleared
    await worker.fetch(new Request("https://relay.example/api/v1/subscriptions", {
      method: "POST",
      headers: { Authorization: `Bearer ${deviceToken}`, "Content-Type": "application/json" },
      body: JSON.stringify({ endpoint: "https://web.push.apple.com/stale-sub", p256dh: "p", auth: "a" }),
    }), env);
    expect(db._stores.subscriptions.size).toBe(1);

    const rotRes = await worker.fetch(new Request("https://relay.example/api/v1/admin/rotate-vapid", {
      method: "POST",
      headers: ownerAuth,
    }), env);
    expect(rotRes.status).toBe(200);
    const rot = (await rotRes.json()) as any;
    expect(rot.rotated).toBe(true);
    expect(rot.vapidPublicKey).not.toBe(init1.vapidPublicKey);
    expect(db._stores.subscriptions.size).toBe(0);

    // Secret-managed VAPID returns 409 on rotate-vapid
    const secretEnv = makeEnv(db, {
      VAPID_PUBLIC_KEY: init1.vapidPublicKey,
      VAPID_PRIVATE_KEY: "dummy-secret-scalar",
    });
    const conflictRes = await worker.fetch(new Request("https://relay.example/api/v1/admin/rotate-vapid", {
      method: "POST",
      headers: { Authorization: `Bearer ${secretEnv.OWNER_TOKEN}` },
    }), secretEnv);
    expect(conflictRes.status).toBe(409);

    // Concurrent initialization on a fresh DB picks exactly ONE winning keypair
    const raceDb = createMockD1();
    const raceEnv = makeEnv(raceDb);
    const raceAuth = { Authorization: `Bearer ${raceEnv.OWNER_TOKEN}` };
    const [r1, r2] = await Promise.all([
      worker.fetch(new Request("https://relay.example/api/v1/admin/initialize", { method: "POST", headers: raceAuth }), raceEnv),
      worker.fetch(new Request("https://relay.example/api/v1/admin/initialize", { method: "POST", headers: raceAuth }), raceEnv),
    ]);
    const body1 = (await r1.json()) as any;
    const body2 = (await r2.json()) as any;
    expect([r1.status, r2.status].sort()).toEqual([200, 201]);
    expect([body1.created, body2.created].sort()).toEqual([false, true]);
    expect(body1.vapidPublicKey).toBe(body2.vapidPublicKey);
  });
});
