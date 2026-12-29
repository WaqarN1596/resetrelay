import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import {
  ALL_CATEGORIES,
  badgeForEvent,
  detectInstallContext,
  filterHistoryEvents,
  formatConfidenceLabel,
  formatResetTimestamp,
  formatStatusPresentation,
  isCacheablePublicDataPath,
  resolveNotificationClickTarget,
  safeExternalUrl,
  signalRelativeTime,
} from "../public/helpers.js";

const publicDir = path.resolve(import.meta.dirname, "../public");

describe("ResetRelay Mobile PWA helpers & RULES.md parity", () => {
  it("renders authoritative announcement timing without manufacturing midnight countdowns", () => {
    const nowMs = Date.parse("2026-12-29T04:30:00Z");

    // Date-only: "We will reset again tomorrow"
    const dateOnly = formatStatusPresentation(
      {
        state: "announced",
        primaryForecast: { probability24h: 0.44, probability48h: 0.69 },
        activeEvent: {
          summary: "We will reset again tomorrow",
          timingPrecision: "dateOnly",
          scheduledTime: null,
          expectedDateLabel: "Dec 29",
          expectedDeadline: "2026-12-30T08:00:00Z",
        },
      },
      nowMs
    );
    expect(dateOnly.headline).toBe("Reset officially announced");
    expect(dateOnly.subtitle).toBe("Expected Dec 29 · Exact time unknown");
    expect(dateOnly.badge).toBe("Soon");

    // Exact future scheduled time -> countdown
    const exactFuture = formatStatusPresentation(
      {
        state: "announced",
        activeEvent: {
          summary: "Reset tomorrow at 4 PM PT",
          timingPrecision: "exactTime",
          scheduledTime: "2026-12-29T08:45:00Z",
        },
      },
      nowMs
    );
    expect(exactFuture.headline).toBe("Reset scheduled");
    expect(exactFuture.badge).toBe("4h 15m");
    expect(exactFuture.subtitle).toContain("in 4h 15m");

    // Exact scheduled time passed without confirmation -> never claims completion
    const exactPast = formatStatusPresentation(
      {
        state: "announced",
        activeEvent: {
          summary: "Reset at 4 PM PT",
          timingPrecision: "exactTime",
          scheduledTime: "2026-12-29T04:00:00Z",
        },
      },
      nowMs
    );
    expect(exactPast.headline).toBe("Reset scheduled time passed");
    expect(exactPast.subtitle).toContain("awaiting confirmation");
    expect(exactPast.badge).toBe("Due");

    // Approximate window
    const approx = formatStatusPresentation(
      {
        state: "announced",
        activeEvent: {
          summary: "Reset sometime this afternoon",
          timingPrecision: "approximateWindow",
          expectedDateLabel: "Dec 29",
          expectedWindowLabel: "this afternoon",
        },
      },
      nowMs
    );
    expect(approx.badge).toBe("Soon");
    expect(approx.subtitle).toBe("Expected Dec 29, this afternoon · Approx.");

    // Rolling out
    const rolling = formatStatusPresentation({ state: "rollingOut", activeEvent: { summary: "Rolling out now" } }, nowMs);
    expect(rolling.headline).toBe("Reset rollout in progress");
    expect(rolling.badge).toBe("Rolling out");

    // Forecast-based low / moderate / high
    expect(formatStatusPresentation({ state: "idle", primaryForecast: { probability24h: 0.22 } }, nowMs).headline).toBe("Low reset likelihood");
    expect(formatStatusPresentation({ state: "idle", primaryForecast: { probability24h: 0.55 } }, nowMs).headline).toBe("Moderate reset likelihood");
    expect(formatStatusPresentation({ state: "highLikelihood", primaryForecast: { probability24h: 0.85 } }, nowMs).badge).toBe("85%");

    // Stale / offline
    const stale = formatStatusPresentation({ state: "stale", generatedAt: "2026-12-29T03:00:00Z" }, nowMs);
    expect(stale.headline).toBe("Data stale or offline");
    expect(stale.badge).toBe("Stale");
  });

  it("uses historical badge for fulfilled/old announcements and formats timestamps cleanly", () => {
    const nowMs = Date.parse("2026-12-29T12:00:00Z");
    expect(
      badgeForEvent(
        { classification: "officialAnnouncement", eventTimestamp: "2026-12-28T10:00:00Z" },
        "2026-12-28T23:30:00Z",
        nowMs
      ).label
    ).toBe("Past reset");

    expect(signalRelativeTime("2026-12-29T11:42:00Z", nowMs)).toBe("18m ago");
    expect(signalRelativeTime("2026-12-28T19:58:00Z", nowMs)).toBe("16h ago");

    const sameYear = formatResetTimestamp("2026-12-27T19:02:00Z", nowMs);
    expect(sameYear).not.toContain("2026");
    const prevYear = formatResetTimestamp("2025-12-27T19:02:00Z", nowMs);
    expect(prevYear).toContain("2025");
  });

  it("sorts history events strictly newest first and filters cleanly by category", () => {
    const events = [
      { id: "old-banked", classification: "bankedResetAvailable", eventTimestamp: "2026-12-26T05:00:00Z" },
      { id: "newest", classification: "officialAnnouncement", eventTimestamp: "2026-12-29T01:00:00Z" },
      { id: "hint", classification: "officialHint", eventTimestamp: "2026-12-28T19:00:00Z" },
      { id: "confirmed", classification: "resetConfirmed", eventTimestamp: "2026-12-28T23:30:00Z" },
      { id: "rollout", classification: "resetPropagating", eventTimestamp: "2026-12-28T23:10:00Z" },
    ];
    expect(filterHistoryEvents(events, "all").map((e: any) => e.id)).toEqual([
      "newest",
      "confirmed",
      "rollout",
      "hint",
      "old-banked",
    ]);
    expect(filterHistoryEvents(events, "resets").map((e: any) => e.id)).toEqual(["confirmed", "rollout"]);
    expect(filterHistoryEvents(events, "announcements")).toHaveLength(1);
    expect(filterHistoryEvents(events, "hints")).toHaveLength(1);
    expect(filterHistoryEvents(events, "banked")).toHaveLength(1);
  });

  it("formats forecast confidence consistently with macOS ResetRelay", () => {
    expect(formatConfidenceLabel({ confidence: "low", scope: "global_or_new_banked" })).toBe("Low confidence");
    expect(formatConfidenceLabel({ confidence: "medium", scope: "global_only" })).toBe("Medium confidence");
    expect(formatConfidenceLabel({ confidence: "high", scope: "global_or_new_banked" })).toBe("High confidence");
    expect(formatConfidenceLabel({ confidence: null, scope: "global_or_new_banked" })).toBe("Global or banked");
    expect(formatConfidenceLabel({ confidence: null, scope: "global_only" })).toBe("Global only");
  });

  it("sanitizes external URLs and notification click targets against javascript:/data: XSS", () => {
    expect(safeExternalUrl("https://x.com/thsottiaux/status/123")).toBe("https://x.com/thsottiaux/status/123");
    expect(safeExternalUrl("javascript:alert(1)")).toBeNull();
    expect(safeExternalUrl("data:text/html,<script>alert(1)</script>")).toBeNull();

    expect(resolveNotificationClickTarget({ url: "/#alerts" })).toBe("/#alerts");
    expect(resolveNotificationClickTarget({ url: "https://codex-reset.com/" })).toBe("https://codex-reset.com/");
    expect(resolveNotificationClickTarget({ url: "javascript:alert(1)" })).toBe("/#overview");
  });

  it("enforces strict Service Worker public-data caching and sensitive endpoint exclusion", () => {
    expect(isCacheablePublicDataPath("/api/v1/snapshot", "GET", false)).toBe(true);
    expect(isCacheablePublicDataPath("/api/v1/events", "GET", false)).toBe(true);

    // Must NEVER cache auth, pairing, preferences, subscriptions, test pushes, mutations, or Authorization requests
    expect(isCacheablePublicDataPath("/api/v1/snapshot", "GET", true)).toBe(false);
    expect(isCacheablePublicDataPath("/api/v1/snapshot", "POST", false)).toBe(false);
    expect(isCacheablePublicDataPath("/api/v1/pair/claim", "POST", false)).toBe(false);
    expect(isCacheablePublicDataPath("/api/v1/pairing", "POST", false)).toBe(false);
    expect(isCacheablePublicDataPath("/api/v1/devices", "GET", false)).toBe(false);
    expect(isCacheablePublicDataPath("/api/v1/preferences", "GET", false)).toBe(false);
    expect(isCacheablePublicDataPath("/api/v1/subscriptions", "GET", false)).toBe(false);
    expect(isCacheablePublicDataPath("/api/v1/test-notification", "POST", false)).toBe(false);
  });

  it("detects iOS Home Screen installation requirement before Web Push", () => {
    const iosBrowser = detectInstallContext({
      userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)",
      standalone: false,
      hasPushManager: false,
      isSecure: true,
    });
    expect(iosBrowser.isIOS).toBe(true);
    expect(iosBrowser.needsIOSInstallFirst).toBe(true);
    expect(iosBrowser.pushSupported).toBe(false);

    const iosInstalled = detectInstallContext({
      userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)",
      standalone: true,
      hasPushManager: true,
      isSecure: true,
    });
    expect(iosInstalled.needsIOSInstallFirst).toBe(false);
    expect(iosInstalled.pushSupported).toBe(true);

    const android = detectInstallContext({
      userAgent: "Mozilla/5.0 (Linux; Android 15; Pixel 9)",
      standalone: false,
      hasPushManager: true,
      isSecure: true,
    });
    expect(android.isAndroid).toBe(true);
    expect(android.pushSupported).toBe(true);
  });

  it("ships valid manifest, icons, CSP-safe HTML (no inline scripts/handlers), and lightweight bundle", () => {
    const manifest = JSON.parse(fs.readFileSync(path.join(publicDir, "manifest.webmanifest"), "utf8"));
    expect(manifest.name).toBe("ResetRelay");
    expect(manifest.display).toBe("standalone");
    expect(manifest.icons.some((i: any) => i.purpose === "maskable")).toBe(true);
    for (const icon of manifest.icons) {
      expect(fs.existsSync(path.join(publicDir, icon.src.replace(/^\//, "")))).toBe(true);
    }

    const html = fs.readFileSync(path.join(publicDir, "index.html"), "utf8");
    expect(html).not.toMatch(/<script(?![^>]*src=)/i); // zero inline <script>
    expect(html).not.toMatch(/\son[a-z]+\s*=/i); // zero inline onclick/onload handlers
    expect(html).toContain("Data: codex-reset.com");
    expect(html).toContain("https://chatgpt.com/codex/settings/usage");
    expect(html).toContain("viewport-fit=cover");

    const css = fs.readFileSync(path.join(publicDir, "styles.css"), "utf8");
    expect(css).toContain("[hidden]");
    expect(css).toContain("prefers-color-scheme: dark");

    const sw = fs.readFileSync(path.join(publicDir, "sw.js"), "utf8");
    expect(sw).toContain("isSensitiveApiPath");
    expect(sw).toContain("notificationclick");
    expect(sw).toContain("push");
    expect(sw).not.toContain("OWNER_TOKEN");

    // Ensure zero admin secrets or raw upstream fetches in frontend JS
    const appJs = fs.readFileSync(path.join(publicDir, "app.js"), "utf8");
    expect(appJs).not.toContain("api/forecast");
    expect(appJs).not.toContain("tibosay.com/api");
    expect(appJs).not.toContain("OWNER_TOKEN");
    expect(ALL_CATEGORIES).toHaveLength(6);

    // Total code payload (HTML + CSS + JS + SW + manifest) stays ultra-light (< 90 KB raw, ~21 KB gzip)
    const codeBytes = ["index.html", "styles.css", "app.js", "helpers.js", "sw.js", "manifest.webmanifest"]
      .reduce((acc, f) => acc + fs.statSync(path.join(publicDir, f)).size, 0);
    expect(codeBytes).toBeLessThan(90_000);
  });

  it("wires Deploy to Cloudflare defaults, collapsed diagnostics, and safe #pair= hash intake", () => {
    const pkg = JSON.parse(fs.readFileSync(path.resolve(publicDir, "../package.json"), "utf8"));
    expect(pkg.scripts.deploy).toContain("wrangler d1 migrations apply DB --remote");
    expect(pkg.scripts.deploy).toContain("wrangler deploy");
    expect(pkg.cloudflare?.bindings?.OWNER_TOKEN?.description).toContain("ResetRelay Mac");

    // Cloudflare Deploy button prompts every key in .env.example as required — ONLY OWNER_TOKEN may appear.
    const envExample = fs.readFileSync(path.resolve(publicDir, "../.env.example"), "utf8");
    const declaredKeys = envExample
      .split(/\r?\n/)
      .map((line) => line.trim())
      .filter((line) => line.length > 0 && !line.startsWith("#"))
      .map((line) => line.split("=")[0]);
    expect(declaredKeys).toEqual(["OWNER_TOKEN"]);

    const html = fs.readFileSync(path.join(publicDir, "index.html"), "utf8");
    expect(html).toContain("Diagnostics &amp; technical details");
    expect(html).toContain("<details>");

    const appJs = fs.readFileSync(path.join(publicDir, "app.js"), "utf8");
    expect(appJs).toContain("intakePairingFragment");
    expect(appJs).toContain('history.replaceState(null, "", "#alerts")');
    expect(appJs).toContain("not yet consumed");
    expect(appJs).toContain("state.pendingPairCode = null");
    expect(appJs).toContain("Copy Pairing Code");
    expect(appJs).not.toMatch(/\bonclick\s*:/);
    // Must not auto-invoke pairWithCode inside intakePairingFragment
    const intakeSlice = appJs.slice(appJs.indexOf("function intakePairingFragment"));
    expect(intakeSlice.slice(0, intakeSlice.indexOf("// --- Boot ---"))).not.toContain("pairWithCode(");
  });
});
