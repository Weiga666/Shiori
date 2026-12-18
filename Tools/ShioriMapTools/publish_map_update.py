#!/usr/bin/env python3
"""
Shiori Modular Map Release Publisher & Delta Patch Packager.

Usage:
  1. Generate a compact offline delta patch (.smap) containing ONLY modules that changed
     compared to a baseline manifest (or previous .smap):
       python publish_map_update.py --release-dir <dir> --prev-manifest <old_manifest.json> --patch-out <ShioriMap-Patch-vX.smap>

  2. Publish modular assets directly to GitHub Release `map-latest` on Weiga666/Shiori
     (uploads ONLY modules whose SHA-256 changed vs the currently live remote manifest.json!):
       python publish_map_update.py --release-dir <dir> --publish-github --notes "修正縮小道路點狀化與台北主要幹道顯示"
"""

import argparse
import hashlib
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile

REPO = "Weiga666/Shiori"
RELEASE_TAG = "map-latest"
CORE_MODULES = ["basemap.pmtiles", "routing.snet", "search.sqlite", "alerts.sqlite", "junctions.spack"]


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
    raise RuntimeError("Cannot obtain GitHub token from GITHUB_TOKEN or git credential helper.")


def gh_api(url: str, token: str, method: str = "GET", payload: bytes | None = None,
           content_type: str = "application/json", timeout: int = 120):
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "User-Agent": "ShioriMapPublisher/1.0",
    }
    if payload is not None:
        headers["Content-Type"] = content_type
    req = urllib.request.Request(url, data=payload, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read()
        return resp.status, (json.loads(raw) if raw and "json" in resp.headers.get("Content-Type", "") else raw)


def upload_release_asset(upload_url_template: str, file_path: str, asset_name: str, token: str):
    """Streams large files (up to 2 GiB) cleanly to GitHub Releases without loading entire file into RAM."""
    import http.client

    base = upload_url_template.split("{", 1)[0]
    full_url = f"{base}?name={urllib.parse.quote(asset_name)}"
    parsed = urllib.parse.urlparse(full_url)
    file_size = os.path.getsize(file_path)

    print(f"  [Upload] {asset_name} ({file_size / 1_048_576:.2f} MB) -> {RELEASE_TAG} ...", flush=True)
    t0 = time.time()

    conn = http.client.HTTPSConnection(parsed.netloc, timeout=600)
    path_with_query = parsed.path + ("?" + parsed.query if parsed.query else "")
    conn.putrequest("POST", path_with_query)
    conn.putheader("Authorization", f"Bearer {token}")
    conn.putheader("Accept", "application/vnd.github+json")
    conn.putheader("User-Agent", "ShioriMapPublisher/1.0")
    conn.putheader("Content-Type", "application/octet-stream")
    conn.putheader("Content-Length", str(file_size))
    conn.endheaders()

    sent = 0
    last_print = t0
    chunk_size = 4 * 1024 * 1024
    with open(file_path, "rb") as f:
        while True:
            buf = f.read(chunk_size)
            if not buf:
                break
            conn.send(buf)
            sent += len(buf)
            now = time.time()
            if file_size > 20 * 1024 * 1024 and (now - last_print >= 5.0 or sent == file_size):
                pct = sent * 100.0 / file_size
                mbps = (sent / 1_048_576.0) / max(0.01, now - t0)
                print(f"    {asset_name}: {pct:5.1f}% ({sent / 1_048_576:.1f}/{file_size / 1_048_576:.1f} MB, {mbps:.1f} MB/s)", flush=True)
                last_print = now

    resp = conn.getresponse()
    body = resp.read()
    conn.close()
    if resp.status not in (200, 201):
        raise RuntimeError(f"Upload failed for {asset_name}: HTTP {resp.status} {body[:400]!r}")
    elapsed = time.time() - t0
    print(f"  [OK] Uploaded {asset_name} in {elapsed:.1f}s", flush=True)
    return json.loads(body)


def load_manifest_from_path(path: str) -> dict:
    if path.lower().endswith(".smap") or path.lower().endswith(".zip"):
        with zipfile.ZipFile(path, "r") as zf:
            return json.loads(zf.read("manifest.json").decode("utf-8"))
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def compute_changed_modules(new_manifest: dict, old_manifest: dict | None) -> tuple[list[str], list[str]]:
    new_files = new_manifest.get("files") or {}
    old_files = (old_manifest or {}).get("files") or {}
    changed = []
    unchanged = []
    for name, entry in new_files.items():
        old_entry = old_files.get(name)
        if (
            old_entry
            and str(old_entry.get("sha256", "")).lower() == str(entry.get("sha256", "")).lower()
            and int(old_entry.get("size", -1)) == int(entry.get("size", -2))
        ):
            unchanged.append(name)
        else:
            changed.append(name)
    return changed, unchanged


def build_delta_patch_smap(release_dir: str, manifest: dict, changed_modules: list[str], out_path: str):
    patch_manifest = dict(manifest)
    patch_manifest["update_mode"] = "delta"
    patch_manifest["changed_files"] = list(changed_modules)

    t0 = time.time()
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_STORED, allowZip64=True) as zf:
        zf.writestr("manifest.json", json.dumps(patch_manifest, ensure_ascii=False, indent=2).encode("utf-8"))
        for name in changed_modules:
            fp = os.path.join(release_dir, name)
            if not os.path.exists(fp):
                raise FileNotFoundError(f"Missing module {fp}")
            zf.write(fp, arcname=name)
            print(f"  [Patch] + {name} ({os.path.getsize(fp) / 1_048_576:.2f} MB)")
    print(
        f"[ShioriMapPublisher] Wrote delta patch {out_path} "
        f"({os.path.getsize(out_path) / 1_048_576:.2f} MB) in {time.time() - t0:.2f}s"
    )


def publish_to_github_release(release_dir: str, manifest: dict, repo: str, tag: str):
    token = get_github_token()

    # 1. Fetch or create release
    release = None
    try:
        _, release = gh_api(f"https://api.github.com/repos/{repo}/releases/tags/{tag}", token)
        print(f"[GitHub] Found existing release '{tag}' (id={release['id']}, {len(release.get('assets', []))} assets)")
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
        body = json.dumps({
            "tag_name": tag,
            "target_commitish": "main",
            "name": "Shiori Offline Map Live Feed (Taiwan)",
            "body": (
                "Shiori App 內一鍵差異線上圖資更新源（自動依 SHA-256 比對，僅下載變動模組）。\n\n"
                f"最新版本：`{manifest.get('pack_version', '')}`"
            ),
            "draft": False,
            "prerelease": False,
        }).encode("utf-8")
        _, release = gh_api(f"https://api.github.com/repos/{repo}/releases", token, method="POST", payload=body)
        print(f"[GitHub] Created release '{tag}' (id={release['id']})")

    existing_assets = {a["name"]: a for a in release.get("assets", [])}
    upload_url = release["upload_url"]

    # 2. Fetch currently live remote manifest.json (if present) to skip unchanged modules!
    remote_manifest = None
    if "manifest.json" in existing_assets:
        try:
            dl_url = existing_assets["manifest.json"]["browser_download_url"]
            req = urllib.request.Request(dl_url, headers={"User-Agent": "ShioriMapPublisher/1.0"})
            with urllib.request.urlopen(req, timeout=30) as r:
                remote_manifest = json.loads(r.read().decode("utf-8"))
        except Exception as exc:
            print(f"  [Warn] Could not read remote manifest.json ({exc}); will verify against asset sizes.")

    # Ensure every file in manifest actually exists on remote release; if not present, mark changed
    changed, unchanged = compute_changed_modules(manifest, remote_manifest)
    really_upload = []
    for name in (manifest.get("files") or {}).keys():
        asset = existing_assets.get(name)
        expected_size = int(manifest["files"][name]["size"])
        if name in changed or asset is None or int(asset.get("size", -1)) != expected_size:
            really_upload.append(name)

    skipped = [n for n in (manifest.get("files") or {}).keys() if n not in really_upload]
    print(f"[GitHub] Modules to upload: {really_upload}")
    print(f"[GitHub] Unchanged modules skipped on CDN: {skipped}")

    # 3. Upload changed modules FIRST (delete old asset of same name right before replacing)
    for name in really_upload:
        fp = os.path.join(release_dir, name)
        if name in existing_assets:
            aid = existing_assets[name]["id"]
            gh_api(f"https://api.github.com/repos/{repo}/releases/assets/{aid}", token, method="DELETE")
        upload_release_asset(upload_url, fp, name, token)

    # 4. Upload manifest.json LAST so clients never see a manifest pointing to half-uploaded modules!
    tmp_manifest_path = os.path.join(release_dir, "manifest.json")
    with open(tmp_manifest_path, "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)
    if "manifest.json" in existing_assets:
        aid = existing_assets["manifest.json"]["id"]
        gh_api(f"https://api.github.com/repos/{repo}/releases/assets/{aid}", token, method="DELETE")
    upload_release_asset(upload_url, tmp_manifest_path, "manifest.json", token)

    # 5. Update release description with latest version & notes
    notes = manifest.get("release_notes") or ""
    file_lines = "\n".join(
        f"- `{k}`: {v['size'] / 1_048_576:.2f} MB (`{v['sha256'][:12]}…`)"
        for k, v in (manifest.get("files") or {}).items()
    )
    patch_body = json.dumps({
        "name": f"Shiori Map Live Feed ({manifest.get('pack_version', '')})",
        "body": (
            f"Shiori App 內一鍵線上差異圖資更新源（僅下載 SHA-256 變動的模組）。\n\n"
            f"- **最新版本**：`{manifest.get('pack_version', '')}`\n"
            f"- **建置時間**：`{manifest.get('built_at', '')}`\n"
            + (f"- **更新說明**：{notes}\n" if notes else "")
            + f"\n### 模組清單\n{file_lines}\n"
        ),
    }).encode("utf-8")
    gh_api(f"https://api.github.com/repos/{repo}/releases/{release['id']}", token, method="PATCH", payload=patch_body)
    print(
        f"[GitHub] Published live feed: "
        f"https://github.com/{repo}/releases/download/{tag}/manifest.json"
    )


def main():
    ap = argparse.ArgumentParser(description="Shiori Modular Map Publisher & Delta Patch Packager")
    ap.add_argument("--release-dir", required=True, help="Directory containing built manifest.json & map modules")
    ap.add_argument("--notes", default="", help="Optional release notes stored in manifest.json")
    ap.add_argument("--prev-manifest", default="", help="Previous manifest.json or .smap to diff against for delta patch")
    ap.add_argument("--patch-out", default="", help="Output path for compact offline delta patch .smap")
    ap.add_argument("--publish-github", action="store_true", help="Publish changed modules + manifest to GitHub Release")
    ap.add_argument("--repo", default=REPO)
    ap.add_argument("--tag", default=RELEASE_TAG)
    args = ap.parse_args()

    manifest_path = os.path.join(args.release_dir, "manifest.json")
    manifest = load_manifest_from_path(manifest_path)
    if args.notes:
        manifest["release_notes"] = args.notes
        with open(manifest_path, "w", encoding="utf-8") as f:
            json.dump(manifest, f, ensure_ascii=False, indent=2)

    if args.patch_out:
        prev = load_manifest_from_path(args.prev_manifest) if args.prev_manifest else None
        changed, unchanged = compute_changed_modules(manifest, prev)
        print(f"[Diff] Changed modules: {changed} | Unchanged: {unchanged}")
        if not changed:
            print("[Diff] No modules changed compared to baseline; skipping patch.")
        else:
            build_delta_patch_smap(args.release_dir, manifest, changed, args.patch_out)

    if args.publish_github:
        publish_to_github_release(args.release_dir, manifest, args.repo, args.tag)


if __name__ == "__main__":
    main()
