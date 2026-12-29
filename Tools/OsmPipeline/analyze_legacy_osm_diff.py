#!/usr/bin/env python3
"""
Island-wide Legacy (ShioriMaster.gpkg) vs Current OSM (ShioriOsmMaster_v37.gpkg)
overlay diff engine.

100% read-only on both input GPKGs and custom_overrides.json.
Outputs:
  1. legacy_osm_diff.sqlite (atomic .building -> os.replace with 5x retry)
  2. legacy_osm_diff_report_v1.json (structured summary & top samples)
"""

from __future__ import annotations

import argparse
import collections
import datetime
import json
import math
import os
import sqlite3
import struct
import time
from typing import Any

# Fast Taiwan local planar projection (centered at 121.0E, 23.7N; <1.5% scale error, 30x faster than full TWD97)
_LON0 = 121.0
_LAT0 = 23.7
_M_PER_DEG_LAT = 111320.0
_M_PER_DEG_LON = 111320.0 * math.cos(math.radians(_LAT0))  # ~101931.0 m/deg
_CELL_M = 60.0

MAJOR_FORMS = frozenset({
    "bridge", "tunnel", "overpass", "underpass",
    "freeway_viaduct", "expressway_viaduct", "arterial_viaduct",
    "freeway_ramp", "interchange_ramp", "system_interchange_ramp",
})

ACCESS_FORMS = frozenset({
    "fast_lane", "slow_lane", "bridge", "tunnel",
})

DIFF_CATEGORIES_ACTIONABLE = frozenset({
    "missing_major_or_ramp",
    "missing_turnbay_or_median",
    "oneway_direction_conflict",
    "vehicle_access_mismatch",
    "structure_or_speed_mismatch",
    "missing_minor_named_road",
})


def compute_tier(road_class: str, is_ramp: int) -> int:
    if is_ramp or road_class in ("freeway", "expressway", "highway"):
        return 0
    if road_class in ("arterial", "major_road"):
        return 1
    if road_class in ("collector", "minor_road"):
        return 2
    return 3


def parse_linestring_wkb(blob: bytes | memoryview | None) -> list[tuple[float, float]]:
    """Parse either GeoPackageBinary (GP header + WKB) or raw WKB LineString into [(lon, lat), ...]."""
    if not blob:
        return []
    mv = memoryview(blob)
    n = len(mv)
    if n < 9:
        return []
    pos = 0
    # GeoPackageBinary header starts with 'GP' (0x47, 0x50)
    if mv[0] == 0x47 and mv[1] == 0x50:
        flags = mv[3]
        env_code = (flags >> 1) & 0x07
        env_sizes = (0, 32, 48, 48, 64)
        env_sz = env_sizes[env_code] if env_code < 5 else 0
        pos = 8 + env_sz
        if pos + 9 > n:
            return []
    byte_order = mv[pos]
    endian = "<" if byte_order == 1 else ">"
    wtype = struct.unpack_from(endian + "I", mv, pos + 1)[0]
    base_type = wtype & 0xFF
    has_z = bool((wtype & 0x80000000) or (1000 <= wtype < 2000) or (3000 <= wtype < 4000))
    has_m = bool((wtype & 0x40000000) or (2000 <= wtype < 3000) or (3000 <= wtype < 4000))
    stride = 16 + (8 if has_z else 0) + (8 if has_m else 0)
    pos += 5
    if base_type == 5:
        # MultiLineString: take first LineString
        if pos + 4 > n:
            return []
        n_geoms = struct.unpack_from(endian + "I", mv, pos)[0]
        pos += 4
        if n_geoms == 0 or pos + 9 > n:
            return []
        sub_bo = mv[pos]
        endian = "<" if sub_bo == 1 else ">"
        sub_wt = struct.unpack_from(endian + "I", mv, pos + 1)[0]
        has_z = bool((sub_wt & 0x80000000) or (1000 <= sub_wt < 2000) or (3000 <= sub_wt < 4000))
        has_m = bool((sub_wt & 0x40000000) or (2000 <= sub_wt < 3000) or (3000 <= sub_wt < 4000))
        stride = 16 + (8 if has_z else 0) + (8 if has_m else 0)
        pos += 5
    elif base_type != 2:
        return []
    if pos + 4 > n:
        return []
    npts = struct.unpack_from(endian + "I", mv, pos)[0]
    pos += 4
    if npts < 2 or pos + npts * stride > n:
        return []
    if stride == 16:
        raw = struct.unpack_from(f"{endian}{npts * 2}d", mv, pos)
        return [(raw[i], raw[i + 1]) for i in range(0, npts * 2, 2)]
    pts: list[tuple[float, float]] = []
    for i in range(npts):
        lon, lat = struct.unpack_from(endian + "dd", mv, pos + i * stride)
        pts.append((lon, lat))
    return pts


def _to_planar(lon: float, lat: float) -> tuple[float, float]:
    return ((lon - _LON0) * _M_PER_DEG_LON, (lat - _LAT0) * _M_PER_DEG_LAT)


def _bearing_deg(x0: float, y0: float, x1: float, y1: float) -> float:
    dx = x1 - x0
    dy = y1 - y0
    if dx == 0.0 and dy == 0.0:
        return 0.0
    ang = math.degrees(math.atan2(dx, dy))
    return ang + 360.0 if ang < 0.0 else ang


def _undirected_angle_diff(a: float, b: float) -> float:
    d = abs(a - b) % 180.0
    return 180.0 - d if d > 90.0 else d


def _directed_angle_diff(a: float, b: float) -> float:
    d = abs(a - b) % 360.0
    return 360.0 - d if d > 180.0 else d


def sample_polyline(
    coords: list[tuple[float, float]],
    length_m: float,
    step_m: float = 35.0,
    max_pts: int = 9,
) -> tuple[list[tuple[float, float, float]], tuple[float, float, float, float], tuple[float, float]]:
    """
    Sample 3..max_pts points along polyline in planar meters with local tangent bearing.
    Returns (samples[(mx, my, brg_deg)], bbox(min_lon, max_lon, min_lat, max_lat), center(lon, lat)).
    """
    min_lon = max_lon = coords[0][0]
    min_lat = max_lat = coords[0][1]
    ppts: list[tuple[float, float]] = []
    cum: list[float] = [0.0]
    prev_x, prev_y = _to_planar(coords[0][0], coords[0][1])
    ppts.append((prev_x, prev_y))
    for lon, lat in coords[1:]:
        if lon < min_lon:
            min_lon = lon
        elif lon > max_lon:
            max_lon = lon
        if lat < min_lat:
            min_lat = lat
        elif lat > max_lat:
            max_lat = lat
        x, y = _to_planar(lon, lat)
        cum.append(cum[-1] + math.hypot(x - prev_x, y - prev_y))
        ppts.append((x, y))
        prev_x, prev_y = x, y

    total = cum[-1]
    if total < 1e-3:
        brg = 0.0
        mid_lon, mid_lat = coords[0]
        return [(ppts[0][0], ppts[0][1], brg)], (min_lon, max_lon, min_lat, max_lat), (mid_lon, mid_lat)

    if length_m > 120.0:
        n_samp = min(max_pts, max(3, int(round(total / step_m)) + 1))
        fracs = [(i + 0.5) / n_samp for i in range(n_samp)]
    elif total > 40.0 and len(ppts) >= 4:
        n_samp = min(max_pts, max(3, min(7, int(round(total / 20.0)) + 1)))
        fracs = [(i + 0.5) / n_samp for i in range(n_samp)]
    else:
        fracs = [0.2, 0.5, 0.8]

    samples: list[tuple[float, float, float]] = []
    seg_i = 0
    n_seg = len(ppts) - 1
    center_lon, center_lat = coords[len(coords) // 2]
    for f in fracs:
        target = f * total
        while seg_i < n_seg - 1 and cum[seg_i + 1] < target:
            seg_i += 1
        seg_len = cum[seg_i + 1] - cum[seg_i]
        t = (target - cum[seg_i]) / seg_len if seg_len > 1e-6 else 0.0
        x0, y0 = ppts[seg_i]
        x1, y1 = ppts[seg_i + 1]
        mx = x0 + (x1 - x0) * t
        my = y0 + (y1 - y0) * t
        brg = _bearing_deg(x0, y0, x1, y1)
        samples.append((mx, my, brg))
        if abs(f - 0.5) < 0.16:
            c0_lon, c0_lat = coords[seg_i]
            c1_lon, c1_lat = coords[seg_i + 1]
            center_lon = c0_lon + (c1_lon - c0_lon) * t
            center_lat = c0_lat + (c1_lat - c0_lat) * t

    return samples, (min_lon, max_lon, min_lat, max_lat), (center_lon, center_lat)


def _cell_key(mx: float, my: float) -> int:
    gx = int(math.floor(mx / _CELL_M)) + 32768
    gy = int(math.floor(my / _CELL_M)) + 32768
    return (gx << 16) | (gy & 0xFFFF)


def _load_override_lids(overrides_path: str) -> set[int]:
    lids: set[int] = set()
    if not overrides_path or not os.path.exists(overrides_path):
        return lids
    try:
        with open(overrides_path, "r", encoding="utf-8") as f:
            ov = json.load(f)
    except Exception:
        return lids
    for sec in ("link_overrides", "added_links"):
        for item in ov.get(sec, []) or []:
            if not isinstance(item, dict) or item.get("enabled") is False:
                continue
            for k in ("link_id", "link_id_hint"):
                v = item.get(k)
                if v is not None:
                    try:
                        lids.add(int(v))
                    except (TypeError, ValueError):
                        pass
    return lids


def _osm_dir_allows(oneway: str, osm_brg: float, target_brg: float, max_ang: float = 45.0) -> bool:
    """Return True if an OSM link with given oneway and SE bearing permits travel along target_brg."""
    if oneway == "closed":
        return False
    if oneway in ("both", "forward") and _directed_angle_diff(osm_brg, target_brg) <= max_ang:
        return True
    if oneway in ("both", "backward") and _directed_angle_diff((osm_brg + 180.0) % 360.0, target_brg) <= max_ang:
        return True
    return False


class OsmSpatialDiffIndex:
    """Compact 60m planar exact-segment spatial grid over OSM road_links for high-throughput diff analysis."""

    def __init__(self) -> None:
        self.links: list[dict[str, Any]] = []
        # cell_key -> list of (x0, y0, dx, dy, inv_len2, brg, oidx)
        self.grid: dict[int, list[tuple[float, float, float, float, float, float, int]]] = collections.defaultdict(list)

    def add_link(self, rec: dict[str, Any], coords: list[tuple[float, float]]) -> None:
        idx = len(self.links)
        self.links.append(rec)
        # Index exact OSM line segments (subdivided to <=50m chunks) so point-to-segment distance
        # and local segment bearing have ZERO 15m quantization or corner-aliasing error.
        px0, py0 = _to_planar(coords[0][0], coords[0][1])
        grid = self.grid
        for lon, lat in coords[1:]:
            px1, py1 = _to_planar(lon, lat)
            seg_dx = px1 - px0
            seg_dy = py1 - py0
            seg_len2 = seg_dx * seg_dx + seg_dy * seg_dy
            if seg_len2 < 1e-4:
                px0, py0 = px1, py1
                continue
            seg_len = math.sqrt(seg_len2)
            brg = _bearing_deg(px0, py0, px1, py1)
            n_sub = 1 if seg_len <= 50.0 else int(math.ceil(seg_len / 50.0))
            inv_n = 1.0 / n_sub
            sub_dx = seg_dx * inv_n
            sub_dy = seg_dy * inv_n
            sub_inv_l2 = 1.0 / (sub_dx * sub_dx + sub_dy * sub_dy)
            cx0, cy0 = px0, py0
            for _ in range(n_sub):
                cx1 = cx0 + sub_dx
                cy1 = cy0 + sub_dy
                entry = (cx0, cy0, sub_dx, sub_dy, sub_inv_l2, brg, idx)
                k0 = _cell_key(cx0, cy0)
                grid[k0].append(entry)
                k1 = _cell_key(cx1, cy1)
                if k1 != k0:
                    grid[k1].append(entry)
                km = _cell_key(cx0 + 0.5 * sub_dx, cy0 + 0.5 * sub_dy)
                if km != k0 and km != k1:
                    grid[km].append(entry)
                cx0, cy0 = cx1, cy1
            px0, py0 = px1, py1

    def evaluate_legacy_link(
        self,
        leg: dict[str, Any],
        samples: list[tuple[float, float, float]],
    ) -> dict[str, Any]:
        """
        Evaluate a legacy link against OSM exact line segments with 2-tier nearby rebinding (v4.0):
          - Tier 1 (Strict Core, <=28m, <=30 deg): exact same-layer matching, direction preference,
            corridor bidirectional equivalence, and parallel fast/slow vehicle-access union.
          - Tier 2 (Nearby Rebind): recovers genuine nearby counterparts without inflating attribute
            conflict noise:
              * Tunnel-to-tunnel equivalence (legacy often sets elev=1, tun=1 vs OSM elev=0, tun=1)
              * Same-name / same-route_ref offset up to 58m (95m for dual-bore tunnels) & <=55 deg
              * Curved/kinked same-layer roads (<=28m, <=48 deg) & shifted parallel corridors (<=45m, <=26 deg)
              * Short intersection/turn-bay stubs (<=28m length, <=18m at <=75 deg or <=12m perpendicular <=90 deg)
              * Non-under_viaduct bridge/overpass/connector elevation-tag compatibility
        """
        n_samp = len(samples)
        if n_samp == 0:
            return {
                "coverage_ratio": 0.0,
                "same_layer_coverage": 0.0,
                "strict_same_coverage": 0.0,
                "any_layer_coverage": 0.0,
                "matched_osm_idx": None,
                "matched_same_dist_m": 999.0,
                "matched_via_rebind": False,
                "cross_layer_only": False,
                "osm_corridor_pos": False,
                "osm_corridor_neg": False,
                "union_car": 0,
                "union_bigbike": 0,
                "union_scooter": 0,
            }

        leg_elev = leg["is_elevated"]
        leg_tun = leg["is_tunnel"]
        leg_ow = leg["oneway"]
        leg_rc = leg["road_class"]
        leg_rf = leg["road_form"]
        leg_rmp = leg["is_ramp"]
        leg_name = leg["name"]
        leg_ref = leg["route_ref"]
        leg_len = leg["length_m"]
        leg_pos = leg_ow in ("both", "forward")
        leg_neg = leg_ow in ("both", "backward")
        leg_is_oneway = (leg_pos != leg_neg)
        leg_is_short_stub = (
            leg_len <= 28
            and leg_rf in ("junction_connector", "lane_connector", "turn_bay", "under_viaduct")
        )

        strict_same_hits = 0
        rebind_same_hits = 0
        any_layer_hits = 0
        best_osm_votes: collections.Counter[int] = collections.Counter()
        best_strict_votes: collections.Counter[int] = collections.Counter()
        best_strict_dist_sum: collections.defaultdict[int, float] = collections.defaultdict(float)
        best_rebind_votes: collections.Counter[int] = collections.Counter()
        best_rebind_dist_sum: collections.defaultdict[int, float] = collections.defaultdict(float)
        corridor_pos_hits = 0
        corridor_neg_hits = 0
        u_car_hits = 0
        u_bb_hits = 0
        u_sc_hits = 0

        r2_same = 28.0 * 28.0
        r2_cross = 22.0 * 22.0
        r2_corr = 32.0 * 32.0
        r2_rebind_aligned = 45.0 * 45.0
        r2_rebind_name = 58.0 * 58.0
        r2_rebind_tun = 95.0 * 95.0
        r2_stub = 18.0 * 18.0
        r2_stub_perp = 12.0 * 12.0
        grid = self.grid
        links = self.links

        def _scan_point(mx: float, my: float, qbrg: float, cell_rad: int) -> tuple[int, float, int, float, int, bool, bool, bool, bool, bool]:
            gx0 = int(math.floor(mx / _CELL_M)) + 32768
            gy0 = int(math.floor(my / _CELL_M)) + 32768
            best_strict_score = 1e9
            best_strict_idx = -1
            best_strict_d = 999.0
            best_rebind_score = 1e9
            best_rebind_idx = -1
            best_rebind_d = 999.0
            best_any_score = 1e9
            best_any_idx = -1

            pt_pos = False
            pt_neg = False
            pt_car = False
            pt_bb = False
            pt_sc = False

            max_d2_scan = r2_rebind_tun if (leg_tun == 1 and cell_rad >= 2) else r2_rebind_name
            offsets = range(-cell_rad, cell_rad + 1)

            for dx in offsets:
                for dy in offsets:
                    bucket = grid.get(((gx0 + dx) << 16) | ((gy0 + dy) & 0xFFFF))
                    if not bucket:
                        continue
                    for x0, y0, sdx, sdy, inv_l2, obrg, oidx in bucket:
                        ang = _undirected_angle_diff(qbrg, obrg)
                        if ang > 75.0 and not leg_is_short_stub:
                            continue
                        px = mx - x0
                        py = my - y0
                        t = (px * sdx + py * sdy) * inv_l2
                        if t <= 0.0:
                            d2 = px * px + py * py
                        elif t >= 1.0:
                            qx = px - sdx
                            qy = py - sdy
                            d2 = qx * qx + qy * qy
                        else:
                            qx = px - t * sdx
                            qy = py - t * sdy
                            d2 = qx * qx + qy * qy
                        if d2 > max_d2_scan:
                            continue
                        ol = links[oidx]
                        elev_same = (ol["is_elevated"] == leg_elev)
                        tun_same = (ol["is_tunnel"] == leg_tun)
                        tun_both = (leg_tun == 1 and ol["is_tunnel"] == 1)
                        # Freeway/expressway/ramp embankment equivalence: treat elev=1 vs 0 as compatible corridor
                        hwy_embank_compat = (
                            tun_same
                            and (
                                (leg_rc in ("freeway", "expressway", "highway") and ol["road_class"] in ("freeway", "expressway"))
                                or (leg_rmp == 1 and ol["is_ramp"] == 1)
                            )
                        )
                        same_layer = (elev_same and tun_same) or tun_both or hwy_embank_compat

                        same_name_or_ref = (
                            (leg_name != "" and leg_name == ol["name"])
                            or (leg_ref != "" and leg_ref == ol["route_ref"])
                        )
                        # Non-under_viaduct bridge/overpass/connector tag diff (legacy elev=1 vs OSM elev=0)
                        bridge_tag_compat = (
                            tun_same
                            and not same_layer
                            and leg_rf != "under_viaduct"
                            and ol["road_form"] != "under_viaduct"
                            and (
                                leg_rf in ("bridge", "overpass")
                                or ol["road_form"] in ("bridge", "overpass")
                                or same_name_or_ref
                            )
                        )

                        # Tier 1: Strict Core (<=28m, <=30 deg, same_layer) + 32m corridor union
                        if same_layer and ang <= 30.0 and d2 <= r2_corr:
                            o_ow = ol["oneway"]
                            allows_p = _osm_dir_allows(o_ow, obrg, qbrg, 45.0)
                            allows_n = _osm_dir_allows(o_ow, obrg, (qbrg + 180.0) % 360.0, 45.0)
                            if allows_p:
                                pt_pos = True
                            if allows_n:
                                pt_neg = True
                            allows_leg_dir = (leg_pos and allows_p) or (leg_neg and allows_n) or (not leg_pos and not leg_neg)
                            if allows_leg_dir:
                                if ol["allow_car"]:
                                    pt_car = True
                                if ol["allow_bigbike"]:
                                    pt_bb = True
                                if ol["allow_scooter"]:
                                    pt_sc = True

                            if d2 <= r2_same:
                                d_m = math.sqrt(d2)
                                sc = d_m + ang * 0.25 + (0.0 if elev_same else 4.0)
                                if leg_is_oneway and not allows_leg_dir:
                                    sc += 20.0  # Strongly prefer same-direction carriageway!
                                if sc < best_strict_score:
                                    best_strict_score = sc
                                    best_strict_idx = oidx
                                    best_strict_d = d_m
                                if sc < best_rebind_score:
                                    best_rebind_score = sc
                                    best_rebind_idx = oidx
                                    best_rebind_d = d_m
                                if sc < best_any_score:
                                    best_any_score = sc
                                    best_any_idx = oidx
                                continue

                        # Tier 2: Nearby Rebind (same_layer or non-under_viaduct bridge tag compat)
                        rebind_ok = False
                        rebind_pen = 12.0
                        if tun_both and same_name_or_ref and d2 <= r2_rebind_tun and ang <= 55.0:
                            rebind_ok = True
                            rebind_pen = 6.0
                        elif (same_layer or bridge_tag_compat) and same_name_or_ref and d2 <= r2_rebind_name and ang <= 55.0:
                            rebind_ok = True
                            rebind_pen = 8.0 if same_layer else 14.0
                        elif (same_layer or bridge_tag_compat) and d2 <= r2_same and ang <= 48.0:
                            rebind_ok = True
                            rebind_pen = 12.0 if same_layer else 18.0
                        elif (same_layer or bridge_tag_compat) and d2 <= r2_rebind_aligned and ang <= 26.0:
                            rebind_ok = True
                            rebind_pen = 14.0 if same_layer else 20.0
                        elif leg_is_short_stub and tun_same and (
                            elev_same
                            or (leg_rf == "under_viaduct" and ol["road_form"] == "bridge")
                            or bridge_tag_compat
                        ):
                            if (ang <= 75.0 and d2 <= r2_stub) or (ang > 75.0 and d2 <= r2_stub_perp):
                                rebind_ok = True
                                rebind_pen = 16.0 if ang <= 75.0 else 22.0

                        if rebind_ok:
                            d_m = math.sqrt(d2)
                            o_ow = ol["oneway"]
                            allows_p = _osm_dir_allows(o_ow, obrg, qbrg, 60.0)
                            allows_n = _osm_dir_allows(o_ow, obrg, (qbrg + 180.0) % 360.0, 60.0)
                            allows_leg_dir = (leg_pos and allows_p) or (leg_neg and allows_n) or (not leg_pos and not leg_neg)
                            sc = d_m + ang * 0.30 + rebind_pen + (0.0 if same_name_or_ref else 5.0)
                            if leg_is_oneway and not allows_leg_dir:
                                sc += 18.0
                            if sc < best_rebind_score:
                                best_rebind_score = sc
                                best_rebind_idx = oidx
                                best_rebind_d = d_m
                            if sc < best_any_score:
                                best_any_score = sc
                                best_any_idx = oidx
                        elif not same_layer and ang <= 35.0 and d2 <= r2_cross:
                            sc = math.sqrt(d2) + ang * 0.25 + 45.0  # heavy cross-layer penalty
                            if sc < best_any_score:
                                best_any_score = sc
                                best_any_idx = oidx

            return (
                best_strict_idx, best_strict_d,
                best_rebind_idx, best_rebind_d,
                best_any_idx,
                pt_pos, pt_neg, pt_car, pt_bb, pt_sc,
            )

        for mx, my, qbrg in samples:
            (
                b_s_idx, b_s_d, b_r_idx, b_r_d, b_a_idx,
                pt_pos, pt_neg, pt_car, pt_bb, pt_sc,
            ) = _scan_point(mx, my, qbrg, 1)
            # Wide 2-cell fallback ONLY for unmatched underground tunnel sample points (dual-bore 60-95m drift)
            if b_r_idx < 0 and leg_tun == 1:
                (
                    b_s_idx, b_s_d, b_r_idx, b_r_d, b_a_idx,
                    pt_pos, pt_neg, pt_car, pt_bb, pt_sc,
                ) = _scan_point(mx, my, qbrg, 2)

            if b_s_idx >= 0:
                strict_same_hits += 1
                best_strict_votes[b_s_idx] += 1
                best_strict_dist_sum[b_s_idx] += b_s_d
            if b_r_idx >= 0:
                rebind_same_hits += 1
                best_rebind_votes[b_r_idx] += 1
                best_rebind_dist_sum[b_r_idx] += b_r_d
            if b_a_idx >= 0:
                any_layer_hits += 1
                best_osm_votes[b_a_idx] += 1
            if pt_pos:
                corridor_pos_hits += 1
            if pt_neg:
                corridor_neg_hits += 1
            if pt_car:
                u_car_hits += 1
            if pt_bb:
                u_bb_hits += 1
            if pt_sc:
                u_sc_hits += 1

        strict_cov = strict_same_hits / n_samp
        same_cov = rebind_same_hits / n_samp
        any_cov = any_layer_hits / n_samp
        matched_idx = None
        matched_same_dist_m = 999.0
        matched_via_rebind = False
        cross_layer_only = False
        if best_strict_votes:
            matched_idx, cnt = best_strict_votes.most_common(1)[0]
            matched_same_dist_m = best_strict_dist_sum[matched_idx] / max(1, cnt)
        elif best_rebind_votes:
            matched_idx, cnt = best_rebind_votes.most_common(1)[0]
            matched_same_dist_m = best_rebind_dist_sum[matched_idx] / max(1, cnt)
            matched_via_rebind = True
        elif best_osm_votes:
            matched_idx = best_osm_votes.most_common(1)[0][0]
            cross_layer_only = True

        thresh = max(1, int(math.ceil(n_samp * 0.5)))
        return {
            "coverage_ratio": round(same_cov if same_cov > 0.0 else any_cov, 4),
            "same_layer_coverage": round(same_cov, 4),
            "strict_same_coverage": round(strict_cov, 4),
            "any_layer_coverage": round(any_cov, 4),
            "matched_osm_idx": matched_idx,
            "matched_same_dist_m": round(matched_same_dist_m, 2),
            "matched_via_rebind": matched_via_rebind,
            "cross_layer_only": cross_layer_only,
            "osm_corridor_pos": corridor_pos_hits >= thresh,
            "osm_corridor_neg": corridor_neg_hits >= thresh,
            "union_car": 1 if u_car_hits >= thresh else 0,
            "union_bigbike": 1 if u_bb_hits >= thresh else 0,
            "union_scooter": 1 if u_sc_hits >= thresh else 0,
        }


def classify_legacy_diff(
    leg: dict[str, Any],
    ev: dict[str, Any],
    osm_link: dict[str, Any] | None,
    has_override: int,
    leg_has_opposite_oneway: bool = False,
) -> dict[str, Any] | None:
    """
    Apply the 6 legacy-anchored diff categories in strict priority order.
    Returns diff_item dict (without diff_id/geom/center) or None if no diff.
    """
    rc = leg["road_class"]
    rf = leg["road_form"]
    length_m = leg["length_m"]
    tier = leg["tier"]
    cov = ev["same_layer_coverage"]
    strict_cov = ev.get("strict_same_coverage", cov)
    any_cov = ev["any_layer_coverage"]
    name = leg["name"]

    if rf == "restricted_lane" or leg["oneway"] == "closed":
        return None
    if leg["allow_car"] == 0 and leg["allow_bigbike"] == 0 and leg["allow_scooter"] == 0:
        return None

    # 1. missing_major_or_ramp (exclude tiny unnamed Tier 3 rural lane culverts from major_or_ramp!)
    is_unnamed_rural_culvert = (tier == 3 and rc == "lane" and rf == "bridge" and name == "")
    is_major_or_ramp = (
        tier <= 1
        or rc == "collector"
        or leg["is_ramp"] == 1
        or (rf in MAJOR_FORMS and not is_unnamed_rural_culvert)
    )
    if is_major_or_ramp and length_m >= 18 and cov < 0.55:
        # Guard: if OSM covers >= 65% on another layer (not under_viaduct) with same name/ref or adjacent tier,
        # it is a bridge/embankment elevation tag difference, NOT a missing road!
        is_elev_tag_only = (
            any_cov >= 0.65
            and osm_link is not None
            and osm_link["road_form"] != "under_viaduct"
            and (
                (name != "" and name == osm_link["name"])
                or (leg["route_ref"] != "" and leg["route_ref"] == osm_link["route_ref"])
                or abs(tier - osm_link["tier"]) <= 1
            )
        )
        if not is_elev_tag_only:
            sev = "high" if (tier == 0 or leg["is_ramp"] == 1 or length_m >= 60) else "medium"
            score = (100.0 if sev == "high" else 70.0) + min(40.0, length_m / 10.0) + (15.0 if tier == 0 else 0.0)
            return {
                "category": "missing_major_or_ramp",
                "severity": sev,
                "priority_score": round(score, 2),
                "title": f"缺漏幹道/匝道：{name or rc} ({length_m}m)",
                "detail": f"原圖資 {rc}/{rf} (elev={leg['is_elevated']}, tun={leg['is_tunnel']}, ramp={leg['is_ramp']}) 同層覆蓋率僅 {cov:.0%}",
                "suggested_updates": None,
            }

    # 2. missing_turnbay_or_median
    is_turnbay = (rf == "turn_bay" and length_m >= 12)
    is_median_conn = (rf in ("junction_connector", "lane_connector") and 14 <= length_m <= 65 and tier <= 2)
    if (is_turnbay or is_median_conn) and cov < 0.55:
        is_elev_tag_only = (
            any_cov >= 0.65
            and osm_link is not None
            and osm_link["road_form"] != "under_viaduct"
            and (
                (name != "" and name == osm_link["name"])
                or (leg["route_ref"] != "" and leg["route_ref"] == osm_link["route_ref"])
                or abs(tier - osm_link["tier"]) <= 1
            )
        )
        if not is_elev_tag_only:
            sev = "medium" if is_turnbay or length_m >= 22 else "low"
            score = (65.0 if sev == "medium" else 40.0) + min(20.0, length_m / 3.0)
            return {
                "category": "missing_turnbay_or_median",
                "severity": sev,
                "priority_score": round(score, 2),
                "title": f"缺漏轉彎道/分隔島缺口：{name or rf} ({length_m}m)",
                "detail": f"原圖資 {rf} ({length_m}m) 於 OSM 同層覆蓋率 {cov:.0%}",
                "suggested_updates": None,
            }

    # 3. oneway_direction_conflict (divided-carriageway-safe!)
    if (
        osm_link is not None
        and not ev["cross_layer_only"]
        and strict_cov >= 0.65
        and length_m >= 22
        and rf not in ("junction_connector", "restricted_lane")
        and rc not in ("track", "alley")
    ):
        leg_pos = leg["oneway"] in ("both", "forward")
        leg_neg = leg["oneway"] in ("both", "backward")
        osm_pos = ev["osm_corridor_pos"]
        osm_neg = ev["osm_corridor_neg"]
        if leg_pos != leg_neg:
            # Legacy link is one-way
            leg_dir_allowed = (leg_pos and osm_pos) or (leg_neg and osm_neg)
            if not leg_dir_allowed:
                # True reversed one-way conflict!
                score = 95.0 + (15.0 if tier <= 1 else 0.0) + min(20.0, length_m / 15.0)
                return {
                    "category": "oneway_direction_conflict",
                    "severity": "high",
                    "priority_score": round(score, 2),
                    "title": f"單行方向相反：{name or osm_link['name'] or rc}",
                    "detail": f"原圖資 oneway={leg['oneway']}，OSM 走廊完全禁止該方向 (pos={int(osm_pos)}, neg={int(osm_neg)})",
                    "suggested_updates": {"oneway": leg["oneway"]},
                }
            # OSM corridor allows leg's direction: only flag medium if directly matched close (<=14m)
            # OSM link is bidirectional 'both' AND legacy does NOT have a parallel opposite one-way carriageway!
            if (
                osm_link["oneway"] == "both"
                and ev.get("matched_same_dist_m", 999.0) <= 14.0
                and not leg_has_opposite_oneway
                and name != ""
                and tier <= 2
            ):
                score = 60.0 + (15.0 if tier <= 1 else 0.0) + min(20.0, length_m / 15.0)
                return {
                    "category": "oneway_direction_conflict",
                    "severity": "medium",
                    "priority_score": round(score, 2),
                    "title": f"單雙向不一致：{name or osm_link['name'] or rc}",
                    "detail": f"原圖資為獨立單行道 ({leg['oneway']})，OSM 近距離匹配路段標為雙向 (both)",
                    "suggested_updates": {"oneway": leg["oneway"]},
                }
        else:
            # Legacy link is bidirectional 'both': only flag if OSM 32m corridor misses either direction
            if not (osm_pos and osm_neg) and name != "" and tier <= 2:
                score = 60.0 + (15.0 if tier <= 1 else 0.0) + min(20.0, length_m / 15.0)
                return {
                    "category": "oneway_direction_conflict",
                    "severity": "medium",
                    "priority_score": round(score, 2),
                    "title": f"單雙向不一致：{name or osm_link['name'] or rc}",
                    "detail": f"原圖資為雙向 (both)，OSM 走廊僅允許 (pos={int(osm_pos)}, neg={int(osm_neg)})",
                    "suggested_updates": {"oneway": "both"},
                }

    # 4. vehicle_access_mismatch (same-layer important corridor, after Rule 4 parallel fast/slow union check)
    is_access_corridor = (tier <= 2 or leg["is_ramp"] == 1 or rf in ACCESS_FORMS)
    if (
        osm_link is not None
        and not ev["cross_layer_only"]
        and strict_cov >= 0.65
        and is_access_corridor
        and length_m >= 25
    ):
        leg_acc = (leg["allow_car"], leg["allow_bigbike"], leg["allow_scooter"])
        osm_acc = (osm_link["allow_car"], osm_link["allow_bigbike"], osm_link["allow_scooter"])
        osm_union = (ev["union_car"], ev["union_bigbike"], ev["union_scooter"])
        if leg_acc != osm_acc and leg_acc != osm_union:
            bb_diff = leg["allow_bigbike"] != ev["union_bigbike"]
            sc_diff = leg["allow_scooter"] != ev["union_scooter"]
            car_diff = leg["allow_car"] != ev["union_car"]
            sev = "high" if (tier <= 1 or leg["is_ramp"] == 1 or bb_diff) else "medium"
            score = (85.0 if sev == "high" else 55.0) + (10.0 if bb_diff else 0.0) + (5.0 if sc_diff else 0.0)
            parts = []
            if car_diff:
                parts.append(f"汽車 {leg['allow_car']}≠{ev['union_car']}")
            if bb_diff:
                parts.append(f"重機 {leg['allow_bigbike']}≠{ev['union_bigbike']}")
            if sc_diff:
                parts.append(f"白牌 {leg['allow_scooter']}≠{ev['union_scooter']}")
            return {
                "category": "vehicle_access_mismatch",
                "severity": sev,
                "priority_score": round(score, 2),
                "title": f"車種權限差異：{name or osm_link['name'] or rc} ({', '.join(parts)})",
                "detail": f"同層走廊聯集比對不一致（已排除平行快慢車道等效）",
                "suggested_updates": {
                    "allow_car": leg["allow_car"],
                    "allow_bigbike": leg["allow_bigbike"],
                    "allow_scooter": leg["allow_scooter"],
                },
            }

    # 5. structure_or_speed_mismatch
    if (
        osm_link is not None
        and (tier <= 1 or leg["is_ramp"] == 1)
        and length_m >= 35
    ):
        if ev["cross_layer_only"] and any_cov >= 0.65:
            sev = "high" if tier == 0 else "medium"
            score = (80.0 if sev == "high" else 55.0) + min(20.0, length_m / 20.0)
            return {
                "category": "structure_or_speed_mismatch",
                "severity": sev,
                "priority_score": round(score, 2),
                "title": f"高架/隧道層級不一致：{name or osm_link['name'] or rc}",
                "detail": f"原圖資 (elev={leg['is_elevated']}, tun={leg['is_tunnel']}) 僅能跨層匹配 OSM (elev={osm_link['is_elevated']}, tun={osm_link['is_tunnel']})",
                "suggested_updates": {"is_elevated": leg["is_elevated"], "is_tunnel": leg["is_tunnel"]},
            }
        if not ev["cross_layer_only"] and strict_cov >= 0.65:
            ls = leg["speed_fwd_kmh"]
            os_ = osm_link["speed_fwd_kmh"]
            if ls > 0 and os_ > 0 and abs(ls - os_) >= 20:
                sev = "medium" if abs(ls - os_) >= 30 else "low"
                score = (55.0 if sev == "medium" else 35.0) + min(20.0, abs(ls - os_) * 0.5)
                return {
                    "category": "structure_or_speed_mismatch",
                    "severity": sev,
                    "priority_score": round(score, 2),
                    "title": f"速限落差：{name or osm_link['name'] or rc} ({ls} vs {os_} km/h)",
                    "detail": f"同層主幹道速限差距 {abs(ls - os_)} km/h",
                    "suggested_updates": {"speed_fwd_kmh": ls, "speed_bwd_kmh": leg["speed_bwd_kmh"]},
                }

    # 6. missing_minor_named_road
    if (
        rc in ("minor_road", "local")
        and name != ""
        and leg["allow_car"] == 1
        and rf == "normal"
        and length_m >= 45
        and any_cov < 0.45
    ):
        score = 35.0 + min(25.0, length_m / 10.0)
        return {
            "category": "missing_minor_named_road",
            "severity": "low",
            "priority_score": round(score, 2),
            "title": f"缺漏具名次要道路：{name} ({length_m}m)",
            "detail": f"原圖資 {rc} 具名道路於 OSM 覆蓋率僅 {any_cov:.0%}",
            "suggested_updates": None,
        }

    return None


def _props_json(rec: dict[str, Any] | None) -> str:
    if rec is None:
        return "{}"
    keys = (
        "link_id", "name", "route_ref", "road_class", "road_form", "oneway",
        "length_m", "speed_fwd_kmh", "speed_bwd_kmh",
        "allow_car", "allow_bigbike", "allow_scooter",
        "is_elevated", "is_tunnel", "is_ramp", "signal_fwd", "signal_bwd",
    )
    return json.dumps({k: rec.get(k) for k in keys}, ensure_ascii=False)


def _atomic_replace_with_retry(src: str, dst: str, retries: int = 5, delay_s: float = 0.3) -> None:
    last_err: Exception | None = None
    for attempt in range(retries):
        try:
            os.replace(src, dst)
            return
        except OSError as e:
            last_err = e
            if attempt < retries - 1:
                time.sleep(delay_s)
    if last_err:
        raise last_err


def build_diff_sqlite(
    legacy_gpkg: str,
    osm_gpkg: str,
    out_sqlite: str,
    overrides_path: str = "",
    report_out: str = "",
) -> dict[str, Any]:
    t0 = time.time()
    override_lids = _load_override_lids(overrides_path)

    # 1. Load OSM road_links (read-only) and build 60m spatial grid
    print(f"[Diff] Loading OSM links (RO): {osm_gpkg}", flush=True)
    osm_idx = OsmSpatialDiffIndex()
    osm_coords_for_new: list[tuple[int, list[tuple[float, float]], bytes]] = []
    co = sqlite3.connect(f"file:{osm_gpkg}?mode=ro", uri=True)
    try:
        for row in co.execute(
            "SELECT link_id, name, route_ref, road_class, road_form, oneway, length_m, "
            "speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter, "
            "is_elevated, is_tunnel, is_ramp, signal_fwd, signal_bwd, geom FROM road_links"
        ):
            coords = parse_linestring_wkb(row[17])
            if len(coords) < 2:
                continue
            rc = row[3] or ""
            rmp = int(row[14] or 0)
            tier = compute_tier(rc, rmp)
            rec = {
                "link_id": int(row[0]),
                "tier": tier,
                "name": row[1] or "",
                "route_ref": row[2] or "",
                "road_class": rc,
                "road_form": row[4] or "",
                "oneway": row[5] or "both",
                "length_m": int(row[6] or 0),
                "speed_fwd_kmh": int(row[7] or 0),
                "speed_bwd_kmh": int(row[8] or 0),
                "allow_car": int(row[9] or 0),
                "allow_bigbike": int(row[10] or 0),
                "allow_scooter": int(row[11] or 0),
                "is_elevated": int(row[12] or 0),
                "is_tunnel": int(row[13] or 0),
                "is_ramp": rmp,
                "signal_fwd": int(row[15] or 0),
                "signal_bwd": int(row[16] or 0),
            }
            oidx = len(osm_idx.links)
            osm_idx.add_link(rec, coords)
            if (tier <= 1 or rmp == 1) and rec["length_m"] >= 35 and rec["road_form"] != "restricted_lane":
                osm_coords_for_new.append((oidx, coords, row[17]))
    finally:
        co.close()
    print(
        f"[Diff] OSM loaded: {len(osm_idx.links):,} links, {len(osm_idx.grid):,} grid cells "
        f"({time.time() - t0:.1f}s)",
        flush=True,
    )

    # 2. Prepare temporary output SQLite (.building)
    os.makedirs(os.path.dirname(os.path.abspath(out_sqlite)), exist_ok=True)
    tmp_path = out_sqlite + ".building"
    if os.path.exists(tmp_path):
        os.remove(tmp_path)

    dst = sqlite3.connect(tmp_path)
    dst.executescript("""
        PRAGMA synchronous = OFF;
        PRAGMA journal_mode = OFF;
        PRAGMA temp_store = MEMORY;
        PRAGMA cache_size = -65536;

        CREATE TABLE diff_meta (key TEXT PRIMARY KEY, value TEXT);
        CREATE VIRTUAL TABLE legacy_links_rtree USING rtree(id, minX, maxX, minY, maxY);
        CREATE TABLE legacy_links (
            link_id INTEGER PRIMARY KEY,
            tier INTEGER,
            name TEXT,
            route_ref TEXT,
            road_class TEXT,
            road_form TEXT,
            oneway TEXT,
            length_m INTEGER,
            speed_fwd_kmh INTEGER,
            speed_bwd_kmh INTEGER,
            allow_car INTEGER,
            allow_bigbike INTEGER,
            allow_scooter INTEGER,
            is_elevated INTEGER,
            is_tunnel INTEGER,
            is_ramp INTEGER,
            signal_fwd INTEGER,
            signal_bwd INTEGER,
            matched_osm_id INTEGER,
            coverage_ratio REAL,
            geom BLOB
        );
        CREATE VIRTUAL TABLE diff_rtree USING rtree(id, minX, maxX, minY, maxY);
        CREATE TABLE diff_items (
            diff_id INTEGER PRIMARY KEY,
            diff_key TEXT UNIQUE,
            category TEXT,
            severity TEXT,
            priority_score REAL,
            title TEXT,
            detail TEXT,
            road_name TEXT,
            legacy_link_id INTEGER,
            osm_link_id INTEGER,
            center_lon REAL,
            center_lat REAL,
            length_m INTEGER,
            has_override INTEGER,
            legacy_props_json TEXT,
            osm_props_json TEXT,
            suggested_updates_json TEXT,
            geom BLOB
        );
        CREATE TABLE diff_clusters (
            zoom_band TEXT,
            cell_key TEXT,
            center_lon REAL,
            center_lat REAL,
            total_count INTEGER,
            high_count INTEGER,
            by_category_json TEXT,
            min_lon REAL,
            min_lat REAL,
            max_lon REAL,
            max_lat REAL,
            PRIMARY KEY (zoom_band, cell_key)
        );
    """)

    # 3. Stream Legacy road_links (RO): match against OSM, write legacy_links + diff_items, and build compact leg_grid
    t1 = time.time()
    print(f"[Diff] Streaming Legacy links (RO): {legacy_gpkg}", flush=True)
    leg_grid: dict[int, list[tuple[float, float, float, int]]] = collections.defaultdict(list)
    leg_batch: list[tuple] = []
    leg_rtree_batch: list[tuple] = []
    diff_batch: list[tuple] = []
    diff_rtree_batch: list[tuple] = []
    diff_id = 0
    leg_count = 0

    cat_counts: collections.Counter[str] = collections.Counter()
    sev_counts: collections.Counter[str] = collections.Counter()
    ov_counts: collections.Counter[str] = collections.Counter()
    top_samples: dict[str, list[dict[str, Any]]] = collections.defaultdict(list)

    # Cluster accumulators: zoom_band -> cell_key -> [sum_lon, sum_lat, n_all, actionable_cnt, high_cnt, Counter(cat), min_lon, min_lat, max_lon, max_lat]
    clusters: dict[str, dict[str, list[Any]]] = {"coarse": {}, "medium": {}}

    def _add_to_clusters(cat: str, sev: str, lon: float, lat: float) -> None:
        is_act = cat in DIFF_CATEGORIES_ACTIONABLE
        is_hi = is_act and (sev == "high")
        for band, step in (("coarse", 0.05), ("medium", 0.015)):
            cx = int(math.floor(lon / step))
            cy = int(math.floor(lat / step))
            ck = f"{cx}_{cy}"
            acc = clusters[band].get(ck)
            if acc is None:
                c_cnt: collections.Counter[str] = collections.Counter()
                c_cnt[cat] = 1
                clusters[band][ck] = [
                    lon, lat, 1,
                    1 if is_act else 0,
                    1 if is_hi else 0,
                    c_cnt,
                    lon, lat, lon, lat,
                ]
            else:
                acc[0] += lon
                acc[1] += lat
                acc[2] += 1
                if is_act:
                    acc[3] += 1
                if is_hi:
                    acc[4] += 1
                acc[5][cat] += 1
                if lon < acc[6]:
                    acc[6] = lon
                if lat < acc[7]:
                    acc[7] = lat
                if lon > acc[8]:
                    acc[8] = lon
                if lat > acc[9]:
                    acc[9] = lat

    def _record_sample(cat: str, item: dict[str, Any]) -> None:
        arr = top_samples[cat]
        if len(arr) < 30:
            arr.append(item)
            if len(arr) == 30:
                arr.sort(key=lambda x: x["priority_score"], reverse=True)
        elif item["priority_score"] > arr[-1]["priority_score"]:
            arr[-1] = item
            arr.sort(key=lambda x: x["priority_score"], reverse=True)

    cl = sqlite3.connect(f"file:{legacy_gpkg}?mode=ro", uri=True)
    # Pre-pass: index legacy one-way links (only forward/backward) into compact grid so we can tell
    # whether a legacy one-way link is part of a divided dual-carriageway (has opposite one-way within 35m).
    leg_ow_grid: dict[int, list[tuple[float, float, float]]] = collections.defaultdict(list)
    for ow_str, lm_val, gblob in cl.execute(
        "SELECT oneway, length_m, geom FROM road_links WHERE oneway IN ('forward', 'backward')"
    ):
        c_pts = parse_linestring_wkb(gblob)
        if len(c_pts) < 2:
            continue
        s_ow, _, _ = sample_polyline(c_pts, float(lm_val or 0), step_m=35.0, max_pts=max(9, min(80, int((lm_val or 0) // 40) + 3)))
        for mx, my, brg in s_ow:
            travel_brg = brg if ow_str == "forward" else (brg + 180.0) % 360.0
            leg_ow_grid[_cell_key(mx, my)].append((mx, my, travel_brg))

    def _legacy_has_opposite_oneway(samples_list: list[tuple[float, float, float]], ow_str: str) -> bool:
        if ow_str not in ("forward", "backward") or not samples_list:
            return False
        mid_mx, mid_my, mid_brg = samples_list[len(samples_list) // 2]
        opp_brg = (mid_brg + 180.0) % 360.0 if ow_str == "forward" else mid_brg
        gx0 = int(math.floor(mid_mx / _CELL_M)) + 32768
        gy0 = int(math.floor(mid_my / _CELL_M)) + 32768
        r2 = 35.0 * 35.0
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                bucket = leg_ow_grid.get(((gx0 + dx) << 16) | ((gy0 + dy) & 0xFFFF))
                if not bucket:
                    continue
                for ox, oy, obrg in bucket:
                    ddx = ox - mid_mx
                    ddy = oy - mid_my
                    if ddx * ddx + ddy * ddy <= r2 and _directed_angle_diff(opp_brg, obrg) <= 35.0:
                        return True
        return False

    try:
        for row in cl.execute(
            "SELECT link_id, name, route_ref, road_class, road_form, oneway, length_m, "
            "speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter, "
            "is_elevated, is_tunnel, is_ramp, signal_fwd, signal_bwd, geom FROM road_links"
        ):
            coords = parse_linestring_wkb(row[17])
            if len(coords) < 2:
                continue
            leg_count += 1
            rc = row[3] or ""
            rmp = int(row[14] or 0)
            tier = compute_tier(rc, rmp)
            leg = {
                "link_id": int(row[0]),
                "tier": tier,
                "name": row[1] or "",
                "route_ref": row[2] or "",
                "road_class": rc,
                "road_form": row[4] or "",
                "oneway": row[5] or "both",
                "length_m": int(row[6] or 0),
                "speed_fwd_kmh": int(row[7] or 0),
                "speed_bwd_kmh": int(row[8] or 0),
                "allow_car": int(row[9] or 0),
                "allow_bigbike": int(row[10] or 0),
                "allow_scooter": int(row[11] or 0),
                "is_elevated": int(row[12] or 0),
                "is_tunnel": int(row[13] or 0),
                "is_ramp": rmp,
                "signal_fwd": int(row[15] or 0),
                "signal_bwd": int(row[16] or 0),
            }
            lm_f = float(leg["length_m"])
            q_max = max(9, min(80, int(lm_f // 40) + 3))
            samples, (min_lon, max_lon, min_lat, max_lat), (c_lon, c_lat) = sample_polyline(
                coords, lm_f, step_m=35.0, max_pts=q_max,
            )
            # Dense 15m legacy grid for reverse new_major_in_osm check (zero blind spots on 30m-180m links & tunnels!)
            if lm_f > 30.0:
                dense_s, _, _ = sample_polyline(coords, max(121.0, lm_f), step_m=15.0, max_pts=max(40, int(lm_f // 15) + 4))
                for mx, my, brg in dense_s:
                    leg_grid[_cell_key(mx, my)].append((mx, my, brg, leg["is_tunnel"]))
            else:
                for mx, my, brg in samples:
                    leg_grid[_cell_key(mx, my)].append((mx, my, brg, leg["is_tunnel"]))

            ev = osm_idx.evaluate_legacy_link(leg, samples)
            osm_link = osm_idx.links[ev["matched_osm_idx"]] if ev["matched_osm_idx"] is not None else None
            matched_osm_id = osm_link["link_id"] if osm_link is not None else None

            leg_batch.append((
                leg["link_id"], tier, leg["name"], leg["route_ref"], rc, leg["road_form"],
                leg["oneway"], leg["length_m"], leg["speed_fwd_kmh"], leg["speed_bwd_kmh"],
                leg["allow_car"], leg["allow_bigbike"], leg["allow_scooter"],
                leg["is_elevated"], leg["is_tunnel"], rmp, leg["signal_fwd"], leg["signal_bwd"],
                matched_osm_id, ev["coverage_ratio"], row[17],
            ))
            leg_rtree_batch.append((leg["link_id"], min_lon, max_lon, min_lat, max_lat))

            has_ov = 1 if (matched_osm_id is not None and matched_osm_id in override_lids) else 0
            leg_has_opp = False
            if (
                osm_link is not None
                and osm_link["oneway"] == "both"
                and leg["oneway"] in ("forward", "backward")
                and ev["matched_same_dist_m"] <= 14.0
            ):
                leg_has_opp = _legacy_has_opposite_oneway(samples, leg["oneway"])
            d = classify_legacy_diff(leg, ev, osm_link, has_ov, leg_has_opposite_oneway=leg_has_opp)
            if d is not None:
                diff_id += 1
                cat = d["category"]
                sev = d["severity"]
                dkey = f"{cat}:leg:{leg['link_id']}"
                rname = leg["name"] or (osm_link["name"] if osm_link else "")
                diff_batch.append((
                    diff_id, dkey, cat, sev, d["priority_score"],
                    d["title"], d["detail"], rname,
                    leg["link_id"], matched_osm_id,
                    round(c_lon, 6), round(c_lat, 6), leg["length_m"], has_ov,
                    _props_json(leg), _props_json(osm_link),
                    json.dumps(d["suggested_updates"], ensure_ascii=False) if d["suggested_updates"] else "{}",
                    row[17],
                ))
                diff_rtree_batch.append((diff_id, min_lon, max_lon, min_lat, max_lat))
                cat_counts[cat] += 1
                sev_counts[sev] += 1
                ov_counts["with_override" if has_ov else "without_override"] += 1
                _add_to_clusters(cat, sev, c_lon, c_lat)
                _record_sample(cat, {
                    "diff_key": dkey,
                    "severity": sev,
                    "priority_score": d["priority_score"],
                    "title": d["title"],
                    "road_name": rname,
                    "legacy_link_id": leg["link_id"],
                    "osm_link_id": matched_osm_id,
                    "center_lon": round(c_lon, 6),
                    "center_lat": round(c_lat, 6),
                    "length_m": leg["length_m"],
                    "has_override": has_ov,
                })

            if len(leg_batch) >= 20000:
                dst.executemany(
                    "INSERT INTO legacy_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    leg_batch,
                )
                dst.executemany("INSERT INTO legacy_links_rtree VALUES (?,?,?,?,?)", leg_rtree_batch)
                leg_batch.clear()
                leg_rtree_batch.clear()
            if len(diff_batch) >= 10000:
                dst.executemany(
                    "INSERT INTO diff_items VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    diff_batch,
                )
                dst.executemany("INSERT INTO diff_rtree VALUES (?,?,?,?,?)", diff_rtree_batch)
                diff_batch.clear()
                diff_rtree_batch.clear()
    finally:
        cl.close()

    if leg_batch:
        dst.executemany("INSERT INTO legacy_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", leg_batch)
        dst.executemany("INSERT INTO legacy_links_rtree VALUES (?,?,?,?,?)", leg_rtree_batch)
        leg_batch.clear()
        leg_rtree_batch.clear()

    print(
        f"[Diff] Legacy streamed: {leg_count:,} links, {diff_id:,} legacy-anchored diffs ({time.time() - t1:.1f}s)",
        flush=True,
    )

    # 4. Reverse check: new_major_in_osm (OSM tier <= 1 or is_ramp == 1, length_m >= 35, leg coverage < 0.45)
    t2 = time.time()
    r2_rev_close = 30.0 * 30.0
    r2_rev_aligned = 48.0 * 48.0
    r2_rev_tun = 95.0 * 95.0
    for oidx, coords, gblob in osm_coords_for_new:
        ol = osm_idx.links[oidx]
        lm_o = float(ol["length_m"])
        q_o_max = max(9, min(80, int(lm_o // 35) + 3))
        samples, (min_lon, max_lon, min_lat, max_lat), (c_lon, c_lat) = sample_polyline(
            coords, lm_o, step_m=30.0, max_pts=q_o_max,
        )
        if not samples:
            continue
        o_is_tun = ol["is_tunnel"]
        cell_rad = 2 if o_is_tun == 1 else 1
        hits = 0
        for mx, my, qbrg in samples:
            gx0 = int(math.floor(mx / _CELL_M)) + 32768
            gy0 = int(math.floor(my / _CELL_M)) + 32768
            found = False
            for dx in range(-cell_rad, cell_rad + 1):
                if found:
                    break
                for dy in range(-cell_rad, cell_rad + 1):
                    bucket = leg_grid.get(((gx0 + dx) << 16) | ((gy0 + dy) & 0xFFFF))
                    if not bucket:
                        continue
                    for lx, ly, lbrg, l_tun in bucket:
                        ddx = lx - mx
                        ddy = ly - my
                        d2 = ddx * ddx + ddy * ddy
                        if o_is_tun == 1 and l_tun == 1:
                            if d2 <= r2_rev_tun and _undirected_angle_diff(qbrg, lbrg) <= 45.0:
                                found = True
                                break
                        elif d2 <= r2_rev_close and _undirected_angle_diff(qbrg, lbrg) <= 48.0:
                            found = True
                            break
                        elif d2 <= r2_rev_aligned and _undirected_angle_diff(qbrg, lbrg) <= 30.0:
                            found = True
                            break
                    if found:
                        break
            if found:
                hits += 1
        cov = hits / len(samples)
        if cov < 0.45:
            diff_id += 1
            cat = "new_major_in_osm"
            sev = "low"
            score = 30.0 + min(30.0, ol["length_m"] / 15.0)
            has_ov = 1 if ol["link_id"] in override_lids else 0
            dkey = f"{cat}:osm:{c_lon:.4f}:{c_lat:.4f}:{ol['link_id']}"
            rname = ol["name"] or ol["route_ref"]
            diff_batch.append((
                diff_id, dkey, cat, sev, round(score, 2),
                f"OSM 新增幹道/匝道：{rname or ol['road_class']} ({ol['length_m']}m)",
                f"原圖資覆蓋率僅 {cov:.0%}（新闢道路/交流道）",
                rname,
                None, ol["link_id"],
                round(c_lon, 6), round(c_lat, 6), ol["length_m"], has_ov,
                "{}", _props_json(ol), "{}", gblob,
            ))
            diff_rtree_batch.append((diff_id, min_lon, max_lon, min_lat, max_lat))
            cat_counts[cat] += 1
            sev_counts[sev] += 1
            ov_counts["with_override" if has_ov else "without_override"] += 1
            _add_to_clusters(cat, sev, c_lon, c_lat)
            _record_sample(cat, {
                "diff_key": dkey,
                "severity": sev,
                "priority_score": round(score, 2),
                "title": f"OSM 新增幹道/匝道：{rname or ol['road_class']} ({ol['length_m']}m)",
                "road_name": rname,
                "legacy_link_id": None,
                "osm_link_id": ol["link_id"],
                "center_lon": round(c_lon, 6),
                "center_lat": round(c_lat, 6),
                "length_m": ol["length_m"],
                "has_override": has_ov,
            })

    if diff_batch:
        dst.executemany("INSERT INTO diff_items VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", diff_batch)
        dst.executemany("INSERT INTO diff_rtree VALUES (?,?,?,?,?)", diff_rtree_batch)
        diff_batch.clear()
        diff_rtree_batch.clear()

    # 5. Write diff_clusters & indexes & diff_meta
    cluster_rows = []
    for band, cells in clusters.items():
        for ck, acc in cells.items():
            n_all = acc[2]
            cluster_rows.append((
                band, ck,
                round(acc[0] / n_all, 6), round(acc[1] / n_all, 6),
                acc[3], acc[4],
                json.dumps(dict(acc[5]), ensure_ascii=False),
                round(acc[6], 6), round(acc[7], 6), round(acc[8], 6), round(acc[9], 6),
            ))
    dst.executemany("INSERT INTO diff_clusters VALUES (?,?,?,?,?,?,?,?,?,?,?)", cluster_rows)

    dst.executescript("""
        CREATE INDEX idx_diff_prio ON diff_items(priority_score DESC);
        CREATE INDEX idx_diff_cat ON diff_items(category, priority_score DESC);
        CREATE INDEX idx_diff_sev ON diff_items(severity, priority_score DESC);
        CREATE INDEX idx_diff_name ON diff_items(road_name);
        CREATE INDEX idx_diff_osm ON diff_items(osm_link_id);
        CREATE INDEX idx_diff_leg ON diff_items(legacy_link_id);
    """)

    built_at = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    elapsed = round(time.time() - t0, 2)
    summary = {
        "schema_ver": "1",
        "built_at": built_at,
        "elapsed_sec": elapsed,
        "legacy_links_total": leg_count,
        "osm_links_total": len(osm_idx.links),
        "total_diff_items": diff_id,
        "actionable_diff_items": sum(v for k, v in cat_counts.items() if k in DIFF_CATEGORIES_ACTIONABLE),
        "by_category": dict(cat_counts),
        "by_severity": dict(sev_counts),
        "by_override": dict(ov_counts),
        "clusters_coarse": len(clusters["coarse"]),
        "clusters_medium": len(clusters["medium"]),
    }

    dst.executemany(
        "INSERT INTO diff_meta (key, value) VALUES (?, ?)",
        [
            ("schema_ver", "1"),
            ("built_at", built_at),
            ("legacy_gpkg", legacy_gpkg),
            ("osm_gpkg", osm_gpkg),
            ("summary_json", json.dumps(summary, ensure_ascii=False)),
        ],
    )
    dst.commit()
    dst.close()

    _atomic_replace_with_retry(tmp_path, out_sqlite, retries=5, delay_s=0.3)

    report = {
        "summary": summary,
        "top_samples_by_category": dict(top_samples),
    }
    if report_out:
        os.makedirs(os.path.dirname(os.path.abspath(report_out)), exist_ok=True)
        with open(report_out, "w", encoding="utf-8") as f:
            json.dump(report, f, ensure_ascii=False, indent=2)

    print(f"[Diff] DONE in {elapsed}s (reverse={time.time() - t2:.1f}s): {json.dumps(summary, ensure_ascii=False)}", flush=True)
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description="Analyze Legacy vs Current OSM GPKG overlay diffs.")
    parser.add_argument("--legacy", required=True, help="Path to ShioriMaster.gpkg (read-only)")
    parser.add_argument("--osm", required=True, help="Path to ShioriOsmMaster_v37.gpkg (read-only)")
    parser.add_argument("--out", required=True, help="Output legacy_osm_diff.sqlite path")
    parser.add_argument("--overrides", default="", help="Optional custom_overrides.json (read-only)")
    parser.add_argument("--report-out", default="", help="Optional summary report JSON path")
    args = parser.parse_args()
    build_diff_sqlite(args.legacy, args.osm, args.out, overrides_path=args.overrides, report_out=args.report_out)


if __name__ == "__main__":
    main()
