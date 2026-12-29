/**
 * Cryptographic & SSRF/input-validation primitives for single-owner ResetRelay Relay.
 * Uses only native Web Crypto APIs (Cloudflare Workers runtime compatible).
 */

export async function sha256Hex(input: string): Promise<string> {
  const bytes = new TextEncoder().encode(input);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export function randomToken(byteLength = 32): string {
  const bytes = new Uint8Array(byteLength);
  crypto.getRandomValues(bytes);
  return base64UrlEncode(bytes);
}

export function base64UrlEncode(bytes: Uint8Array): string {
  let bin = "";
  for (let i = 0; i < bytes.length; i++) {
    bin += String.fromCharCode(bytes[i]);
  }
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

export function base64UrlDecode(raw: string): Uint8Array {
  const padded = raw.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(raw.length / 4) * 4, "=");
  const bin = atob(padded);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) {
    out[i] = bin.charCodeAt(i);
  }
  return out;
}

/** Constant-time string comparison via SHA-256 digest XOR to avoid timing leaks. */
export async function timingSafeEqual(a: string, b: string): Promise<boolean> {
  const [ha, hb] = await Promise.all([sha256Hex(a), sha256Hex(b)]);
  let diff = 0;
  for (let i = 0; i < ha.length; i++) {
    diff |= ha.charCodeAt(i) ^ hb.charCodeAt(i);
  }
  return diff === 0;
}

export function extractBearerToken(request: Request): string | null {
  const header = request.headers.get("authorization") ?? "";
  const match = header.match(/^Bearer\s+(.+)$/i);
  return match ? match[1].trim() : null;
}

const PRIVATE_HOST_PATTERNS = [
  /^localhost$/i,
  /^127\./,
  /^10\./,
  /^172\.(1[6-9]|2\d|3[01])\./,
  /^192\.168\./,
  /^169\.254\./,
  /^0\./,
  /^\[?::1\]?$/,
  /\.local$/i,
  /\.internal$/i,
];

/** Strict HTTPS-only URL check blocking private/loopback/link-local hosts (SSRF defense). */
export function isSafeRemoteHttpsUrl(raw: string): boolean {
  let url: URL;
  try {
    url = new URL(raw.trim());
  } catch {
    return false;
  }
  if (url.protocol !== "https:") return false;
  if (url.username || url.password) return false;
  const host = url.hostname.toLowerCase();
  if (!host || host.length > 253) return false;
  return !PRIVATE_HOST_PATTERNS.some((re) => re.test(host));
}

const ALLOWED_PUSH_HOST_SUFFIXES = [
  "push.apple.com",
  "fcm.googleapis.com",
  "updates.push.services.mozilla.com",
  "notify.windows.com",
  "push.services.mozilla.com",
];

/** Validates Web Push endpoints against HTTPS, SSRF rules, and known browser push services. */
export function isAllowedPushEndpoint(raw: string): boolean {
  if (!isSafeRemoteHttpsUrl(raw)) return false;
  const host = new URL(raw).hostname.toLowerCase();
  return ALLOWED_PUSH_HOST_SUFFIXES.some((s) => host === s || host.endsWith(`.${s}`));
}

export function sanitizeText(raw: unknown, maxLength = 400): string {
  if (typeof raw !== "string") return "";
  const cleaned = raw.replace(/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/g, "").replace(/\s+/g, " ").trim();
  return cleaned.length <= maxLength ? cleaned : `${cleaned.slice(0, maxLength).trimEnd()}…`;
}

export function safeHttpUrl(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  try {
    const u = new URL(raw.trim());
    if (u.protocol !== "https:" && u.protocol !== "http:") return null;
    return u.toString();
  } catch {
    return null;
  }
}

export function extractXPostId(urlStr: string | null): string | null {
  if (!urlStr) return null;
  try {
    const u = new URL(urlStr);
    const h = u.hostname.toLowerCase();
    if (h !== "x.com" && h !== "twitter.com" && !h.endsWith(".x.com") && !h.endsWith(".twitter.com")) {
      return null;
    }
    const m = u.pathname.match(/\/status\/(\d{10,})/);
    return m ? m[1] : null;
  } catch {
    return null;
  }
}

export async function readBoundedText(response: Response, maxBytes = 512_000): Promise<string> {
  const lenHeader = response.headers.get("content-length");
  if (lenHeader && Number(lenHeader) > maxBytes) {
    throw new Error(`Response exceeded max size (${maxBytes}B)`);
  }
  const text = await response.text();
  if (new TextEncoder().encode(text).byteLength > maxBytes) {
    throw new Error(`Response exceeded max size (${maxBytes}B)`);
  }
  return text;
}

export async function readBoundedJson(response: Response, maxBytes = 512_000): Promise<{ text: string; data: unknown }> {
  const text = await readBoundedText(response, maxBytes);
  return { text, data: JSON.parse(text) };
}

export function fnv1aHex(input: string): string {
  let h = 2166136261;
  for (let i = 0; i < input.length; i++) {
    h ^= input.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return (h >>> 0).toString(16).padStart(8, "0");
}
