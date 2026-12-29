import {
  ALL_CATEGORIES,
  badgeForEvent,
  detectInstallContext,
  filterHistoryEvents,
  formatConfidenceLabel,
  formatResetTimestamp,
  formatStatusPresentation,
  relativeTime,
  safeExternalUrl,
  signalRelativeTime,
  urlBase64ToUint8Array,
} from "./helpers.js";

const STORAGE_AUTH_KEY = "resetrelay.auth.v1";
const STORAGE_SNAPSHOT_KEY = "resetrelay.snapshot.v1";
const STORAGE_ETAG_KEY = "resetrelay.snapshotEtag.v1";
const STORAGE_HISTORY_KEY = "resetrelay.events.v1";

const POLL_INTERVAL_MS = 90_000;
const COUNTDOWN_TICK_MS = 60_000;
const HISTORY_PAGE_SIZE = 25;

const state = {
  tab: "overview",
  snapshot: readJsonStorage(STORAGE_SNAPSHOT_KEY),
  snapshotEtag: readTextStorage(STORAGE_ETAG_KEY),
  health: null,
  capabilities: null,
  events: readJsonStorage(STORAGE_HISTORY_KEY) || [],
  historyOffset: 0,
  historyHasMore: true,
  historyFilter: "all",
  historyLoaded: false,
  historyError: null,
  offline: !navigator.onLine,
  usingCached: false,
  auth: readJsonStorage(STORAGE_AUTH_KEY), // { token, role, label, deviceId? }
  prefs: null,
  callerSubs: [],
  pendingPairCode: null,
  swReg: null,
  pollTimer: null,
  countdownTimer: null,
  lastPollMs: 0,
};

function readTextStorage(key) {
  try { return localStorage.getItem(key); } catch { return null; }
}
function writeTextStorage(key, val) {
  try {
    if (val === null || val === undefined) localStorage.removeItem(key);
    else localStorage.setItem(key, val);
  } catch { /* ignore quota / private mode */ }
}
function readJsonStorage(key) {
  const raw = readTextStorage(key);
  if (!raw) return null;
  try { return JSON.parse(raw); } catch { return null; }
}
function writeJsonStorage(key, val) {
  try {
    if (val === null || val === undefined) localStorage.removeItem(key);
    else localStorage.setItem(key, JSON.stringify(val));
  } catch { /* ignore */ }
}

function el(tag, props = {}, children = []) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (v === null || v === undefined || v === false) continue;
    if (k === "className") node.className = v;
    else if (k === "textContent") node.textContent = v;
    else if (k === "dataset") Object.assign(node.dataset, v);
    else if (k === "checked" || k === "disabled") node[k] = Boolean(v);
    else if (k === "onClick" && typeof v === "function") node.addEventListener("click", v);
    else node.setAttribute(k, String(v));
  }
  for (const c of Array.isArray(children) ? children : [children]) {
    if (c === null || c === undefined || c === false) continue;
    node.appendChild(typeof c === "string" ? document.createTextNode(c) : c);
  }
  return node;
}

function makeExtLink(text, url) {
  const safe = safeExternalUrl(url);
  if (!safe) return null;
  return el("a", {
    className: "ext-link",
    href: safe,
    target: "_blank",
    rel: "noopener noreferrer",
    textContent: `${text} ↗`,
  });
}

function renderRadarSvg(resetState) {
  const colorMap = {
    idle: "var(--state-idle)",
    highLikelihood: "var(--state-high)",
    officialHint: "var(--state-hint)",
    announced: "var(--state-announced)",
    rollingOut: "var(--state-rolling)",
    confirmed: "var(--state-confirmed)",
    bankedAvailable: "var(--state-banked)",
    stale: "var(--state-stale)",
  };
  const stroke = colorMap[resetState] || "var(--state-idle)";
  const svgNS = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(svgNS, "svg");
  svg.setAttribute("viewBox", "0 0 28 28");
  svg.setAttribute("width", "30");
  svg.setAttribute("height", "30");

  const ring = document.createElementNS(svgNS, "circle");
  ring.setAttribute("cx", "14");
  ring.setAttribute("cy", "14");
  ring.setAttribute("r", "11");
  ring.setAttribute("fill", "none");
  ring.setAttribute("stroke", stroke);
  ring.setAttribute("stroke-width", "2");
  ring.setAttribute("opacity", resetState === "stale" ? "0.4" : "0.9");
  svg.appendChild(ring);

  const arc = document.createElementNS(svgNS, "path");
  arc.setAttribute("d", "M 19.6 14 A 5.6 5.6 0 1 0 14 19.6");
  arc.setAttribute("fill", "none");
  arc.setAttribute("stroke", stroke);
  arc.setAttribute("stroke-width", "1.8");
  arc.setAttribute("stroke-linecap", "round");
  svg.appendChild(arc);

  if (resetState === "announced" || resetState === "rollingOut" || resetState === "highLikelihood") {
    const sweep = document.createElementNS(svgNS, "line");
    sweep.setAttribute("x1", "14");
    sweep.setAttribute("y1", "14");
    sweep.setAttribute("x2", "21");
    sweep.setAttribute("y2", "7");
    sweep.setAttribute("stroke", stroke);
    sweep.setAttribute("stroke-width", "2");
    sweep.setAttribute("stroke-linecap", "round");
    svg.appendChild(sweep);
  }

  const dot = document.createElementNS(svgNS, "circle");
  dot.setAttribute("cx", "14");
  dot.setAttribute("cy", "14");
  dot.setAttribute("r", "2.4");
  dot.setAttribute("fill", stroke);
  svg.appendChild(dot);

  return svg;
}

// --- Rendering ---

function renderBanner() {
  const banner = document.getElementById("globalBanner");
  if (state.offline) {
    banner.hidden = false;
    banner.className = "banner";
    banner.textContent = state.snapshot?.generatedAt
      ? `Offline — showing cached data from ${formatResetTimestamp(state.snapshot.generatedAt)}. Status may be outdated.`
      : "Offline — unable to reach your relay.";
    return;
  }
  if (state.snapshot?.stale) {
    banner.hidden = false;
    banner.className = "banner";
    banner.textContent = "Relay data is stale. Check provider health below.";
    return;
  }
  banner.hidden = true;
}

function renderOverview() {
  renderBanner();
  const snap = state.snapshot;
  const nowMs = Date.now();

  const glyphBox = document.getElementById("radarGlyph");
  const headlineEl = document.getElementById("statusHeadline");
  const subEl = document.getElementById("statusSub");
  const badgeEl = document.getElementById("statusBadge");
  const disBox = document.getElementById("disagreementsBox");

  if (!snap) {
    glyphBox.replaceChildren(renderRadarSvg("stale"));
    headlineEl.textContent = state.offline ? "Offline" : "Waiting for first snapshot";
    subEl.textContent = state.offline
      ? "No cached snapshot yet."
      : "Your relay needs ~1 minute after deployment to collect its first baseline.";
    badgeEl.hidden = true;
    disBox.hidden = true;
    document.getElementById("forecastBody").replaceChildren(el("p", { className: "muted", textContent: "Forecast unavailable." }));
    document.getElementById("signalCard").hidden = true;
    document.getElementById("lastResetCard").hidden = true;
    renderRelayFooter();
    return;
  }

  const pres = formatStatusPresentation(snap, nowMs);
  glyphBox.replaceChildren(renderRadarSvg(snap.state));
  headlineEl.textContent = pres.headline;
  subEl.textContent = pres.subtitle;
  if (pres.badge) {
    badgeEl.hidden = false;
    badgeEl.textContent = pres.badge;
    badgeEl.className = `badge badge--${pres.tone}`;
  } else {
    badgeEl.hidden = true;
  }

  if (Array.isArray(snap.disagreements) && snap.disagreements.length > 0) {
    disBox.hidden = false;
    disBox.replaceChildren(
      ...snap.disagreements.slice(0, 2).map((d) =>
        el("div", { className: "banner", textContent: d })
      )
    );
  } else {
    disBox.hidden = true;
  }

  // Forecast
  const fBody = document.getElementById("forecastBody");
  const primary = snap.primaryForecast;
  if (primary && typeof primary.probability24h === "number") {
    const p24 = Math.round(primary.probability24h * 100);
    const p48 = typeof primary.probability48h === "number" ? Math.round(primary.probability48h * 100) : null;
    const sec = Array.isArray(snap.secondaryForecasts) ? snap.secondaryForecasts[0] : null;
    const sec24 = sec && typeof sec.probability24h === "number" ? Math.round(sec.probability24h * 100) : null;
    const threshold = state.prefs?.highLikelihoodThresholdPercent ?? 80;

    const detailsChildren = [
      el("span", {
        textContent: `Scope: ${primary.scope === "global_or_new_banked" ? "Global or new banked reset" : "Global only (fallback)"}`,
      }),
    ];
    if (snap.globalOnlyForecast && typeof snap.globalOnlyForecast.probability24h === "number" && primary.scope === "global_or_new_banked") {
      const g24 = Math.round(snap.globalOnlyForecast.probability24h * 100);
      const g48 = typeof snap.globalOnlyForecast.probability48h === "number"
        ? ` / ${Math.round(snap.globalOnlyForecast.probability48h * 100)}% (48h)`
        : "";
      const gConf = snap.globalOnlyForecast.confidence ? ` · ${snap.globalOnlyForecast.confidence}` : "";
      detailsChildren.push(el("span", { textContent: `Global-only model: ${g24}% (24h)${g48}${gConf}` }));
    }
    if (primary.timeWindowLabel) {
      detailsChildren.push(el("span", { textContent: `Historical peak: ${primary.timeWindowLabel}` }));
    }
    if (sec24 !== null) {
      const sec6 = typeof sec.probability6h === "number" ? ` / ${Math.round(sec.probability6h * 100)}% (6h)` : "";
      detailsChildren.push(el("span", { textContent: `TiboSay independent estimate: ${sec24}% (24h)${sec6}` }));
    }
    detailsChildren.push(
      el("span", { textContent: "Statistical model estimates are not guaranteed schedules or accuracy rates." }),
      el("div", { style: "display:flex;gap:12px;margin-top:4px" }, [
        makeExtLink("Data: codex-reset.com", "https://codex-reset.com/"),
        makeExtLink("tibosay.com", "https://tibosay.com/"),
      ])
    );

    const metaRowChildren = [
      el("span", { textContent: formatConfidenceLabel(primary) }),
    ];
    if (sec24 !== null) {
      metaRowChildren.push(el("span", { textContent: `TiboSay · ${sec24}%` }));
    }

    fBody.replaceChildren(
      el("div", { className: "forecast-main" }, [
        el("div", { className: "forecast-primary" }, [
          el("span", { className: "forecast-pct", textContent: `${p24}%` }),
          el("span", { className: "forecast-window", textContent: "within 24h" }),
        ]),
        p48 !== null ? el("span", { className: "forecast-48", textContent: `${p48}% · 48h` }) : null,
      ]),
      el("div", { className: "progress-track", role: "progressbar", "aria-valuenow": String(p24), "aria-valuemin": "0", "aria-valuemax": "100" }, [
        el("div", {
          className: p24 >= threshold ? "progress-fill progress-fill--high" : "progress-fill",
          style: `width:${Math.max(0, Math.min(100, p24))}%`,
        }),
      ]),
      el("div", { className: "meta-row" }, metaRowChildren),
      el("details", {}, [
        el("summary", { textContent: "Forecast details & attribution" }),
        el("div", { className: "detail-body" }, detailsChildren),
      ])
    );
  } else {
    fBody.replaceChildren(el("p", { className: "muted", textContent: "Forecast unavailable." }));
  }

  // Latest Tibo signal
  const sigCard = document.getElementById("signalCard");
  const sig = snap.latestSignal;
  if (sig && sig.summary) {
    sigCard.hidden = false;
    const badge = badgeForEvent(sig, snap.lastConfirmedReset?.eventTimestamp, nowMs);
    sigCard.replaceChildren(
      el("div", { className: "section-head" }, [
        el("h2", { className: "section-label", textContent: "Latest Tibo Signal" }),
        el("span", { className: `badge badge--${badge.tone}`, textContent: badge.label }),
      ]),
      el("p", { className: "signal-text", textContent: sig.summary }),
      el("div", { className: "meta-row" }, [
        el("span", { textContent: `${sig.author || "@thsottiaux"} · ${signalRelativeTime(sig.eventTimestamp, nowMs)}` }),
        makeExtLink("View post", sig.sourceUrl),
      ])
    );
  } else {
    sigCard.hidden = true;
  }

  // Last reported reset
  const lastCard = document.getElementById("lastResetCard");
  const last = snap.lastConfirmedReset;
  if (last) {
    lastCard.hidden = false;
    const isBanked = last.resetType === "banked";
    const corrob = Array.isArray(last.corroboratingProviders) && last.corroboratingProviders.length > 0
      ? `Reported by ${last.corroboratingProviders.join(", ")}`
      : `Source: ${last.provider}`;
    lastCard.replaceChildren(
      el("div", { className: "section-head" }, [
        el("h2", { className: "section-label", textContent: "Last Reported Reset" }),
        makeExtLink("Source", last.sourceUrl),
      ]),
      el("div", { style: "display:flex;align-items:baseline;gap:8px;flex-wrap:wrap" }, [
        el("span", { className: "reset-rel", textContent: relativeTime(last.eventTimestamp, nowMs) }),
        el("span", {
          className: isBanked ? "badge badge--orange" : "muted",
          textContent: isBanked ? "Banked reset" : "Regular reset",
        }),
      ]),
      el("span", { className: "reset-exact", textContent: formatResetTimestamp(last.eventTimestamp, nowMs) }),
      el("details", {}, [
        el("summary", { textContent: "Source details" }),
        el("div", { className: "detail-body" }, [
          el("span", { textContent: corrob }),
          el("span", { textContent: "Public tracker report — personal account quota is not verified." }),
        ]),
      ])
    );
  } else {
    lastCard.hidden = true;
  }

  renderRelayFooter();
  scheduleCountdownTickIfNeeded();
}

function renderRelayFooter() {
  const dot = document.getElementById("relayDot");
  const text = document.getElementById("relayStatusText");
  const diag = document.getElementById("sourceDiagnosticsBody");

  const snap = state.snapshot;
  if (state.offline) {
    dot.className = "health-dot health-dot--warn";
    text.textContent = snap?.generatedAt
      ? `Cached · ${relativeTime(snap.generatedAt)}`
      : "Offline";
  } else if (snap?.stale) {
    dot.className = "health-dot health-dot--err";
    text.textContent = snap.generatedAt ? `Stale · ${relativeTime(snap.generatedAt)}` : "Data stale";
  } else if (snap?.generatedAt) {
    dot.className = "health-dot health-dot--ok";
    text.textContent = `Updated ${relativeTime(snap.generatedAt)}`;
  } else {
    dot.className = "health-dot";
    text.textContent = "Waiting for relay…";
  }

  const sources = state.health?.sources || snap?.sources || [];
  if (sources.length === 0) {
    diag.replaceChildren(el("span", { textContent: "No provider checks recorded yet." }));
    return;
  }
  diag.replaceChildren(
    ...sources.map((s) => {
      const ok = s.fresh ?? (s.schemaValid && !s.providerReportedStale && (s.consecutiveFailures ?? 0) === 0);
      const label = s.lastSuccessAt
        ? `${ok ? "Fresh" : "Stale"} · ${relativeTime(s.lastSuccessAt)}`
        : "Pending";
      return el("div", { className: "source-row" }, [
        el("span", { textContent: s.provider }),
        el("span", { style: ok ? "color:var(--state-confirmed)" : "color:var(--state-banked)", textContent: label }),
      ]);
    })
  );
}

function renderHistory() {
  const body = document.getElementById("historyBody");
  const moreBtn = document.getElementById("historyLoadMore");

  document.querySelectorAll(".chip[data-filter]").forEach((btn) => {
    btn.setAttribute("aria-pressed", String(btn.dataset.filter === state.historyFilter));
  });

  if (!state.historyLoaded && state.events.length === 0 && !state.historyError) {
    body.replaceChildren(el("p", { className: "muted", textContent: "Loading reset history…" }));
    moreBtn.hidden = true;
    return;
  }

  if (state.historyError && state.events.length === 0) {
    body.replaceChildren(el("p", { className: "muted", textContent: `Unable to load history: ${state.historyError}` }));
    moreBtn.hidden = true;
    return;
  }

  const filtered = filterHistoryEvents(state.events, state.historyFilter);
  if (filtered.length === 0) {
    body.replaceChildren(el("p", { className: "muted", textContent: "No matching events recorded yet." }));
    moreBtn.hidden = !state.historyHasMore;
    return;
  }

  const lastIso = state.snapshot?.lastConfirmedReset?.eventTimestamp ?? null;
  const nowMs = Date.now();
  const children = filtered.map((ev) => {
    const b = badgeForEvent(ev, lastIso, nowMs);
    return el("article", { className: "history-item" }, [
      el("div", { className: "section-head" }, [
        el("span", { className: `badge badge--${b.tone}`, textContent: b.label }),
        el("span", { className: "muted", textContent: formatResetTimestamp(ev.eventTimestamp, nowMs) }),
      ]),
      el("p", { className: "signal-text", textContent: ev.summary || "Reset event" }),
      el("div", { className: "meta-row" }, [
        el("span", {
          textContent: Array.isArray(ev.corroboratingProviders) && ev.corroboratingProviders.length > 0
            ? ev.corroboratingProviders.join(", ")
            : ev.provider,
        }),
        makeExtLink("Source", ev.sourceUrl),
      ]),
    ]);
  });

  if (state.offline && state.events.length > 0) {
    children.unshift(el("p", { className: "muted", style: "margin-bottom:6px", textContent: "Offline — showing cached history." }));
  }

  body.replaceChildren(...children);
  moreBtn.hidden = !state.historyHasMore || state.offline;
}

function renderAlerts() {
  const ctx = detectInstallContext({
    userAgent: navigator.userAgent,
    standalone: window.matchMedia?.("(display-mode: standalone)").matches || Boolean(navigator.standalone),
    hasPushManager: "serviceWorker" in navigator && "PushManager" in window && "Notification" in window,
    isSecure: window.isSecureContext,
  });

  // Platform-specific Home Screen installation guidance (iOS requires install before Web Push!)
  const installCard = document.getElementById("installCard");
  if (ctx.needsIOSInstallFirst) {
    installCard.hidden = false;
    const iosNodes = [
      el("h2", { className: "section-label", textContent: "Install on iPhone / iPad" }),
      el("p", {
        className: "muted",
        textContent: "On iOS, Web Push notifications require installing ResetRelay to your Home Screen first. Tap Share, then “Add to Home Screen”, and open ResetRelay from the Home Screen icon before redeeming your pairing code so it is not used up in Safari.",
      }),
    ];
    if (state.pendingPairCode) {
      const code = state.pendingPairCode;
      iosNodes.push(
        el("p", {
          className: "muted",
          textContent: `Pairing code ready (not yet used): ${code}`,
        }),
        el("div", { className: "btn-row" }, [
          el("button", {
            className: "btn btn--primary",
            type: "button",
            textContent: "Copy Pairing Code",
            onClick: () => {
              navigator.clipboard?.writeText(code).catch(() => {});
              const msg = document.getElementById("connMsg");
              if (msg) msg.textContent = "Code copied — open ResetRelay from your Home Screen and paste it below.";
            },
          }),
        ])
      );
    }
    installCard.replaceChildren(...iosNodes);
  } else if (!ctx.standalone && ctx.isAndroid) {
    installCard.hidden = false;
    installCard.replaceChildren(
      el("h2", { className: "section-label", textContent: "Install App" }),
      el("p", {
        className: "muted",
        textContent: "You can install ResetRelay from your browser menu (“Install app” or “Add to Home screen”) for quick standalone access.",
      })
    );
  } else {
    installCard.hidden = true;
  }

  // Connection state
  const isAuthed = Boolean(state.auth?.token);
  const connBadge = document.getElementById("connBadge");
  document.getElementById("connDisconnected").hidden = isAuthed;
  document.getElementById("connConnected").hidden = !isAuthed;
  if (isAuthed) {
    connBadge.textContent = state.auth.role === "owner" ? "Owner" : "Paired";
    connBadge.className = "badge badge--green";
    document.getElementById("connRole").textContent = state.auth.role === "owner" ? "Owner token" : "Paired device (scoped)";
    document.getElementById("connLabel").textContent = state.auth.label || state.auth.deviceId || "This browser";
  } else {
    connBadge.textContent = "Not paired";
    connBadge.className = "badge";
  }

  // Push status
  const perm = "Notification" in window ? Notification.permission : "unsupported";
  document.getElementById("permStatus").textContent =
    perm === "granted" ? "Allowed" : perm === "denied" ? "Denied (enable in browser settings)" : perm === "default" ? "Not requested" : "Unsupported";
  document.getElementById("pushSupportStatus").textContent = ctx.pushSupported ? "Supported" : ctx.needsIOSInstallFirst ? "Requires Home Screen install" : "Unavailable";
  document.getElementById("relayPushStatus").textContent = state.capabilities
    ? state.capabilities.webPushEnabled ? "Configured" : "Not configured on relay"
    : "Unknown";

  const isSubscribed = state.callerSubs.length > 0;
  const subBadge = document.getElementById("subStatusBadge");
  subBadge.textContent = isSubscribed ? "Active" : "Off";
  subBadge.className = isSubscribed ? "badge badge--green" : "badge";

  const enableBtn = document.getElementById("enablePushBtn");
  const disableBtn = document.getElementById("disablePushBtn");
  const testBtn = document.getElementById("testPushBtn");
  const canEnablePush = isAuthed && ctx.pushSupported && !ctx.needsIOSInstallFirst && Boolean(state.capabilities?.webPushEnabled);
  enableBtn.disabled = !canEnablePush || perm === "denied";
  enableBtn.hidden = isSubscribed;
  disableBtn.hidden = !isSubscribed || !isAuthed;
  testBtn.disabled = !isAuthed;

  // Categories & threshold
  const catContainer = document.getElementById("categoriesList");
  const activeCats = new Set(
    (state.callerSubs[0]?.categories) || (state.prefs?.enabledCategories) || ALL_CATEGORIES.map((c) => c.id)
  );
  const canEditCats = isAuthed;
  catContainer.replaceChildren(
    ...ALL_CATEGORIES.map((c) => {
      const input = el("input", {
        type: "checkbox",
        id: `cat-${c.id}`,
        checked: activeCats.has(c.id) ? "checked" : false,
        disabled: !canEditCats,
        dataset: { category: c.id },
      });
      return el("label", { className: "toggle-row", for: `cat-${c.id}` }, [
        el("span", { textContent: c.label }),
        input,
      ]);
    })
  );

  const slider = document.getElementById("thresholdSlider");
  const valEl = document.getElementById("thresholdValue");
  const thresh = state.prefs?.highLikelihoodThresholdPercent ?? 80;
  slider.value = String(thresh);
  valEl.textContent = `${thresh}%`;
  const isOwner = state.auth?.role === "owner";
  slider.disabled = !isOwner;
  document.getElementById("thresholdHint").textContent = isOwner
    ? "Applies to the relay's primary 24h forecast."
    : "Global threshold requires owner token; device category preferences can be saved below.";
  document.getElementById("savePrefsBtn").disabled = !isAuthed;
}

function capitalize(s) {
  return s ? s.charAt(0).toUpperCase() + s.slice(1) : "";
}

// --- Data Fetching ---

async function apiFetch(path, options = {}) {
  const headers = new Headers(options.headers || {});
  if (state.auth?.token && options.auth !== false) {
    headers.set("Authorization", `Bearer ${state.auth.token}`);
  }
  const resp = await fetch(path, { ...options, headers });
  if (resp.status === 401 && options.auth !== false && state.auth?.token) {
    clearAuth("Session expired or device was revoked. Please pair again.");
  }
  return resp;
}

async function refreshOverview({ force = false } = {}) {
  try {
    const headers = {};
    if (!force && state.snapshotEtag) {
      headers["If-None-Match"] = state.snapshotEtag;
    }
    const [snapRes, healthRes, capRes] = await Promise.all([
      fetch("/api/v1/snapshot", { headers }),
      fetch("/api/v1/health").catch(() => null),
      state.capabilities && !force ? Promise.resolve(null) : fetch("/api/v1/capabilities").catch(() => null),
    ]);

    state.offline = false;
    state.lastPollMs = Date.now();

    if (snapRes.status === 200) {
      const fromCache = snapRes.headers.get("x-resetrelay-cached") === "1";
      state.snapshot = await snapRes.json();
      if (!fromCache) {
        state.snapshotEtag = snapRes.headers.get("etag");
        writeJsonStorage(STORAGE_SNAPSHOT_KEY, state.snapshot);
        writeTextStorage(STORAGE_ETAG_KEY, state.snapshotEtag);
      }
      state.offline = fromCache;
      state.usingCached = fromCache;
    } else if (snapRes.status === 304) {
      state.usingCached = false;
    } else if (snapRes.status === 503) {
      state.snapshot = null;
    }

    if (healthRes && healthRes.ok) {
      state.health = await healthRes.json();
    }
    if (capRes && capRes.ok) {
      state.capabilities = await capRes.json();
    }
  } catch {
    state.offline = true;
    state.usingCached = Boolean(state.snapshot);
  }
  renderOverview();
  if (state.tab === "alerts") renderAlerts();
}

async function refreshHistory({ append = false } = {}) {
  const offset = append ? state.historyOffset : 0;
  try {
    const resp = await fetch(`/api/v1/events?limit=${HISTORY_PAGE_SIZE}&offset=${offset}`);
    if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
    const data = await resp.json();
    const list = Array.isArray(data.events) ? data.events : [];
    state.offline = false;
    state.historyError = null;
    state.historyLoaded = true;
    if (append) {
      const seen = new Set(state.events.map((e) => e.canonicalId));
      for (const ev of list) if (!seen.has(ev.canonicalId)) state.events.push(ev);
    } else {
      state.events = list;
      writeJsonStorage(STORAGE_HISTORY_KEY, list.slice(0, 30));
    }
    state.historyOffset = offset + list.length;
    state.historyHasMore = list.length >= HISTORY_PAGE_SIZE;
  } catch (err) {
    state.historyError = err instanceof Error ? err.message : "Network error";
    state.historyLoaded = true;
  }
  renderHistory();
}

async function refreshAuthData() {
  if (!state.auth?.token) {
    state.prefs = null;
    state.callerSubs = [];
    renderAlerts();
    return;
  }
  try {
    const [prefsRes, subsRes] = await Promise.all([
      apiFetch("/api/v1/preferences", { cache: "no-store" }),
      apiFetch("/api/v1/subscriptions", { cache: "no-store" }),
    ]);
    if (prefsRes.ok) state.prefs = await prefsRes.json();
    if (subsRes.ok) {
      const data = await subsRes.json();
      state.callerSubs = Array.isArray(data.subscriptions) ? data.subscriptions : [];
      if (data.role && state.auth) {
        state.auth.role = data.role;
        writeJsonStorage(STORAGE_AUTH_KEY, state.auth);
      }
    }
  } catch {
    // Keep existing UI state if temporarily offline
  }
  renderAlerts();
}

function clearAuth(msg = "") {
  state.auth = null;
  state.prefs = null;
  state.callerSubs = [];
  writeJsonStorage(STORAGE_AUTH_KEY, null);
  const connMsg = document.getElementById("connMsg");
  if (connMsg) connMsg.textContent = msg;
  renderAlerts();
}

// --- Alerts Actions ---

function selectedCategoriesFromUI() {
  return [...document.querySelectorAll('#categoriesList input[type="checkbox"]:checked')].map((n) => n.dataset.category);
}

async function pairWithCode() {
  const input = document.getElementById("pairingCodeInput");
  const msg = document.getElementById("connMsg");
  const code = input.value.trim();
  if (code.length < 16) {
    msg.textContent = "Enter a valid pairing code.";
    return;
  }
  msg.textContent = "Pairing…";
  try {
    const resp = await fetch("/api/v1/pair/claim", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ pairingToken: code }),
    });
    const data = await resp.json().catch(() => ({}));
    if (!resp.ok) {
      msg.textContent = data.error || `Pairing failed (HTTP ${resp.status}).`;
      return;
    }
    state.auth = { token: data.deviceToken, role: "device", deviceId: data.deviceId, label: data.label };
    state.pendingPairCode = null;
    writeJsonStorage(STORAGE_AUTH_KEY, state.auth);
    input.value = "";
    msg.textContent = "";
    await refreshAuthData();
  } catch {
    msg.textContent = "Network error while pairing.";
  }
}

async function connectWithOwnerToken() {
  const input = document.getElementById("pairingCodeInput");
  const msg = document.getElementById("connMsg");
  const token = input.value.trim();
  if (token.length < 16) {
    msg.textContent = "Enter a valid owner token (16+ chars).";
    return;
  }
  msg.textContent = "Verifying…";
  try {
    const resp = await fetch("/api/v1/devices", {
      headers: { Authorization: `Bearer ${token}` },
      cache: "no-store",
    });
    if (!resp.ok) {
      msg.textContent = "Owner token rejected by relay.";
      return;
    }
    state.auth = { token, role: "owner", label: "Owner browser" };
    writeJsonStorage(STORAGE_AUTH_KEY, state.auth);
    input.value = "";
    msg.textContent = "";
    await refreshAuthData();
  } catch {
    msg.textContent = "Network error verifying owner token.";
  }
}

async function enableWebPush() {
  const msg = document.getElementById("alertsMsg");
  if (!state.capabilities?.vapidPublicKey) {
    msg.textContent = "Relay does not have VAPID Web Push keys configured.";
    return;
  }
  try {
    const reg = state.swReg || (await navigator.serviceWorker.ready);
    const perm = await Notification.requestPermission();
    if (perm !== "granted") {
      msg.textContent = perm === "denied" ? "Permission denied in browser settings." : "Permission request dismissed.";
      renderAlerts();
      return;
    }
    const existing = await reg.pushManager.getSubscription();
    const sub = existing || (await reg.pushManager.subscribe({
      userVisibleOnly: true,
      applicationServerKey: urlBase64ToUint8Array(state.capabilities.vapidPublicKey),
    }));
    const json = sub.toJSON();
    const resp = await apiFetch("/api/v1/subscriptions", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        endpoint: json.endpoint,
        p256dh: json.keys?.p256dh,
        auth: json.keys?.auth,
        categories: selectedCategoriesFromUI(),
      }),
    });
    if (!resp.ok) {
      const err = await resp.json().catch(() => ({}));
      msg.textContent = err.error || `Subscription failed (HTTP ${resp.status}).`;
      return;
    }
    msg.textContent = "Subscribed to Web Push alerts on this device.";
    await refreshAuthData();
  } catch (err) {
    msg.textContent = err instanceof Error ? `Failed: ${err.message}` : "Failed to enable Web Push.";
  }
}

async function disableWebPush() {
  const msg = document.getElementById("alertsMsg");
  try {
    const subId = state.callerSubs[0]?.id;
    if (subId) {
      await apiFetch(`/api/v1/subscriptions/${encodeURIComponent(subId)}`, { method: "DELETE" });
    }
    if (state.swReg) {
      const sub = await state.swReg.pushManager.getSubscription();
      if (sub) await sub.unsubscribe();
    }
    msg.textContent = "Unsubscribed from Web Push alerts.";
    await refreshAuthData();
  } catch {
    msg.textContent = "Failed to unsubscribe cleanly.";
  }
}

async function sendTestPush() {
  const msg = document.getElementById("alertsMsg");
  msg.textContent = "Sending test…";
  try {
    const resp = await apiFetch("/api/v1/test-notification", { method: "POST" });
    const data = await resp.json().catch(() => ({}));
    if (!resp.ok) {
      msg.textContent = data.error || `Test failed (HTTP ${resp.status}).`;
      return;
    }
    if (data.webPushSent > 0 || data.ntfySent) {
      msg.textContent = `Accepted by push service (Web Push: ${data.webPushSent}${data.ntfySent ? ", ntfy: sent" : ""}). Confirm visible delivery on your device.`;
    } else {
      msg.textContent = "Relay accepted request, but 0 active destinations matched. Enable Push Alerts first.";
    }
    if (data.expiredRemoved > 0) await refreshAuthData();
  } catch {
    msg.textContent = "Network error sending test notification.";
  }
}

async function savePreferences() {
  const msg = document.getElementById("prefsMsg");
  const categories = selectedCategoriesFromUI();
  msg.textContent = "Saving…";
  try {
    if (state.callerSubs.length > 0 && state.swReg) {
      const sub = await state.swReg.pushManager.getSubscription();
      if (sub) {
        const json = sub.toJSON();
        await apiFetch("/api/v1/subscriptions", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ endpoint: json.endpoint, p256dh: json.keys?.p256dh, auth: json.keys?.auth, categories }),
        });
      }
    }
    if (state.auth?.role === "owner") {
      const threshold = Number(document.getElementById("thresholdSlider").value);
      const resp = await apiFetch("/api/v1/preferences", {
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ highLikelihoodThresholdPercent: threshold, enabledCategories: categories }),
      });
      if (!resp.ok) {
        msg.textContent = `Save failed (HTTP ${resp.status}).`;
        return;
      }
      state.prefs = await resp.json();
    }
    msg.textContent = "Preferences saved.";
    await refreshAuthData();
  } catch {
    msg.textContent = "Network error saving preferences.";
  }
}

// --- Navigation & Lifecycle ---

function switchTab(tab, updateHash = true) {
  const valid = ["overview", "history", "alerts"];
  const next = valid.includes(tab) ? tab : "overview";
  state.tab = next;
  for (const t of valid) {
    document.getElementById(`view-${t}`).hidden = t !== next;
    document.getElementById(`tab-${t}`).setAttribute("aria-selected", String(t === next));
  }
  if (updateHash && location.hash !== `#${next}`) {
    history.replaceState(null, "", `#${next}`);
  }
  if (next === "history" && !state.historyLoaded) refreshHistory();
  if (next === "alerts") {
    renderAlerts();
    if (state.auth?.token) refreshAuthData();
  }
}

function scheduleCountdownTickIfNeeded() {
  if (state.countdownTimer) {
    clearInterval(state.countdownTimer);
    state.countdownTimer = null;
  }
  const active = state.snapshot?.activeEvent;
  if (document.hidden || state.snapshot?.state !== "announced" || active?.timingPrecision !== "exactTime" || !active?.scheduledTime) {
    return;
  }
  state.countdownTimer = setInterval(() => {
    if (!document.hidden && state.tab === "overview") renderOverview();
  }, COUNTDOWN_TICK_MS);
}

function startPolling() {
  stopPolling();
  if (document.hidden) return;
  state.pollTimer = setInterval(() => {
    if (!document.hidden) refreshOverview();
  }, POLL_INTERVAL_MS);
}

function stopPolling() {
  if (state.pollTimer) {
    clearInterval(state.pollTimer);
    state.pollTimer = null;
  }
  if (state.countdownTimer) {
    clearInterval(state.countdownTimer);
    state.countdownTimer = null;
  }
}

function registerServiceWorker() {
  if (!("serviceWorker" in navigator)) return;
  navigator.serviceWorker
    .register("/sw.js", { scope: "/" })
    .then((reg) => {
      state.swReg = reg;
    })
    .catch(() => {
      // Non-fatal in unsupported contexts
    });
}

function bindEvents() {
  document.querySelectorAll(".tab-btn[data-tab]").forEach((btn) => {
    btn.addEventListener("click", () => switchTab(btn.dataset.tab));
  });

  // Keyboard arrow navigation for tablist
  const tabBtns = [...document.querySelectorAll(".tab-btn[data-tab]")];
  tabBtns.forEach((btn, idx) => {
    btn.addEventListener("keydown", (e) => {
      if (e.key === "ArrowRight") {
        const next = tabBtns[(idx + 1) % tabBtns.length];
        next.focus();
        switchTab(next.dataset.tab);
      } else if (e.key === "ArrowLeft") {
        const prev = tabBtns[(idx - 1 + tabBtns.length) % tabBtns.length];
        prev.focus();
        switchTab(prev.dataset.tab);
      }
    });
  });

  document.getElementById("refreshBtn").addEventListener("click", () => {
    refreshOverview({ force: true });
    if (state.tab === "history") refreshHistory();
    if (state.tab === "alerts" && state.auth?.token) refreshAuthData();
  });

  document.querySelectorAll(".chip[data-filter]").forEach((chip) => {
    chip.addEventListener("click", () => {
      state.historyFilter = chip.dataset.filter;
      renderHistory();
    });
  });

  document.getElementById("historyLoadMore").addEventListener("click", () => refreshHistory({ append: true }));
  document.getElementById("pairBtn").addEventListener("click", pairWithCode);
  document.getElementById("ownerTokenBtn").addEventListener("click", connectWithOwnerToken);
  document.getElementById("disconnectBtn").addEventListener("click", () => clearAuth("Disconnected from this browser."));
  document.getElementById("enablePushBtn").addEventListener("click", enableWebPush);
  document.getElementById("disablePushBtn").addEventListener("click", disableWebPush);
  document.getElementById("testPushBtn").addEventListener("click", sendTestPush);
  document.getElementById("savePrefsBtn").addEventListener("click", savePreferences);
  document.getElementById("thresholdSlider").addEventListener("input", (e) => {
    document.getElementById("thresholdValue").textContent = `${e.target.value}%`;
  });

  window.addEventListener("hashchange", () => switchTab(location.hash.slice(1), false));
  window.addEventListener("online", () => {
    state.offline = false;
    refreshOverview({ force: true });
    if (state.tab === "history") refreshHistory();
  });
  window.addEventListener("offline", () => {
    state.offline = true;
    renderOverview();
    if (state.tab === "history") renderHistory();
  });
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) {
      stopPolling();
    } else {
      if (Date.now() - state.lastPollMs > 30_000) refreshOverview();
      startPolling();
      scheduleCountdownTickIfNeeded();
    }
  });
}

// --- Hash-Fragment Pairing Code Intake (NEVER auto-claims on load!) ---
function intakePairingFragment() {
  const hash = location.hash || "";
  if (!hash.startsWith("#pair=")) return false;
  let rawCode = "";
  try {
    rawCode = decodeURIComponent(hash.slice("#pair=".length)).trim();
  } catch {
    rawCode = "";
  }
  // Strip pairing fragment from address bar / history immediately
  history.replaceState(null, "", "#alerts");
  if (rawCode.length >= 16) {
    state.pendingPairCode = rawCode;
    const input = document.getElementById("pairingCodeInput");
    const msg = document.getElementById("connMsg");
    if (input) input.value = rawCode;
    if (msg) msg.textContent = "Pairing code loaded — tap Pair Device to authorize (not yet consumed).";
  }
  return true;
}

// --- Boot ---
bindEvents();
registerServiceWorker();
renderOverview();
const hadPairFragment = intakePairingFragment();
switchTab(hadPairFragment ? "alerts" : (location.hash.slice(1) || "overview"), false);
refreshOverview();
if (state.auth?.token) refreshAuthData();
startPolling();
