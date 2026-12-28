"""
Exact WGS84 <-> TWD97 TM2 projection, WKB encode/decode, and geometry utilities
matching ShioriMapCore GeoProjection.cpp & build_osm_master.py.
"""
from __future__ import annotations

import math
import struct

_PI = math.pi
_DEG2RAD = _PI / 180.0
_RAD2DEG = 180.0 / _PI
_A = 6378137.0
_F = 1.0 / 298.257222101
_B = _A * (1.0 - _F)
_E2 = (_A * _A - _B * _B) / (_A * _A)
_EP2 = (_A * _A - _B * _B) / (_B * _B)
_E4 = _E2 * _E2
_E6 = _E4 * _E2
_K0 = 0.9999
_DX = 250000.0
_LON0 = 121.0 * _DEG2RAD
_M0 = 1.0 - _E2 / 4.0 - 3.0 * _E4 / 64.0 - 5.0 * _E6 / 256.0
_M2 = 3.0 * _E2 / 8.0 + 3.0 * _E4 / 32.0 + 45.0 * _E6 / 1024.0
_M4 = 15.0 * _E4 / 256.0 + 45.0 * _E6 / 1024.0
_M6 = 35.0 * _E6 / 3072.0


def wgs84_to_twd97(lon_deg: float, lat_deg: float) -> tuple[float, float]:
    lat = lat_deg * _DEG2RAD
    lon = lon_deg * _DEG2RAD
    sin_lat = math.sin(lat)
    cos_lat = math.cos(lat)
    tan_lat = sin_lat / cos_lat if abs(cos_lat) > 1e-12 else 0.0
    n = _A / math.sqrt(1.0 - _E2 * sin_lat * sin_lat)
    t = tan_lat * tan_lat
    c = _EP2 * cos_lat * cos_lat
    A = (lon - _LON0) * cos_lat
    M = _A * (
        _M0 * lat
        - _M2 * math.sin(2.0 * lat)
        + _M4 * math.sin(4.0 * lat)
        - _M6 * math.sin(6.0 * lat)
    )
    A2 = A * A
    A3 = A2 * A
    A4 = A3 * A
    A5 = A4 * A
    A6 = A5 * A
    x = _DX + _K0 * n * (
        A
        + (1.0 - t + c) * A3 / 6.0
        + (5.0 - 18.0 * t + t * t + 72.0 * c - 58.0 * _EP2) * A5 / 120.0
    )
    y = _K0 * (
        M
        + n
        * tan_lat
        * (
            A2 / 2.0
            + (5.0 - t + 9.0 * c + 4.0 * c * c) * A4 / 24.0
            + (61.0 - 58.0 * t + t * t + 600.0 * c - 330.0 * _EP2) * A6 / 720.0
        )
    )
    return x, y


def skip_gpkg_hdr(blob: bytes) -> int:
    if len(blob) >= 8 and blob[0] == 71 and blob[1] == 80:  # 'G', 'P'
        env = (blob[3] >> 1) & 7
        hdr = 8 + (32 if env == 1 else (48 if env in (2, 3) else (64 if env == 4 else 0)))
        return hdr if hdr <= len(blob) else len(blob)
    return 0


def wkb_point(lon: float, lat: float) -> bytes:
    return struct.pack("<BIdd", 1, 1, lon, lat)


def wkb_linestring(coords: list[tuple[float, float]] | list[list[float]]) -> bytes:
    n = len(coords)
    buf = bytearray(9 + 16 * n)
    struct.pack_into("<BII", buf, 0, 1, 2, n)
    off = 9
    for pt in coords:
        struct.pack_into("<dd", buf, off, float(pt[0]), float(pt[1]))
        off += 16
    return bytes(buf)


def gpkg_geom_envelope(wkb: bytes, srid: int = 4326, bbox: tuple[float, float, float, float] | None = None) -> bytes:
    """Wrap raw ISO WKB with standard OGC GeoPackage binary header for QGIS compatibility."""
    if bbox is not None:
        minx, miny, maxx, maxy = bbox
        # flags: standard binary (0), little-endian (1), xy envelope (1 << 1 = 2) -> 0x03
        hdr = struct.pack("<2sBBI4d", b"GP", 0, 0x03, srid, minx, maxx, miny, maxy)
    else:
        hdr = struct.pack("<2sBBI", b"GP", 0, 0x01, srid)
    return hdr + wkb


def decode_point(blob: bytes | None) -> tuple[float, float] | None:
    if not blob:
        return None
    pos = skip_gpkg_hdr(blob)
    if pos + 21 > len(blob):
        return None
    wtype = struct.unpack_from("<I", blob, pos + 1)[0]
    if wtype != 1:
        return None
    return struct.unpack_from("<dd", blob, pos + 5)


def decode_linestring(blob: bytes | None) -> list[tuple[float, float]]:
    if not blob:
        return []
    pos = skip_gpkg_hdr(blob)
    if pos + 9 > len(blob):
        return []
    wtype, npts = struct.unpack_from("<II", blob, pos + 1)
    if wtype != 2 or pos + 9 + npts * 16 > len(blob):
        return []
    pts = []
    off = pos + 9
    for _ in range(npts):
        pts.append(struct.unpack_from("<dd", blob, off))
        off += 16
    return pts


def bearing_deg(lon1: float, lat1: float, lon2: float, lat2: float) -> float:
    x1, y1 = wgs84_to_twd97(lon1, lat1)
    x2, y2 = wgs84_to_twd97(lon2, lat2)
    return (math.degrees(math.atan2(x2 - x1, y2 - y1)) + 360.0) % 360.0


def polyline_length_m(coords: list[tuple[float, float]]) -> int:
    if len(coords) < 2:
        return 1
    pts = [wgs84_to_twd97(lon, lat) for lon, lat in coords]
    tot = 0.0
    for i in range(len(pts) - 1):
        tot += math.hypot(pts[i + 1][0] - pts[i][0], pts[i + 1][1] - pts[i][1])
    return max(1, int(round(tot)))


def polyline_midpoint_and_heading(coords: list[tuple[float, float]], forward: bool = True) -> tuple[float, float, float]:
    """Return (lon, lat, heading_deg) at the metric midpoint of the polyline."""
    if not coords:
        return 121.5, 25.0, 0.0
    if len(coords) == 1:
        return coords[0][0], coords[0][1], 0.0
    pts = coords if forward else list(reversed(coords))
    pts97 = [wgs84_to_twd97(lon, lat) for lon, lat in pts]
    seg_lens = [math.hypot(pts97[i + 1][0] - pts97[i][0], pts97[i + 1][1] - pts97[i][1]) for i in range(len(pts97) - 1)]
    half = sum(seg_lens) * 0.5
    acc = 0.0
    for i, sl in enumerate(seg_lens):
        if acc + sl >= half or i == len(seg_lens) - 1:
            t = (half - acc) / sl if sl > 1e-6 else 0.5
            t = max(0.0, min(1.0, t))
            lon = pts[i][0] + t * (pts[i + 1][0] - pts[i][0])
            lat = pts[i][1] + t * (pts[i + 1][1] - pts[i][1])
            brg = (math.degrees(math.atan2(pts97[i + 1][0] - pts97[i][0], pts97[i + 1][1] - pts97[i][1])) + 360.0) % 360.0
            return lon, lat, brg
        acc += sl
    return pts[0][0], pts[0][1], 0.0


def point_back_from_end(coords: list[tuple[float, float]], dist_m: float = 14.0, forward: bool = True) -> tuple[float, float, float]:
    """Return (lon, lat, approach_heading_deg) at `dist_m` before the end of traversal."""
    pts = coords if forward else list(reversed(coords))
    if len(pts) < 2:
        return pts[0][0], pts[0][1], 0.0
    pts97 = [wgs84_to_twd97(lon, lat) for lon, lat in pts]
    rem = dist_m
    for i in range(len(pts) - 2, -1, -1):
        sl = math.hypot(pts97[i + 1][0] - pts97[i][0], pts97[i + 1][1] - pts97[i][1])
        if sl < 1e-6:
            continue
        brg = (math.degrees(math.atan2(pts97[i + 1][0] - pts97[i][0], pts97[i + 1][1] - pts97[i][1])) + 360.0) % 360.0
        if rem <= sl or i == 0:
            frac = min(0.85, rem / sl) if sl > 1e-6 else 0.5
            lon = pts[i + 1][0] - frac * (pts[i + 1][0] - pts[i][0])
            lat = pts[i + 1][1] - frac * (pts[i + 1][1] - pts[i][1])
            return lon, lat, brg
        rem -= sl
    return pts[0][0], pts[0][1], 0.0


def point_forward_from_start(coords: list[tuple[float, float]], dist_m: float = 16.0, forward: bool = True) -> tuple[float, float, float]:
    """Return (lon, lat, depart_heading_deg) at `dist_m` after the start of traversal."""
    pts = coords if forward else list(reversed(coords))
    if len(pts) < 2:
        return pts[0][0], pts[0][1], 0.0
    pts97 = [wgs84_to_twd97(lon, lat) for lon, lat in pts]
    rem = dist_m
    for i in range(len(pts) - 1):
        sl = math.hypot(pts97[i + 1][0] - pts97[i][0], pts97[i + 1][1] - pts97[i][1])
        if sl < 1e-6:
            continue
        brg = (math.degrees(math.atan2(pts97[i + 1][0] - pts97[i][0], pts97[i + 1][1] - pts97[i][1])) + 360.0) % 360.0
        if rem <= sl or i == len(pts) - 2:
            frac = min(0.85, rem / sl) if sl > 1e-6 else 0.5
            lon = pts[i][0] + frac * (pts[i + 1][0] - pts[i][0])
            lat = pts[i][1] + frac * (pts[i + 1][1] - pts[i][1])
            return lon, lat, brg
        rem -= sl
    return pts[-1][0], pts[-1][1], 0.0


def project_and_split_polyline(coords: list[tuple[float, float]], lon: float, lat: float):
    """Project (lon, lat) onto polyline and return ((mlon, mlat), part1_coords, part2_coords, dist_m)."""
    pts97 = [wgs84_to_twd97(c[0], c[1]) for c in coords]
    qx, qy = wgs84_to_twd97(lon, lat)
    best_i = 0
    best_t = 0.5
    best_d2 = 1e18
    for i in range(len(pts97) - 1):
        x0, y0 = pts97[i]
        x1, y1 = pts97[i + 1]
        dx, dy = x1 - x0, y1 - y0
        l2 = dx * dx + dy * dy
        if l2 < 1e-6:
            continue
        t = max(0.0, min(1.0, ((qx - x0) * dx + (qy - y0) * dy) / l2))
        px, py = x0 + t * dx, y0 + t * dy
        d2 = (qx - px) ** 2 + (qy - py) ** 2
        if d2 < best_d2:
            best_d2 = d2
            best_i = i
            best_t = t
    lon0, lat0 = coords[best_i]
    lon1, lat1 = coords[best_i + 1]
    mlon = lon0 + best_t * (lon1 - lon0)
    mlat = lat0 + best_t * (lat1 - lat0)
    c1 = list(coords[: best_i + 1]) + [(mlon, mlat)]
    c2 = [(mlon, mlat)] + list(coords[best_i + 1 :])
    # Deduplicate consecutive identical vertices
    def _dedup(arr):
        out = [arr[0]]
        for p in arr[1:]:
            if abs(p[0] - out[-1][0]) > 1e-8 or abs(p[1] - out[-1][1]) > 1e-8:
                out.append(p)
        return out if len(out) >= 2 else arr[:2]
    return (mlon, mlat), _dedup(c1), _dedup(c2), math.sqrt(best_d2)


def make_turn_arc(from_coords: list[tuple[float, float]], from_fwd: bool, to_coords: list[tuple[float, float]], to_fwd: bool) -> list[list[float]]:
    """Build a crisp quadratic Bezier visual curve representing a turn restriction from -> to."""
    p0_lon, p0_lat, _ = point_back_from_end(from_coords, dist_m=18.0, forward=from_fwd)
    p2_lon, p2_lat, _ = point_forward_from_start(to_coords, dist_m=18.0, forward=to_fwd)
    jct = from_coords[-1] if from_fwd else from_coords[0]
    p1_lon, p1_lat = jct[0], jct[1]
    out = []
    steps = 12
    for k in range(steps + 1):
        t = k / steps
        omt = 1.0 - t
        lon = omt * omt * p0_lon + 2.0 * omt * t * p1_lon + t * t * p2_lon
        lat = omt * omt * p0_lat + 2.0 * omt * t * p1_lat + t * t * p2_lat
        out.append([round(lon, 7), round(lat, 7)])
    return out
