-- ResetRelay Relay D1 Schema (v1)
-- Single-user self-hosted deployment; bounded retention, zero personal Codex data.

CREATE TABLE IF NOT EXISTS meta (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS provider_state (
  provider TEXT PRIMARY KEY,
  etag TEXT,
  last_modified TEXT,
  content_hash TEXT,
  last_attempt_at TEXT,
  last_success_at TEXT,
  last_content_updated_at TEXT,
  last_http_status INTEGER,
  last_error TEXT,
  consecutive_failures INTEGER NOT NULL DEFAULT 0,
  retry_after_until TEXT,
  provider_reported_stale INTEGER NOT NULL DEFAULT 0,
  schema_valid INTEGER NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS events (
  canonical_id TEXT PRIMARY KEY,
  original_post_id TEXT,
  source_url TEXT,
  provider TEXT NOT NULL,
  corroborating_providers TEXT NOT NULL,
  event_timestamp TEXT NOT NULL,
  classification TEXT NOT NULL,
  reset_type TEXT NOT NULL,
  announcement_status TEXT NOT NULL,
  summary TEXT NOT NULL,
  author TEXT,
  expected_deadline TEXT,
  timing_precision TEXT,
  scheduled_time TEXT,
  expected_date_label TEXT,
  expected_window_label TEXT,
  banked_expiration TEXT,
  disagreement TEXT,
  fetched_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_events_timestamp ON events(event_timestamp DESC);

CREATE TABLE IF NOT EXISTS devices (
  device_id TEXT PRIMARY KEY,
  label TEXT NOT NULL,
  token_hash TEXT NOT NULL UNIQUE,
  scope TEXT NOT NULL DEFAULT 'device',
  created_at TEXT NOT NULL,
  last_seen_at TEXT,
  revoked_at TEXT
);

CREATE TABLE IF NOT EXISTS pairing_tokens (
  token_hash TEXT PRIMARY KEY,
  label TEXT NOT NULL,
  expires_at TEXT NOT NULL,
  used_at TEXT,
  created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS subscriptions (
  id TEXT PRIMARY KEY,
  device_id TEXT,
  endpoint TEXT NOT NULL UNIQUE,
  p256dh TEXT NOT NULL,
  auth TEXT NOT NULL,
  categories_json TEXT NOT NULL,
  created_at TEXT NOT NULL,
  last_success_at TEXT,
  failure_count INTEGER NOT NULL DEFAULT 0,
  FOREIGN KEY (device_id) REFERENCES devices(device_id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS deliveries (
  dedup_key TEXT PRIMARY KEY,
  category TEXT NOT NULL,
  delivered_at TEXT NOT NULL,
  status TEXT NOT NULL,
  channel TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_deliveries_time ON deliveries(delivered_at DESC);
