#!/usr/bin/env python3
"""
Shiori Junction Image Packer (.spack) & Release Bundler (.smap)

Packs custom-drawn junction illustration images (.webp / .png / .jpg) into a
zero-copy mmap SPACK001 archive (`junctions.spack`) for Shiori.

- Supports incremental / partial sets: intersections not yet included in `.spack`
  automatically render Shiori's Top-Down Tactical Fallback View on iOS.
- Optionally converts PNG/JPG to high-clarity WebP (default q85) via Pillow.
- Can also package a release folder into a single uncompressed `.smap` bundle
  for 1-tap Files App import into Shiori.

Examples:
  python pack_junctions.py ./my_drawn_junctions ./junctions.spack --convert-webp --quality 85 --tag 2026.12.17
  python pack_junctions.py --bundle-smap ./Shiori_MapReleases/2026.12.17 ./ShioriMap-2026.12.17.smap
"""

import argparse
import io
import os
import re
import struct
import sys
import zipfile
from pathlib import Path

SPACK_MAGIC = b"SPACK001"
SUPPORTED_EXTS = {".webp": 1, ".png": 2, ".jpg": 3, ".jpeg": 3}


KEY_PATTERN = re.compile(r"^j_[a-z]+_\d{4}$")


def normalize_key(path: Path) -> str:
    # Single naming rule: the filename stem IS the junction key, exactly (e.g. "j_tpe_0001.webp").
    stem = path.stem
    return stem if KEY_PATTERN.match(stem) else ""


def fnv1a_64(text: str) -> int:
    h = 14695981039346656037
    for b in text.encode("utf-8"):
        h ^= b
        h = (h * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    return h


def load_image_bytes(path: Path, convert_webp: bool, quality: int, max_width: int) -> tuple[bytes, int]:
    ext = path.suffix.lower()
    if not convert_webp and max_width <= 0:
        return path.read_bytes(), SUPPORTED_EXTS[ext]

    try:
        from PIL import Image
    except ImportError:
        print("ERROR: Pillow is required for --convert-webp or --max-width (pip install pillow)", file=sys.stderr)
        sys.exit(1)

    with Image.open(path) as img:
        if max_width > 0 and img.width > max_width:
            ratio = max_width / float(img.width)
            new_h = max(1, int(round(img.height * ratio)))
            img = img.resize((max_width, new_h), Image.Resampling.LANCZOS)

        buf = io.BytesIO()
        if convert_webp:
            if img.mode not in ("RGB", "RGBA"):
                img = img.convert("RGBA" if "A" in img.getbands() else "RGB")
            img.save(buf, format="WEBP", quality=quality, method=6)
            return buf.getvalue(), 1
        else:
            fmt = "PNG" if ext == ".png" else ("WEBP" if ext == ".webp" else "JPEG")
            img.save(buf, format=fmt)
            return buf.getvalue(), SUPPORTED_EXTS[ext]


def pack_spack(input_dir: Path, out_path: Path, convert_webp: bool, quality: int, max_width: int, tag: str) -> None:
    files = sorted(
        p for p in input_dir.rglob("*")
        if p.is_file() and p.suffix.lower() in SUPPORTED_EXTS
    )
    if not files:
        print(f"No supported images (.webp/.png/.jpg) found in {input_dir}", file=sys.stderr)
        sys.exit(1)

    dedup: dict[str, tuple[int, bytes, int]] = {}
    seen: dict[str, Path] = {}
    invalid: list[Path] = []
    duplicates: list[tuple[Path, Path]] = []
    for p in files:
        key = normalize_key(p)
        if not key:
            invalid.append(p)
            continue
        if key in seen:
            duplicates.append((seen[key], p))
            continue
        seen[key] = p
    if invalid or duplicates:
        for p in invalid:
            print(f"ERROR: filename is not a junction key (expected j_<area>_<4 digits>.<ext>): {p}", file=sys.stderr)
        for a, b in duplicates:
            print(f"ERROR: same junction key in more than one file: {a} / {b}", file=sys.stderr)
        sys.exit(1)
    for key, p in seen.items():
        blob, fmt = load_image_bytes(p, convert_webp, quality, max_width)
        dedup[key] = (fnv1a_64(key), blob, fmt)

    records = sorted(dedup.items(), key=lambda kv: (kv[1][0], kv[0]))
    entry_count = len(records)

    string_pool = bytearray()
    data_pool = bytearray()
    index_entries = []

    for key, (h, blob, fmt) in records:
        key_bytes = key.encode("utf-8")
        key_off = len(string_pool)
        string_pool.extend(key_bytes)
        data_off = len(data_pool)
        data_pool.extend(blob)
        index_entries.append((h, key_off, len(key_bytes), data_off, len(blob), fmt))

    index_offset = 64
    string_pool_offset = index_offset + entry_count * 32
    raw_data_offset = string_pool_offset + len(string_pool)
    data_offset = (raw_data_offset + 7) & ~7
    pad_len = data_offset - raw_data_offset

    tag_bytes = tag.encode("utf-8")[:23]
    tag_padded = tag_bytes + b"\x00" * (24 - len(tag_bytes))

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("wb") as f:
        f.write(struct.pack(
            "<8sIIQQQ24s",
            SPACK_MAGIC, 1, entry_count, index_offset, string_pool_offset, data_offset, tag_padded
        ))
        for h, koff, klen, doff, dsz, fmt in index_entries:
            f.write(struct.pack("<QIIQIB3s", h, koff, klen, doff, dsz, fmt, b"\x00\x00\x00"))
        f.write(string_pool)
        if pad_len:
            f.write(b"\x00" * pad_len)
        f.write(data_pool)

    size_mb = out_path.stat().st_size / (1024.0 * 1024.0)
    print(f"[pack_junctions] Packed {entry_count} images -> {out_path} ({size_mb:.2f} MB, tag='{tag}')")


def bundle_smap(release_dir: Path, out_smap: Path) -> None:
    required = ["manifest.json", "routing.snet", "basemap.pmtiles", "search.sqlite", "alerts.sqlite"]
    optional = ["junctions.spack"]
    missing = [name for name in required if not (release_dir / name).is_file()]
    if missing:
        print(f"ERROR: Missing required release files in {release_dir}: {', '.join(missing)}", file=sys.stderr)
        sys.exit(1)

    out_smap.parent.mkdir(parents=True, exist_ok=True)
    # Use ZIP_STORED because basemap.pmtiles & WebP assets are already compressed;
    # zero-compression enables ultra-fast streaming unpack on iOS!
    with zipfile.ZipFile(out_smap, "w", compression=zipfile.ZIP_STORED) as zf:
        for name in required + optional:
            fp = release_dir / name
            if fp.is_file():
                zf.write(fp, arcname=name)
                print(f"  + {name} ({fp.stat().st_size / (1024*1024):.2f} MB)")

    print(f"[pack_junctions] Created Shiori Map Bundle: {out_smap} ({out_smap.stat().st_size / (1024*1024):.2f} MB)")


def main() -> None:
    parser = argparse.ArgumentParser(description="Shiori Junction Asset Packer (.spack) & Release Bundler (.smap)")
    parser.add_argument("input", type=Path, help="Input images folder (or release folder with --bundle-smap)")
    parser.add_argument("output", type=Path, help="Output .spack path (or .smap path with --bundle-smap)")
    parser.add_argument("--convert-webp", action="store_true", help="Transcode PNG/JPG inputs to WebP")
    parser.add_argument("--quality", type=int, default=85, help="WebP quality (default: 85)")
    parser.add_argument("--max-width", type=int, default=0, help="Optional max width resize (0 = keep original)")
    parser.add_argument("--tag", type=str, default="custom", help="Pack version tag stored in SPACK header")
    parser.add_argument("--bundle-smap", action="store_true", help="Bundle compiled release directory into a .smap file")
    args = parser.parse_args()

    if args.bundle_smap:
        bundle_smap(args.input, args.output)
    else:
        pack_spack(args.input, args.output, args.convert_webp, args.quality, args.max_width, args.tag)


if __name__ == "__main__":
    main()
