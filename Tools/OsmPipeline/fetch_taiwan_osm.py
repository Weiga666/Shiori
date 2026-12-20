#!/usr/bin/env python3
"""Fast parallel HTTP-Range downloader for Taiwan OSM PBF (geo2day primary, Geofabrik fallback)."""
import argparse
import concurrent.futures
import os
import subprocess
import sys
import time
import urllib.request

DEFAULT_URLS = [
    "https://geo2day.com/asia/taiwan.pbf",
    "https://download.geofabrik.de/asia/taiwan-latest.osm.pbf",
]


def probe_url(url: str) -> tuple[int, bool]:
    req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "ShioriOsmBuilder/3.0"})
    with urllib.request.urlopen(req, timeout=15) as r:
        length = int(r.headers.get("Content-Length") or 0)
        accepts = (r.headers.get("Accept-Ranges") or "").lower() == "bytes"
        return length, accepts


def download_chunk(url: str, start: int, end: int, part_path: str) -> int:
    cmd = [
        "curl.exe", "-f", "-sS", "-L", "--retry", "4", "--retry-delay", "2",
        "-r", f"{start}-{end}",
        "-o", part_path,
        url,
    ]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(f"curl chunk {start}-{end} failed: {r.stderr.strip()}")
    return os.path.getsize(part_path)


def main() -> None:
    parser = argparse.ArgumentParser(description="Download Taiwan OSM PBF using parallel HTTP ranges.")
    parser.add_argument("--out", required=True, help="Output .osm.pbf path")
    parser.add_argument("--url", default="", help="Override source URL")
    parser.add_argument("--workers", type=int, default=6, help="Parallel range workers")
    args = parser.parse_args()

    urls = [args.url] if args.url else DEFAULT_URLS
    chosen_url = None
    total_size = 0
    for u in urls:
        try:
            sz, ok = probe_url(u)
            if sz > 50_000_000:
                chosen_url = u
                total_size = sz
                print(f"[OSM] Selected {u} ({sz / 1048576:.2f} MB, ranges={ok})", flush=True)
                break
        except Exception as e:
            print(f"[OSM] Probe {u} failed: {e}", flush=True)

    if not chosen_url:
        raise SystemExit("No working Taiwan OSM PBF mirror found")

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    t0 = time.time()
    n_chunks = max(1, args.workers * 4)  # 24 chunks (~13 MB each) for smooth parallelism & fast retry
    chunk_sz = (total_size + n_chunks - 1) // n_chunks
    parts: list[tuple[int, int, str]] = []
    for i in range(n_chunks):
        s = i * chunk_sz
        e = min(total_size - 1, s + chunk_sz - 1)
        if s > e:
            break
        parts.append((s, e, f"{args.out}.chunk{i:03d}"))

    done_bytes = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as ex:
        fut_map = {ex.submit(download_chunk, chosen_url, s, e, p): (i, s, e, p) for i, (s, e, p) in enumerate(parts)}
        for fut in concurrent.futures.as_completed(fut_map):
            idx, s, e, p = fut_map[fut]
            got = fut.result()
            expected = e - s + 1
            if got != expected:
                raise RuntimeError(f"Chunk {idx} size mismatch: got {got}, expected {expected}")
            done_bytes += got
            dt = max(0.1, time.time() - t0)
            print(
                f"[OSM] {done_bytes / 1048576:.1f} / {total_size / 1048576:.1f} MB "
                f"({done_bytes * 100.0 / total_size:.1f}%, {done_bytes / 1048576 / dt:.2f} MB/s)",
                flush=True,
            )

    tmp_out = args.out + ".assembling"
    with open(tmp_out, "wb") as out_f:
        for _, _, p in parts:
            with open(p, "rb") as pf:
                while True:
                    buf = pf.read(4 * 1024 * 1024)
                    if not buf:
                        break
                    out_f.write(buf)
            os.remove(p)

    os.replace(tmp_out, args.out)
    print(f"[OSM] Done! {args.out} ({os.path.getsize(args.out) / 1048576:.2f} MB) in {time.time() - t0:.1f}s", flush=True)


if __name__ == "__main__":
    main()
