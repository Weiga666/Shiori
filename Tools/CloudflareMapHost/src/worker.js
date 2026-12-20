/**
 * Shiori Private Offline Map Feed Worker (Cloudflare R2 + KV Single-Device P-256 Binding)
 *
 * Security model:
 *   - R2 bucket `MAP_BUCKET` is 100% PRIVATE.
 *   - Each issued `.skey` has a unique `(keyId, secret)` registered in `KEY_STORE` (Cloudflare KV).
 *   - On first use, the Worker binds `keyId` permanently to that iPhone's hardware/Keychain P-256 public key
 *     (stored `ThisDeviceOnly` on iOS). Every request must be ECDSA P-256 SHA-256 signed with timestamp ±300s.
 *   - Forwarding a `.skey` to any 2nd device returns HTTP 403 (`device_mismatch`) with 0 R2 reads.
 *   - Admin management (`/_admin/*`) requires the Worker Secret `MAP_ACCESS_TOKEN` (never put inside any `.skey`).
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

const ALLOWED_CHANNELS = new Set(["", "osm"]);
const DELTA_KEY_RE = /^deltas\/[A-Za-z0-9._-]+$/;
const KEY_ID_RE = /^[A-Za-z0-9_-]{4,48}$/;
const MAX_CLOCK_SKEW_SEC = 300;

function stripChannelPrefix(key) {
  const slash = key.indexOf("/");
  if (slash > 0) {
    const ch = key.slice(0, slash);
    if (ALLOWED_CHANNELS.has(ch) && ch !== "") {
      return key.slice(slash + 1);
    }
  }
  return key;
}

function isAllowedObjectKey(key) {
  if (!key || key.includes("..")) return false;
  const rel = stripChannelPrefix(key);
  if (ALLOWED_ROOT_FILES.has(rel)) return true;
  if (DELTA_KEY_RE.test(rel)) return true;
  return false;
}

function isManifestKey(key) {
  return stripChannelPrefix(key) === "manifest.json";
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

async function sha256Hex(str) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(str));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function decodeBase64(b64) {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

async function verifyP256Signature(pubKeyB64, sigB64, canonicalMessage) {
  try {
    const pubBytes = decodeBase64(pubKeyB64);
    const sigBytes = decodeBase64(sigB64);
    // Uncompressed P-256 SEC1 key = 65 bytes (0x04 || X || Y); IEEE P1363 signature = 64 bytes (r || s)
    if (pubBytes.byteLength !== 65 || pubBytes[0] !== 0x04 || sigBytes.byteLength !== 64) {
      return false;
    }
    const cryptoKey = await crypto.subtle.importKey(
      "raw",
      pubBytes,
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      ["verify"]
    );
    const msgBytes = new TextEncoder().encode(canonicalMessage);
    return await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      cryptoKey,
      sigBytes,
      msgBytes
    );
  } catch {
    return false;
  }
}

function jsonResp(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
}

function contentTypeForKey(key) {
  if (key.endsWith(".json")) return "application/json; charset=utf-8";
  if (key.endsWith(".gz")) return "application/gzip";
  return "application/octet-stream";
}

async function handleAdmin(request, env, pathname) {
  const adminSecret = (env.MAP_ACCESS_TOKEN || "").trim();
  const provided = (request.headers.get("X-Admin-Token") || "").trim();
  if (!adminSecret || !provided || !timingSafeEqual(provided, adminSecret)) {
    return jsonResp({ error: "unauthorized" }, 401);
  }
  if (!env.KEY_STORE) {
    return jsonResp({ error: "kv_not_bound" }, 500);
  }

  if (pathname === "/_admin/list" && request.method === "GET") {
    const listed = await env.KEY_STORE.list({ prefix: "key:" });
    const items = [];
    for (const k of listed.keys) {
      const rec = await env.KEY_STORE.get(k.name, "json");
      if (rec) {
        items.push({
          keyId: rec.keyId,
          label: rec.label || "",
          bound: Boolean(rec.boundPubKey),
          boundAt: rec.boundAt || null,
          expiresAt: rec.expiresAt || null,
          revoked: Boolean(rec.revoked),
          createdAt: rec.createdAt || null,
        });
      }
    }
    return jsonResp({ count: items.length, keys: items });
  }

  if (request.method !== "POST") {
    return jsonResp({ error: "method_not_allowed" }, 405);
  }

  const body = await request.json().catch(() => null);
  if (!body || typeof body !== "object") {
    return jsonResp({ error: "invalid_json" }, 400);
  }

  if (pathname === "/_admin/issue") {
    const keyId = String(body.keyId || "").trim();
    const secretHash = String(body.secretHash || "").trim().toLowerCase();
    const label = String(body.label || "").trim().slice(0, 64);
    const expiresAt = body.expiresAt ? String(body.expiresAt).trim() : null;
    if (!KEY_ID_RE.test(keyId) || !/^[0-9a-f]{64}$/.test(secretHash)) {
      return jsonResp({ error: "invalid_params" }, 400);
    }
    const rec = {
      keyId,
      label,
      secretHash,
      boundPubKey: null,
      boundAt: null,
      expiresAt,
      revoked: false,
      createdAt: new Date().toISOString(),
    };
    await env.KEY_STORE.put(`key:${keyId}`, JSON.stringify(rec));
    return jsonResp({ ok: true, keyId, label, expiresAt });
  }

  if (pathname === "/_admin/revoke" || pathname === "/_admin/unbind" || pathname === "/_admin/delete") {
    const keyId = String(body.keyId || "").trim();
    if (!KEY_ID_RE.test(keyId)) return jsonResp({ error: "invalid_key_id" }, 400);
    const kvKey = `key:${keyId}`;
    if (pathname === "/_admin/delete") {
      await env.KEY_STORE.delete(kvKey);
      return jsonResp({ ok: true, keyId, deleted: true });
    }
    const rec = await env.KEY_STORE.get(kvKey, "json");
    if (!rec) return jsonResp({ error: "not_found" }, 404);
    if (pathname === "/_admin/revoke") {
      rec.revoked = true;
    } else {
      rec.boundPubKey = null;
      rec.boundAt = null;
      rec.revoked = false;
    }
    await env.KEY_STORE.put(kvKey, JSON.stringify(rec));
    return jsonResp({ ok: true, keyId, revoked: rec.revoked, bound: Boolean(rec.boundPubKey) });
  }

  return jsonResp({ error: "not_found" }, 404);
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const pathname = url.pathname;

    if (pathname.startsWith("/_admin/")) {
      return handleAdmin(request, env, pathname);
    }

    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method Not Allowed", { status: 405 });
    }

    const key = decodeURIComponent(pathname.replace(/^\/+/, ""));
    if (!key || !isAllowedObjectKey(key)) {
      return new Response("Not Found", { status: 404 });
    }

    // Strict Single-Device P-256 Authenticated Access
    const authHeader = request.headers.get("Authorization") || "";
    const providedSecret = authHeader.startsWith("Bearer ") ? authHeader.slice(7).trim() : "";
    const keyId = (request.headers.get("X-Shiori-Key-Id") || "").trim();
    const tsStr = (request.headers.get("X-Shiori-Ts") || "").trim();
    const pubKeyB64 = (request.headers.get("X-Shiori-PubKey") || "").trim();
    const sigB64 = (request.headers.get("X-Shiori-Sig") || "").trim();

    if (!providedSecret || !KEY_ID_RE.test(keyId) || !tsStr || !pubKeyB64 || !sigB64) {
      return jsonResp({ error: "unauthorized", message: "缺少單機憑證或裝置簽章" }, 401);
    }

    const tsNum = Number(tsStr);
    const nowSec = Math.floor(Date.now() / 1000);
    if (!Number.isFinite(tsNum) || Math.abs(nowSec - tsNum) > MAX_CLOCK_SKEW_SEC) {
      return jsonResp({ error: "timestamp_expired", message: "裝置時間誤差過大或簽章已過期" }, 401);
    }

    if (!env.KEY_STORE) {
      return jsonResp({ error: "kv_not_bound" }, 500);
    }

    const kvKey = `key:${keyId}`;
    const rec = await env.KEY_STORE.get(kvKey, "json");
    if (!rec) {
      return jsonResp({ error: "invalid_key", message: "無效的憑證編號" }, 401);
    }

    const providedHash = await sha256Hex(providedSecret);
    if (!timingSafeEqual(providedHash, String(rec.secretHash || ""))) {
      return jsonResp({ error: "invalid_secret", message: "憑證密鑰錯誤" }, 401);
    }

    if (rec.revoked) {
      return jsonResp({ error: "revoked", message: "此憑證已被停用" }, 403);
    }
    if (rec.expiresAt && Date.now() > Date.parse(rec.expiresAt)) {
      return jsonResp({ error: "expired", message: "此憑證已過期" }, 403);
    }

    const canonical = `SHIORI1\n${request.method}\n/${key}\n${keyId}\n${tsStr}`;
    const sigOK = await verifyP256Signature(pubKeyB64, sigB64, canonical);
    if (!sigOK) {
      return jsonResp({ error: "invalid_signature", message: "裝置簽章驗證失敗" }, 401);
    }

    // Trust-On-First-Use (TOFU) single-device lock
    if (!rec.boundPubKey) {
      rec.boundPubKey = pubKeyB64;
      rec.boundAt = new Date().toISOString();
      await env.KEY_STORE.put(kvKey, JSON.stringify(rec));
    } else if (!timingSafeEqual(rec.boundPubKey, pubKeyB64)) {
      return jsonResp({ error: "device_mismatch", message: "此憑證已綁定其他裝置，無法重複使用" }, 403);
    }

    // All cryptographic & single-device checks passed -> stream from private R2 bucket!
    if (request.method === "HEAD") {
      const head = await env.MAP_BUCKET.head(key);
      if (!head) return new Response("Not Found", { status: 404 });
      const headers = new Headers();
      head.writeHttpMetadata(headers);
      headers.set("Content-Type", contentTypeForKey(key));
      headers.set("Content-Length", String(head.size));
      headers.set("ETag", head.httpEtag);
      headers.set("Accept-Ranges", "bytes");
      headers.set("Cache-Control", isManifestKey(key) ? "no-store" : "private, max-age=31536000, immutable");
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
    headers.set("Cache-Control", isManifestKey(key) ? "no-store" : "private, max-age=31536000, immutable");

    if (!("body" in object) || !object.body) {
      return new Response(null, { status: 304, headers });
    }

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
