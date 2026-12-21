#!/usr/bin/env node
/**
 * Shiori Single-Device Credential Manager (Cloudflare KV + AES-256-GCM `.skey`)
 *
 * Commands:
 *   node manage_keys.mjs issue  --label "tester-alice" [--days 30] [--out path.skey]
 *   node manage_keys.mjs list
 *   node manage_keys.mjs revoke <keyId>
 *   node manage_keys.mjs unbind <keyId>   (allows transferring key to a new phone)
 *   node manage_keys.mjs delete <keyId>
 */
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const cmd = args[0] || "";

function getArg(flag, fallback = "") {
  const i = args.indexOf(flag);
  return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
}

function loadEnv(envPath) {
  const out = {};
  for (const line of fs.readFileSync(envPath, "utf8").split(/\r?\n/)) {
    const t = line.trim();
    if (!t || t.startsWith("#") || !t.includes("=")) continue;
    const eq = t.indexOf("=");
    out[t.slice(0, eq).trim()] = t.slice(eq + 1).trim();
  }
  return out;
}

const envPath = getArg("--env", path.join(__dirname, ".env.r2"));
const env = loadEnv(envPath);
const workerUrl = (env.SHIORI_WORKER_URL || "").replace(/\/+$/, "");
const adminToken = (env.SHIORI_MAP_ACCESS_TOKEN || "").trim();

if (!workerUrl || !adminToken) {
  console.error("Missing SHIORI_WORKER_URL or SHIORI_MAP_ACCESS_TOKEN in", envPath);
  process.exit(1);
}

async function adminReq(endpoint, method = "GET", body = null) {
  const resp = await fetch(`${workerUrl}${endpoint}`, {
    method,
    headers: {
      "X-Admin-Token": adminToken,
      "Content-Type": "application/json",
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await resp.text();
  let json;
  try { json = JSON.parse(text); } catch { json = { raw: text }; }
  if (!resp.ok) {
    throw new Error(`HTTP ${resp.status}: ${JSON.stringify(json)}`);
  }
  return json;
}

function sealSkeyPayload(payloadObj) {
  const seed = Buffer.concat([
    Buffer.from("Shiori-MapKey", "utf8"),
    Buffer.from("-v1-9F7A2C8E", "utf8"),
    Buffer.from("-TW-R2-Seal2026", "utf8"),
  ]);
  const key = crypto.createHash("sha256").update(seed).digest();
  const nonce = crypto.randomBytes(12);
  const plaintext = Buffer.from(JSON.stringify(payloadObj), "utf8");
  const cipher = crypto.createCipheriv("aes-256-gcm", key, nonce);
  const ciphertext = Buffer.concat([cipher.update(plaintext), cipher.final()]);
  const tag = cipher.getAuthTag();
  const combined = Buffer.concat([nonce, ciphertext, tag]);
  return `SHKEY003.${combined.toString("base64")}\n`;
}

if (cmd === "issue") {
  const label = getArg("--label", "tester");
  const channel = getArg("--channel", "").replace(/^\/+|\/+$/g, "");
  const daysStr = getArg("--days", "");
  const expiresArg = getArg("--expires", "");
  let expiresAt = null;
  if (expiresArg) {
    const parsed = new Date(expiresArg);
    if (Number.isNaN(parsed.getTime())) {
      console.error("Invalid --expires date:", expiresArg);
      process.exit(1);
    }
    expiresAt = parsed.toISOString();
  } else {
    const days = daysStr ? Number(daysStr) : 0;
    expiresAt = days > 0 ? new Date(Date.now() + days * 86400 * 1000).toISOString() : null;
  }
  const keyId = `k_${crypto.randomBytes(6).toString("hex")}`;
  const secret = crypto.randomBytes(32).toString("base64url");
  const secretHash = crypto.createHash("sha256").update(secret, "utf8").digest("hex");

  await adminReq("/_admin/issue", "POST", { keyId, label, secretHash, expiresAt });

  const safeLabel = label.replace(/[^A-Za-z0-9_-]+/g, "_") || keyId;
  const defaultDir = channel === "osm" ? "Shiori_OsmReleases" : "Shiori_MapReleases";
  const keyPrefix = channel === "osm" ? "ShioriOsmKey" : "ShioriKey";
  const defaultOut = path.resolve(
    __dirname, "..", "..", "..", defaultDir, `${keyPrefix}_${safeLabel}.skey`
  );
  const outPath = getArg("--out", defaultOut);
  const manifestUrl = channel ? `${workerUrl}/${channel}/manifest.json` : `${workerUrl}/manifest.json`;
  const armored = sealSkeyPayload({
    url: manifestUrl,
    keyId,
    token: secret,
    label,
  });
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  fs.writeFileSync(outPath, armored, "utf8");
  console.log(`[OK] Issued single-device key ${keyId} (channel="${channel || "default"}", label="${label}", expires=${expiresAt || "never"})`);
  console.log(`     Feed: ${manifestUrl}`);
  console.log(`     File: ${outPath} (${armored.length} bytes)`);
} else if (cmd === "list") {
  const res = await adminReq("/_admin/list", "GET");
  console.log(`Total issued keys: ${res.count}`);
  for (const k of res.keys) {
    const state = k.revoked ? "REVOKED" : (k.bound ? `BOUND(${k.boundAt?.slice(0, 10)})` : "UNBOUND");
    console.log(`  ${k.keyId}  [${state}]  label=${k.label}  expires=${k.expiresAt || "never"}`);
  }
} else if (cmd === "revoke" || cmd === "unbind" || cmd === "delete") {
  const keyId = args[1];
  if (!keyId) {
    console.error(`Usage: node manage_keys.mjs ${cmd} <keyId>`);
    process.exit(1);
  }
  const res = await adminReq(`/_admin/${cmd}`, "POST", { keyId });
  console.log(`[OK] ${cmd} ${keyId}:`, JSON.stringify(res));
} else {
  console.log("Usage:");
  console.log('  node manage_keys.mjs issue  --label "alice" [--days 30] [--out file.skey]');
  console.log("  node manage_keys.mjs list");
  console.log("  node manage_keys.mjs revoke <keyId>");
  console.log("  node manage_keys.mjs unbind <keyId>");
  console.log("  node manage_keys.mjs delete <keyId>");
}
