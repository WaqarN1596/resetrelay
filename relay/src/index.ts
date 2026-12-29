import {
  claimPairingToken,
  clearAllSubscriptions,
  createDevice,
  createPairingToken,
  deleteSubscription,
  findActiveDeviceByTokenHash,
  getMeta,
  getPreferences,
  getProviderStates,
  getSnapshot,
  getStoredVapidKeys,
  hasDelivery,
  listDevices,
  listEvents,
  listSubscriptions,
  listSubscriptionsForCaller,
  recordDelivery,
  removeSubscriptionById,
  revokeDevice,
  savePreferences,
  saveSnapshot,
  saveStoredVapidKeys,
  saveStoredVapidKeysIfAbsent,
  setMeta,
  upsertEvents,
  upsertProviderState,
  upsertSubscription,
} from "./db";
import { buildSnapshot, notificationForState } from "./engine";
import { sendRelayNtfy } from "./notifications/ntfy";
import { DEFAULT_VAPID_SUBJECT, generateVapidKeyPair, sendWebPush, type VapidConfig } from "./notifications/webpush";
import { fetchCodexReset, fetchCodexResets, fetchGptResets, fetchTiboSay, HttpStatusError } from "./providers";
import {
  extractBearerToken,
  fnv1aHex,
  isAllowedPushEndpoint,
  randomToken,
  sanitizeText,
  sha256Hex,
  timingSafeEqual,
} from "./security";
import {
  ALL_CATEGORIES,
  PROVIDER_MIN_INTERVAL_SECONDS,
  type Env,
  type NotificationCategory,
  type ProviderID,
  type ProviderStateRecord,
  type ResetForecast,
} from "./types";

const MAX_BODY_BYTES = 16_384;

const SECURITY_HEADERS: Record<string, string> = {
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "no-referrer",
  "X-Frame-Options": "DENY",
};

const PWA_CSP =
  "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; manifest-src 'self'; worker-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'";

function jsonResponse(body: unknown, status = 200, extraHeaders: HeadersInit = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": status === 200 ? "public, max-age=30" : "no-store",
      ...SECURITY_HEADERS,
      ...extraHeaders,
    },
  });
}

function withAssetSecurityHeaders(response: Response, pathname: string): Response {
  const headers = new Headers(response.headers);
  for (const [k, v] of Object.entries(SECURITY_HEADERS)) {
    headers.set(k, v);
  }
  const contentType = headers.get("content-type") ?? "";
  if (contentType.includes("text/html") || pathname === "/" || pathname === "/index.html") {
    headers.set("Content-Security-Policy", PWA_CSP);
    headers.set("Cache-Control", "no-cache");
  } else if (pathname === "/sw.js") {
    headers.set("Cache-Control", "no-cache");
    headers.set("Service-Worker-Allowed", "/");
  }
  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers,
  });
}

function normalizeVapidSubject(candidate?: string): string {
  const trimmed = candidate?.trim() ?? "";
  if (!trimmed || trimmed.toLowerCase().includes(".invalid")) {
    return DEFAULT_VAPID_SUBJECT;
  }
  return trimmed;
}

async function resolveVapidConfig(env: Env): Promise<{ config: VapidConfig; source: "secret" | "d1" } | null> {
  if (env.VAPID_PUBLIC_KEY && env.VAPID_PRIVATE_KEY) {
    return {
      config: {
        publicKey: env.VAPID_PUBLIC_KEY,
        privateKey: env.VAPID_PRIVATE_KEY,
        subject: normalizeVapidSubject(env.VAPID_SUBJECT),
      },
      source: "secret",
    };
  }
  const stored = await getStoredVapidKeys(env.DB);
  if (!stored) return null;
  return {
    config: {
      publicKey: stored.publicKey,
      privateKey: stored.privateKey,
      subject: normalizeVapidSubject(env.VAPID_SUBJECT || stored.subject),
    },
    source: "d1",
  };
}

async function isOwnerRequest(request: Request, env: Env): Promise<boolean> {
  if (!env.OWNER_TOKEN || env.OWNER_TOKEN.length < 16) return false;
  const presented = extractBearerToken(request);
  if (!presented) return false;
  return timingSafeEqual(presented, env.OWNER_TOKEN);
}

async function authenticateDeviceOrOwner(request: Request, env: Env): Promise<{ role: "owner" } | { role: "device"; deviceId: string } | null> {
  if (await isOwnerRequest(request, env)) return { role: "owner" };
  const presented = extractBearerToken(request);
  if (!presented) return null;
  const hash = await sha256Hex(presented);
  const device = await findActiveDeviceByTokenHash(env.DB, hash);
  return device ? { role: "device", deviceId: device.device_id } : null;
}

async function readJsonBody(request: Request): Promise<Record<string, any> | null> {
  const len = Number(request.headers.get("content-length") ?? "0");
  if (len > MAX_BODY_BYTES) return null;
  const text = await request.text();
  if (new TextEncoder().encode(text).byteLength > MAX_BODY_BYTES) return null;
  try {
    return JSON.parse(text) as Record<string, any>;
  } catch {
    return null;
  }
}

export async function runScheduledPoll(env: Env, nowDate = new Date()): Promise<{ polled: ProviderID[]; notified: boolean }> {
  const nowIso = nowDate.toISOString();
  const nowMs = nowDate.getTime();
  const states = await getProviderStates(env.DB);
  const stateMap = new Map<ProviderID, ProviderStateRecord>(states.map((s) => [s.provider, s]));

  const due = (["codex-reset.com", "tibosay.com", "codex-resets.com", "gpt-resets.com"] as ProviderID[]).filter((pid) => {
    const prev = stateMap.get(pid);
    if (!prev) return true;
    if (prev.retryAfterUntil && Date.parse(prev.retryAfterUntil) > nowMs) return false;
    if (!prev.lastAttemptAt) return true;
    const elapsedSec = (nowMs - Date.parse(prev.lastAttemptAt)) / 1000;
    return elapsedSec >= PROVIDER_MIN_INTERVAL_SECONDS[pid];
  });

  if (due.length === 0) return { polled: [], notified: false };

  const prevSnap = await getSnapshot(env.DB);
  let primaryForecast: ResetForecast | null = prevSnap?.primaryForecast ?? null;
  let globalOnlyForecast: ResetForecast | null = prevSnap?.globalOnlyForecast ?? null;
  let secondaryForecasts: ResetForecast[] = prevSnap?.secondaryForecasts ?? [];
  const newEvents = [];

  for (const pid of due) {
    const prev = stateMap.get(pid) ?? {
      provider: pid,
      etag: null,
      lastModified: null,
      contentHash: null,
      lastAttemptAt: null,
      lastSuccessAt: null,
      lastContentUpdatedAt: null,
      lastHttpStatus: null,
      lastError: null,
      consecutiveFailures: 0,
      retryAfterUntil: null,
      providerReportedStale: false,
      schemaValid: true,
    };
    prev.lastAttemptAt = nowIso;

    try {
      const res =
        pid === "codex-reset.com"
          ? await fetchCodexReset(prev, env.USER_AGENT, nowIso)
          : pid === "tibosay.com"
          ? await fetchTiboSay(prev, env.USER_AGENT, nowIso)
          : pid === "codex-resets.com"
          ? await fetchCodexResets(prev, env.USER_AGENT, nowIso)
          : await fetchGptResets(prev, env.USER_AGENT, nowIso);

      prev.lastSuccessAt = nowIso;
      prev.lastHttpStatus = res.httpStatus;
      prev.lastError = null;
      prev.consecutiveFailures = 0;
      prev.retryAfterUntil = null;
      prev.etag = res.etag ?? prev.etag;
      prev.lastModified = res.lastModified ?? prev.lastModified;
      prev.contentHash = res.contentHash ?? prev.contentHash;
      prev.lastContentUpdatedAt = res.lastContentUpdatedAt ?? prev.lastContentUpdatedAt;
      prev.providerReportedStale = res.providerReportedStale;
      prev.schemaValid = res.schemaValid;

      if (!res.unchanged) {
        if (res.primaryForecast) primaryForecast = res.primaryForecast;
        if (res.globalOnlyForecast) globalOnlyForecast = res.globalOnlyForecast;
        if (res.secondaryForecast) {
          secondaryForecasts = [res.secondaryForecast];
        }
        newEvents.push(...res.events, ...res.signals);
      }
    } catch (err) {
      prev.consecutiveFailures += 1;
      prev.lastError = sanitizeText(err instanceof Error ? err.message : String(err), 160);
      if (err instanceof HttpStatusError) {
        prev.lastHttpStatus = err.status;
      }
      const retryAfterMs = err instanceof HttpStatusError ? err.retryAfterMs : null;
      const backoffMs = retryAfterMs ?? Math.min(900_000, Math.pow(2, prev.consecutiveFailures) * 60_000);
      prev.retryAfterUntil = new Date(nowMs + backoffMs).toISOString();
    }
    stateMap.set(pid, prev);
    await upsertProviderState(env.DB, prev);
  }

  if (newEvents.length > 0) {
    await upsertEvents(env.DB, newEvents);
  }

  const allEvents = await listEvents(env.DB, 50, 0);
  const prefs = await getPreferences(env.DB);
  const nextSnap = buildSnapshot({
    relayVersion: env.RELAY_VERSION,
    nowIso,
    previousState: prevSnap?.state ?? "idle",
    primaryForecast,
    globalOnlyForecast,
    secondaryForecasts,
    events: allEvents,
    sources: [...stateMap.values()],
    prefs,
  });

  await saveSnapshot(env.DB, nextSnap);

  // Establish baseline on first successful poll — NEVER flood historical alerts!
  const baselineDone = (await getMeta(env.DB, "baseline_complete")) === "true";
  if (!baselineDone) {
    if (nextSnap.sources.some((s) => s.lastSuccessAt !== null)) {
      await setMeta(env.DB, "baseline_complete", "true", nowIso);
    }
    return { polled: due, notified: false };
  }

  const notif = notificationForState(nextSnap, prefs);
  if (!notif) return { polled: due, notified: false };

  // Track delivery deduplication and retry eligibility INDEPENDENTLY per destination & channel
  // so a successful Web Push to Device A never suppresses retrying Device B or ntfy (and vice versa).
  const vapidResolved = await resolveVapidConfig(env);
  const vapid = vapidResolved?.config ?? null;
  let deliveredCount = 0;

  if (vapid) {
    const subs = await listSubscriptions(env.DB);
    for (const sub of subs) {
      if (!sub.categories.includes(notif.category)) continue;
      const wpDedupKey = `${notif.dedupKey}:wp:${sub.id}`;
      if (await hasDelivery(env.DB, wpDedupKey)) continue;
      try {
        const res = await sendWebPush(
          sub,
          { title: notif.title, body: notif.body, url: notif.url, category: notif.category },
          vapid
        );
        if (res.ok) {
          deliveredCount += 1;
          await recordDelivery(env.DB, wpDedupKey, notif.category, "webpush", "sent", nowIso);
        } else if (res.expired) {
          await removeSubscriptionById(env.DB, sub.id);
        }
      } catch {
        // Leave wpDedupKey unrecorded so the next poll retries only this failed destination.
      }
    }
  }

  if (prefs.ntfyEnabled && env.NTFY_SERVER_URL && env.NTFY_TOPIC) {
    const ntfyDedupKey = `${notif.dedupKey}:ntfy`;
    if (!(await hasDelivery(env.DB, ntfyDedupKey))) {
      try {
        const res = await sendRelayNtfy({
          serverUrl: env.NTFY_SERVER_URL,
          topic: env.NTFY_TOPIC,
          bearerToken: env.NTFY_BEARER_TOKEN,
          title: notif.title,
          body: notif.body,
          clickUrl: notif.url,
          userAgent: env.USER_AGENT,
        });
        if (res.ok) {
          deliveredCount += 1;
          await recordDelivery(env.DB, ntfyDedupKey, notif.category, "ntfy", "sent", nowIso);
        }
      } catch {
        // Leave ntfyDedupKey unrecorded so ntfy retries independently on the next poll.
      }
    }
  }

  return { polled: due, notified: deliveredCount > 0 };
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const path = url.pathname;
    const nowIso = new Date().toISOString();

    // --- Public read-only API ---
    if (request.method === "GET" && path === "/api/v1/health") {
      const [snap, baseline, sources] = await Promise.all([
        getSnapshot(env.DB),
        getMeta(env.DB, "baseline_complete"),
        getProviderStates(env.DB),
      ]);
      const nowMs = Date.now();
      return jsonResponse({
        status: !snap ? "initializing" : snap.stale ? "stale" : "ok",
        relayVersion: env.RELAY_VERSION,
        baselineComplete: baseline === "true",
        lastGeneratedAt: snap?.generatedAt ?? null,
        sources: sources.map((s) => ({
          provider: s.provider,
          lastSuccessAt: s.lastSuccessAt,
          schemaValid: s.schemaValid,
          providerReportedStale: s.providerReportedStale,
          consecutiveFailures: s.consecutiveFailures,
          fresh: Boolean(s.lastSuccessAt && nowMs - Date.parse(s.lastSuccessAt) <= 20 * 60_000 && s.schemaValid && !s.providerReportedStale),
        })),
        attribution: "Data: codex-reset.com",
      });
    }

    if (request.method === "GET" && path === "/api/v1/capabilities") {
      const vapid = await resolveVapidConfig(env);
      return jsonResponse({
        relayId: "resetrelay-relay",
        apiVersion: "v1",
        relayVersion: env.RELAY_VERSION,
        initialized: vapid !== null,
        vapidSource: vapid?.source ?? null,
        webPushEnabled: vapid !== null,
        vapidPublicKey: vapid?.config.publicKey ?? null,
        ntfyConfigured: Boolean(env.NTFY_SERVER_URL && env.NTFY_TOPIC),
        categories: ALL_CATEGORIES,
        attribution: "https://codex-reset.com/",
      });
    }

    if (request.method === "GET" && path === "/api/v1/snapshot") {
      const snap = await getSnapshot(env.DB);
      if (!snap) return jsonResponse({ error: "No snapshot collected yet" }, 503);
      const serialized = JSON.stringify(snap);
      const etag = `W/"${fnv1aHex(serialized)}"`;
      if (request.headers.get("if-none-match") === etag) {
        return new Response(null, {
          status: 304,
          headers: {
            ETag: etag,
            "Cache-Control": "public, max-age=30",
            ...SECURITY_HEADERS,
          },
        });
      }
      return new Response(serialized, {
        status: 200,
        headers: {
          "Content-Type": "application/json; charset=utf-8",
          "Cache-Control": "public, max-age=30",
          ETag: etag,
          ...SECURITY_HEADERS,
        },
      });
    }

    if (request.method === "GET" && path === "/api/v1/events") {
      const limit = Number(url.searchParams.get("limit") ?? "30");
      const offset = Number(url.searchParams.get("offset") ?? "0");
      const events = await listEvents(env.DB, Number.isFinite(limit) ? limit : 30, Number.isFinite(offset) ? offset : 0);
      return jsonResponse({ apiVersion: "v1", events, attribution: "Data: codex-reset.com" });
    }

    // --- Single-use pairing token claim ---
    if (request.method === "POST" && path === "/api/v1/pair/claim") {
      const body = await readJsonBody(request);
      const code = typeof body?.pairingToken === "string" ? body.pairingToken.trim() : "";
      if (code.length < 16) return jsonResponse({ error: "Invalid pairing token" }, 400);
      const claimed = await claimPairingToken(env.DB, await sha256Hex(code), nowIso);
      if (!claimed) return jsonResponse({ error: "Pairing token invalid, expired, or already used" }, 401);
      const deviceId = `dev-${randomToken(8)}`;
      const deviceToken = randomToken(32);
      const ok = await createDevice(env.DB, deviceId, claimed.label, await sha256Hex(deviceToken), nowIso);
      if (!ok) return jsonResponse({ error: "Device limit reached" }, 429);
      return jsonResponse({ deviceId, deviceToken, label: claimed.label }, 201, { "Cache-Control": "no-store" });
    }

    // --- Owner-only management endpoints ---
    if (request.method === "POST" && path === "/api/v1/admin/initialize") {
      if (!(await isOwnerRequest(request, env))) return jsonResponse({ error: "Unauthorized" }, 401);
      const existing = await resolveVapidConfig(env);
      if (existing) {
        return jsonResponse(
          {
            initialized: true,
            created: false,
            vapidSource: existing.source,
            vapidPublicKey: existing.config.publicKey,
            relayId: "resetrelay-relay",
            apiVersion: "v1",
            relayVersion: env.RELAY_VERSION,
          },
          200,
          { "Cache-Control": "no-store" }
        );
      }
      const subject = normalizeVapidSubject(env.VAPID_SUBJECT);
      const generated = await generateVapidKeyPair(subject);
      const inserted = await saveStoredVapidKeysIfAbsent(env.DB, {
        publicKey: generated.publicKey,
        privateKey: generated.privateKey,
        subject: generated.subject,
        generatedAt: nowIso,
      });
      if (!inserted) {
        const winner = await resolveVapidConfig(env);
        if (winner) {
          return jsonResponse(
            {
              initialized: true,
              created: false,
              vapidSource: winner.source,
              vapidPublicKey: winner.config.publicKey,
              relayId: "resetrelay-relay",
              apiVersion: "v1",
              relayVersion: env.RELAY_VERSION,
            },
            200,
            { "Cache-Control": "no-store" }
          );
        }
      }
      return jsonResponse(
        {
          initialized: true,
          created: true,
          vapidSource: "d1",
          vapidPublicKey: generated.publicKey,
          relayId: "resetrelay-relay",
          apiVersion: "v1",
          relayVersion: env.RELAY_VERSION,
        },
        201,
        { "Cache-Control": "no-store" }
      );
    }

    if (request.method === "POST" && path === "/api/v1/admin/rotate-vapid") {
      if (!(await isOwnerRequest(request, env))) return jsonResponse({ error: "Unauthorized" }, 401);
      if (env.VAPID_PUBLIC_KEY && env.VAPID_PRIVATE_KEY) {
        return jsonResponse(
          { error: "VAPID keys are managed by Worker secrets. Update VAPID_PUBLIC_KEY and VAPID_PRIVATE_KEY via Cloudflare Dashboard or wrangler secret put." },
          409,
          { "Cache-Control": "no-store" }
        );
      }
      const subject = normalizeVapidSubject(env.VAPID_SUBJECT);
      const generated = await generateVapidKeyPair(subject);
      await saveStoredVapidKeys(env.DB, {
        publicKey: generated.publicKey,
        privateKey: generated.privateKey,
        subject: generated.subject,
        generatedAt: nowIso,
      });
      await clearAllSubscriptions(env.DB);
      return jsonResponse(
        { rotated: true, vapidSource: "d1", vapidPublicKey: generated.publicKey },
        200,
        { "Cache-Control": "no-store" }
      );
    }

    if (request.method === "POST" && path === "/api/v1/pairing") {
      if (!(await isOwnerRequest(request, env))) return jsonResponse({ error: "Unauthorized" }, 401);
      const body = await readJsonBody(request);
      const label = sanitizeText(body?.label ?? "Paired device", 60) || "Paired device";
      const token = randomToken(24);
      const expiresAt = new Date(Date.now() + 10 * 60_000).toISOString();
      await createPairingToken(env.DB, await sha256Hex(token), label, expiresAt, nowIso);
      return jsonResponse({ pairingToken: token, label, expiresAt }, 201, { "Cache-Control": "no-store" });
    }

    if (request.method === "GET" && path === "/api/v1/devices") {
      if (!(await isOwnerRequest(request, env))) return jsonResponse({ error: "Unauthorized" }, 401);
      return jsonResponse({ devices: await listDevices(env.DB) }, 200, { "Cache-Control": "no-store" });
    }

    if (request.method === "DELETE" && path.startsWith("/api/v1/devices/")) {
      if (!(await isOwnerRequest(request, env))) return jsonResponse({ error: "Unauthorized" }, 401);
      const id = path.slice("/api/v1/devices/".length);
      if (!id) return jsonResponse({ error: "Missing device id" }, 400);
      await revokeDevice(env.DB, id, nowIso);
      return jsonResponse({ revoked: id }, 200, { "Cache-Control": "no-store" });
    }

    // --- Authenticated device or owner endpoints ---
    if (path === "/api/v1/preferences") {
      const auth = await authenticateDeviceOrOwner(request, env);
      if (!auth) return jsonResponse({ error: "Unauthorized" }, 401);
      if (request.method === "GET") {
        return jsonResponse(await getPreferences(env.DB), 200, { "Cache-Control": "no-store" });
      }
      if (request.method === "PUT") {
        if (auth.role !== "owner") return jsonResponse({ error: "Owner token required" }, 403);
        const body = await readJsonBody(request);
        if (!body) return jsonResponse({ error: "Invalid JSON" }, 400);
        const current = await getPreferences(env.DB);
        const next = {
          highLikelihoodThresholdPercent:
            typeof body.highLikelihoodThresholdPercent === "number"
              ? Math.min(95, Math.max(50, Math.round(body.highLikelihoodThresholdPercent)))
              : current.highLikelihoodThresholdPercent,
          enabledCategories: Array.isArray(body.enabledCategories)
            ? body.enabledCategories.filter((c: unknown): c is NotificationCategory => ALL_CATEGORIES.includes(c as NotificationCategory))
            : current.enabledCategories,
          ntfyEnabled: typeof body.ntfyEnabled === "boolean" ? body.ntfyEnabled : current.ntfyEnabled,
        };
        await savePreferences(env.DB, next, nowIso);
        return jsonResponse(next, 200, { "Cache-Control": "no-store" });
      }
    }

    if (path === "/api/v1/subscriptions" && request.method === "GET") {
      const auth = await authenticateDeviceOrOwner(request, env);
      if (!auth) return jsonResponse({ error: "Unauthorized" }, 401);
      const deviceId = auth.role === "device" ? auth.deviceId : null;
      const subscriptions = await listSubscriptionsForCaller(env.DB, deviceId);
      return jsonResponse({ role: auth.role, subscriptions }, 200, { "Cache-Control": "no-store" });
    }

    if (path === "/api/v1/subscriptions" && request.method === "POST") {
      const auth = await authenticateDeviceOrOwner(request, env);
      if (!auth) return jsonResponse({ error: "Unauthorized" }, 401);
      const body = await readJsonBody(request);
      if (!body || typeof body.endpoint !== "string" || typeof body.p256dh !== "string" || typeof body.auth !== "string") {
        return jsonResponse({ error: "Invalid subscription payload" }, 400);
      }
      if (!isAllowedPushEndpoint(body.endpoint)) {
        return jsonResponse({ error: "Push endpoint is not an allowed HTTPS push service" }, 400);
      }
      const cats = Array.isArray(body.categories)
        ? body.categories.filter((c: unknown): c is NotificationCategory => ALL_CATEGORIES.includes(c as NotificationCategory))
        : [...ALL_CATEGORIES];
      const subId = `sub-${randomToken(8)}`;
      const deviceId = auth.role === "device" ? auth.deviceId : null;
      const ok = await upsertSubscription(env.DB, {
        id: subId,
        deviceId,
        endpoint: body.endpoint,
        p256dh: body.p256dh,
        auth: body.auth,
        categories: cats,
        nowIso,
      });
      if (!ok) return jsonResponse({ error: "Subscription limit reached" }, 429);
      return jsonResponse({ id: subId, status: "registered" }, 201, { "Cache-Control": "no-store" });
    }

    if (path.startsWith("/api/v1/subscriptions/") && request.method === "DELETE") {
      const auth = await authenticateDeviceOrOwner(request, env);
      if (!auth) return jsonResponse({ error: "Unauthorized" }, 401);
      const id = path.slice("/api/v1/subscriptions/".length);
      const deviceId = auth.role === "device" ? auth.deviceId : null;
      await deleteSubscription(env.DB, id, deviceId);
      return jsonResponse({ deleted: id }, 200, { "Cache-Control": "no-store" });
    }

    if (path === "/api/v1/test-notification" && request.method === "POST") {
      const auth = await authenticateDeviceOrOwner(request, env);
      if (!auth) return jsonResponse({ error: "Unauthorized" }, 401);
      const vapid = (await resolveVapidConfig(env))?.config ?? null;
      let webPushSent = 0;
      let expiredRemoved = 0;
      if (vapid) {
        const allSubs = await listSubscriptions(env.DB);
        // Paired devices may only send a test push to their own subscription; owners test all active destinations.
        const targets = auth.role === "owner" ? allSubs : allSubs.filter((s) => s.deviceId === auth.deviceId);
        for (const sub of targets) {
          try {
            const r = await sendWebPush(
              sub,
              {
                title: "ResetRelay Relay — Test",
                body: "Web Push delivery is configured. Visible display depends on device notification settings.",
                url: "/#alerts",
                category: "test",
              },
              vapid
            );
            if (r.ok) webPushSent += 1;
            if (r.expired) {
              expiredRemoved += 1;
              await removeSubscriptionById(env.DB, sub.id);
            }
          } catch {
            // Do not crash test handler on transient push-service error
          }
        }
      }
      let ntfySent = false;
      if (auth.role === "owner") {
        const prefs = await getPreferences(env.DB);
        if (prefs.ntfyEnabled && env.NTFY_SERVER_URL && env.NTFY_TOPIC) {
          try {
            const r = await sendRelayNtfy({
              serverUrl: env.NTFY_SERVER_URL,
              topic: env.NTFY_TOPIC,
              bearerToken: env.NTFY_BEARER_TOKEN,
              title: "ResetRelay Relay — Test",
              body: "Optional ntfy relay delivery is configured correctly.",
              clickUrl: "https://codex-reset.com/",
              userAgent: env.USER_AGENT,
            });
            ntfySent = r.ok;
          } catch {
            ntfySent = false;
          }
        }
      }
      return jsonResponse({ accepted: true, webPushSent, expiredRemoved, ntfySent }, 200, { "Cache-Control": "no-store" });
    }

    // Reject unknown API routes with JSON 404 (never fall through to SPA index.html)
    if (path.startsWith("/api/")) {
      return jsonResponse({ error: "Not found" }, 404);
    }

    // Serve static PWA assets with security headers & safe caching
    if (env.ASSETS) {
      const assetResp = await env.ASSETS.fetch(request);
      return withAssetSecurityHeaders(assetResp, path);
    }
    return jsonResponse({ error: "Not found" }, 404);
  },

  async scheduled(_controller: ScheduledController, env: Env, ctx: ExecutionContext): Promise<void> {
    ctx.waitUntil(runScheduledPoll(env));
  },
};
