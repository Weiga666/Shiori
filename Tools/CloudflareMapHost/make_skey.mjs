#!/usr/bin/env node
/**
 * Encrypts R2 Worker feed URL + Bearer token from `.env.r2` into an AES-256-GCM `.skey` file
 * readable exclusively by Shiori iOS (`SHMapFeedCrypto`).
 *
 * Usage:
 *   node make_skey.mjs [--env .env.r2] [--out ShioriMapFeed.skey]
 */
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
function getArg(flag, fallback) {
  const idx = args.indexOf(flag);
  return idx >= 0 && idx + 1 < args.length ? args[idx + 1] : fallback;
}

const envPath = getArg("--env", path.join(__dirname, ".env.r2"));
const outPath = getArg("--out", path.resolve(__dirname, "..", "..", "..", "Shiori_MapReleases", "ShioriMapFeed.skey"));

const envText = fs.readFileSync(envPath, "utf8");
const env = {};
for (const line of envText.split(/\r?\n/)) {
  const t = line.trim();
  if (!t || t.startsWith("#") || !t.includes("=")) continue;
  const i = t.indexOf("=");
  env[t.slice(0, i).trim()] = t.slice(i + 1).trim();
}

const workerBase = (env.SHIORI_WORKER_URL || "").replace(/\/+$/, "");
const token = (env.SHIORI_MAP_ACCESS_TOKEN || "").trim();
if (!workerBase || !token) {
  console.error("Missing SHIORI_WORKER_URL or SHIORI_MAP_ACCESS_TOKEN in", envPath);
  process.exit(1);
}

const manifestUrl = workerBase.endsWith("/manifest.json") ? workerBase : `${workerBase}/manifest.json`;
const seed = Buffer.concat([
  Buffer.from("Shiori-MapKey", "utf8"),
  Buffer.from("-v1-9F7A2C8E", "utf8"),
  Buffer.from("-TW-R2-Seal2026", "utf8"),
]);
const key = crypto.createHash("sha256").update(seed).digest();
const nonce = crypto.randomBytes(12);
const plaintext = Buffer.from(JSON.stringify({ url: manifestUrl, token }), "utf8");

const cipher = crypto.createCipheriv("aes-256-gcm", key, nonce);
const ciphertext = Buffer.concat([cipher.update(plaintext), cipher.final()]);
const tag = cipher.getAuthTag();

// Format v2: pure ASCII Base64 envelope `SHKEY002.<base64(12B nonce | ciphertext | 16B tag)>`
// Immune to UTF-8 text sniffers, Drive/Safari downloads, and trailing newlines!
const combined = Buffer.concat([nonce, ciphertext, tag]);
const armored = `SHKEY002.${combined.toString("base64")}\n`;
fs.mkdirSync(path.dirname(outPath), { recursive: true });
fs.writeFileSync(outPath, armored, "utf8");

// Immediate self-verification round-trip
const verifyText = fs.readFileSync(outPath, "utf8").trim();
if (!verifyText.startsWith("SHKEY002.")) throw new Error("Bad prefix");
const verifyBuf = Buffer.from(verifyText.slice("SHKEY002.".length), "base64");
const decipher = crypto.createDecipheriv("aes-256-gcm", key, verifyBuf.subarray(0, 12));
decipher.setAuthTag(verifyBuf.subarray(verifyBuf.length - 16));
const dec = JSON.parse(Buffer.concat([decipher.update(verifyBuf.subarray(12, verifyBuf.length - 16)), decipher.final()]).toString("utf8"));
if (dec.url !== manifestUrl || dec.token !== token) {
  throw new Error("Round-trip verification failed!");
}
console.log(`[OK] Wrote ASCII-armored encrypted credential -> ${outPath} (${armored.length} bytes, AES-256-GCM verified)`);
