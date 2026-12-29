import {
  claimPairingToken,
  createDevice,
  createPairingToken,
  deleteSubscription,
  findActiveDeviceByTokenHash,
  getMeta,
  getPreferences,
  getProviderStates,
  getSnapshot,
  hasDelivery,
  listDevices,
  listEvents,
  listSubscriptions,
  recordDelivery,
  removeSubscriptionById,
  revokeDevice,
  savePreferences,
  saveSnapshot,
  setMeta,
  upsertEvents,
  upsertProviderState,
  upsertSubscription,
} from "./db";
import { buildSnapshot, notificationForState } from "./engine";
import { sendRelayNtfy } from "./notifications/ntfy";
import { sendWebPush, type VapidConfig } from "./notifications/webpush";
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

function jsonResponse(body: unknown, status = 200, extraHeaders: HeadersInit = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": status === 200 ? "public, max-age=30" : "no-store",
      "X-Content-Type-Options": "nosniff",
      ...extraHeaders,
    },
  });
}

function getVapidConfig(env: Env): VapidConfig | null {
  if (!env.VAPID_PUBLIC_KEY || !env.VAPID_PRIVATE_KEY || !env.VAPID_SUBJECT) return null;
  return {
    publicKey: env.VAPID_PUBLIC_KEY,
    privateKey: env.VAPID_PRIVATE_KEY,
    subject: env.VAPID_SUBJECT,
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

  const alreadySent = await hasDelivery(env.DB, notif.dedupKey);
  if (alreadySent) return { polled: due, notified: false };

  const vapid = getVapidConfig(env);
  let deliveredCount = 0;
  let attemptedCount = 0;

  if (vapid) {
    const subs = await listSubscriptions(env.DB);
    for (const sub of subs) {
      if (!sub.categories.includes(notif.category)) continue;
      attemptedCount += 1;
      try {
        const res = await sendWebPush(
          sub,
          { title: notif.title, body: notif.body, url: notif.url, category: notif.category },
          vapid
        );
        if (res.ok) deliveredCount += 1;
        if (res.expired) {
          await removeSubscriptionById(env.DB, sub.id);
        }
      } catch {
        // Isolate per-subscription failure so other devices / ntfy still receive the alert.
      }
    }
  }

  if (prefs.ntfyEnabled && env.NTFY_SERVER_URL && env.NTFY_TOPIC) {
    attemptedCount += 1;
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
      if (res.ok) deliveredCount += 1;
    } catch {
      // Preserve retry eligibility if no delivery channel succeeded.
    }
  }

  // Only record dedupKey if at least one channel succeeded (or no channels are configured/subscribed).
  if (attemptedCount === 0) {
    return { polled: due, notified: false };
  }
  if (deliveredCount > 0) {
    await recordDelivery(env.DB, notif.dedupKey, notif.category, "fanout", "sent", nowIso);
    return { polled: due, notified: true };
  }
  return { polled: due, notified: false };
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
      return jsonResponse({
        apiVersion: "v1",
        relayVersion: env.RELAY_VERSION,
        webPushEnabled: getVapidConfig(env) !== null,
        vapidPublicKey: env.VAPID_PUBLIC_KEY ?? null,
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
            "X-Content-Type-Options": "nosniff",
          },
        });
      }
      return new Response(serialized, {
        status: 200,
        headers: {
          "Content-Type": "application/json; charset=utf-8",
          "Cache-Control": "public, max-age=30",
          ETag: etag,
          "X-Content-Type-Options": "nosniff",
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
      if (!(await isOwnerRequest(request, env))) return jsonResponse({ error: "Unauthorized" }, 401);
      const vapid = getVapidConfig(env);
      let webPushSent = 0;
      if (vapid) {
        const subs = await listSubscriptions(env.DB);
        for (const sub of subs) {
          const r = await sendWebPush(sub, { title: "ResetRelay Relay — Test", body: "Web Push delivery is configured correctly.", url: "https://codex-reset.com/" }, vapid);
          if (r.ok) webPushSent += 1;
          if (r.expired) await removeSubscriptionById(env.DB, sub.id);
        }
      }
      let ntfySent = false;
      const prefs = await getPreferences(env.DB);
      if (prefs.ntfyEnabled && env.NTFY_SERVER_URL && env.NTFY_TOPIC) {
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
      }
      return jsonResponse({ accepted: true, webPushSent, ntfySent }, 200, { "Cache-Control": "no-store" });
    }

    // Serve static PWA placeholder assets
    if (env.ASSETS) {
      return env.ASSETS.fetch(request);
    }
    return jsonResponse({ error: "Not found" }, 404);
  },

  async scheduled(_controller: ScheduledController, env: Env, ctx: ExecutionContext): Promise<void> {
    ctx.waitUntil(runScheduledPoll(env));
  },
};
