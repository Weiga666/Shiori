/**
 * Shiori Private Offline Map Feed Worker (Cloudflare R2 + Bearer Token Auth)
 *
 * Security:
 *   - R2 bucket `MAP_BUCKET` stays 100% PRIVATE (Public Access disabled).
 *   - Every request requires `Authorization: Bearer <MAP_ACCESS_TOKEN>` (stored as encrypted Worker Secret).
 *   - Constant-time token verification + strict key allowlist (prevents path traversal).
 *   - Streams large files (up to 5 TB) with HTTP Range support directly from Cloudflare Taipei edge POP.
 */

const ALLOWED_ROOT_FILES = new Set([
  "manifest.json",
  "basemap.pmtiles",
  "routing.snet",
  "search.sqlite",
  "alerts.sqlite",
  "alerts.sqlite.gz",
  "junctions.spack",
]);

const DELTA_KEY_RE = /^deltas\/[A-Za-z0-9._-]+$/;

function isAllowedKey(key) {
  if (ALLOWED_ROOT_FILES.has(key)) return true;
  if (DELTA_KEY_RE.test(key) && !key.includes("..")) return true;
  return false;
}

function timingSafeEqual(a, b) {
  const enc = new TextEncoder();
  const ab = enc.encode(a);
  const bb = enc.encode(b);
  if (ab.byteLength !== bb.byteLength) return false;
  let diff = 0;
  for (let i = 0; i < ab.byteLength; i++) {
    diff |= ab[i] ^ bb[i];
  }
  return diff === 0;
}

function contentTypeForKey(key) {
  if (key.endsWith(".json")) return "application/json; charset=utf-8";
  if (key.endsWith(".gz")) return "application/gzip";
  return "application/octet-stream";
}

export default {
  async fetch(request, env) {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method Not Allowed", { status: 405 });
    }

    const expectedToken = (env.MAP_ACCESS_TOKEN || "").trim();
    if (!expectedToken) {
      return new Response("Worker secret MAP_ACCESS_TOKEN not configured", { status: 500 });
    }

    const authHeader = request.headers.get("Authorization") || "";
    const providedToken = authHeader.startsWith("Bearer ") ? authHeader.slice(7).trim() : "";
    if (!providedToken || !timingSafeEqual(providedToken, expectedToken)) {
      return new Response("Unauthorized", {
        status: 401,
        headers: { "WWW-Authenticate": 'Bearer realm="ShioriMapFeed"' },
      });
    }

    const url = new URL(request.url);
    const key = decodeURIComponent(url.pathname.replace(/^\/+/, ""));
    if (!key || !isAllowedKey(key)) {
      return new Response("Not Found", { status: 404 });
    }

    if (request.method === "HEAD") {
      const head = await env.MAP_BUCKET.head(key);
      if (!head) return new Response("Not Found", { status: 404 });
      const headers = new Headers();
      head.writeHttpMetadata(headers);
      headers.set("Content-Type", contentTypeForKey(key));
      headers.set("Content-Length", String(head.size));
      headers.set("ETag", head.httpEtag);
      headers.set("Accept-Ranges", "bytes");
      headers.set("Cache-Control", key === "manifest.json" ? "no-store" : "private, max-age=31536000, immutable");
      return new Response(null, { status: 200, headers });
    }

    const hasRangeHeader = request.headers.has("range");
    const object = await env.MAP_BUCKET.get(key, {
      range: hasRangeHeader ? request.headers : undefined,
      onlyIf: request.headers,
    });
    if (!object) {
      return new Response("Not Found", { status: 404 });
    }

    const headers = new Headers();
    object.writeHttpMetadata(headers);
    headers.set("Content-Type", contentTypeForKey(key));
    headers.set("ETag", object.httpEtag);
    headers.set("Accept-Ranges", "bytes");
    headers.set("Cache-Control", key === "manifest.json" ? "no-store" : "private, max-age=31536000, immutable");

    // 304 Not Modified (when onlyIf precondition didn't return body)
    if (!("body" in object) || !object.body) {
      return new Response(null, { status: 304, headers });
    }

    // Handle 206 Partial Content ONLY when the client explicitly sent a Range header
    if (hasRangeHeader && object.range && typeof object.range.offset === "number") {
      const start = object.range.offset;
      const length = object.range.length ?? (object.size - start);
      const end = start + length - 1;
      headers.set("Content-Range", `bytes ${start}-${end}/${object.size}`);
      headers.set("Content-Length", String(length));
      return new Response(object.body, { status: 206, headers });
    }

    headers.set("Content-Length", String(object.size));
    return new Response(object.body, { status: 200, headers });
  },
};
