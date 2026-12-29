import {
  DEFAULT_PREFERENCES,
  type ProviderID,
  type ProviderStateRecord,
  type RelayPreferences,
  type RelaySnapshot,
  type ResetEvent,
} from "./types";

const MAX_EVENTS = 100;
const MAX_DELIVERIES = 200;
const MAX_DEVICES = 10;
const MAX_SUBSCRIPTIONS = 10;

export async function getMeta(db: D1Database, key: string): Promise<string | null> {
  const row = await db.prepare("SELECT value FROM meta WHERE key = ?").bind(key).first<{ value: string }>();
  return row?.value ?? null;
}

export async function setMeta(db: D1Database, key: string, value: string, nowIso: string): Promise<void> {
  await db
    .prepare("INSERT INTO meta (key, value, updated_at) VALUES (?, ?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at")
    .bind(key, value, nowIso)
    .run();
}

export async function getPreferences(db: D1Database): Promise<RelayPreferences> {
  const raw = await getMeta(db, "preferences");
  if (!raw) return { ...DEFAULT_PREFERENCES };
  try {
    const parsed = JSON.parse(raw) as Partial<RelayPreferences>;
    return {
      highLikelihoodThresholdPercent:
        typeof parsed.highLikelihoodThresholdPercent === "number"
          ? Math.min(95, Math.max(50, Math.round(parsed.highLikelihoodThresholdPercent)))
          : DEFAULT_PREFERENCES.highLikelihoodThresholdPercent,
      enabledCategories: Array.isArray(parsed.enabledCategories) ? parsed.enabledCategories : [...DEFAULT_PREFERENCES.enabledCategories],
      ntfyEnabled: Boolean(parsed.ntfyEnabled),
    };
  } catch {
    return { ...DEFAULT_PREFERENCES };
  }
}

export async function savePreferences(db: D1Database, prefs: RelayPreferences, nowIso: string): Promise<void> {
  await setMeta(db, "preferences", JSON.stringify(prefs), nowIso);
}

export async function getSnapshot(db: D1Database): Promise<RelaySnapshot | null> {
  const raw = await getMeta(db, "snapshot");
  if (!raw) return null;
  try {
    return JSON.parse(raw) as RelaySnapshot;
  } catch {
    return null;
  }
}

export async function saveSnapshot(db: D1Database, snapshot: RelaySnapshot): Promise<void> {
  await setMeta(db, "snapshot", JSON.stringify(snapshot), snapshot.generatedAt);
}

export async function getProviderStates(db: D1Database): Promise<ProviderStateRecord[]> {
  const res = await db.prepare("SELECT * FROM provider_state").all<Record<string, any>>();
  return (res.results ?? []).map((r) => ({
    provider: r.provider as ProviderID,
    etag: r.etag ?? null,
    lastModified: r.last_modified ?? null,
    contentHash: r.content_hash ?? null,
    lastAttemptAt: r.last_attempt_at ?? null,
    lastSuccessAt: r.last_success_at ?? null,
    lastContentUpdatedAt: r.last_content_updated_at ?? null,
    lastHttpStatus: r.last_http_status ?? null,
    lastError: r.last_error ?? null,
    consecutiveFailures: Number(r.consecutive_failures ?? 0),
    retryAfterUntil: r.retry_after_until ?? null,
    providerReportedStale: Boolean(r.provider_reported_stale),
    schemaValid: Boolean(r.schema_valid),
  }));
}

export async function upsertProviderState(db: D1Database, s: ProviderStateRecord): Promise<void> {
  await db
    .prepare(
      `INSERT INTO provider_state (
        provider, etag, last_modified, content_hash, last_attempt_at, last_success_at,
        last_content_updated_at, last_http_status, last_error, consecutive_failures,
        retry_after_until, provider_reported_stale, schema_valid
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(provider) DO UPDATE SET
        etag = excluded.etag,
        last_modified = excluded.last_modified,
        content_hash = excluded.content_hash,
        last_attempt_at = excluded.last_attempt_at,
        last_success_at = excluded.last_success_at,
        last_content_updated_at = excluded.last_content_updated_at,
        last_http_status = excluded.last_http_status,
        last_error = excluded.last_error,
        consecutive_failures = excluded.consecutive_failures,
        retry_after_until = excluded.retry_after_until,
        provider_reported_stale = excluded.provider_reported_stale,
        schema_valid = excluded.schema_valid`
    )
    .bind(
      s.provider, s.etag, s.lastModified, s.contentHash, s.lastAttemptAt, s.lastSuccessAt,
      s.lastContentUpdatedAt, s.lastHttpStatus, s.lastError, s.consecutiveFailures,
      s.retryAfterUntil, s.providerReportedStale ? 1 : 0, s.schemaValid ? 1 : 0
    )
    .run();
}

export async function upsertEvents(db: D1Database, events: ResetEvent[]): Promise<void> {
  if (events.length === 0) return;
  const stmts = events.map((ev) =>
    db
      .prepare(
        `INSERT INTO events (
          canonical_id, original_post_id, source_url, provider, corroborating_providers,
          event_timestamp, classification, reset_type, announcement_status, summary,
          author, expected_deadline, timing_precision, scheduled_time,
          expected_date_label, expected_window_label, banked_expiration, disagreement, fetched_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(canonical_id) DO UPDATE SET
          corroborating_providers = excluded.corroborating_providers,
          classification = excluded.classification,
          announcement_status = excluded.announcement_status,
          summary = excluded.summary,
          expected_deadline = COALESCE(excluded.expected_deadline, events.expected_deadline),
          timing_precision = COALESCE(excluded.timing_precision, events.timing_precision),
          scheduled_time = COALESCE(excluded.scheduled_time, events.scheduled_time),
          expected_date_label = COALESCE(excluded.expected_date_label, events.expected_date_label),
          expected_window_label = COALESCE(excluded.expected_window_label, events.expected_window_label),
          disagreement = excluded.disagreement,
          fetched_at = excluded.fetched_at`
      )
      .bind(
        ev.canonicalId, ev.originalPostId, ev.sourceUrl, ev.provider,
        JSON.stringify(ev.corroboratingProviders), ev.eventTimestamp, ev.classification,
        ev.resetType, ev.announcementStatus, ev.summary, ev.author,
        ev.expectedDeadline, ev.timingPrecision ?? null, ev.scheduledTime ?? null,
        ev.expectedDateLabel ?? null, ev.expectedWindowLabel ?? null,
        ev.bankedExpiration, ev.disagreement, ev.fetchedAt
      )
  );
  await db.batch(stmts);
  // Bounded retention
  await db
    .prepare("DELETE FROM events WHERE canonical_id NOT IN (SELECT canonical_id FROM events ORDER BY event_timestamp DESC LIMIT ?)")
    .bind(MAX_EVENTS)
    .run();
}

export async function listEvents(db: D1Database, limit = 30, offset = 0): Promise<ResetEvent[]> {
  const safeLimit = Math.min(Math.max(1, limit), 100);
  const safeOffset = Math.max(0, offset);
  const res = await db
    .prepare("SELECT * FROM events ORDER BY event_timestamp DESC LIMIT ? OFFSET ?")
    .bind(safeLimit, safeOffset)
    .all<Record<string, any>>();
  return (res.results ?? []).map((r) => ({
    canonicalId: r.canonical_id,
    originalPostId: r.original_post_id ?? null,
    sourceUrl: r.source_url ?? null,
    provider: r.provider as ProviderID,
    corroboratingProviders: JSON.parse(r.corroborating_providers || "[]"),
    eventTimestamp: r.event_timestamp,
    fetchedAt: r.fetched_at,
    classification: r.classification,
    resetType: r.reset_type,
    announcementStatus: r.announcement_status,
    summary: r.summary,
    author: r.author ?? null,
    expectedDeadline: r.expected_deadline ?? null,
    timingPrecision: r.timing_precision ?? null,
    scheduledTime: r.scheduled_time ?? null,
    expectedDateLabel: r.expected_date_label ?? null,
    expectedWindowLabel: r.expected_window_label ?? null,
    bankedExpiration: r.banked_expiration ?? null,
    disagreement: r.disagreement ?? null,
  }));
}

export async function hasDelivery(db: D1Database, dedupKey: string): Promise<boolean> {
  const row = await db.prepare("SELECT 1 FROM deliveries WHERE dedup_key = ?").bind(dedupKey).first();
  return row !== null;
}

export async function recordDelivery(db: D1Database, dedupKey: string, category: string, channel: string, status: string, nowIso: string): Promise<void> {
  await db
    .prepare("INSERT OR IGNORE INTO deliveries (dedup_key, category, delivered_at, status, channel) VALUES (?, ?, ?, ?, ?)")
    .bind(dedupKey, category, nowIso, status, channel)
    .run();
  await db
    .prepare("DELETE FROM deliveries WHERE dedup_key NOT IN (SELECT dedup_key FROM deliveries ORDER BY delivered_at DESC LIMIT ?)")
    .bind(MAX_DELIVERIES)
    .run();
}

export async function createPairingToken(db: D1Database, tokenHash: string, label: string, expiresAtIso: string, nowIso: string): Promise<void> {
  await db
    .prepare("INSERT INTO pairing_tokens (token_hash, label, expires_at, created_at) VALUES (?, ?, ?, ?)")
    .bind(tokenHash, label, expiresAtIso, nowIso)
    .run();
}

export async function claimPairingToken(db: D1Database, tokenHash: string, nowIso: string): Promise<{ label: string } | null> {
  // Single atomic conditional update prevents concurrent double-claims and enforces expiry in SQLite/D1.
  const row = await db
    .prepare("UPDATE pairing_tokens SET used_at = ? WHERE token_hash = ? AND used_at IS NULL AND expires_at > ? RETURNING label")
    .bind(nowIso, tokenHash, nowIso)
    .first<{ label: string }>();
  return row ? { label: row.label } : null;
}

export async function countActiveDevices(db: D1Database): Promise<number> {
  const row = await db.prepare("SELECT COUNT(*) as c FROM devices WHERE revoked_at IS NULL").first<{ c: number }>();
  return Number(row?.c ?? 0);
}

export async function createDevice(db: D1Database, deviceId: string, label: string, tokenHash: string, nowIso: string): Promise<boolean> {
  const count = await countActiveDevices(db);
  if (count >= MAX_DEVICES) return false;
  await db
    .prepare("INSERT INTO devices (device_id, label, token_hash, scope, created_at) VALUES (?, ?, ?, 'device', ?)")
    .bind(deviceId, label, tokenHash, nowIso)
    .run();
  return true;
}

export async function findActiveDeviceByTokenHash(db: D1Database, tokenHash: string): Promise<{ device_id: string; label: string } | null> {
  const row = await db
    .prepare("SELECT device_id, label FROM devices WHERE token_hash = ? AND revoked_at IS NULL")
    .bind(tokenHash)
    .first<{ device_id: string; label: string }>();
  return row ?? null;
}

export async function listDevices(db: D1Database): Promise<Array<{ deviceId: string; label: string; createdAt: string; revokedAt: string | null }>> {
  const res = await db.prepare("SELECT device_id, label, created_at, revoked_at FROM devices ORDER BY created_at DESC").all<Record<string, any>>();
  return (res.results ?? []).map((r) => ({
    deviceId: r.device_id,
    label: r.label,
    createdAt: r.created_at,
    revokedAt: r.revoked_at ?? null,
  }));
}

export async function revokeDevice(db: D1Database, deviceId: string, nowIso: string): Promise<void> {
  await db.batch([
    db.prepare("UPDATE devices SET revoked_at = ? WHERE device_id = ?").bind(nowIso, deviceId),
    db.prepare("DELETE FROM subscriptions WHERE device_id = ?").bind(deviceId),
  ]);
}

export async function upsertSubscription(
  db: D1Database,
  params: { id: string; deviceId: string | null; endpoint: string; p256dh: string; auth: string; categories: string[]; nowIso: string }
): Promise<boolean> {
  const countRow = await db.prepare("SELECT COUNT(*) as c FROM subscriptions").first<{ c: number }>();
  const existing = await db.prepare("SELECT id FROM subscriptions WHERE endpoint = ?").bind(params.endpoint).first();
  if (!existing && Number(countRow?.c ?? 0) >= MAX_SUBSCRIPTIONS) {
    return false;
  }
  await db
    .prepare(
      `INSERT INTO subscriptions (id, device_id, endpoint, p256dh, auth, categories_json, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT(endpoint) DO UPDATE SET
         device_id = excluded.device_id,
         p256dh = excluded.p256dh,
         auth = excluded.auth,
         categories_json = excluded.categories_json`
    )
    .bind(params.id, params.deviceId, params.endpoint, params.p256dh, params.auth, JSON.stringify(params.categories), params.nowIso)
    .run();
  return true;
}

export async function deleteSubscription(db: D1Database, idOrEndpoint: string, deviceId: string | null): Promise<void> {
  if (deviceId === null) {
    await db
      .prepare("DELETE FROM subscriptions WHERE (id = ? OR endpoint = ?) AND device_id IS NULL")
      .bind(idOrEndpoint, idOrEndpoint)
      .run();
    return;
  }
  await db
    .prepare("DELETE FROM subscriptions WHERE (id = ? OR endpoint = ?) AND device_id = ?")
    .bind(idOrEndpoint, idOrEndpoint, deviceId)
    .run();
}

export async function listSubscriptions(db: D1Database): Promise<Array<{ id: string; deviceId: string | null; endpoint: string; p256dh: string; auth: string; categories: string[]; createdAt: string }>> {
  const res = await db
    .prepare(
      `SELECT s.id, s.device_id, s.endpoint, s.p256dh, s.auth, s.categories_json, s.created_at
       FROM subscriptions s
       LEFT JOIN devices d ON d.device_id = s.device_id
       WHERE s.device_id IS NULL OR d.revoked_at IS NULL`
    )
    .all<Record<string, any>>();
  return (res.results ?? []).map((r) => ({
    id: r.id,
    deviceId: r.device_id ?? null,
    endpoint: r.endpoint,
    p256dh: r.p256dh,
    auth: r.auth,
    categories: JSON.parse(r.categories_json || "[]"),
    createdAt: r.created_at,
  }));
}

export async function listSubscriptionsForCaller(
  db: D1Database,
  deviceId: string | null
): Promise<Array<{ id: string; categories: string[]; createdAt: string }>> {
  const all = await listSubscriptions(db);
  return all
    .filter((s) => s.deviceId === deviceId)
    .map((s) => ({ id: s.id, categories: s.categories, createdAt: s.createdAt }));
}

export async function removeSubscriptionById(db: D1Database, id: string): Promise<void> {
  await db.prepare("DELETE FROM subscriptions WHERE id = ?").bind(id).run();
}

export async function clearAllSubscriptions(db: D1Database): Promise<void> {
  await db.prepare("DELETE FROM subscriptions").run();
}

export interface StoredVapidKeys {
  publicKey: string;
  privateKey: string;
  subject: string;
  generatedAt: string;
}

export async function getStoredVapidKeys(db: D1Database): Promise<StoredVapidKeys | null> {
  const raw = await getMeta(db, "vapid_keypair");
  if (!raw) return null;
  try {
    const parsed = JSON.parse(raw) as Partial<StoredVapidKeys>;
    if (typeof parsed.publicKey === "string" && typeof parsed.privateKey === "string" && typeof parsed.subject === "string") {
      return {
        publicKey: parsed.publicKey,
        privateKey: parsed.privateKey,
        subject: parsed.subject,
        generatedAt: typeof parsed.generatedAt === "string" ? parsed.generatedAt : "",
      };
    }
    return null;
  } catch {
    return null;
  }
}

export async function saveStoredVapidKeys(db: D1Database, keys: StoredVapidKeys): Promise<void> {
  await setMeta(db, "vapid_keypair", JSON.stringify(keys), keys.generatedAt);
}

/**
 * Atomically inserts a generated VAPID keypair only if none is currently stored.
 * Returns true if this caller won the race and inserted, or false if another
 * concurrent initializer already wrote one.
 */
export async function saveStoredVapidKeysIfAbsent(db: D1Database, keys: StoredVapidKeys): Promise<boolean> {
  const res = await db
    .prepare("INSERT OR IGNORE INTO meta (key, value, updated_at) VALUES (?, ?, ?)")
    .bind("vapid_keypair", JSON.stringify(keys), keys.generatedAt)
    .run();
  return (res.meta?.changes ?? 0) > 0;
}
