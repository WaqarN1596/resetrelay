import { base64UrlDecode, base64UrlEncode } from "../security";

/**
 * Minimal, standards-based Web Push sender using only native Web Crypto APIs:
 * - VAPID ES256 JWT (RFC 8292)
 * - Content-Encoding: aes128gcm (RFC 8291 / RFC 8188)
 *
 * Zero Node.js dependencies; compatible with Cloudflare Workers free tier.
 */

export interface PushSubscriptionInput {
  endpoint: string;
  p256dh: string;
  auth: string;
}

export interface VapidConfig {
  publicKey: string;  // base64url uncompressed 65-byte P-256 point
  privateKey: string; // base64url 32-byte scalar `d`
  subject: string;    // e.g. mailto:admin@example.com
}

/**
 * Standards-compliant default VAPID contact URI (RFC 8292 Section 2.1).
 * Uses a real routable HTTPS URL instead of a reserved `.invalid` domain so strict
 * push gateways (such as Apple's web.push.apple.com) accept generated JWTs.
 */
export const DEFAULT_VAPID_SUBJECT = "https://github.com/WaqarN1596/resetrelay";

/** Generates a fresh, cryptographically random P-256 VAPID keypair via native Web Crypto. */
export async function generateVapidKeyPair(subject = DEFAULT_VAPID_SUBJECT): Promise<VapidConfig> {
  const pair = (await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"]
  )) as CryptoKeyPair;
  const pubRaw = new Uint8Array((await crypto.subtle.exportKey("raw", pair.publicKey)) as ArrayBuffer);
  const jwk = (await crypto.subtle.exportKey("jwk", pair.privateKey)) as JsonWebKey;
  if (!jwk.d || pubRaw.length !== 65 || pubRaw[0] !== 0x04) {
    throw new Error("Failed to export generated VAPID P-256 keypair");
  }
  return {
    publicKey: base64UrlEncode(pubRaw),
    privateKey: jwk.d,
    subject,
  };
}

export async function createVapidAuthHeader(endpoint: string, vapid: VapidConfig, nowSeconds = Math.floor(Date.now() / 1000)): Promise<string> {
  const origin = new URL(endpoint).origin;
  const headerB64 = base64UrlEncode(new TextEncoder().encode(JSON.stringify({ typ: "JWT", alg: "ES256" })));
  const payloadB64 = base64UrlEncode(new TextEncoder().encode(JSON.stringify({
    aud: origin,
    exp: nowSeconds + 12 * 3600,
    sub: vapid.subject,
  })));
  const unsigned = `${headerB64}.${payloadB64}`;

  const pubBytes = base64UrlDecode(vapid.publicKey);
  if (pubBytes.length !== 65 || pubBytes[0] !== 0x04) {
    throw new Error("Invalid VAPID public key format (expected 65-byte uncompressed P-256 point)");
  }
  const jwk: JsonWebKey = {
    kty: "EC",
    crv: "P-256",
    x: base64UrlEncode(pubBytes.slice(1, 33)),
    y: base64UrlEncode(pubBytes.slice(33, 65)),
    d: vapid.privateKey,
    ext: false,
  };
  const key = await crypto.subtle.importKey("jwk", jwk, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(unsigned)));
  return `vapid t=${unsigned}.${base64UrlEncode(sig)}, k=${vapid.publicKey}`;
}

function concatBytes(...arrays: Uint8Array[]): Uint8Array {
  const total = arrays.reduce((acc, a) => acc + a.length, 0);
  const out = new Uint8Array(total);
  let offset = 0;
  for (const a of arrays) {
    out.set(a, offset);
    offset += a.length;
  }
  return out;
}

async function hkdf(salt: Uint8Array, ikm: Uint8Array, info: Uint8Array, length: number): Promise<Uint8Array> {
  const keyMaterial = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info }, keyMaterial, length * 8);
  return new Uint8Array(bits);
}

export interface EncryptOptions {
  /** Optional deterministic salt (16 bytes) for RFC 8291 test-vector verification. */
  salt?: Uint8Array;
  /** Optional deterministic sender ECDH keypair for RFC 8291 test-vector verification. */
  senderKeyPair?: CryptoKeyPair;
}

/** Encrypts a UTF-8 JSON payload per RFC 8291 (`aes128gcm`). */
export async function encryptWebPushPayload(
  sub: PushSubscriptionInput,
  payloadJson: string,
  opts?: EncryptOptions
): Promise<Uint8Array> {
  const uaPublicBytes = base64UrlDecode(sub.p256dh);
  const authSecret = base64UrlDecode(sub.auth);
  if (uaPublicBytes.length !== 65 || uaPublicBytes[0] !== 0x04) {
    throw new Error("Invalid subscription p256dh key");
  }
  if (authSecret.length !== 16) {
    throw new Error("Invalid subscription auth secret");
  }

  const uaPublicKey = await crypto.subtle.importKey("raw", uaPublicBytes, { name: "ECDH", namedCurve: "P-256" }, false, []);
  const localKeyPair = opts?.senderKeyPair
    ?? ((await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"])) as CryptoKeyPair);
  const asPublicBytes = new Uint8Array((await crypto.subtle.exportKey("raw", localKeyPair.publicKey)) as ArrayBuffer);
  const deriveAlgorithm = { name: "ECDH", public: uaPublicKey } as unknown as SubtleCryptoDeriveKeyAlgorithm;
  const sharedSecret = new Uint8Array(await crypto.subtle.deriveBits(deriveAlgorithm, localKeyPair.privateKey, 256));

  const enc = new TextEncoder();
  const keyInfo = concatBytes(enc.encode("WebPush: info\0"), uaPublicBytes, asPublicBytes);
  const ikm = await hkdf(authSecret, sharedSecret, keyInfo, 32);

  const salt = opts?.salt ?? crypto.getRandomValues(new Uint8Array(16));
  const cek = await hkdf(salt, ikm, enc.encode("Content-Encoding: aes128gcm\0"), 16);
  const nonce = await hkdf(salt, ikm, enc.encode("Content-Encoding: nonce\0"), 12);

  const plaintext = concatBytes(enc.encode(payloadJson), new Uint8Array([0x02])); // RFC 8188 final delimiter
  const aesKey = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, ["encrypt"]);
  const ciphertext = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, aesKey, plaintext));

  // Header: salt (16) || rs (4, uint32 BE = 4096) || idlen (1 = 65) || as_public (65)
  const header = new Uint8Array(21 + asPublicBytes.length);
  header.set(salt, 0);
  new DataView(header.buffer).setUint32(16, 4096, false);
  header[20] = asPublicBytes.length;
  header.set(asPublicBytes, 21);

  return concatBytes(header, ciphertext);
}

export async function sendWebPush(
  sub: PushSubscriptionInput,
  payload: Record<string, unknown>,
  vapid: VapidConfig
): Promise<{ ok: boolean; status: number; expired: boolean }> {
  const authHeader = await createVapidAuthHeader(sub.endpoint, vapid);
  const body = await encryptWebPushPayload(sub, JSON.stringify(payload));
  const resp = await fetch(sub.endpoint, {
    method: "POST",
    headers: {
      Authorization: authHeader,
      "Content-Type": "application/octet-stream",
      "Content-Encoding": "aes128gcm",
      TTL: "3600",
    },
    body,
  });
  return {
    ok: resp.ok,
    status: resp.status,
    expired: resp.status === 404 || resp.status === 410,
  };
}
