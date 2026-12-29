/**
 * Pure presentation, formatting, timing, URL safety, and cache-policy helpers
 * for ResetRelay Mobile PWA. Shared by app.js and unit-tested directly in Vitest.
 *
 * IMPORTANT: Does NOT duplicate relay event classification logic — renders the
 * authoritative state, timingPrecision, and forecast scopes returned by /api/v1/*.
 */

export const ALL_CATEGORIES = [
  { id: "officialAnnouncement", label: "Official reset announcements" },
  { id: "confirmed", label: "Reported completed resets" },
  { id: "rollingOut", label: "Active rollouts" },
  { id: "bankedReset", label: "Public banked reset announcements" },
  { id: "officialHint", label: "Official reset hints" },
  { id: "highLikelihood", label: "High-likelihood forecasts" },
];

export function safeExternalUrl(raw) {
  if (typeof raw !== "string" || !raw.trim()) return null;
  try {
    const u = new URL(raw.trim());
    if (u.protocol !== "https:" && u.protocol !== "http:") return null;
    return u.toString();
  } catch {
    return null;
  }
}

export function compactDuration(seconds) {
  const total = Math.max(0, Math.round(seconds));
  const days = Math.floor(total / 86400);
  const hours = Math.floor((total % 86400) / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  if (days > 0) return hours > 0 ? `${days}d ${hours}h` : `${days}d`;
  if (hours > 0) return minutes > 0 ? `${hours}h ${minutes}m` : `${hours}h`;
  if (minutes > 0) return `${minutes}m`;
  return `${total}s`;
}

export function relativeTime(iso, nowMs = Date.now()) {
  const ms = Date.parse(iso);
  if (!Number.isFinite(ms)) return "unknown";
  const diffSec = (nowMs - ms) / 1000;
  if (diffSec < 0) return `in ${compactDuration(Math.abs(diffSec))}`;
  if (diffSec < 60) return "just now";
  return `${compactDuration(diffSec)} ago`;
}

/** Simplified timestamp for Tibo signal cards: minute-level < 1h, coarse >= 1h. */
export function signalRelativeTime(iso, nowMs = Date.now()) {
  const ms = Date.parse(iso);
  if (!Number.isFinite(ms)) return "";
  const diffSec = (nowMs - ms) / 1000;
  if (diffSec < 0) return `in ${compactDuration(Math.abs(diffSec))}`;
  if (diffSec < 60) return "just now";
  const total = Math.floor(diffSec);
  if (total < 3600) return `${Math.floor(total / 60)}m ago`;
  if (total < 86400) return `${Math.floor(total / 3600)}h ago`;
  return `${Math.floor(total / 86400)}d ago`;
}

/** Localizes a timestamp, omitting the year if in the current calendar year. */
export function formatResetTimestamp(iso, nowMs = Date.now()) {
  const ms = Date.parse(iso);
  if (!Number.isFinite(ms)) return "";
  const d = new Date(ms);
  const now = new Date(nowMs);
  const sameYear = d.getFullYear() === now.getFullYear();
  try {
    const datePart = new Intl.DateTimeFormat(undefined, {
      month: "short",
      day: "numeric",
      ...(sameYear ? {} : { year: "numeric" }),
    }).format(d);
    const timePart = new Intl.DateTimeFormat(undefined, {
      hour: "numeric",
      minute: "2-digit",
    }).format(d);
    return `${datePart} at ${timePart}`;
  } catch {
    return d.toLocaleString();
  }
}

/**
 * Formats authoritative announcement headline, subtitle, and badge per RULES.md.
 * Never manufactures a countdown from inferred end-of-day deadlines.
 */
export function formatStatusPresentation(snapshot, nowMs = Date.now()) {
  const state = snapshot?.state || "stale";
  const active = snapshot?.activeEvent || null;

  if (state === "rollingOut") {
    return {
      headline: "Reset rollout in progress",
      subtitle: active?.summary ? active.summary : "A Codex reset is currently rolling out.",
      badge: "Rolling out",
      tone: "cyan",
    };
  }

  if (state === "announced" && active) {
    const precision = active.timingPrecision || "unspecified";
    if (precision === "exactTime" && active.scheduledTime) {
      const schedMs = Date.parse(active.scheduledTime);
      const formatted = formatResetTimestamp(active.scheduledTime, nowMs);
      if (Number.isFinite(schedMs) && nowMs >= schedMs) {
        return {
          headline: "Reset scheduled time passed",
          subtitle: `${formatted} · awaiting confirmation`,
          badge: "Due",
          tone: "blue",
        };
      }
      const countdown = compactDuration((schedMs - nowMs) / 1000);
      return {
        headline: "Reset scheduled",
        subtitle: `${formatted} (in ${countdown})`,
        badge: countdown,
        tone: "blue",
      };
    }
    if (precision === "dateOnly") {
      return {
        headline: "Reset officially announced",
        subtitle: active.expectedDateLabel
          ? `Expected ${active.expectedDateLabel} · Exact time unknown`
          : "Exact time unknown",
        badge: "Soon",
        tone: "blue",
      };
    }
    if (precision === "approximateWindow") {
      const windowLabel = active.expectedWindowLabel || "soon";
      const sub =
        active.expectedDateLabel && !windowLabel.toLowerCase().includes(active.expectedDateLabel.toLowerCase())
          ? `Expected ${active.expectedDateLabel}, ${windowLabel} · Approx.`
          : `Expected ${windowLabel}`;
      return {
        headline: "Reset officially announced",
        subtitle: sub,
        badge: "Soon",
        tone: "blue",
      };
    }
    return {
      headline: "Reset officially announced",
      subtitle: "Exact time unknown",
      badge: "Soon",
      tone: "blue",
    };
  }

  if (state === "confirmed") {
    return {
      headline: "Reset reported",
      subtitle: active?.eventTimestamp
        ? `Reported ${relativeTime(active.eventTimestamp, nowMs)}`
        : "Recent global reset reported by trackers.",
      badge: "Reported",
      tone: "green",
    };
  }

  if (state === "bankedAvailable") {
    return {
      headline: "Banked reset available",
      subtitle: active?.summary || "Public banked reset opportunity reported.",
      badge: "Banked",
      tone: "orange",
    };
  }

  if (state === "officialHint") {
    return {
      headline: "Tibo hinted at a reset",
      subtitle: active?.eventTimestamp
        ? `Posted ${signalRelativeTime(active.eventTimestamp, nowMs)}`
        : "Potential upcoming reset signal.",
      badge: "Hint",
      tone: "purple",
    };
  }

  if (state === "highLikelihood") {
    const pct = snapshot?.primaryForecast?.probability24h != null
      ? Math.round(snapshot.primaryForecast.probability24h * 100)
      : null;
    return {
      headline: "High reset likelihood",
      subtitle: pct !== null ? `${pct}% est. within 24h (statistical forecast)` : "Forecast above threshold.",
      badge: pct !== null ? `${pct}%` : "High",
      tone: "amber",
    };
  }

  if (state === "stale") {
    return {
      headline: "Data stale or offline",
      subtitle: snapshot?.generatedAt
        ? `Last updated ${relativeTime(snapshot.generatedAt, nowMs)}`
        : "Unable to reach upstream trackers.",
      badge: "Stale",
      tone: "neutral",
    };
  }

  const pct = snapshot?.primaryForecast?.probability24h != null
    ? Math.round(snapshot.primaryForecast.probability24h * 100)
    : null;
  if (pct !== null && pct >= 45) {
    return {
      headline: "Moderate reset likelihood",
      subtitle: `${pct}% est. within 24h (statistical forecast)`,
      badge: null,
      tone: "neutral",
    };
  }
  return {
    headline: "Low reset likelihood",
    subtitle: pct !== null ? `${pct}% est. within 24h (statistical forecast)` : "No active reset announcements.",
    badge: null,
    tone: "neutral",
  };
}

/** @param {any} ev @param {string | null} [lastConfirmedIso] @param {number} [nowMs] */
export function badgeForEvent(ev, lastConfirmedIso = null, nowMs = Date.now()) {
  const cls = ev?.classification || "unrelated";
  const evMs = Date.parse(ev?.eventTimestamp || "");
  const lastMs = lastConfirmedIso ? Date.parse(lastConfirmedIso) : -Infinity;
  const ageMs = Number.isFinite(evMs) ? nowMs - evMs : Infinity;
  const isBeforeLast = Number.isFinite(evMs) && Number.isFinite(lastMs) && evMs < lastMs - 60_000;

  if (cls === "bankedResetAvailable" || cls === "bankedResetAnnounced") {
    return ageMs <= 24 * 3600_000
      ? { label: "Banked reset", tone: "orange" }
      : { label: "Past banked", tone: "neutral" };
  }
  if (cls === "resetPropagating" || cls === "resetInitiated") {
    return ageMs <= 4 * 3600_000 && !isBeforeLast
      ? { label: "Rolling out", tone: "cyan" }
      : { label: "Past reset", tone: "neutral" };
  }
  if (cls === "officialAnnouncement") {
    const schedFuture = ev?.scheduledTime && Date.parse(ev.scheduledTime) > nowMs;
    const deadlineFuture = ev?.expectedDeadline && Date.parse(ev.expectedDeadline) > nowMs;
    return schedFuture || deadlineFuture || (ageMs <= 36 * 3600_000 && !isBeforeLast)
      ? { label: "Reset announced", tone: "blue" }
      : { label: "Past reset", tone: "neutral" };
  }
  if (cls === "officialHint") {
    return ageMs <= 18 * 3600_000 && !isBeforeLast
      ? { label: "Reset hint", tone: "purple" }
      : { label: "Past reset", tone: "neutral" };
  }
  if (cls === "resetConfirmed") {
    return ageMs <= 12 * 3600_000
      ? { label: "Reset reported", tone: "green" }
      : { label: "Past reset", tone: "neutral" };
  }
  if (cls === "permanentLimitChange") return { label: "Limit change", tone: "neutral" };
  return { label: "Report", tone: "neutral" };
}

export function formatConfidenceLabel(forecast) {
  if (typeof forecast?.confidence === "string" && forecast.confidence.trim()) {
    const c = forecast.confidence.trim();
    return `${c.charAt(0).toUpperCase()}${c.slice(1).toLowerCase()} confidence`;
  }
  if (forecast?.scope === "global_or_new_banked") return "Global or banked";
  if (forecast?.scope === "global_only") return "Global only";
  return "Estimate";
}

export function filterHistoryEvents(events, filter) {
  if (!Array.isArray(events)) return [];
  const sorted = [...events].sort((a, b) => {
    const ta = Date.parse(a?.eventTimestamp || "");
    const tb = Date.parse(b?.eventTimestamp || "");
    const sa = Number.isFinite(ta) ? ta : 0;
    const sb = Number.isFinite(tb) ? tb : 0;
    return sb - sa;
  });
  switch (filter) {
    case "resets":
      return sorted.filter((e) => e.classification === "resetConfirmed" || e.classification === "resetPropagating" || e.classification === "resetInitiated");
    case "announcements":
      return sorted.filter((e) => e.classification === "officialAnnouncement");
    case "hints":
      return sorted.filter((e) => e.classification === "officialHint");
    case "banked":
      return sorted.filter((e) => e.classification === "bankedResetAvailable" || e.classification === "bankedResetAnnounced");
    default:
      return sorted;
  }
}

export function urlBase64ToUint8Array(base64Url) {
  const padding = "=".repeat((4 - (base64Url.length % 4)) % 4);
  const base64 = (base64Url + padding).replace(/-/g, "+").replace(/_/g, "/");
  const raw = atob(base64);
  const out = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
  return out;
}

/**
 * Service Worker cache allowlist / exclusion rule (shared with sw.js & unit-tested).
 * NEVER caches auth responses, pairing credentials, preferences, or subscription data.
 */
export function isCacheablePublicDataPath(pathname, method = "GET", hasAuthHeader = false) {
  if (method !== "GET" || hasAuthHeader) return false;
  return pathname === "/api/v1/snapshot" || pathname === "/api/v1/events";
}

export function resolveNotificationClickTarget(data) {
  const raw = typeof data?.url === "string" ? data.url : "/#overview";
  if (raw.startsWith("/#") || raw === "/") return raw;
  const safe = safeExternalUrl(raw);
  if (safe) return safe;
  return "/#overview";
}

export function detectInstallContext({ userAgent = "", standalone = false, hasPushManager = false, isSecure = true } = {}) {
  const isIOS = /iPhone|iPad|iPod/i.test(userAgent);
  const isAndroid = /Android/i.test(userAgent);
  return {
    isIOS,
    isAndroid,
    standalone,
    needsIOSInstallFirst: isIOS && !standalone,
    pushSupported: isSecure && hasPushManager,
  };
}
