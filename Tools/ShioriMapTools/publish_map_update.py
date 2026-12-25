#!/usr/bin/env python3
"""
Shiori Micro-Delta Map Publisher (Tile-Level PMTiles Overlay + 64KB SHPATCH1 Block Delta + Gzip).

Produces sub-5-second incremental updates for Shiori iOS:
  - basemap.pmtiles -> tile-level PMTiles v3 overlay containing ONLY changed/added vector tiles
  - routing.snet / search.sqlite -> 64 KB block-level SHPATCH1 raw-deflate binary patch
  - alerts.sqlite -> RFC 1952 gzip (~300 KB)

Hosting targets (PRIVATE ONLY - refuses public app repo by default!):
  1) Private GitHub Repository Release (`--publish-github --repo Owner/PrivateMapRepo --tag map-latest`)
  2) Static Private Feed Directory for Cloudflare R2 / NAS / Tailscale (`--export-feed-dir <dir>`)
  3) Compact Offline Delta .smap (`--patch-out <path>`)
"""

import argparse
import datetime
import gzip
import hashlib
import hmac
import http.client
import json
import os
import shutil
import struct
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zipfile
import zlib

PUBLIC_APP_REPO = "Weiga666/Shiori"
DEFAULT_PRIVATE_REPO = "Weiga666/Shiori-MapData"
RELEASE_TAG = "map-latest"


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


# ---------------------------------------------------------------------------
# 1. Pure-Python PMTiles v3 Tile-Level Diff Writer (ONLY changed tiles!)
# ---------------------------------------------------------------------------

def _read_varint(buf: bytes, pos: int) -> tuple[int, int]:
    res, shift = 0, 0
    while True:
        b = buf[pos]
        pos += 1
        res |= (b & 0x7F) << shift
        if not (b & 0x80):
            return res, pos
        shift += 7


def _write_varint(out: bytearray, val: int):
    while val >= 0x80:
        out.append((val & 0x7F) | 0x80)
        val >>= 7
    out.append(val)


def _parse_pmtiles_dir(raw: bytes) -> list[tuple[int, int, int, int]]:
    pos = 0
    n, pos = _read_varint(raw, pos)
    tids = []
    last = 0
    for _ in range(n):
        d, pos = _read_varint(raw, pos)
        last += d
        tids.append(last)
    runs = []
    for _ in range(n):
        v, pos = _read_varint(raw, pos)
        runs.append(v)
    lens = []
    for _ in range(n):
        v, pos = _read_varint(raw, pos)
        lens.append(v)
    offs = []
    for i in range(n):
        v, pos = _read_varint(raw, pos)
        offs.append(offs[i - 1] + lens[i - 1] if (v == 0 and i > 0) else v - 1)
    return list(zip(tids, offs, lens, runs))


def _serialize_pmtiles_dir(entries: list[tuple[int, int, int, int]]) -> bytes:
    raw = bytearray()
    _write_varint(raw, len(entries))
    last = 0
    for tid, _, _, _ in entries:
        _write_varint(raw, tid - last)
        last = tid
    for _, _, _, run in entries:
        _write_varint(raw, run)
    for _, _, length, _ in entries:
        _write_varint(raw, length)
    for i, (_, off, length, _) in enumerate(entries):
        if i > 0 and off == entries[i - 1][1] + entries[i - 1][2]:
            _write_varint(raw, 0)
        else:
            _write_varint(raw, off + 1)
    return gzip.compress(bytes(raw), compresslevel=6)


def _read_pmtiles_index(f) -> tuple[bytes, dict[int, tuple[int, int]]]:
    f.seek(0)
    hdr = f.read(127)
    if hdr[:7] != b"PMTiles":
        raise ValueError("Invalid PMTiles header")
    ro, rl, _mo, _ml, lo, _ll, do, _dl = struct.unpack("<8Q", hdr[8:72])
    tiles: dict[int, tuple[int, int]] = {}

    def walk(off: int, length: int):
        f.seek(off)
        raw = gzip.decompress(f.read(length))
        for tid, eoff, elen, erun in _parse_pmtiles_dir(raw):
            if erun == 0:
                walk(lo + eoff, elen)
            else:
                for r in range(erun):
                    tiles[tid + r] = (do + eoff, elen)

    walk(ro, rl)
    return hdr, tiles


def build_pmtiles_tile_delta(old_pmtiles: str, new_pmtiles: str, out_delta_pmtiles: str) -> tuple[int, int]:
    """Writes a valid PMTiles v3 overlay containing ONLY tiles that changed or were added vs old_pmtiles."""
    t0 = time.time()
    with open(old_pmtiles, "rb") as fo, open(new_pmtiles, "rb") as fn:
        _old_hdr, old_idx = _read_pmtiles_index(fo)
        new_hdr, new_idx = _read_pmtiles_index(fn)

        changed_blobs: list[tuple[int, bytes]] = []
        for tid in sorted(new_idx.keys()):
            n_off, n_len = new_idx[tid]
            o_loc = old_idx.get(tid)
            fn.seek(n_off)
            n_bytes = fn.read(n_len)
            if o_loc is not None and o_loc[1] == n_len:
                fo.seek(o_loc[0])
                if fo.read(o_loc[1]) == n_bytes:
                    continue
            changed_blobs.append((tid, n_bytes))

    if not changed_blobs:
        return 0, len(new_idx)

    # Deduplicate identical blobs and build PMTiles v3 root + leaf directories
    data_buf = bytearray()
    blob_map: dict[bytes, tuple[int, int]] = {}
    dir_entries: list[tuple[int, int, int, int]] = []
    for tid, blob in changed_blobs:
        loc = blob_map.get(blob)
        if loc is None:
            loc = (len(data_buf), len(blob))
            blob_map[blob] = loc
            data_buf.extend(blob)
        dir_entries.append((tid, loc[0], loc[1], 1))

    # Split into leaves if root > 16 KB (PMTiles v3 spec)
    root_gz = _serialize_pmtiles_dir(dir_entries)
    leaf_buf = bytearray()
    if len(root_gz) > 16384:
        chunk_size = 2048
        root_entries = []
        for i in range(0, len(dir_entries), chunk_size):
            sub = dir_entries[i : i + chunk_size]
            lgz = _serialize_pmtiles_dir(sub)
            root_entries.append((sub[0][0], len(leaf_buf), len(lgz), 0))
            leaf_buf.extend(lgz)
        root_gz = _serialize_pmtiles_dir(root_entries)

    meta_gz = gzip.compress(b'{"name":"shiori_delta"}', compresslevel=6)
    root_off = 127
    meta_off = root_off + len(root_gz)
    leaf_off = meta_off + len(meta_gz)
    data_off = leaf_off + len(leaf_buf)

    hdr = bytearray(new_hdr)
    struct.pack_into(
        "<8Q",
        hdr,
        8,
        root_off,
        len(root_gz),
        meta_off,
        len(meta_gz),
        leaf_off,
        len(leaf_buf),
        data_off,
        len(data_buf),
    )
    struct.pack_into("<3Q", hdr, 72, len(dir_entries), len(dir_entries), len(blob_map))

    os.makedirs(os.path.dirname(os.path.abspath(out_delta_pmtiles)), exist_ok=True)
    with open(out_delta_pmtiles, "wb") as out:
        out.write(hdr)
        out.write(root_gz)
        out.write(meta_gz)
        out.write(leaf_buf)
        out.write(data_buf)

    print(
        f"  [TileDelta] {len(changed_blobs)}/{len(new_idx)} tiles changed -> "
        f"{os.path.getsize(out_delta_pmtiles) / 1_048_576:.2f} MB in {time.time() - t0:.2f}s"
    )
    return len(changed_blobs), len(new_idx)


# ---------------------------------------------------------------------------
# 2. SHPATCH1 64KB Block-Level Binary Delta (matches Apple COMPRESSION_ZLIB)
# ---------------------------------------------------------------------------

def build_shpatch1(old_path: str, new_path: str, out_patch: str, block_size: int = 65536) -> int:
    """Produces SHPATCH1 binary patch with raw RFC 1951 deflate (wbits=-15) matching Apple COMPRESSION_ZLIB."""
    t0 = time.time()
    new_size = os.path.getsize(new_path)
    ops: list[tuple[int, int, int, bytes]] = []

    with open(old_path, "rb") as fo, open(new_path, "rb") as fn:
        offset = 0
        while offset < new_size:
            nb = fn.read(block_size)
            ob = fo.read(len(nb))
            if nb != ob:
                comp = zlib.compressobj(6, zlib.DEFLATED, -15)
                zbytes = comp.compress(nb) + comp.flush()
                if len(zbytes) < len(nb):
                    ops.append((offset, len(nb), len(zbytes), zbytes))
                else:
                    ops.append((offset, len(nb), 0, nb))
            offset += len(nb)

    os.makedirs(os.path.dirname(os.path.abspath(out_patch)), exist_ok=True)
    with open(out_patch, "wb") as out:
        out.write(b"SHPATCH1")
        out.write(struct.pack("<QII", new_size, block_size, len(ops)))
        for off, raw_len, comp_len, payload in ops:
            out.write(struct.pack("<QII", off, raw_len, comp_len))
            out.write(payload)

    sz = os.path.getsize(out_patch)
    print(
        f"  [SHPATCH1] {os.path.basename(new_path)}: {len(ops)} changed 64KB blocks -> "
        f"{sz / 1_048_576:.2f} MB (vs {new_size / 1_048_576:.2f} MB full) in {time.time() - t0:.2f}s"
    )
    return sz


def build_gzip_variant(src_path: str, out_gz: str) -> tuple[int, str]:
    os.makedirs(os.path.dirname(os.path.abspath(out_gz)), exist_ok=True)
    with open(src_path, "rb") as fi, gzip.open(out_gz, "wb", compresslevel=6) as fo:
        shutil.copyfileobj(fi, fo, length=1024 * 1024)
    return os.path.getsize(out_gz), sha256_file(out_gz)


# ---------------------------------------------------------------------------
# 3. GitHub Private Release Uploader & Feed Generator
# ---------------------------------------------------------------------------

def get_github_token() -> str:
    env_tok = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if env_tok:
        return env_tok.strip()
    out = subprocess.run(
        ["git", "credential", "fill"],
        input="protocol=https\nhost=github.com\n\n",
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    for line in out.splitlines():
        if line.startswith("password="):
            return line.split("=", 1)[1].strip()
    raise RuntimeError("Cannot obtain GitHub token.")


def gh_api(url: str, token: str, method: str = "GET", payload: bytes | None = None,
           content_type: str = "application/json", timeout: int = 120):
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "User-Agent": "ShioriMapPublisher/2.0",
    }
    if payload is not None:
        headers["Content-Type"] = content_type
    req = urllib.request.Request(url, data=payload, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read()
        return resp.status, (json.loads(raw) if raw and "json" in resp.headers.get("Content-Type", "") else raw)


def upload_release_asset(upload_url_template: str, file_path: str, asset_name: str, token: str):
    base = upload_url_template.split("{", 1)[0]
    full_url = f"{base}?name={urllib.parse.quote(asset_name)}"
    parsed = urllib.parse.urlparse(full_url)
    file_size = os.path.getsize(file_path)

    print(f"  [Upload] {asset_name} ({file_size / 1_048_576:.2f} MB) ...", flush=True)
    t0 = time.time()
    conn = http.client.HTTPSConnection(parsed.netloc, timeout=600)
    conn.putrequest("POST", parsed.path + ("?" + parsed.query if parsed.query else ""))
    conn.putheader("Authorization", f"Bearer {token}")
    conn.putheader("Accept", "application/vnd.github+json")
    conn.putheader("User-Agent", "ShioriMapPublisher/2.0")
    conn.putheader("Content-Type", "application/octet-stream")
    conn.putheader("Content-Length", str(file_size))
    conn.endheaders()

    sent = 0
    with open(file_path, "rb") as f:
        while True:
            buf = f.read(4 * 1024 * 1024)
            if not buf:
                break
            conn.send(buf)
            sent += len(buf)
    resp = conn.getresponse()
    body = resp.read()
    conn.close()
    if resp.status not in (200, 201):
        raise RuntimeError(f"Upload failed for {asset_name}: HTTP {resp.status} {body[:300]!r}")
    print(f"  [OK] Uploaded {asset_name} in {time.time() - t0:.1f}s", flush=True)
    return json.loads(body)


def prepare_micro_deltas(release_dir: str, prev_release_dir: str | None, stage_dir: str, notes: str) -> tuple[dict, list[tuple[str, str]]]:
    """Generates gzip variants + tile-level PMTiles delta + SHPATCH1 block deltas into stage_dir."""
    with open(os.path.join(release_dir, "manifest.json"), "r", encoding="utf-8") as f:
        manifest = json.load(f)
    if notes:
        manifest["release_notes"] = notes

    prev_manifest = None
    if prev_release_dir and os.path.exists(os.path.join(prev_release_dir, "manifest.json")):
        with open(os.path.join(prev_release_dir, "manifest.json"), "r", encoding="utf-8") as f:
            prev_manifest = json.load(f)

    extra_artifacts: list[tuple[str, str]] = []  # (relative_path, local_disk_path)
    ver_tag = manifest.get("pack_version", "latest").replace("/", "_")
    os.makedirs(os.path.join(stage_dir, "deltas"), exist_ok=True)

    for fname, entry in (manifest.get("files") or {}).items():
        new_fp = os.path.join(release_dir, fname)
        if not os.path.exists(new_fp):
            continue

        # 1. Gzip fast-transfer for compact SQLite/asset modules (<= 25 MB, e.g. alerts.sqlite -> ~300 KB!)
        if fname.endswith(".sqlite") and entry["size"] <= 25 * 1024 * 1024:
            gz_rel = f"{fname}.gz"
            gz_path = os.path.join(stage_dir, gz_rel)
            gz_size, gz_sha = build_gzip_variant(new_fp, gz_path)
            if gz_size < entry["size"]:
                entry["gzip"] = {"file": gz_rel, "size": gz_size, "sha256": gz_sha}
                extra_artifacts.append((gz_rel, gz_path))

        # 2. Micro-delta against previous release directory (tile overlay for PMTiles, SHPATCH1 for snet/sqlite)
        if prev_release_dir and prev_manifest:
            old_entry = (prev_manifest.get("files") or {}).get(fname)
            old_fp = os.path.join(prev_release_dir, fname)
            if old_entry and os.path.exists(old_fp) and old_entry["sha256"].lower() != entry["sha256"].lower():
                short_old = old_entry["sha256"][:8]
                if fname == "basemap.pmtiles":
                    rel = f"deltas/basemap_{short_old}_to_{ver_tag}.pmtiles"
                    out_fp = os.path.join(stage_dir, rel)
                    changed_cnt, _ = build_pmtiles_tile_delta(old_fp, new_fp, out_fp)
                    if changed_cnt > 0 and os.path.getsize(out_fp) < entry["size"] * 0.85:
                        entry.setdefault("deltas", []).append({
                            "from_sha256": old_entry["sha256"],
                            "kind": "pmtiles_overlay",
                            "file": rel,
                            "size": os.path.getsize(out_fp),
                            "sha256": sha256_file(out_fp),
                        })
                        extra_artifacts.append((rel, out_fp))
                elif fname in ("routing.snet", "search.sqlite"):
                    stem = fname.split(".")[0]
                    rel = f"deltas/{stem}_{short_old}_to_{ver_tag}.shpatch"
                    out_fp = os.path.join(stage_dir, rel)
                    psz = build_shpatch1(old_fp, new_fp, out_fp)
                    if psz < entry["size"] * 0.70:
                        entry.setdefault("deltas", []).append({
                            "from_sha256": old_entry["sha256"],
                            "kind": "block_patch",
                            "file": rel,
                            "size": psz,
                            "sha256": sha256_file(out_fp),
                        })
                        extra_artifacts.append((rel, out_fp))

    out_manifest_path = os.path.join(stage_dir, "manifest.json")
    with open(out_manifest_path, "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)
    return manifest, extra_artifacts


# ---------------------------------------------------------------------------
# 3b. Pure-Python AWS SigV4 Cloudflare R2 Uploader (Zero Dependencies, 64MB Multipart)
# ---------------------------------------------------------------------------

def load_dotenv_file(path: str) -> dict[str, str]:
    env: dict[str, str] = {}
    if not path or not os.path.exists(path):
        return env
    with open(path, "r", encoding="utf-8") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip().strip('"').strip("'")
    return env


class R2S3Client:
    """Zero-dependency Cloudflare R2 S3-compatible client (AWS SigV4, region='auto', 64MB multipart)."""

    def __init__(self, account_id: str, bucket: str, access_key: str, secret_key: str):
        self.account_id = account_id.strip()
        self.bucket = bucket.strip()
        self.access_key = access_key.strip()
        self.secret_key = secret_key.strip()
        self.host = f"{self.account_id}.r2.cloudflarestorage.com"
        self.region = "auto"
        self.service = "s3"

    @staticmethod
    def _sign(key: bytes, msg: str) -> bytes:
        return hmac.new(key, msg.encode("utf-8"), hashlib.sha256).digest()

    def _signing_key(self, date_stamp: str) -> bytes:
        k_date = self._sign(("AWS4" + self.secret_key).encode("utf-8"), date_stamp)
        k_region = self._sign(k_date, self.region)
        k_service = self._sign(k_region, self.service)
        return self._sign(k_service, "aws4_request")

    def _signed_headers(
        self,
        method: str,
        canonical_uri: str,
        query_params: dict[str, str] | None,
        payload_hash: str,
        extra_headers: dict[str, str] | None = None,
    ) -> tuple[str, dict[str, str]]:
        now = datetime.datetime.now(datetime.timezone.utc)
        amz_date = now.strftime("%Y%m%dT%H%M%SZ")
        date_stamp = now.strftime("%Y%m%d")

        qp = query_params or {}
        canonical_query = "&".join(
            f"{urllib.parse.quote(k, safe='-_.~')}={urllib.parse.quote(str(qp[k]), safe='-_.~')}"
            for k in sorted(qp.keys())
        )

        hdrs = {
            "host": self.host,
            "x-amz-content-sha256": payload_hash,
            "x-amz-date": amz_date,
        }
        if extra_headers:
            for k, v in extra_headers.items():
                hdrs[k.lower()] = v

        signed_keys = sorted(hdrs.keys())
        canonical_headers = "".join(f"{k}:{hdrs[k].strip()}\n" for k in signed_keys)
        signed_headers_str = ";".join(signed_keys)
        canonical_request = "\n".join([
            method,
            canonical_uri,
            canonical_query,
            canonical_headers,
            signed_headers_str,
            payload_hash,
        ])
        scope = f"{date_stamp}/{self.region}/{self.service}/aws4_request"
        string_to_sign = "\n".join([
            "AWS4-HMAC-SHA256",
            amz_date,
            scope,
            hashlib.sha256(canonical_request.encode("utf-8")).hexdigest(),
        ])
        signature = hmac.new(self._signing_key(date_stamp), string_to_sign.encode("utf-8"), hashlib.sha256).hexdigest()
        auth = (
            f"AWS4-HMAC-SHA256 Credential={self.access_key}/{scope}, "
            f"SignedHeaders={signed_headers_str}, Signature={signature}"
        )

        out_headers = dict(hdrs)
        out_headers["Authorization"] = auth
        path_with_query = canonical_uri + ("?" + canonical_query if canonical_query else "")
        return path_with_query, out_headers

    def _object_uri(self, key: str) -> str:
        encoded_key = "/".join(urllib.parse.quote(seg, safe="-_.~") for seg in key.lstrip("/").split("/"))
        return f"/{self.bucket}/{encoded_key}"

    def _request(
        self,
        method: str,
        key: str,
        query_params: dict[str, str] | None = None,
        body: bytes = b"",
        content_type: str | None = None,
        timeout: int = 180,
    ) -> tuple[int, dict[str, str], bytes]:
        payload_hash = hashlib.sha256(body).hexdigest()
        extra = {}
        if content_type:
            extra["content-type"] = content_type
        if body or method in ("PUT", "POST"):
            extra["content-length"] = str(len(body))
        path_q, headers = self._signed_headers(method, self._object_uri(key), query_params, payload_hash, extra)
        conn = http.client.HTTPSConnection(self.host, timeout=timeout)
        try:
            conn.request(method, path_q, body=body if body else None, headers=headers)
            resp = conn.getresponse()
            data = resp.read()
            resp_headers = {k.lower(): v for k, v in resp.getheaders()}
            return resp.status, resp_headers, data
        finally:
            conn.close()

    def get_object(self, key: str) -> bytes | None:
        status, _, data = self._request("GET", key)
        if status == 404:
            return None
        if status != 200:
            raise RuntimeError(f"R2 GET {key} failed: HTTP {status} {data[:300]!r}")
        return data

    def head_object_size(self, key: str) -> int | None:
        status, hdrs, _ = self._request("HEAD", key)
        if status == 404:
            return None
        if status == 200:
            return int(hdrs.get("content-length", -1))
        return None

    def delete_object(self, key: str):
        status, _, data = self._request("DELETE", key)
        if status not in (200, 204, 404):
            raise RuntimeError(f"R2 DELETE {key} failed: HTTP {status} {data[:300]!r}")

    def list_objects(self, prefix: str = "") -> list[tuple[str, int]]:
        """Lists (key, size_bytes) for all objects in the bucket via S3 ListObjectsV2."""
        items: list[tuple[str, int]] = []
        token: str | None = None
        while True:
            qp = {"list-type": "2"}
            if prefix:
                qp["prefix"] = prefix
            if token:
                qp["continuation-token"] = token
            payload_hash = hashlib.sha256(b"").hexdigest()
            path_q, headers = self._signed_headers("GET", f"/{self.bucket}", qp, payload_hash)
            conn = http.client.HTTPSConnection(self.host, timeout=60)
            try:
                conn.request("GET", path_q, headers=headers)
                resp = conn.getresponse()
                data = resp.read()
                if resp.status != 200:
                    raise RuntimeError(f"R2 ListObjectsV2 failed: HTTP {resp.status} {data[:300]!r}")
            finally:
                conn.close()
            root = ET.fromstring(data)
            for c in root.iter():
                if c.tag.endswith("Contents"):
                    k = next((ch.text for ch in c if ch.tag.endswith("Key")), None)
                    sz = next((int(ch.text or "0") for ch in c if ch.tag.endswith("Size")), 0)
                    if k:
                        items.append((k, sz))
            is_trunc = next((el.text for el in root.iter() if el.tag.endswith("IsTruncated")), "false")
            if is_trunc != "true":
                break
            token = next((el.text for el in root.iter() if el.tag.endswith("NextContinuationToken")), None)
            if not token:
                break
        return items

    def put_bytes(self, key: str, data: bytes, content_type: str = "application/octet-stream"):
        status, _, resp = self._request("PUT", key, body=data, content_type=content_type, timeout=180)
        if status not in (200, 201):
            raise RuntimeError(f"R2 PUT {key} failed: HTTP {status} {resp[:300]!r}")

    def put_file(self, key: str, local_path: str, content_type: str = "application/octet-stream"):
        file_size = os.path.getsize(local_path)
        t0 = time.time()
        # Small files (<= 32 MB): single direct PUT with full SHA-256 verification
        if file_size <= 32 * 1024 * 1024:
            with open(local_path, "rb") as f:
                data = f.read()
            status, _, resp = self._request("PUT", key, body=data, content_type=content_type, timeout=300)
            if status not in (200, 201):
                raise RuntimeError(f"R2 PUT {key} failed: HTTP {status} {resp[:300]!r}")
            print(f"  [R2 OK] {key} ({file_size / 1_048_576:.2f} MB) in {time.time() - t0:.1f}s", flush=True)
            return

        # Large files (> 32 MB): resilient 64 MB S3 Multipart Upload with per-part SHA-256 & 3x retry
        part_size = 64 * 1024 * 1024
        total_parts = (file_size + part_size - 1) // part_size
        print(f"  [R2 Multipart] {key} ({file_size / 1_048_576:.1f} MB, {total_parts} parts) ...", flush=True)

        st, _, init_xml = self._request("POST", key, query_params={"uploads": ""}, content_type=content_type)
        if st != 200:
            raise RuntimeError(f"R2 InitiateMultipartUpload failed for {key}: HTTP {st} {init_xml[:300]!r}")
        root = ET.fromstring(init_xml)
        upload_id = next((el.text for el in root.iter() if el.tag.endswith("UploadId")), None)
        if not upload_id:
            raise RuntimeError(f"Missing UploadId in R2 response: {init_xml[:300]!r}")

        completed_parts: list[tuple[int, str]] = []
        try:
            with open(local_path, "rb") as f:
                for part_num in range(1, total_parts + 1):
                    chunk = f.read(part_size)
                    etag = None
                    for attempt in range(1, 4):
                        try:
                            pst, phdrs, pbody = self._request(
                                "PUT",
                                key,
                                query_params={"partNumber": str(part_num), "uploadId": upload_id},
                                body=chunk,
                                timeout=300,
                            )
                            if pst in (200, 201) and "etag" in phdrs:
                                etag = phdrs["etag"]
                                break
                            raise RuntimeError(f"HTTP {pst} {pbody[:200]!r}")
                        except Exception as exc:
                            if attempt == 3:
                                raise RuntimeError(f"Part {part_num}/{total_parts} failed after 3 attempts: {exc}") from exc
                            print(f"    [Retry {attempt}/3] {key} part {part_num}: {exc}", flush=True)
                            time.sleep(2 * attempt)
                    completed_parts.append((part_num, etag or ""))
                    sent = min(file_size, part_num * part_size)
                    mbps = (sent / 1_048_576.0) / max(0.01, time.time() - t0)
                    print(
                        f"    {key}: part {part_num}/{total_parts} ({sent * 100.0 / file_size:5.1f}%, {mbps:.1f} MB/s)",
                        flush=True,
                    )

            xml_parts = "".join(
                f"<Part><PartNumber>{pn}</PartNumber><ETag>{et}</ETag></Part>"
                for pn, et in completed_parts
            )
            complete_body = f"<CompleteMultipartUpload>{xml_parts}</CompleteMultipartUpload>".encode("utf-8")
            cst, _, cbody = self._request(
                "POST",
                key,
                query_params={"uploadId": upload_id},
                body=complete_body,
                content_type="application/xml",
            )
            if cst != 200:
                raise RuntimeError(f"R2 CompleteMultipartUpload failed for {key}: HTTP {cst} {cbody[:300]!r}")
            print(f"  [R2 OK] {key} uploaded in {time.time() - t0:.1f}s", flush=True)
        except Exception:
            try:
                self._request("DELETE", key, query_params={"uploadId": upload_id})
            except Exception:
                pass
            raise


def apply_manifest_metadata(
    manifest: dict,
    latest_app: dict | None = None,
    reports: dict | None = None,
    remote_manifest: dict | None = None,
    preserve_remote_meta: bool = True,
) -> dict:
    """Merges optional latest_app (Contract A) and reports (Contract B) metadata into manifest."""
    if preserve_remote_meta and isinstance(remote_manifest, dict):
        if latest_app is None and isinstance(remote_manifest.get("latest_app"), dict):
            manifest["latest_app"] = dict(remote_manifest["latest_app"])
        if reports is None and isinstance(remote_manifest.get("reports"), dict):
            manifest["reports"] = dict(remote_manifest["reports"])

    if latest_app is not None:
        merged_app = dict(manifest.get("latest_app") or {})
        for k, v in latest_app.items():
            if v is not None and v != "":
                merged_app[k] = v
        if merged_app:
            manifest["latest_app"] = merged_app

    if reports is not None:
        merged_reports = dict(manifest.get("reports") or {})
        for k, v in reports.items():
            if v is not None:
                merged_reports[k] = v
        if merged_reports:
            manifest["reports"] = merged_reports

    return manifest


def publish_to_r2(
    release_dir: str,
    stage_dir: str,
    manifest: dict,
    extra_artifacts: list[tuple[str, str]],
    env_file: str,
    prefix: str = "",
    latest_app: dict | None = None,
    reports: dict | None = None,
    preserve_remote_meta: bool = True,
    dry_run: bool = False,
) -> dict:
    file_env = load_dotenv_file(env_file)
    def cfg(key: str, default: str = "") -> str:
        return (os.environ.get(key) or file_env.get(key) or default).strip()

    account_id = cfg("R2_ACCOUNT_ID")
    bucket = cfg("R2_BUCKET", "shiori-maps")
    access_key = cfg("R2_ACCESS_KEY_ID")
    secret_key = cfg("R2_SECRET_ACCESS_KEY")
    if not (account_id and access_key and secret_key):
        raise SystemExit(
            f"Missing R2 credentials. Copy Tools/CloudflareMapHost/.env.r2.example to {env_file} "
            "and fill R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY."
        )

    clean_prefix = prefix.strip("/")
    def r2_key(rel: str) -> str:
        return f"{clean_prefix}/{rel.lstrip('/')}" if clean_prefix else rel.lstrip("/")

    r2 = R2S3Client(account_id, bucket, access_key, secret_key)
    remote_manifest = None
    manifest_r2_key = r2_key("manifest.json")
    raw_remote = r2.get_object(manifest_r2_key)
    if raw_remote:
        try:
            remote_manifest = json.loads(raw_remote.decode("utf-8"))
            print(f"[R2] Connected to private bucket '{bucket}' prefix='{clean_prefix or '/'}' (live version: {remote_manifest.get('pack_version')})")
        except Exception:
            pass
    else:
        print(f"[R2] Connected to private bucket '{bucket}' prefix='{clean_prefix or '/'}' (initial publish)")

    # Auto-populate default Worker report endpoint if SHIORI_WORKER_URL exists and no remote/explicit reports config
    effective_reports = dict(reports) if reports is not None else None
    if effective_reports is None and not (preserve_remote_meta and isinstance((remote_manifest or {}).get("reports"), dict)):
        worker_url = cfg("SHIORI_WORKER_URL").rstrip("/")
        if worker_url:
            report_path = f"/{clean_prefix}/reports" if clean_prefix else "/reports"
            effective_reports = {"endpoint_url": f"{worker_url}{report_path}", "fallback_editor_url": ""}

    apply_manifest_metadata(
        manifest,
        latest_app=latest_app,
        reports=effective_reports,
        remote_manifest=remote_manifest,
        preserve_remote_meta=preserve_remote_meta,
    )
    out_manifest_path = os.path.join(stage_dir, "manifest.json")
    with open(out_manifest_path, "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)

    # Free-tier hard storage guard (Cloudflare R2 Free Tier = 10 GB-month; enforce 8.5 GB strict ceiling across entire bucket!)
    max_storage_bytes = int(float(cfg("R2_MAX_STORAGE_GB", "8.5")) * 1_073_741_824)
    current_objects = dict(r2.list_objects())

    # Collect keys that will be referenced by the new manifest (under this prefix)
    referenced_keys = {manifest_r2_key}
    for fname, entry in (manifest.get("files") or {}).items():
        referenced_keys.add(r2_key(fname))
        if entry.get("gzip") and entry["gzip"].get("file"):
            referenced_keys.add(r2_key(entry["gzip"]["file"]))
        for d in (entry.get("deltas") or []):
            if d.get("file"):
                referenced_keys.add(r2_key(d["file"]))

    # Auto-prune ONLY unreferenced old deltas/* under THIS channel prefix so sibling channels and reports/* stay untouched
    delta_prefix = r2_key("deltas/")
    pruned_keys: list[dict] = []
    pruned_bytes = 0
    for old_key, old_sz in list(current_objects.items()):
        if old_key.startswith(delta_prefix) and old_key not in referenced_keys:
            pruned_keys.append({"key": old_key, "size": old_sz})
            pruned_bytes += old_sz
            if dry_run:
                print(f"  [Dry-Run Prune] Would remove obsolete delta {old_key} ({old_sz / 1_048_576:.2f} MB)")
            else:
                r2.delete_object(old_key)
                print(f"  [R2 Prune] Removed obsolete delta {old_key} ({old_sz / 1_048_576:.2f} MB)")
            del current_objects[old_key]

    # Project post-upload bucket size BEFORE uploading a single byte
    projected = dict(current_objects)
    for rel, local_fp in extra_artifacts:
        projected[r2_key(rel)] = os.path.getsize(local_fp)
    for fname, entry in (manifest.get("files") or {}).items():
        projected[r2_key(fname)] = int(entry["size"])
    projected[manifest_r2_key] = os.path.getsize(out_manifest_path)
    projected_total = sum(projected.values())
    exceeds_cap = projected_total > max_storage_bytes
    if exceeds_cap and not dry_run:
        raise SystemExit(
            f"[R2 Free-Tier Guard BLOCKED] Projected bucket size "
            f"{projected_total / 1_073_741_824:.2f} GB exceeds hard cap "
            f"{max_storage_bytes / 1_073_741_824:.2f} GB (Cloudflare R2 Free Tier = 10 GB). "
            f"Upload aborted to prevent charges!"
        )
    print(
        f"[R2 Free-Tier Guard] Projected total bucket storage: "
        f"{projected_total / 1_073_741_824:.2f} GB / {max_storage_bytes / 1_073_741_824:.2f} GB cap "
        f"(10.00 GB free tier, pruned {pruned_bytes / 1_048_576:.1f} MB) {'BLOCKED' if exceeds_cap else 'OK'}"
    )

    # Plan upload / skip list
    remote_files = (remote_manifest or {}).get("files") or {}
    planned_uploads: list[dict] = []
    planned_skips: list[dict] = []

    for rel, local_fp in extra_artifacts:
        planned_uploads.append({
            "key": r2_key(rel),
            "size": os.path.getsize(local_fp),
            "kind": "extra",
            "local_path": local_fp,
            "content_type": "application/gzip" if rel.endswith(".gz") else "application/octet-stream",
        })

    for fname, entry in (manifest.get("files") or {}).items():
        fp = os.path.join(release_dir, fname)
        if not os.path.exists(fp):
            continue
        rem = remote_files.get(fname)
        rk = r2_key(fname)
        remote_sz = current_objects.get(rk)
        if remote_sz is None:
            remote_sz = r2.head_object_size(rk)
        if (
            rem
            and str(rem.get("sha256", "")).lower() == str(entry.get("sha256", "")).lower()
            and remote_sz == int(entry["size"])
        ):
            planned_skips.append({"key": rk, "size": int(entry["size"]), "reason": "sha256_unchanged"})
            continue
        planned_uploads.append({
            "key": rk,
            "size": int(entry["size"]),
            "kind": "core",
            "local_path": fp,
            "content_type": "application/octet-stream",
        })

    planned_uploads.append({
        "key": manifest_r2_key,
        "size": os.path.getsize(out_manifest_path),
        "kind": "manifest",
        "local_path": out_manifest_path,
        "content_type": "application/json; charset=utf-8",
    })

    summary = {
        "dry_run": dry_run,
        "bucket": bucket,
        "prefix": clean_prefix,
        "live_version": (remote_manifest or {}).get("pack_version"),
        "target_version": manifest.get("pack_version"),
        "projected_bytes": projected_total,
        "projected_gb": round(projected_total / 1_073_741_824, 3),
        "cap_bytes": max_storage_bytes,
        "cap_gb": round(max_storage_bytes / 1_073_741_824, 3),
        "exceeds_cap": exceeds_cap,
        "pruned_bytes": pruned_bytes,
        "pruned": pruned_keys,
        "uploads": [{"key": u["key"], "size": u["size"], "kind": u["kind"]} for u in planned_uploads],
        "skips": planned_skips,
        "upload_total_bytes": sum(u["size"] for u in planned_uploads),
        "latest_app": manifest.get("latest_app"),
        "reports": manifest.get("reports"),
    }

    if dry_run:
        for u in planned_uploads:
            print(f"  [Dry-Run Upload] {u['key']} ({u['size'] / 1_048_576:.2f} MB, {u['kind']})")
        for s in planned_skips:
            print(f"  [Dry-Run Skip]   {s['key']} ({s['size'] / 1_048_576:.2f} MB unchanged)")
        print(f"[Dry-Run] Total upload: {summary['upload_total_bytes'] / 1_048_576:.2f} MB. No changes were written to R2.")
        return summary

    # 1. Upload micro-deltas, gzip variants & changed core modules
    for s in planned_skips:
        print(f"  [R2 Skip] {s['key']} unchanged ({s['size'] / 1_048_576:.1f} MB skipped)")
    for u in planned_uploads:
        if u["kind"] == "manifest":
            continue
        r2.put_file(u["key"], u["local_path"], content_type=u["content_type"])

    # 2. Upload manifest.json LAST for atomic cutover
    r2.put_file(manifest_r2_key, out_manifest_path, content_type="application/json; charset=utf-8")
    print(f"[R2] Published version '{manifest.get('pack_version')}' to private bucket '{bucket}' ({manifest_r2_key})!")
    return summary


def main():
    default_env_file = os.path.abspath(
        os.path.join(os.path.dirname(__file__), "..", "CloudflareMapHost", ".env.r2")
    )
    ap = argparse.ArgumentParser(description="Shiori Micro-Delta Map Publisher")
    ap.add_argument("--release-dir", required=True, help="Directory with latest built modules + manifest.json")
    ap.add_argument("--prev-release-dir", default="", help="Previous unpacked release directory for micro-delta generation")
    ap.add_argument("--notes", default="", help="Optional release notes")
    ap.add_argument("--export-feed-dir", default="", help="Export complete private static feed (for R2 / NAS / Worker)")
    ap.add_argument("--publish-r2", action="store_true", help="Publish directly to private Cloudflare R2 bucket")
    ap.add_argument("--dry-run", action="store_true", help="Preview R2 publish plan without uploading or deleting any object")
    ap.add_argument("--dry-run-json", default="", help="Optional path to write structured dry-run JSON summary")
    ap.add_argument("--prefix", default="", help="Optional R2 channel prefix (e.g. 'osm' -> osm/manifest.json)")
    ap.add_argument("--env-file", default=default_env_file, help="Path to .env.r2 credentials file")
    # Contract A: latest_app metadata in manifest.json
    ap.add_argument("--app-version", default="", help="Optional latest iOS app semantic version (e.g. 3.2.0)")
    ap.add_argument("--app-build", type=int, default=0, help="Optional latest iOS app build number (e.g. 43)")
    ap.add_argument("--app-released-at", default="", help="Optional latest_app ISO-8601 UTC timestamp")
    ap.add_argument("--app-notes", default="", help="Optional latest_app release notes summary")
    ap.add_argument("--app-download-url", default="", help="Optional latest_app private download URL (never commit to git)")
    # Contract B: reports endpoint metadata in manifest.json
    ap.add_argument("--report-endpoint-url", default="", help="Optional Worker/public report POST endpoint URL")
    ap.add_argument("--fallback-editor-url", default="", help="Optional fallback public MapEditor report endpoint URL")
    ap.add_argument("--no-preserve-remote-meta", action="store_true", help="Do not inherit existing latest_app/reports from remote manifest")
    ap.add_argument("--publish-github", action="store_true", help="Publish to a PRIVATE GitHub repository release")
    ap.add_argument("--repo", default=DEFAULT_PRIVATE_REPO, help="Target PRIVATE GitHub repo (default: Weiga666/Shiori-MapData)")
    ap.add_argument("--tag", default=RELEASE_TAG)
    args = ap.parse_args()

    latest_app = None
    if any([args.app_version, args.app_build > 0, args.app_notes, args.app_download_url, args.app_released_at]):
        latest_app = {}
        if args.app_version:
            latest_app["version"] = args.app_version.strip()
        if args.app_build > 0:
            latest_app["build"] = int(args.app_build)
        latest_app["released_at"] = (
            args.app_released_at.strip()
            or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        )
        if args.app_notes:
            latest_app["notes"] = args.app_notes.strip()
        if args.app_download_url:
            latest_app["download_url"] = args.app_download_url.strip()

    reports_meta = None
    if args.report_endpoint_url or args.fallback_editor_url:
        reports_meta = {
            "endpoint_url": args.report_endpoint_url.strip(),
            "fallback_editor_url": args.fallback_editor_url.strip(),
        }

    stage_dir = args.export_feed_dir or os.path.join(args.release_dir, "_delta_stage")
    os.makedirs(stage_dir, exist_ok=True)
    manifest, extra_artifacts = prepare_micro_deltas(
        args.release_dir,
        args.prev_release_dir or None,
        stage_dir,
        args.notes,
    )
    if latest_app is not None or reports_meta is not None:
        apply_manifest_metadata(manifest, latest_app=latest_app, reports=reports_meta, preserve_remote_meta=False)
        with open(os.path.join(stage_dir, "manifest.json"), "w", encoding="utf-8") as f:
            json.dump(manifest, f, ensure_ascii=False, indent=2)

    if args.export_feed_dir:
        for fname in (manifest.get("files") or {}).keys():
            src = os.path.join(args.release_dir, fname)
            dst = os.path.join(args.export_feed_dir, fname)
            if os.path.exists(src) and os.path.abspath(src) != os.path.abspath(dst):
                shutil.copy2(src, dst)
        print(f"[Feed] Exported private static feed -> {args.export_feed_dir}")

    if args.publish_r2:
        summary = publish_to_r2(
            args.release_dir,
            stage_dir,
            manifest,
            extra_artifacts,
            args.env_file,
            prefix=args.prefix,
            latest_app=latest_app,
            reports=reports_meta,
            preserve_remote_meta=not args.no_preserve_remote_meta,
            dry_run=args.dry_run,
        )
        if args.dry_run_json:
            with open(args.dry_run_json, "w", encoding="utf-8") as f:
                json.dump(summary, f, ensure_ascii=False, indent=2)

    if args.publish_github:
        if args.repo.lower() == PUBLIC_APP_REPO.lower():
            raise SystemExit(
                f"Refusing to publish map data to public app repo '{PUBLIC_APP_REPO}'. "
                f"Use a private repo such as '{DEFAULT_PRIVATE_REPO}'."
            )
        token = get_github_token()
        _, repo_info = gh_api(f"https://api.github.com/repos/{args.repo}", token)
        if not repo_info.get("private", False):
            raise SystemExit(f"Refusing to publish map data to PUBLIC repo '{args.repo}'. Make it Private first!")

        try:
            _, release = gh_api(f"https://api.github.com/repos/{args.repo}/releases/tags/{args.tag}", token)
        except urllib.error.HTTPError as e:
            if e.code != 404:
                raise
            body = json.dumps({
                "tag_name": args.tag,
                "name": "Shiori Private Map Feed",
                "body": "Private micro-delta map feed for Shiori iOS.",
            }).encode("utf-8")
            _, release = gh_api(f"https://api.github.com/repos/{args.repo}/releases", token, method="POST", payload=body)

        existing = {a["name"]: a for a in release.get("assets", [])}
        upload_url = release["upload_url"]

        def replace_asset(local_fp: str, asset_name: str):
            if asset_name in existing:
                gh_api(f"https://api.github.com/repos/{args.repo}/releases/assets/{existing[asset_name]['id']}", token, method="DELETE")
            upload_release_asset(upload_url, local_fp, asset_name, token)

        # Upload micro-deltas & gzip variants (flatten "/" -> "__" for GitHub asset naming)
        for rel, local_fp in extra_artifacts:
            replace_asset(local_fp, rel.replace("/", "__"))

        # Upload full modules only if missing or size changed
        for fname, entry in (manifest.get("files") or {}).items():
            fp = os.path.join(args.release_dir, fname)
            if not os.path.exists(fp):
                continue
            cur = existing.get(fname)
            if cur and int(cur.get("size", -1)) == int(entry["size"]):
                print(f"  [Skip] {fname} unchanged on private release")
                continue
            replace_asset(fp, fname)

        # Upload manifest.json last
        replace_asset(os.path.join(stage_dir, "manifest.json"), "manifest.json")
        print(f"[GitHub Private] Published -> github://{args.repo}/{args.tag}")


if __name__ == "__main__":
    main()
