/**
 * Shiori Private Offline Map Feed Worker (Cloudflare R2 + KV Single-Device P-256 Binding)
 *
 * Security model:
 *   - R2 bucket `MAP_BUCKET` is 100% PRIVATE.
 *   - Each issued `.skey` has a unique `(keyId, secret)` registered in `KEY_STORE` (Cloudflare KV).
 *   - On first use, the Worker binds `keyId` permanently to that iPhone's hardware/Keychain P-256 public key
 *     (stored `ThisDeviceOnly` on iOS). Every request must be ECDSA P-256 SHA-256 signed with timestamp ±300s.
 *   - Forwarding a `.skey` to any 2nd device returns HTTP 403 (`device_mismatch`) with 0 R2 reads.
 *   - Tester feedback reports (`POST /osm/reports`) reuse the exact same SHIORI1 single-device P-256 signature
 *     and write to private R2 `osm/reports/pending/<YYYYMMDD>-<report_id>.json`.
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
const ALLOWED_REPORT_PATHS = new Set(["osm/reports", "reports"]);
const ALLOWED_REPORT_CATEGORIES = new Set([
  "camera_exists",
  "camera_gone",
  "camera_missing",
  "camera_wrong_limit",
  "parking_error",
  "tag_error",
  "lane_error",
  "turn_restriction_error",
  "road_error",
  "other",
]);
const ALLOWED_CAMERA_TYPES = new Set([
  "fixed",
  "fixed_speed",
  "mobile",
  "mobile_speed",
  "tech",
  "ai_enforcement",
  "red_light",
  "red_light_speed",
  "section_start",
  "section_end",
  "unknown",
  "",
]);
const ALLOWED_VEHICLE_MODES = new Set(["car", "heavy_moto", "bigbike", "scooter", ""]);

const DELTA_KEY_RE = /^deltas\/[A-Za-z0-9._-]+$/;
const KEY_ID_RE = /^[A-Za-z0-9_-]{4,48}$/;
const REPORT_ID_RE = /^[A-Za-z0-9_-]{8,64}$/;
const MAX_CLOCK_SKEW_SEC = 300;
const MAX_REPORT_BODY_BYTES = 16384;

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

async function readBoundedText(request, maxBytes) {
  const lenHeader = request.headers.get("Content-Length");
  if (lenHeader) {
    const declared = Number(lenHeader);
    if (Number.isFinite(declared) && declared > maxBytes) {
      return { error: "payload_too_large" };
    }
  }
  if (!request.body) {
    return { text: "" };
  }
  const reader = request.body.getReader();
  const chunks = [];
  let total = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > maxBytes) {
      await reader.cancel();
      return { error: "payload_too_large" };
    }
    chunks.push(value);
  }
  const combined = new Uint8Array(total);
  let offset = 0;
  for (const ch of chunks) {
    combined.set(ch, offset);
    offset += ch.byteLength;
  }
  return { text: new TextDecoder().decode(combined) };
}

async function verifySingleDeviceAuth(request, env, key) {
  const authHeader = request.headers.get("Authorization") || "";
  const providedSecret = authHeader.startsWith("Bearer ") ? authHeader.slice(7).trim() : "";
  const keyId = (request.headers.get("X-Shiori-Key-Id") || "").trim();
  const tsStr = (request.headers.get("X-Shiori-Ts") || "").trim();
  const pubKeyB64 = (request.headers.get("X-Shiori-PubKey") || "").trim();
  const sigB64 = (request.headers.get("X-Shiori-Sig") || "").trim();

  if (!providedSecret || !KEY_ID_RE.test(keyId) || !tsStr || !pubKeyB64 || !sigB64) {
    return { ok: false, response: jsonResp({ error: "unauthorized", message: "缺少單機憑證或裝置簽章" }, 401) };
  }

  const tsNum = Number(tsStr);
  const nowSec = Math.floor(Date.now() / 1000);
  if (!Number.isFinite(tsNum) || Math.abs(nowSec - tsNum) > MAX_CLOCK_SKEW_SEC) {
    return { ok: false, response: jsonResp({ error: "timestamp_expired", message: "裝置時間誤差過大或簽章已過期" }, 401) };
  }

  if (!env.KEY_STORE) {
    return { ok: false, response: jsonResp({ error: "kv_not_bound" }, 500) };
  }

  const kvKey = `key:${keyId}`;
  const rec = await env.KEY_STORE.get(kvKey, "json");
  if (!rec) {
    return { ok: false, response: jsonResp({ error: "invalid_key", message: "無效的憑證編號" }, 401) };
  }

  const providedHash = await sha256Hex(providedSecret);
  if (!timingSafeEqual(providedHash, String(rec.secretHash || ""))) {
    return { ok: false, response: jsonResp({ error: "invalid_secret", message: "憑證密鑰錯誤" }, 401) };
  }

  if (rec.revoked) {
    return { ok: false, response: jsonResp({ error: "revoked", message: "此憑證已被停用" }, 403) };
  }
  if (rec.expiresAt && Date.now() > Date.parse(rec.expiresAt)) {
    return { ok: false, response: jsonResp({ error: "expired", message: "此憑證已過期" }, 403) };
  }

  const canonical = `SHIORI1\n${request.method}\n/${key}\n${keyId}\n${tsStr}`;
  const sigOK = await verifyP256Signature(pubKeyB64, sigB64, canonical);
  if (!sigOK) {
    return { ok: false, response: jsonResp({ error: "invalid_signature", message: "裝置簽章驗證失敗" }, 401) };
  }

  // Trust-On-First-Use (TOFU) single-device lock
  if (!rec.boundPubKey) {
    rec.boundPubKey = pubKeyB64;
    rec.boundAt = new Date().toISOString();
    await env.KEY_STORE.put(kvKey, JSON.stringify(rec));
  } else if (!timingSafeEqual(rec.boundPubKey, pubKeyB64)) {
    return { ok: false, response: jsonResp({ error: "device_mismatch", message: "此憑證已綁定其他裝置，無法重複使用" }, 403) };
  }

  return { ok: true, keyId, label: rec.label || "" };
}

function dateStampUTC(date = new Date()) {
  const y = date.getUTCFullYear();
  const m = String(date.getUTCMonth() + 1).padStart(2, "0");
  const d = String(date.getUTCDate()).padStart(2, "0");
  return `${y}${m}${d}`;
}

function optionalFiniteNumber(val) {
  if (val === null || val === undefined || val === "") return null;
  const n = Number(val);
  return Number.isFinite(n) ? n : null;
}

function optionalInt(val) {
  const n = optionalFiniteNumber(val);
  return n === null ? null : Math.trunc(n);
}

async function handleSubmitReport(request, env, key) {
  const auth = await verifySingleDeviceAuth(request, env, key);
  if (!auth.ok) return auth.response;

  const rawRes = await readBoundedText(request, MAX_REPORT_BODY_BYTES);
  if (rawRes.error === "payload_too_large") {
    return jsonResp({ error: "payload_too_large", message: "回報內容過大" }, 413);
  }

  let body;
  try {
    body = JSON.parse(rawRes.text || "{}");
  } catch {
    return jsonResp({ error: "invalid_json", message: "JSON 格式錯誤" }, 400);
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return jsonResp({ error: "invalid_json", message: "回報內容必須為 JSON 物件" }, 400);
  }

  let reportId = String(body.report_id || "").trim();
  if (!reportId) {
    reportId = crypto.randomUUID();
  } else if (!REPORT_ID_RE.test(reportId)) {
    return jsonResp({ error: "invalid_report_id", message: "report_id 格式無效" }, 400);
  }

  const category = String(body.category || "").trim();
  if (!ALLOWED_REPORT_CATEGORIES.has(category)) {
    return jsonResp({ error: "invalid_category", message: "不支援的回報分類" }, 400);
  }

  const lat = Number(body.lat);
  const lon = Number(body.lon);
  if (!Number.isFinite(lat) || !Number.isFinite(lon) || lat < -90 || lat > 90 || lon < -180 || lon > 180) {
    return jsonResp({ error: "invalid_coordinates", message: "座標數值無效" }, 400);
  }

  const cameraType = String(body.camera_type || "").trim();
  if (!ALLOWED_CAMERA_TYPES.has(cameraType)) {
    return jsonResp({ error: "invalid_camera_type", message: "不支援的測速類型" }, 400);
  }

  const vehicleMode = String(body.vehicle_mode || "").trim();
  if (!ALLOWED_VEHICLE_MODES.has(vehicleMode)) {
    return jsonResp({ error: "invalid_vehicle_mode", message: "不支援的車種模式" }, 400);
  }

  const nowIso = new Date().toISOString();
  const createdAt = typeof body.created_at === "string" && body.created_at.trim()
    ? body.created_at.trim().slice(0, 40)
    : nowIso;

  const channelPrefix = key.startsWith("osm/") ? "osm/" : "";
  const fileName = `${dateStampUTC()}-${reportId}.json`;
  const r2Key = `${channelPrefix}reports/pending/${fileName}`;

  const record = {
    report_id: reportId,
    created_at: createdAt,
    received_at: nowIso,
    status: "pending",
    category,
    camera_id: optionalInt(body.camera_id),
    camera_type: cameraType || "unknown",
    reported_speed_limit_kmh: optionalInt(body.reported_speed_limit_kmh),
    lat: Number(lat.toFixed(7)),
    lon: Number(lon.toFixed(7)),
    heading_deg: optionalFiniteNumber(body.heading_deg),
    link_id: optionalInt(body.link_id),
    road_name: String(body.road_name || "").trim().slice(0, 128),
    vehicle_mode: vehicleMode || "car",
    app_version: String(body.app_version || "").trim().slice(0, 32),
    app_build: optionalInt(body.app_build),
    map_version: String(body.map_version || "").trim().slice(0, 64),
    reporter_key_id: auth.keyId,
    reporter_label: auth.label,
    note: String(body.note || "").trim().slice(0, 500),
    source: "worker_api",
  };

  await env.MAP_BUCKET.put(r2Key, JSON.stringify(record, null, 2), {
    httpMetadata: { contentType: "application/json; charset=utf-8" },
  });

  return jsonResp({ ok: true, report_id: reportId, key: r2Key }, 201);
}

async function listR2Keys(bucket, prefix, maxKeys = 500) {
  const keys = [];
  let cursor;
  while (keys.length < maxKeys) {
    const page = await bucket.list({ prefix, cursor, limit: Math.min(200, maxKeys - keys.length) });
    for (const obj of page.objects || []) {
      if (obj.key && obj.key.endsWith(".json")) {
        keys.push({ key: obj.key, uploaded: obj.uploaded ? obj.uploaded.toISOString() : null });
      }
    }
    if (!page.truncated || !page.cursor) break;
    cursor = page.cursor;
  }
  return keys;
}

async function handleAdminListReports(env, url) {
  const statusParam = (url.searchParams.get("status") || "pending").trim().toLowerCase();
  const channelParam = (url.searchParams.get("channel") || "osm").trim().replace(/^\/+|\/+$/g, "");
  if (channelParam && !ALLOWED_CHANNELS.has(channelParam)) {
    return jsonResp({ error: "invalid_channel" }, 400);
  }
  const limitRaw = Number(url.searchParams.get("limit") || "200");
  const limit = Number.isFinite(limitRaw) ? Math.max(1, Math.min(500, Math.trunc(limitRaw))) : 200;
  const basePrefix = channelParam ? `${channelParam}/reports` : "reports";

  const pendingKeys = await listR2Keys(env.MAP_BUCKET, `${basePrefix}/pending/`, 500);
  const resolvedKeys = await listR2Keys(env.MAP_BUCKET, `${basePrefix}/resolved/`, 500);

  let target = [];
  if (statusParam === "pending") {
    target = pendingKeys.map((k) => ({ ...k, bucketStatus: "pending" }));
  } else if (statusParam === "resolved") {
    target = resolvedKeys.map((k) => ({ ...k, bucketStatus: "resolved" }));
  } else if (statusParam === "all") {
    target = [
      ...pendingKeys.map((k) => ({ ...k, bucketStatus: "pending" })),
      ...resolvedKeys.map((k) => ({ ...k, bucketStatus: "resolved" })),
    ];
  } else {
    return jsonResp({ error: "invalid_status" }, 400);
  }

  // Newest filenames first (YYYYMMDD-...)
  target.sort((a, b) => (a.key < b.key ? 1 : -1));
  const slice = target.slice(0, limit);

  const reports = [];
  const batchSize = 16;
  for (let i = 0; i < slice.length; i += batchSize) {
    const batch = slice.slice(i, i + batchSize);
    const objs = await Promise.all(batch.map((item) => env.MAP_BUCKET.get(item.key)));
    for (let j = 0; j < batch.length; j++) {
      const obj = objs[j];
      if (!obj) continue;
      try {
        const data = await obj.json();
        data._key = batch[j].key;
        data.status = batch[j].bucketStatus;
        reports.push(data);
      } catch {
        // Skip malformed object
      }
    }
  }

  reports.sort((a, b) => {
    const ta = String(a.created_at || a.received_at || "");
    const tb = String(b.created_at || b.received_at || "");
    return ta < tb ? 1 : (ta > tb ? -1 : 0);
  });

  return jsonResp({
    ok: true,
    count: reports.length,
    pending_count: pendingKeys.length,
    resolved_count: resolvedKeys.length,
    reports,
  });
}

async function handleAdminResolveReport(env, body) {
  const reportId = String(body.report_id || "").trim();
  const explicitKey = String(body.key || "").trim();
  const channelParam = String(body.channel || "osm").trim().replace(/^\/+|\/+$/g, "");
  if (channelParam && !ALLOWED_CHANNELS.has(channelParam)) {
    return jsonResp({ error: "invalid_channel" }, 400);
  }
  if (!reportId && !explicitKey) {
    return jsonResp({ error: "missing_report_id" }, 400);
  }
  if (reportId && !REPORT_ID_RE.test(reportId)) {
    return jsonResp({ error: "invalid_report_id" }, 400);
  }

  const action = String(body.action || body.status || "resolved").trim().toLowerCase();
  if (!["resolved", "pending", "reopen", "delete"].includes(action)) {
    return jsonResp({ error: "invalid_action" }, 400);
  }

  const basePrefix = channelParam ? `${channelParam}/reports` : "reports";
  const pendingPrefix = `${basePrefix}/pending/`;
  const resolvedPrefix = `${basePrefix}/resolved/`;

  let sourceKey = "";
  if (explicitKey) {
    if (explicitKey.includes("..") || (!explicitKey.startsWith(pendingPrefix) && !explicitKey.startsWith(resolvedPrefix))) {
      return jsonResp({ error: "invalid_key" }, 400);
    }
    sourceKey = explicitKey;
  } else {
    const suffix = `-${reportId}.json`;
    const searchPrefixes = action === "reopen" || action === "pending"
      ? [resolvedPrefix, pendingPrefix]
      : [pendingPrefix, resolvedPrefix];
    for (const pfx of searchPrefixes) {
      const keys = await listR2Keys(env.MAP_BUCKET, pfx, 500);
      const hit = keys.find((k) => k.key.endsWith(suffix) || k.key.endsWith(`/${reportId}.json`));
      if (hit) {
        sourceKey = hit.key;
        break;
      }
    }
  }

  if (!sourceKey) {
    return jsonResp({ error: "not_found" }, 404);
  }

  const obj = await env.MAP_BUCKET.get(sourceKey);
  if (!obj) {
    return jsonResp({ error: "not_found" }, 404);
  }

  if (action === "delete") {
    await env.MAP_BUCKET.delete(sourceKey);
    return jsonResp({ ok: true, report_id: reportId || sourceKey, deleted: true, key: sourceKey });
  }

  let data = {};
  try {
    data = await obj.json();
  } catch {
    data = { report_id: reportId };
  }

  const fileName = sourceKey.slice(sourceKey.lastIndexOf("/") + 1);
  const nextStatus = action === "reopen" || action === "pending" ? "pending" : "resolved";
  const destKey = `${basePrefix}/${nextStatus}/${fileName}`;
  const note = String(body.resolution_note || "").trim().slice(0, 500);

  data.status = nextStatus;
  if (nextStatus === "resolved") {
    data.resolved_at = new Date().toISOString();
    if (note) data.resolution_note = note;
  } else {
    data.reopened_at = new Date().toISOString();
  }
  delete data._key;

  await env.MAP_BUCKET.put(destKey, JSON.stringify(data, null, 2), {
    httpMetadata: { contentType: "application/json; charset=utf-8" },
  });
  if (destKey !== sourceKey) {
    await env.MAP_BUCKET.delete(sourceKey);
  }

  return jsonResp({
    ok: true,
    report_id: data.report_id || reportId,
    status: nextStatus,
    key: destKey,
  });
}

async function handleAdmin(request, env, url) {
  const pathname = url.pathname;
  const adminSecret = (env.MAP_ACCESS_TOKEN || "").trim();
  const provided = (request.headers.get("X-Admin-Token") || "").trim();
  if (!adminSecret || !provided || !timingSafeEqual(provided, adminSecret)) {
    return jsonResp({ error: "unauthorized" }, 401);
  }

  if (pathname === "/_admin/reports" && request.method === "GET") {
    return handleAdminListReports(env, url);
  }

  if (pathname === "/_admin/reports/resolve" && request.method === "POST") {
    const body = await request.json().catch(() => null);
    if (!body || typeof body !== "object") {
      return jsonResp({ error: "invalid_json" }, 400);
    }
    return handleAdminResolveReport(env, body);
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
      return handleAdmin(request, env, url);
    }

    const key = decodeURIComponent(pathname.replace(/^\/+/, ""));

    // Tester feedback / camera reports endpoint (SHIORI1 single-device P-256 authenticated)
    if (request.method === "POST" && ALLOWED_REPORT_PATHS.has(key)) {
      return handleSubmitReport(request, env, key);
    }

    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method Not Allowed", { status: 405 });
    }

    if (!key || !isAllowedObjectKey(key)) {
      return new Response("Not Found", { status: 404 });
    }

    const auth = await verifySingleDeviceAuth(request, env, key);
    if (!auth.ok) return auth.response;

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
