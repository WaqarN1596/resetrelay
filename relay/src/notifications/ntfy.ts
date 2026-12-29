import { isSafeRemoteHttpsUrl, safeHttpUrl } from "../security";

/** Optional, disabled-by-default HTTPS-only ntfy sender for public relay alerts. */
export async function sendRelayNtfy(params: {
  serverUrl: string;
  topic: string;
  bearerToken?: string;
  title: string;
  body: string;
  clickUrl?: string | null;
  userAgent: string;
}): Promise<{ ok: boolean; status: number }> {
  const cleanServer = params.serverUrl.trim().replace(/\/+$/, "");
  const cleanTopic = params.topic.trim().replace(/^\/+|\/+$/g, "");
  if (!cleanTopic || !isSafeRemoteHttpsUrl(cleanServer)) {
    return { ok: false, status: 400 };
  }
  const url = `${cleanServer}/${encodeURIComponent(cleanTopic)}`;
  const headers: Record<string, string> = {
    "User-Agent": params.userAgent,
    Title: params.title,
    Tags: "radar",
  };
  if (params.clickUrl && safeHttpUrl(params.clickUrl)) {
    headers.Click = params.clickUrl;
  }
  if (params.bearerToken?.trim()) {
    headers.Authorization = `Bearer ${params.bearerToken.trim()}`;
  }

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 8000);
  try {
    const resp = await fetch(url, { method: "POST", headers, body: params.body, signal: controller.signal });
    return { ok: resp.ok, status: resp.status };
  } finally {
    clearTimeout(timer);
  }
}
