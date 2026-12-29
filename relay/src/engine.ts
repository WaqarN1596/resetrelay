import type {
  EventClassification,
  NotificationCategory,
  ProviderID,
  ProviderStateRecord,
  RelayPreferences,
  RelaySnapshot,
  ResetEvent,
  ResetForecast,
  ResetState,
} from "./types";

const SEVERITY: Record<EventClassification, number> = {
  unrelated: 0,
  speculativeForecast: 1,
  communityReport: 2,
  permanentLimitChange: 2,
  officialHint: 3,
  officialAnnouncement: 4,
  bankedResetAnnounced: 5,
  bankedResetAvailable: 5,
  resetInitiated: 6,
  resetPropagating: 7,
  resetConfirmed: 8,
};

const HEADLINES: Record<ResetState, string> = {
  idle: "Low reset likelihood",
  highLikelihood: "High reset likelihood",
  officialHint: "Tibo hinted at a reset",
  announced: "Reset officially announced",
  rollingOut: "Reset rollout in progress",
  confirmed: "Reset reported",
  bankedAvailable: "Banked reset available",
  stale: "Data stale or offline",
};

export function deduplicateEvents(input: ResetEvent[]): { events: ResetEvent[]; disagreements: string[] } {
  const byId = new Map<string, ResetEvent[]>();
  for (const ev of input) {
    const existing = byId.get(ev.canonicalId) ?? [];
    existing.push(ev);
    byId.set(ev.canonicalId, existing);
  }

  const merged: ResetEvent[] = [];
  const disagreements: string[] = [];

  for (const group of byId.values()) {
    group.sort((a, b) => {
      const aPrimary = a.provider === "codex-reset.com" ? 1 : 0;
      const bPrimary = b.provider === "codex-reset.com" ? 1 : 0;
      if (aPrimary !== bPrimary) return bPrimary - aPrimary;
      if (SEVERITY[a.classification] !== SEVERITY[b.classification]) return SEVERITY[b.classification] - SEVERITY[a.classification];
      return Date.parse(b.eventTimestamp) - Date.parse(a.eventTimestamp);
    });

    const base = { ...group[0] };
    const providers = new Set<ProviderID>();
    const classes = new Set<EventClassification>();
    const precisionRank = (p?: string | null): number =>
      p === "exactTime" ? 3 : p === "approximateWindow" ? 2 : p === "dateOnly" ? 1 : 0;

    for (const item of group) {
      for (const p of item.corroboratingProviders) providers.add(p);
      classes.add(item.classification);
      if (!base.expectedDeadline && item.expectedDeadline) base.expectedDeadline = item.expectedDeadline;
      if (precisionRank(item.timingPrecision) > precisionRank(base.timingPrecision)) {
        base.timingPrecision = item.timingPrecision;
        base.scheduledTime = item.scheduledTime ?? null;
        base.expectedDateLabel = item.expectedDateLabel ?? null;
        base.expectedWindowLabel = item.expectedWindowLabel ?? null;
      } else if (!base.expectedDateLabel && item.expectedDateLabel) {
        base.expectedDateLabel = item.expectedDateLabel;
      }
      if (!base.sourceUrl && item.sourceUrl) base.sourceUrl = item.sourceUrl;
    }
    base.corroboratingProviders = [...providers];

    const hasCompleted = classes.has("resetConfirmed") || classes.has("bankedResetAvailable");
    const hasPending = classes.has("officialAnnouncement") || classes.has("resetPropagating");
    if (hasCompleted && hasPending && providers.size > 1) {
      const msg = `Providers disagree on status for ${base.canonicalId} (pending vs completed).`;
      base.disagreement = msg;
      disagreements.push(msg);
    }
    merged.push(base);
  }

  merged.sort((a, b) => Date.parse(b.eventTimestamp) - Date.parse(a.eventTimestamp));
  return { events: merged, disagreements };
}

export function evaluateState(params: {
  nowMs: number;
  previousState: ResetState;
  allStale: boolean;
  primaryForecast: ResetForecast | null;
  events: ResetEvent[];
  thresholdPercent: number;
  highlightMinutes?: number;
}): { state: ResetState; activeEvent: ResetEvent | null; lastConfirmedReset: ResetEvent | null; latestSignal: ResetEvent | null } {
  const { nowMs, previousState, allStale, primaryForecast, events, thresholdPercent, highlightMinutes = 120 } = params;
  const highlightMs = Math.max(15, highlightMinutes) * 60_000;

  const lastConfirmed = events.find((e) => e.classification === "resetConfirmed" && e.resetType === "regular") ?? null;
  const lastConfirmedMs = lastConfirmed ? Date.parse(lastConfirmed.eventTimestamp) : 0;
  const latestSignal = events.find((e) => e.classification !== "unrelated" && e.classification !== "speculativeForecast") ?? null;

  if (allStale) {
    return { state: "stale", activeEvent: null, lastConfirmedReset: lastConfirmed, latestSignal };
  }

  const rollout = events.find(
    (e) =>
      (e.classification === "resetPropagating" || e.classification === "resetInitiated") &&
      nowMs - Date.parse(e.eventTimestamp) <= 4 * 3600_000 &&
      Date.parse(e.eventTimestamp) >= lastConfirmedMs
  );
  if (rollout) return { state: "rollingOut", activeEvent: rollout, lastConfirmedReset: lastConfirmed, latestSignal };

  if (lastConfirmed && nowMs - lastConfirmedMs >= -300_000 && nowMs - lastConfirmedMs <= highlightMs) {
    return { state: "confirmed", activeEvent: lastConfirmed, lastConfirmedReset: lastConfirmed, latestSignal };
  }

  const banked = events.find(
    (e) =>
      (e.classification === "bankedResetAvailable" || e.classification === "bankedResetAnnounced") &&
      nowMs - Date.parse(e.eventTimestamp) <= Math.max(highlightMs, 12 * 3600_000)
  );
  if (banked) return { state: "bankedAvailable", activeEvent: banked, lastConfirmedReset: lastConfirmed, latestSignal };

  const announced = events.find((e) => {
    if (e.classification !== "officialAnnouncement") return false;
    const ms = Date.parse(e.eventTimestamp);
    if (ms <= lastConfirmedMs) return false; // fulfilled / superseded
    if (e.expectedDeadline) return nowMs <= Date.parse(e.expectedDeadline);
    return nowMs - ms <= 36 * 3600_000;
  });
  if (announced) return { state: "announced", activeEvent: announced, lastConfirmedReset: lastConfirmed, latestSignal };

  const hint = events.find((e) => {
    if (e.classification !== "officialHint") return false;
    const ms = Date.parse(e.eventTimestamp);
    return nowMs - ms <= 18 * 3600_000 && ms > lastConfirmedMs;
  });
  if (hint) return { state: "officialHint", activeEvent: hint, lastConfirmedReset: lastConfirmed, latestSignal };

  const pct = primaryForecast?.probability24h != null ? Math.round(primaryForecast.probability24h * 100) : null;
  if (pct !== null) {
    const entered = pct >= thresholdPercent;
    const stayed = previousState === "highLikelihood" && pct >= Math.max(0, thresholdPercent - 5);
    if (entered || stayed) {
      return { state: "highLikelihood", activeEvent: null, lastConfirmedReset: lastConfirmed, latestSignal };
    }
  }

  return { state: "idle", activeEvent: null, lastConfirmedReset: lastConfirmed, latestSignal };
}

export function notificationForState(snapshot: RelaySnapshot, prefs: RelayPreferences): {
  category: NotificationCategory;
  dedupKey: string;
  title: string;
  body: string;
  url: string | null;
} | null {
  const map: Partial<Record<ResetState, NotificationCategory>> = {
    highLikelihood: "highLikelihood",
    officialHint: "officialHint",
    announced: "officialAnnouncement",
    rollingOut: "rollingOut",
    confirmed: "confirmed",
    bankedAvailable: "bankedReset",
  };
  const category = map[snapshot.state];
  if (!category || !prefs.enabledCategories.includes(category)) return null;

  if (category === "highLikelihood") {
    const dayBucket = Math.floor(Date.parse(snapshot.generatedAt) / 86_400_000);
    const pct = snapshot.primaryForecast?.probability24h != null ? Math.round(snapshot.primaryForecast.probability24h * 100) : prefs.highLikelihoodThresholdPercent;
    return {
      category,
      dedupKey: `highLikelihood:${dayBucket}`,
      title: "ResetRelay — High Reset Likelihood",
      body: `Estimated global or banked reset likelihood reached ${pct}% within 24h. Data: codex-reset.com`,
      url: "https://codex-reset.com/",
    };
  }

  const ev = snapshot.activeEvent;
  if (!ev) return null;

  // Enforce recency bounds matching Mac NotificationPolicy (no stale flood on recovery)
  const ageMs = Date.parse(snapshot.generatedAt) - Date.parse(ev.eventTimestamp);
  const maxAgeMs: Partial<Record<NotificationCategory, number>> = {
    confirmed: 24 * 3600_000,
    rollingOut: 6 * 3600_000,
    officialAnnouncement: 36 * 3600_000,
    bankedReset: 36 * 3600_000,
    officialHint: 18 * 3600_000,
  };
  const limit = maxAgeMs[category];
  if (limit !== undefined && ageMs > limit) return null;

  const titles: Record<NotificationCategory, string> = {
    highLikelihood: "High Reset Likelihood",
    officialHint: "Reset Hint",
    officialAnnouncement: ev.timingPrecision === "exactTime" ? "Reset Scheduled" : "Reset Announced",
    rollingOut: "Reset Rolling Out",
    confirmed: "Reset Reported",
    bankedReset: "Banked Reset",
  };
  let bodyPrefix = "";
  if (category === "officialAnnouncement") {
    if (ev.timingPrecision === "dateOnly") {
      bodyPrefix = ev.expectedDateLabel ? `Expected ${ev.expectedDateLabel} · Exact time unknown — ` : "Exact time unknown — ";
    } else if (ev.timingPrecision === "approximateWindow" && ev.expectedWindowLabel) {
      bodyPrefix = ev.expectedDateLabel
        ? `Expected ${ev.expectedDateLabel}, ${ev.expectedWindowLabel} (approx.) — `
        : `Expected ${ev.expectedWindowLabel} — `;
    } else if (ev.timingPrecision === "exactTime" && ev.scheduledTime) {
      bodyPrefix = `Scheduled for ${ev.scheduledTime} — `;
    }
  }
  return {
    category,
    dedupKey: `${snapshot.state}:${ev.canonicalId}`,
    title: `ResetRelay — ${titles[category]}`,
    body: `${bodyPrefix}${ev.summary} (Data: codex-reset.com)`,
    url: ev.sourceUrl ?? "https://codex-reset.com/",
  };
}

export function buildSnapshot(params: {
  relayVersion: string;
  nowIso: string;
  previousState: ResetState;
  primaryForecast: ResetForecast | null;
  globalOnlyForecast: ResetForecast | null;
  secondaryForecasts: ResetForecast[];
  events: ResetEvent[];
  sources: ProviderStateRecord[];
  prefs: RelayPreferences;
}): RelaySnapshot {
  const nowMs = Date.parse(params.nowIso);
  const { events, disagreements } = deduplicateEvents(params.events);
  const staleCutoffMs = 20 * 60_000;
  const hasFreshSource = params.sources.some(
    (s) => s.schemaValid && !s.providerReportedStale && s.lastSuccessAt != null && nowMs - Date.parse(s.lastSuccessAt) <= staleCutoffMs
  );
  const allStale = params.sources.length > 0 && !hasFreshSource;

  const evalRes = evaluateState({
    nowMs,
    previousState: params.previousState,
    allStale,
    primaryForecast: params.primaryForecast,
    events,
    thresholdPercent: params.prefs.highLikelihoodThresholdPercent,
  });

  const recentDisagreements = events
    .filter((e) => e.disagreement && nowMs - Date.parse(e.eventTimestamp) <= 48 * 3600_000)
    .map((e) => e.disagreement!)
    .slice(0, 2);

  return {
    apiVersion: "v1",
    relayVersion: params.relayVersion,
    generatedAt: params.nowIso,
    state: evalRes.state,
    headline: HEADLINES[evalRes.state],
    primaryForecast: params.primaryForecast,
    globalOnlyForecast: params.globalOnlyForecast,
    secondaryForecasts: params.secondaryForecasts,
    latestSignal: evalRes.latestSignal,
    lastConfirmedReset: evalRes.lastConfirmedReset,
    activeEvent: evalRes.activeEvent,
    disagreements: recentDisagreements,
    sources: params.sources,
    attribution: {
      primary: "Data: codex-reset.com",
      primaryUrl: "https://codex-reset.com/",
      secondary: ["tibosay.com", "codex-resets.com", "gpt-resets.com"],
    },
    stale: allStale,
  };
}
