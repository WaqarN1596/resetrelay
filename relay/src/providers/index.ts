import { extractXPostId, fnv1aHex, readBoundedJson, readBoundedText, safeHttpUrl, sanitizeText } from "../security";
import type { EventClassification, ProviderID, ProviderStateRecord, ResetEvent, ResetForecast } from "../types";

export interface ProviderFetchOutput {
  provider: ProviderID;
  notModified: boolean;
  unchanged: boolean;
  etag: string | null;
  lastModified: string | null;
  contentHash: string | null;
  lastContentUpdatedAt: string | null;
  httpStatus: number;
  providerReportedStale: boolean;
  schemaValid: boolean;
  retryAfterMs?: number | null;
  primaryForecast: ResetForecast | null;
  globalOnlyForecast: ResetForecast | null;
  secondaryForecast: ResetForecast | null;
  events: ResetEvent[];
  signals: ResetEvent[];
}

export function classifyText(text: string, fallbackHint = false): EventClassification {
  const lower = text.toLowerCase();
  if (lower.includes("banked reset") || lower.includes("banked credit")) {
    if (lower.includes("is online") || lower.includes("available now") || lower.includes("live now") || lower.includes("granted")) {
      return "bankedResetAvailable";
    }
    return "bankedResetAnnounced";
  }
  if ((lower.includes("2x") || lower.includes("permanent") || lower.includes("doubled")) && !lower.includes("reset")) {
    return "permanentLimitChange";
  }
  if (["done now", "got through", "has been reset", "limits reset", "reset complete", "something was pressed", "button pressed"].some((p) => lower.includes(p))) {
    return "resetConfirmed";
  }
  if (["rolling out", "propagating", "10-15 minutes", "taking effect", "in progress"].some((p) => lower.includes(p)) && lower.includes("reset")) {
    return "resetPropagating";
  }
  if (["tomorrow there is another", "lands by", "scheduled for", "reset at", "will reset"].some((p) => lower.includes(p))) {
    return "officialAnnouncement";
  }
  if (lower.includes("reset") && ["cooking", "surprise", "gift", "button", "might reset", "holiday", "milestone", "soon"].some((p) => lower.includes(p))) {
    return "officialHint";
  }
  if (fallbackHint && lower.includes("reset")) return "officialHint";
  return "unrelated";
}

function makeCanonicalId(postId: string | null, resetType: string, timestampIso: string): string {
  if (postId) return `x:${postId}`;
  const t = Math.floor(Date.parse(timestampIso) / 3600_000);
  return `${resetType}:${Number.isFinite(t) ? t : "unknown"}`;
}

function normalizeProb(rounded?: number | null, raw?: number | null, model?: number | null): number | null {
  if (typeof rounded === "number" && Number.isFinite(rounded)) return Math.min(1, Math.max(0, rounded / 100));
  if (typeof raw === "number" && Number.isFinite(raw)) return Math.min(1, Math.max(0, raw));
  if (typeof model === "number" && Number.isFinite(model)) return Math.min(1, Math.max(0, model / 100));
  return null;
}

function conditionalHeaders(prev: ProviderStateRecord | undefined, userAgent: string): HeadersInit {
  const h: Record<string, string> = {
    "User-Agent": userAgent,
    Accept: "application/json, application/rss+xml, application/xml;q=0.9",
  };
  if (prev?.etag) h["If-None-Match"] = prev.etag;
  if (prev?.lastModified) h["If-Modified-Since"] = prev.lastModified;
  return h;
}

async function fetchWithTimeout(url: string, init: RequestInit, timeoutMs = 8000): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(url, { ...init, signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
}

export function parseCodexResetForecast(data: unknown, nowIso: string): {
  primary: ResetForecast | null;
  globalOnly: ResetForecast | null;
  alertEvent: ResetEvent | null;
} {
  const obj = (data ?? {}) as Record<string, any>;
  const topUpdated = typeof obj.updated_at === "string" ? obj.updated_at : nowIso;
  const topProb = obj.probabilities ?? {};
  const topWindow = typeof obj.time_window?.label === "string" ? `${obj.time_window.label} UTC` : null;

  const globalOnly: ResetForecast = {
    provider: "codex-reset.com",
    scope: "global_only",
    modelVersion: "global-only",
    updatedAt: topUpdated,
    probability24h: normalizeProb(topProb.rounded_24h, topProb.raw_24h, topProb.model_24h),
    probability48h: normalizeProb(topProb.rounded_48h, topProb.raw_48h, topProb.model_48h),
    probability6h: null,
    confidence: typeof obj.confidence === "string" ? obj.confidence : null,
    timeWindowLabel: topWindow,
  };

  let combined: ResetForecast | null = null;
  if (obj.reset_outlook && obj.reset_outlook.probabilities) {
    const ro = obj.reset_outlook;
    const rp = ro.probabilities;
    combined = {
      provider: "codex-reset.com",
      scope: ro.scope === "global_only" ? "global_only" : "global_or_new_banked",
      modelVersion: typeof ro.version === "string" ? ro.version : null,
      updatedAt: typeof ro.updated_at === "string" ? ro.updated_at : topUpdated,
      probability24h: normalizeProb(rp.rounded_24h, rp.raw_24h, rp.model_24h),
      probability48h: normalizeProb(rp.rounded_48h, rp.raw_48h, rp.model_48h),
      probability6h: null,
      confidence: typeof ro.confidence === "string" ? ro.confidence : null,
      timeWindowLabel: typeof ro.time_window?.label === "string" ? `${ro.time_window.label} UTC` : null,
    };
  }

  let alertEvent: ResetEvent | null = null;
  const alert = obj.latest_alert;
  if (alert && typeof alert.id === "string") {
    const ts = typeof (alert.observed_at ?? alert.confirmed_at ?? alert.source_at) === "string"
      ? (alert.observed_at ?? alert.confirmed_at ?? alert.source_at)
      : nowIso;
    const stateLower = String(alert.state ?? "").toLowerCase();
    const isBanked = String(alert.kind ?? "").toLowerCase().includes("bank");
    let cls: EventClassification = "communityReport";
    if (isBanked) cls = stateLower.includes("confirm") ? "bankedResetAvailable" : "bankedResetAnnounced";
    else if (stateLower.includes("confirm")) cls = "resetConfirmed";
    else if (stateLower.includes("roll") || stateLower.includes("propagat")) cls = "resetPropagating";
    else if (stateLower.includes("announc")) cls = "officialAnnouncement";
    else if (stateLower.includes("watch") || stateLower.includes("hint")) cls = "officialHint";

    const url = safeHttpUrl(alert.confirmation_url ?? alert.url);
    const postId = extractXPostId(url) ?? (/^\d{10,}$/.test(alert.id) ? alert.id : null);
    alertEvent = {
      canonicalId: makeCanonicalId(postId, isBanked ? "banked" : "regular", ts),
      originalPostId: postId,
      sourceUrl: url,
      provider: "codex-reset.com",
      corroboratingProviders: ["codex-reset.com"],
      eventTimestamp: ts,
      fetchedAt: nowIso,
      classification: cls,
      resetType: isBanked ? "banked" : "regular",
      announcementStatus: stateLower || "none",
      summary: sanitizeText(alert.observation_message ?? alert.summary ?? "Reset reported"),
      author: "@thsottiaux",
      expectedDeadline: null,
      bankedExpiration: null,
      disagreement: null,
    };
  }

  return { primary: combined ?? globalOnly, globalOnly, alertEvent };
}

export function parseTiboSayStatus(data: unknown, nowIso: string): {
  forecast: ResetForecast | null;
  events: ResetEvent[];
  signals: ResetEvent[];
} {
  const d = ((data ?? {}) as Record<string, any>).data ?? {};
  let forecast: ResetForecast | null = null;
  if (d.oracle) {
    forecast = {
      provider: "tibosay.com",
      scope: "provider_estimate",
      modelVersion: "oracle",
      updatedAt: typeof d.oracle.updatedAt === "string" ? d.oracle.updatedAt : nowIso,
      probability24h: normalizeProb(d.oracle.chance24h),
      probability48h: null,
      probability6h: normalizeProb(d.oracle.chance6h),
      confidence: null,
      timeWindowLabel: null,
    };
  }

  const events: ResetEvent[] = [];
  for (const [item, scheduled] of [[d.latest_reset, false], [d.scheduled_reset, true]] as const) {
    if (!item || typeof item.id !== "string") continue;
    const ts = typeof item.announced_at === "string" ? item.announced_at : nowIso;
    const isBanked = String(item.reset_type ?? "").toLowerCase().includes("bank");
    const url = safeHttpUrl(item.source?.url);
    const postId = extractXPostId(url) ?? (/^\d{10,}$/.test(item.id) ? item.id : null);
    const cls: EventClassification = scheduled
      ? (isBanked ? "bankedResetAnnounced" : "officialAnnouncement")
      : (isBanked ? "bankedResetAvailable" : "resetConfirmed");
    events.push({
      canonicalId: makeCanonicalId(postId, isBanked ? "banked" : "regular", ts),
      originalPostId: postId,
      sourceUrl: url,
      provider: "tibosay.com",
      corroboratingProviders: ["tibosay.com"],
      eventTimestamp: ts,
      fetchedAt: nowIso,
      classification: cls,
      resetType: isBanked ? "banked" : "regular",
      announcementStatus: String(item.status ?? (scheduled ? "announced" : "completed")),
      summary: sanitizeText(item.text ?? "Reset reported by tibosay.com"),
      author: item.source?.author ? `@${String(item.source.author).replace(/^@/, "")}` : "@thsottiaux",
      expectedDeadline: typeof item.scheduled_for === "string" ? item.scheduled_for : null,
      bankedExpiration: null,
      disagreement: null,
    });
  }

  const signals: ResetEvent[] = [];
  if (Array.isArray(d.radar)) {
    for (const r of d.radar.slice(0, 15)) {
      if (!r || typeof r.id !== "string") continue;
      const ts = typeof r.postedAt === "string" ? r.postedAt : nowIso;
      const text = sanitizeText(r.tweetText ?? r.aiSummaryEn ?? "");
      const cat = String(r.aiCategory ?? "").toLowerCase();
      let cls: EventClassification = "unrelated";
      if (cat === "regular_reset") cls = "resetConfirmed";
      else if (cat === "banked_reset") cls = "bankedResetAvailable";
      else if (cat === "scheduled_reset") cls = "officialAnnouncement";
      else if (cat === "reset_hint") cls = "officialHint";
      else if (cat !== "chatter") cls = classifyText(text, (r.resetHintScore ?? 0) >= 65);
      if (cls === "unrelated") continue;

      const url = safeHttpUrl(r.tweetUrl);
      const postId = extractXPostId(url) ?? (/^\d{10,}$/.test(r.id) ? r.id : null);
      signals.push({
        canonicalId: makeCanonicalId(postId, cls.startsWith("banked") ? "banked" : "regular", ts),
        originalPostId: postId,
        sourceUrl: url,
        provider: "tibosay.com",
        corroboratingProviders: ["tibosay.com"],
        eventTimestamp: ts,
        fetchedAt: nowIso,
        classification: cls,
        resetType: cls.startsWith("banked") ? "banked" : "regular",
        announcementStatus: cat || "signal",
        summary: text,
        author: "@thsottiaux",
        expectedDeadline: typeof r.scheduledForUtc === "string" ? r.scheduledForUtc : null,
        bankedExpiration: null,
        disagreement: null,
      });
    }
  }

  return { forecast, events, signals };
}

export function parseCodexResetsStatus(data: unknown, nowIso: string): ResetEvent[] {
  const d = ((data ?? {}) as Record<string, any>).data ?? {};
  const out: ResetEvent[] = [];
  for (const [item, scheduled] of [[d.latest_reset, false], [d.scheduled_reset, true]] as const) {
    if (!item || typeof item.id !== "string") continue;
    const ts = typeof item.announced_at === "string" ? item.announced_at : nowIso;
    const isBanked = String(item.reset_type ?? "").toLowerCase().includes("bank");
    const url = safeHttpUrl(item.source?.url);
    const postId = extractXPostId(url) ?? (/^\d{10,}$/.test(item.id) ? item.id : null);
    out.push({
      canonicalId: makeCanonicalId(postId, isBanked ? "banked" : "regular", ts),
      originalPostId: postId,
      sourceUrl: url,
      provider: "codex-resets.com",
      corroboratingProviders: ["codex-resets.com"],
      eventTimestamp: ts,
      fetchedAt: nowIso,
      classification: scheduled ? (isBanked ? "bankedResetAnnounced" : "officialAnnouncement") : (isBanked ? "bankedResetAvailable" : "resetConfirmed"),
      resetType: isBanked ? "banked" : "regular",
      announcementStatus: scheduled ? "announced" : "completed",
      summary: sanitizeText(item.text ?? "Reset reported by codex-resets.com"),
      author: "@thsottiaux",
      expectedDeadline: null,
      bankedExpiration: null,
      disagreement: null,
    });
  }
  return out;
}

export class HttpStatusError extends Error {
  readonly status: number;
  readonly retryAfterMs: number | null;
  constructor(status: number, retryAfterMs: number | null = null) {
    super(`HTTP ${status}`);
    this.status = status;
    this.retryAfterMs = retryAfterMs;
  }
}

export function parseRetryAfterMs(headerValue: string | null, nowMs = Date.now()): number | null {
  if (!headerValue) return null;
  const trimmed = headerValue.trim();
  if (!trimmed) return null;
  const seconds = Number(trimmed);
  if (Number.isFinite(seconds) && seconds >= 0) {
    return Math.min(3600_000, Math.round(seconds * 1000));
  }
  const dateMs = Date.parse(trimmed);
  if (Number.isFinite(dateMs) && dateMs > nowMs) {
    return Math.min(3600_000, dateMs - nowMs);
  }
  return null;
}

function decodeXmlEntities(raw: string): string {
  return raw
    .replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, "$1")
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&#39;|&apos;/g, "'");
}

function extractXmlTag(block: string, tag: string): string {
  const m = block.match(new RegExp(`<${tag}(?:\\s[^>]*)?>([\\s\\S]*?)<\\/${tag}>`, "i"));
  return m ? decodeXmlEntities(m[1]).trim() : "";
}

function parseCompactUtcTimestamp(raw: string): string | null {
  const m = raw.match(/(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z/);
  if (!m) return null;
  const iso = `${m[1]}-${m[2]}-${m[3]}T${m[4]}:${m[5]}:${m[6]}Z`;
  return Number.isFinite(Date.parse(iso)) ? iso : null;
}

/** Lightweight RSS 2.0 parser for gpt-resets.com/rss/resets.xml (no XML entities executed). */
export function parseGptResetsRss(xml: string, nowIso: string): ResetEvent[] {
  const events: ResetEvent[] = [];
  const itemMatches = xml.matchAll(/<item(?:\s[^>]*)?>([\s\S]*?)<\/item>/gi);
  for (const match of itemMatches) {
    if (events.length >= 25) break;
    const block = match[1];
    const title = extractXmlTag(block, "title");
    const description = extractXmlTag(block, "description");
    const link = extractXmlTag(block, "link");
    const guid = extractXmlTag(block, "guid");
    const pubDate = extractXmlTag(block, "pubDate");

    const summary = sanitizeText(description || title);
    const url = safeHttpUrl(link);
    const postId = extractXPostId(url);
    const guidIso = parseCompactUtcTimestamp(guid);
    const pubMs = pubDate ? Date.parse(pubDate) : NaN;
    const ts = guidIso ?? (Number.isFinite(pubMs) ? new Date(pubMs).toISOString() : nowIso);
    const lower = `${title} ${description}`.toLowerCase();
    const isBanked = lower.includes("banked");

    events.push({
      canonicalId: makeCanonicalId(postId, isBanked ? "banked" : "regular", ts),
      originalPostId: postId,
      sourceUrl: url,
      provider: "gpt-resets.com",
      corroboratingProviders: ["gpt-resets.com"],
      eventTimestamp: ts,
      fetchedAt: nowIso,
      classification: isBanked ? "bankedResetAvailable" : "resetConfirmed",
      resetType: isBanked ? "banked" : "regular",
      announcementStatus: "completed",
      summary: summary || "Reset reported by gpt-resets.com",
      author: "@thsottiaux",
      expectedDeadline: null,
      bankedExpiration: null,
      disagreement: null,
    });
  }
  return events;
}

export async function fetchCodexReset(prev: ProviderStateRecord | undefined, userAgent: string, nowIso: string): Promise<ProviderFetchOutput> {
  const resp = await fetchWithTimeout("https://codex-reset.com/api/forecast", {
    headers: conditionalHeaders(prev, userAgent),
  });
  if (resp.status === 304) {
    return { provider: "codex-reset.com", notModified: true, unchanged: true, etag: prev?.etag ?? null, lastModified: prev?.lastModified ?? null, contentHash: prev?.contentHash ?? null, lastContentUpdatedAt: prev?.lastContentUpdatedAt ?? null, httpStatus: 304, providerReportedStale: false, schemaValid: true, primaryForecast: null, globalOnlyForecast: null, secondaryForecast: null, events: [], signals: [] };
  }
  if (!resp.ok) throw new HttpStatusError(resp.status, parseRetryAfterMs(resp.headers.get("retry-after")));
  const { text, data } = await readBoundedJson(resp, 256_000);
  const hash = fnv1aHex(text);
  const parsed = parseCodexResetForecast(data, nowIso);
  return {
    provider: "codex-reset.com",
    notModified: false,
    unchanged: prev?.contentHash === hash,
    etag: resp.headers.get("etag"),
    lastModified: resp.headers.get("last-modified"),
    contentHash: hash,
    lastContentUpdatedAt: resp.headers.get("x-published-checked-at") ?? parsed.primary?.updatedAt ?? nowIso,
    httpStatus: resp.status,
    providerReportedStale: false,
    schemaValid: parsed.primary !== null,
    primaryForecast: parsed.primary,
    globalOnlyForecast: parsed.globalOnly,
    secondaryForecast: null,
    events: parsed.alertEvent ? [parsed.alertEvent] : [],
    signals: [],
  };
}

export async function fetchTiboSay(prev: ProviderStateRecord | undefined, userAgent: string, nowIso: string): Promise<ProviderFetchOutput> {
  const resp = await fetchWithTimeout("https://tibosay.com/api/codex/v1/status", {
    headers: conditionalHeaders(prev, userAgent),
  });
  if (resp.status === 304) {
    return { provider: "tibosay.com", notModified: true, unchanged: true, etag: prev?.etag ?? null, lastModified: prev?.lastModified ?? null, contentHash: prev?.contentHash ?? null, lastContentUpdatedAt: prev?.lastContentUpdatedAt ?? null, httpStatus: 304, providerReportedStale: false, schemaValid: true, primaryForecast: null, globalOnlyForecast: null, secondaryForecast: null, events: [], signals: [] };
  }
  if (!resp.ok) throw new HttpStatusError(resp.status, parseRetryAfterMs(resp.headers.get("retry-after")));
  const { text, data } = await readBoundedJson(resp, 512_000);
  const hash = fnv1aHex(text);
  const parsed = parseTiboSayStatus(data, nowIso);
  return {
    provider: "tibosay.com",
    notModified: false,
    unchanged: prev?.contentHash === hash,
    etag: resp.headers.get("etag"),
    lastModified: resp.headers.get("last-modified"),
    contentHash: hash,
    lastContentUpdatedAt: parsed.forecast?.updatedAt ?? nowIso,
    httpStatus: resp.status,
    providerReportedStale: false,
    schemaValid: parsed.forecast !== null || parsed.events.length > 0,
    primaryForecast: null,
    globalOnlyForecast: null,
    secondaryForecast: parsed.forecast,
    events: parsed.events,
    signals: parsed.signals,
  };
}

export async function fetchCodexResets(prev: ProviderStateRecord | undefined, userAgent: string, nowIso: string): Promise<ProviderFetchOutput> {
  const resp = await fetchWithTimeout("https://codex-resets.com/api/v1/status", {
    headers: conditionalHeaders(prev, userAgent),
  });
  if (resp.status === 304) {
    return { provider: "codex-resets.com", notModified: true, unchanged: true, etag: prev?.etag ?? null, lastModified: prev?.lastModified ?? null, contentHash: prev?.contentHash ?? null, lastContentUpdatedAt: prev?.lastContentUpdatedAt ?? null, httpStatus: 304, providerReportedStale: false, schemaValid: true, primaryForecast: null, globalOnlyForecast: null, secondaryForecast: null, events: [], signals: [] };
  }
  if (!resp.ok) throw new HttpStatusError(resp.status, parseRetryAfterMs(resp.headers.get("retry-after")));
  const { text, data } = await readBoundedJson(resp, 64_000);
  const hash = fnv1aHex(text);
  const events = parseCodexResetsStatus(data, nowIso);
  return {
    provider: "codex-resets.com",
    notModified: false,
    unchanged: prev?.contentHash === hash,
    etag: resp.headers.get("etag"),
    lastModified: resp.headers.get("last-modified"),
    contentHash: hash,
    lastContentUpdatedAt: events[0]?.eventTimestamp ?? nowIso,
    httpStatus: resp.status,
    providerReportedStale: false,
    schemaValid: events.length > 0,
    primaryForecast: null,
    globalOnlyForecast: null,
    secondaryForecast: null,
    events,
    signals: [],
  };
}

export async function fetchGptResets(prev: ProviderStateRecord | undefined, userAgent: string, nowIso: string): Promise<ProviderFetchOutput> {
  const resp = await fetchWithTimeout("https://gpt-resets.com/rss/resets.xml", {
    headers: conditionalHeaders(prev, userAgent),
  });
  if (resp.status === 304) {
    return { provider: "gpt-resets.com", notModified: true, unchanged: true, etag: prev?.etag ?? null, lastModified: prev?.lastModified ?? null, contentHash: prev?.contentHash ?? null, lastContentUpdatedAt: prev?.lastContentUpdatedAt ?? null, httpStatus: 304, providerReportedStale: false, schemaValid: true, primaryForecast: null, globalOnlyForecast: null, secondaryForecast: null, events: [], signals: [] };
  }
  if (!resp.ok) throw new HttpStatusError(resp.status, parseRetryAfterMs(resp.headers.get("retry-after")));
  const text = await readBoundedText(resp, 128_000);
  const hash = fnv1aHex(text);
  const events = parseGptResetsRss(text, nowIso);
  return {
    provider: "gpt-resets.com",
    notModified: false,
    unchanged: prev?.contentHash === hash,
    etag: resp.headers.get("etag"),
    lastModified: resp.headers.get("last-modified"),
    contentHash: hash,
    lastContentUpdatedAt: events[0]?.eventTimestamp ?? nowIso,
    httpStatus: resp.status,
    providerReportedStale: false,
    schemaValid: events.length > 0,
    primaryForecast: null,
    globalOnlyForecast: null,
    secondaryForecast: null,
    events,
    signals: [],
  };
}
