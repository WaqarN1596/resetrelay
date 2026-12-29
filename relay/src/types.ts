export type ProviderID =
  | "codex-reset.com"
  | "tibosay.com"
  | "codex-resets.com"
  | "gpt-resets.com";

export type EventClassification =
  | "speculativeForecast"
  | "communityReport"
  | "officialHint"
  | "officialAnnouncement"
  | "resetInitiated"
  | "resetPropagating"
  | "resetConfirmed"
  | "bankedResetAnnounced"
  | "bankedResetAvailable"
  | "permanentLimitChange"
  | "unrelated";

export type ResetType = "regular" | "banked" | "limitChange" | "unknown";

export type TimingPrecision = "exactTime" | "dateOnly" | "approximateWindow" | "unspecified";

export type ForecastScope = "global_or_new_banked" | "global_only" | "provider_estimate";

export type ResetState =
  | "idle"
  | "highLikelihood"
  | "officialHint"
  | "announced"
  | "rollingOut"
  | "confirmed"
  | "bankedAvailable"
  | "stale";

export type NotificationCategory =
  | "highLikelihood"
  | "officialHint"
  | "officialAnnouncement"
  | "rollingOut"
  | "confirmed"
  | "bankedReset";

export interface ResetEvent {
  canonicalId: string;
  originalPostId: string | null;
  sourceUrl: string | null;
  provider: ProviderID;
  corroboratingProviders: ProviderID[];
  eventTimestamp: string; // ISO-8601 UTC
  fetchedAt: string;      // ISO-8601 UTC
  classification: EventClassification;
  resetType: ResetType;
  announcementStatus: string;
  summary: string;
  author: string | null;
  expectedDeadline: string | null;
  timingPrecision?: TimingPrecision | null;
  scheduledTime?: string | null;
  expectedDateLabel?: string | null;
  expectedWindowLabel?: string | null;
  bankedExpiration: string | null;
  disagreement: string | null;
}

export interface ResetForecast {
  provider: ProviderID;
  scope: ForecastScope;
  modelVersion: string | null;
  updatedAt: string;
  probability24h: number | null; // 0..1
  probability48h: number | null; // 0..1
  probability6h: number | null;  // 0..1
  confidence: string | null;
  timeWindowLabel: string | null;
}

export interface ProviderStateRecord {
  provider: ProviderID;
  etag: string | null;
  lastModified: string | null;
  contentHash: string | null;
  lastAttemptAt: string | null;
  lastSuccessAt: string | null;
  lastContentUpdatedAt: string | null;
  lastHttpStatus: number | null;
  lastError: string | null;
  consecutiveFailures: number;
  retryAfterUntil: string | null;
  providerReportedStale: boolean;
  schemaValid: boolean;
}

export interface RelaySnapshot {
  apiVersion: "v1";
  relayVersion: string;
  generatedAt: string;
  state: ResetState;
  headline: string;
  primaryForecast: ResetForecast | null;
  globalOnlyForecast: ResetForecast | null;
  secondaryForecasts: ResetForecast[];
  latestSignal: ResetEvent | null;
  lastConfirmedReset: ResetEvent | null;
  activeEvent: ResetEvent | null;
  disagreements: string[];
  sources: ProviderStateRecord[];
  attribution: {
    primary: string;
    primaryUrl: string;
    secondary: string[];
  };
  stale: boolean;
}

export interface RelayPreferences {
  highLikelihoodThresholdPercent: number;
  enabledCategories: NotificationCategory[];
  ntfyEnabled: boolean;
}

export interface Env {
  DB: D1Database;
  ASSETS?: Fetcher;
  RELAY_VERSION: string;
  USER_AGENT: string;
  OWNER_TOKEN?: string;
  VAPID_PUBLIC_KEY?: string;
  VAPID_PRIVATE_KEY?: string;
  VAPID_SUBJECT?: string;
  NTFY_SERVER_URL?: string;
  NTFY_TOPIC?: string;
  NTFY_BEARER_TOKEN?: string;
}

export const ALL_CATEGORIES: NotificationCategory[] = [
  "highLikelihood",
  "officialHint",
  "officialAnnouncement",
  "rollingOut",
  "confirmed",
  "bankedReset",
];

export const DEFAULT_PREFERENCES: RelayPreferences = {
  highLikelihoodThresholdPercent: 80,
  enabledCategories: [...ALL_CATEGORIES],
  ntfyEnabled: false,
};

export const PROVIDER_MIN_INTERVAL_SECONDS: Record<ProviderID, number> = {
  "codex-reset.com": 60,
  "tibosay.com": 180,
  "codex-resets.com": 180,
  "gpt-resets.com": 300,
};
