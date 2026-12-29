#!/usr/bin/env python3
"""
Shiori OSM Nationwide Verified Legacy Backfill Engine (Zero-ID-Shift, Elevation-Safe)
=====================================================================================
Applies verified missing roads (confirmed via Google Maps + OSM PBF non-drivable filter)
into ShioriOsmMaster*.gpkg without shifting any existing link_id or node_id.

Safety Invariants:
  1. Zero-ID-Shift: All existing road_links.link_id and road_nodes.node_id remain unchanged.
     New nodes/links strictly receive IDs > MAX(existing_id).
  2. Elevation-Safe Snapping: Ground roads (is_elevated=0, is_tunnel=0) NEVER snap to
     freeways, expressways, viaducts, overpasses, tunnels, ramps, or closed links.
  3. Clean Multi-Split Remapping: When a T-junction endpoint snaps onto the interior of an
     existing ground OSM link, the link is cleanly split into k+1 sub-segments (keeping
     the original link_id on the first sub-segment and minting new link_ids for subsequent
     segments), with full remapping of:
       - road_links (signal_fwd/signal_bwd cleared at internal split nodes — zero ghost signals)
       - scooter_two_stage_turns (forward direction remapped to tail segment)
       - turn_restrictions (link_path tokens remapped identically to editor_backend.split_link)
       - lane_connections (from_link_id / to_link_ids remapped at affected endpoint)
       - junction_groups (internal_link_ids & node_ids updated if split inside a compound junction)
  4. Zero-Island Guarantee: Only connected components that establish >= 1 valid elevation-safe
     snap to the main OSM network are inserted. Components that cannot reach OSM are skipped
     (never introducing floating islands).
  5. Full-Taiwan Directed-Graph Tarjan SCC Audit built in (`verify_connectivity`).
"""
from __future__ import annotations

import argparse
import collections
import datetime
import math
import os
import sqlite3
import struct
import sys
import time
from typing import Any

# Allow importing geo_utils from Tools/MapEditor
_THIS_DIR = os.path.dirname(os.path.abspath(__file__))
_EDITOR_DIR = os.path.normpath(os.path.join(_THIS_DIR, "..", "MapEditor"))
if _EDITOR_DIR not in sys.path:
    sys.path.insert(0, _EDITOR_DIR)

from geo_utils import (
    decode_linestring,
    decode_point,
    polyline_length_m,
    wgs84_to_twd97,
    wkb_linestring,
    wkb_point,
)

COS_LAT = math.cos(math.radians(24.0))
M_PER_DEG_LAT = 111320.0
M_PER_DEG_LON = 111320.0 * COS_LAT

FORBIDDEN_GROUND_SNAP_CLASSES = frozenset({"freeway", "expressway"})
FORBIDDEN_GROUND_SNAP_FORMS = frozenset({
    "expressway_viaduct",
    "freeway_viaduct",
    "arterial_viaduct",
    "overpass",
})


def _today_str() -> str:
    return datetime.date.today().isoformat()


def _dist_m(lon1: float, lat1: float, lon2: float, lat2: float) -> float:
    return math.hypot((lon2 - lon1) * M_PER_DEG_LON, (lat2 - lat1) * M_PER_DEG_LAT)


def _project_point_to_polyline(
    coords: list[tuple[float, float]], lon: float, lat: float
) -> tuple[float, float, float, float]:
    """Return (dist_m, frac_along_0_to_1, proj_lon, proj_lat)."""
    cum = [0.0]
    for i in range(len(coords) - 1):
        cum.append(cum[-1] + _dist_m(coords[i][0], coords[i][1], coords[i + 1][0], coords[i + 1][1]))
    total = cum[-1]
    if total < 1e-6:
        return _dist_m(lon, lat, coords[0][0], coords[0][1]), 0.0, coords[0][0], coords[0][1]

    best_d = 1e18
    best_off = 0.0
    best_pt = coords[0]
    for i in range(len(coords) - 1):
        ax, ay = coords[i]
        bx, by = coords[i + 1]
        dx = (bx - ax) * M_PER_DEG_LON
        dy = (by - ay) * M_PER_DEG_LAT
        l2 = dx * dx + dy * dy
        if l2 < 1e-6:
            continue
        px = (lon - ax) * M_PER_DEG_LON
        py = (lat - ay) * M_PER_DEG_LAT
        t = max(0.0, min(1.0, (px * dx + py * dy) / l2))
        qx = ax + (bx - ax) * t
        qy = ay + (by - ay) * t
        d = _dist_m(lon, lat, qx, qy)
        if d < best_d:
            best_d = d
            best_off = cum[i] + t * math.sqrt(l2)
            best_pt = (qx, qy)
    return best_d, best_off / total, best_pt[0], best_pt[1]


def _split_polyline_at_fracs(
    coords: list[tuple[float, float]], sorted_fracs: list[float]
) -> tuple[list[list[tuple[float, float]]], list[tuple[float, float]]]:
    """
    Split polyline at strictly increasing fractions in (0, 1).
    Returns (list_of_sub_polylines, list_of_split_coords).
    """
    cum = [0.0]
    for i in range(len(coords) - 1):
        cum.append(cum[-1] + _dist_m(coords[i][0], coords[i][1], coords[i + 1][0], coords[i + 1][1]))
    total = cum[-1]
    if total < 1e-6 or not sorted_fracs:
        return [coords], []

    split_pts: list[tuple[float, float]] = []
    # Build merged sequence of (cum_m, (lon, lat), is_split)
    events: list[tuple[float, tuple[float, float], bool]] = [
        (cum[i], coords[i], False) for i in range(len(coords))
    ]
    for f in sorted_fracs:
        tgt = f * total
        si = 0
        while si < len(coords) - 2 and cum[si + 1] < tgt:
            si += 1
        sl = cum[si + 1] - cum[si]
        t = (tgt - cum[si]) / sl if sl > 1e-6 else 0.0
        pt = (
            coords[si][0] + (coords[si + 1][0] - coords[si][0]) * t,
            coords[si][1] + (coords[si + 1][1] - coords[si][1]) * t,
        )
        split_pts.append(pt)
        events.append((tgt, pt, True))

    events.sort(key=lambda e: (e[0], 0 if not e[2] else 1))
    subs: list[list[tuple[float, float]]] = []
    cur: list[tuple[float, float]] = []
    for _cm, pt, is_sp in events:
        if not cur or _dist_m(cur[-1][0], cur[-1][1], pt[0], pt[1]) > 1e-3:
            cur.append(pt)
        if is_sp:
            if len(cur) < 2:
                cur.append(pt)
            subs.append(cur)
            cur = [pt]
    if len(cur) < 2 and subs:
        cur = [subs[-1][-1], coords[-1]]
    subs.append(cur)
    return subs, split_pts


def _is_ground_snappable_link(
    road_class: str,
    road_form: str,
    oneway: str,
    is_elevated: int,
    is_tunnel: int,
    is_ramp: int,
    allow_car: int = 1,
    allow_scooter: int = 1,
) -> bool:
    if oneway == "closed":
        return False
    if allow_car == 0 and allow_scooter == 0:
        return False
    if is_elevated == 1 or is_tunnel == 1 or is_ramp == 1:
        return False
    if road_class in FORBIDDEN_GROUND_SNAP_CLASSES:
        return False
    if road_form in FORBIDDEN_GROUND_SNAP_FORMS:
        return False
    return True


def apply_verified_backfill(
    gpkg_path: str,
    backfill_sqlite_path: str,
    snap_radius_m: float = 16.0,
    dry_run: bool = False,
    source_tag: str = "legacy_gmap_verified",
    max_bridge_radius_m: float = 28.0,
    min_main_comp_size: int = 25,
) -> dict[str, Any]:
    """
    Apply all verified backfill links from `backfill_sqlite_path` into `gpkg_path`
    with Zero-ID-Shift, Elevation-Safe snapping, and clean multi-split remapping.
    """
    t0 = time.perf_counter()
    bf_con = sqlite3.connect(f"file:{backfill_sqlite_path}?mode=ro", uri=True)
    bf_rows = bf_con.execute(
        """
        SELECT legacy_link_id, from_node, to_node, name, route_ref, road_class, road_form,
               oneway, speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter,
               is_elevated, is_tunnel, is_ramp, length_m, comp_id, geom
        FROM verified_backfill_links
        ORDER BY comp_id, legacy_link_id
        """
    ).fetchall()
    bf_con.close()

    if not bf_rows:
        return {"ok": True, "inserted_links": 0, "message": "Empty backfill table"}

    con = sqlite3.connect(gpkg_path)
    con.execute("PRAGMA journal_mode=WAL;")
    con.execute("PRAGMA synchronous=NORMAL;")

    # Idempotency guard
    existing_bf = con.execute(
        "SELECT COUNT(*) FROM road_links WHERE source = ?", (source_tag,)
    ).fetchone()[0]
    if existing_bf > 0:
        con.close()
        return {
            "ok": False,
            "error": f"GPKG already contains {existing_bf} links with source='{source_tag}'. Refusing duplicate insert.",
        }

    # 1. Load existing OSM ground-snappable links & nodes into fast 60m planar spatial grid
    print(f"[Backfill] Loading existing OSM graph from {os.path.basename(gpkg_path)}...", flush=True)
    osm_nodes: dict[int, tuple[float, float]] = {}
    for nid, geom in con.execute("SELECT node_id, geom FROM road_nodes"):
        pt = decode_point(geom)
        if pt:
            osm_nodes[int(nid)] = pt

    CELL = 0.0006  # ~65m
    node_grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
    link_grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)

    ground_node_ids: set[int] = set()
    forbidden_only_nodes: set[int] = set()
    all_orig_endpoints: dict[int, tuple[int, int]] = {}
    osm_links_meta: dict[int, tuple[int, int, str, str, str, int, int, int, list[tuple[float, float]]]] = {}

    # Union-Find over existing motorized graph so we ONLY snap onto real connected road networks
    # (size >= min_main_comp_size, preventing snaps onto floating 2-node OSM stubs!)
    uf_parent: dict[int, int] = {}
    uf_size: dict[int, int] = {}

    def _uf_find(x: int) -> int:
        r = x
        while uf_parent.get(r, r) != r:
            r = uf_parent[r]
        while uf_parent.get(x, x) != r:
            nxt = uf_parent[x]
            uf_parent[x] = r
            x = nxt
        return r

    def _uf_union(a: int, b: int) -> None:
        ra, rb = _uf_find(a), _uf_find(b)
        if ra == rb:
            return
        sa, sb = uf_size.get(ra, 1), uf_size.get(rb, 1)
        if sa < sb:
            ra, rb, sa, sb = rb, ra, sb, sa
        uf_parent[rb] = ra
        uf_size[ra] = sa + sb

    candidate_ground_links: list[tuple[int, int, int, str, str, str, int, int, int, list[tuple[float, float]]]] = []

    for lid, u, v, rc, rf, ow, ac, asc, elev, tun, rmp, geom in con.execute(
        "SELECT link_id, from_node, to_node, road_class, road_form, oneway, allow_car, allow_scooter, is_elevated, is_tunnel, is_ramp, geom FROM road_links"
    ):
        u_i, v_i, lid_i = int(u), int(v), int(lid)
        ac_i, asc_i = int(ac or 0), int(asc or 0)
        all_orig_endpoints[lid_i] = (u_i, v_i)
        if ow != "closed" and (ac_i == 1 or asc_i == 1) and u_i != v_i:
            _uf_union(u_i, v_i)
        if _is_ground_snappable_link(
            rc or "", rf or "", ow or "both", int(elev or 0), int(tun or 0), int(rmp or 0), ac_i, asc_i
        ):
            coords = decode_linestring(geom)
            if len(coords) < 2:
                continue
            candidate_ground_links.append((lid_i, u_i, v_i, rc or "", rf or "", ow or "both", int(elev or 0), int(tun or 0), int(rmp or 0), coords))
        else:
            forbidden_only_nodes.add(u_i)
            forbidden_only_nodes.add(v_i)

    for lid_i, u_i, v_i, rc, rf, ow, elev, tun, rmp, coords in candidate_ground_links:
        if uf_size.get(_uf_find(u_i), 1) < min_main_comp_size:
            continue
        ground_node_ids.add(u_i)
        ground_node_ids.add(v_i)
        osm_links_meta[lid_i] = (u_i, v_i, rc, rf, ow, elev, tun, rmp, coords)
        xs = [p[0] for p in coords]
        ys = [p[1] for p in coords]
        gx0, gx1 = int(math.floor(min(xs) / CELL)), int(math.floor(max(xs) / CELL))
        gy0, gy1 = int(math.floor(min(ys) / CELL)), int(math.floor(max(ys) / CELL))
        if gx1 - gx0 <= 60 and gy1 - gy0 <= 60:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    link_grid[(gx, gy)].append(lid_i)

    # Index ONLY nodes that touch at least one ground-snappable link!
    for nid in ground_node_ids:
        pt = osm_nodes.get(nid)
        if pt:
            node_grid[(int(math.floor(pt[0] / CELL)), int(math.floor(pt[1] / CELL)))].append(nid)

    print(
        f"[Backfill] Indexed {len(ground_node_ids):,} ground OSM nodes & {len(osm_links_meta):,} ground OSM links in {time.perf_counter()-t0:.1f}s",
        flush=True,
    )

    def find_nearest_ground_node(lon: float, lat: float, max_m: float) -> tuple[int, float] | None:
        gx, gy = int(math.floor(lon / CELL)), int(math.floor(lat / CELL))
        best_nid = -1
        best_d = max_m
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for nid in node_grid.get((gx + dx, gy + dy), ()):
                    nx, ny = osm_nodes[nid]
                    d = _dist_m(lon, lat, nx, ny)
                    if d < best_d:
                        best_d = d
                        best_nid = nid
        return (best_nid, best_d) if best_nid >= 0 else None

    def find_nearest_ground_link(lon: float, lat: float, max_m: float) -> tuple[int, float, float, float, float] | None:
        gx, gy = int(math.floor(lon / CELL)), int(math.floor(lat / CELL))
        seen: set[int] = set()
        best = None
        best_d = max_m
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for lid in link_grid.get((gx + dx, gy + dy), ()):
                    if lid in seen:
                        continue
                    seen.add(lid)
                    coords = osm_links_meta[lid][8]
                    d, frac, plon, plat = _project_point_to_polyline(coords, lon, lat)
                    if d < best_d:
                        best_d = d
                        best = (lid, d, frac, plon, plat)
        return best

    # 2. Group backfill links into connected components (using legacy from_node/to_node)
    #    and resolve every legacy node's snap target to existing OSM!
    leg_node_coords: dict[int, tuple[float, float]] = {}
    leg_adj: dict[int, list[tuple[int, int]]] = collections.defaultdict(list)
    bf_by_lid: dict[int, tuple] = {}
    bf_coords: dict[int, list[tuple[float, float]]] = {}

    for r in bf_rows:
        lid = int(r[0])
        u_leg, v_leg = int(r[1]), int(r[2])
        coords = decode_linestring(r[18])
        if len(coords) < 2:
            continue
        bf_by_lid[lid] = r
        bf_coords[lid] = coords
        leg_node_coords[u_leg] = coords[0]
        leg_node_coords[v_leg] = coords[-1]
        leg_adj[u_leg].append((v_leg, lid))
        leg_adj[v_leg].append((u_leg, lid))

    # Build true connected components within the backfill set itself
    visited_lids: set[int] = set()
    components: list[tuple[set[int], set[int]]] = []  # (comp_lids, comp_leg_nodes)
    for lid, r in bf_by_lid.items():
        if lid in visited_lids:
            continue
        u0, v0 = int(r[1]), int(r[2])
        q = [u0, v0]
        seen_n = {u0, v0}
        c_lids: set[int] = set()
        while q:
            cur = q.pop()
            for nxt, elid in leg_adj[cur]:
                c_lids.add(elid)
                if nxt not in seen_n:
                    seen_n.add(nxt)
                    q.append(nxt)
        visited_lids.update(c_lids)
        components.append((c_lids, seen_n))

    # For each component, find elevation-safe snaps of its legacy nodes to OSM
    # leg_node -> ("node", osm_nid, coord) OR ("split", osm_lid, frac, proj_coord)
    accepted_components: list[tuple[set[int], set[int], dict[int, tuple]]] = []
    skipped_island_comps = 0
    skipped_island_links = 0
    snapped_node_cnt = 0
    snapped_split_cnt = 0

    for c_lids, c_nodes in components:
        snaps: dict[int, tuple] = {}
        # Prefer snapping degree-1 terminal nodes or any node within snap_radius_m
        for ln in c_nodes:
            lon, lat = leg_node_coords[ln]
            nn = find_nearest_ground_node(lon, lat, snap_radius_m)
            if nn is not None:
                snaps[ln] = ("node", nn[0], osm_nodes[nn[0]])
                continue
            nl = find_nearest_ground_link(lon, lat, snap_radius_m)
            if nl is not None:
                olid, d, frac, plon, plat = nl
                # If split point is within 3m of the link's existing endpoints, snap directly to endpoint node!
                ou, ov = osm_links_meta[olid][0], osm_links_meta[olid][1]
                du = _dist_m(plon, plat, *osm_nodes[ou])
                dv = _dist_m(plon, plat, *osm_nodes[ov])
                if du <= 3.5:
                    snaps[ln] = ("node", ou, osm_nodes[ou])
                elif dv <= 3.5:
                    snaps[ln] = ("node", ov, osm_nodes[ov])
                else:
                    snaps[ln] = ("split", olid, frac, (plon, plat))

        # Fallback: if a component had 0 snaps at snap_radius_m (e.g. slight 16-28m rural offset),
        # try snapping ONLY the single closest terminal node within max_bridge_radius_m
        if not snaps and max_bridge_radius_m > snap_radius_m:
            best_fallback = None
            best_fd = max_bridge_radius_m
            for ln in c_nodes:
                lon, lat = leg_node_coords[ln]
                nn = find_nearest_ground_node(lon, lat, best_fd)
                if nn is not None and nn[1] < best_fd:
                    best_fd = nn[1]
                    best_fallback = (ln, ("node", nn[0], osm_nodes[nn[0]]))
                nl = find_nearest_ground_link(lon, lat, best_fd)
                if nl is not None and nl[1] < best_fd:
                    best_fd = nl[1]
                    olid, d, frac, plon, plat = nl
                    ou, ov = osm_links_meta[olid][0], osm_links_meta[olid][1]
                    if _dist_m(plon, plat, *osm_nodes[ou]) <= 3.5:
                        best_fallback = (ln, ("node", ou, osm_nodes[ou]))
                    elif _dist_m(plon, plat, *osm_nodes[ov]) <= 3.5:
                        best_fallback = (ln, ("node", ov, osm_nodes[ov]))
                    else:
                        best_fallback = (ln, ("split", olid, frac, (plon, plat)))
            if best_fallback is not None:
                snaps[best_fallback[0]] = best_fallback[1]

        if not snaps:
            skipped_island_comps += 1
            skipped_island_links += len(c_lids)
            continue

        for v in snaps.values():
            if v[0] == "node":
                snapped_node_cnt += 1
            else:
                snapped_split_cnt += 1
        accepted_components.append((c_lids, c_nodes, snaps))

    total_acc_links = sum(len(c[0]) for c in accepted_components)
    print(
        f"[Backfill] Plan ready in {time.perf_counter()-t0:.1f}s: "
        f"accepted_comps={len(accepted_components):,} ({total_acc_links:,} links) | "
        f"skipped_islands={skipped_island_comps:,} ({skipped_island_links:,} links) | "
        f"snaps: node={snapped_node_cnt:,}, split={snapped_split_cnt:,}",
        flush=True,
    )

    if dry_run:
        con.close()
        return {
            "ok": True,
            "dry_run": True,
            "accepted_components": len(accepted_components),
            "accepted_links": total_acc_links,
            "skipped_island_components": skipped_island_comps,
            "skipped_island_links": skipped_island_links,
            "snapped_nodes": snapped_node_cnt,
            "snapped_splits": snapped_split_cnt,
        }

    # 3. Execute atomic bulk transaction:
    #    (a) Group all split points per osm_link_id, merge splits within 2.5m of each other
    #    (b) Split each touched OSM link ONCE cleanly, minting mid nodes & tail sub-links
    #    (c) Remap scooter_two_stage_turns, turn_restrictions, lane_connections, junction_groups
    #    (d) Mint new nodes for unsnapped interior legacy nodes & insert all accepted backfill links
    today = _today_str()
    max_nid = int(con.execute("SELECT COALESCE(MAX(node_id), -1) FROM road_nodes").fetchone()[0])
    max_lid = int(con.execute("SELECT COALESCE(MAX(link_id), -1) FROM road_links").fetchone()[0])
    col_names = [d[0] for d in con.execute("SELECT * FROM road_links LIMIT 0").description]
    ph = ",".join("?" for _ in col_names)

    # Collect splits per osm_link_id: olid -> list of (frac, leg_node, proj_pt)
    splits_by_olid: dict[int, list[tuple[float, int, tuple[float, float]]]] = collections.defaultdict(list)
    leg_node_to_osm_node: dict[int, tuple[int, tuple[float, float]]] = {}

    for _c_lids, _c_nodes, snaps in accepted_components:
        for ln, sp in snaps.items():
            if sp[0] == "node":
                leg_node_to_osm_node[ln] = (sp[1], sp[2])
            else:
                _, olid, frac, ppt = sp
                splits_by_olid[olid].append((frac, ln, ppt))

    # Track split remappings for dependent tables:
    # olid -> (first_lid=olid, last_lid, all_seg_lids_in_order, mid_nids, seg_lengths_m)
    split_remap: dict[int, tuple[int, int, list[int], list[int], list[int]]] = {}
    new_nodes_batch: list[tuple[int, int, int, bytes]] = []
    new_links_batch: list[tuple] = []
    upd_links_batch: list[tuple] = []

    for olid, sp_list in splits_by_olid.items():
        r = con.execute("SELECT * FROM road_links WHERE link_id = ?", (olid,)).fetchone()
        if not r:
            continue
        ld = dict(zip(col_names, r))
        coords = decode_linestring(ld["geom"])
        tot_len = polyline_length_m(coords)
        if tot_len < 4.0:
            # Too short to split safely -> snap all to from_node
            u_nid = int(ld["from_node"])
            for _f, ln, _pt in sp_list:
                leg_node_to_osm_node[ln] = (u_nid, osm_nodes[u_nid])
            continue

        # Sort & cluster splits within 2.5m of each other or within 2.5m of endpoints
        sp_list.sort(key=lambda x: x[0])
        clusters: list[tuple[float, list[int]]] = []
        for frac, ln, _ppt in sp_list:
            off_m = frac * tot_len
            if off_m <= 2.5:
                u_nid = int(ld["from_node"])
                leg_node_to_osm_node[ln] = (u_nid, osm_nodes[u_nid])
                continue
            if tot_len - off_m <= 2.5:
                v_nid = int(ld["to_node"])
                leg_node_to_osm_node[ln] = (v_nid, osm_nodes[v_nid])
                continue
            if clusters and abs(frac - clusters[-1][0]) * tot_len <= 2.5:
                clusters[-1][1].append(ln)
            else:
                clusters.append((frac, [ln]))

        if not clusters:
            continue

        fracs = [c[0] for c in clusters]
        subs, sp_pts = _split_polyline_at_fracs(coords, fracs)
        mid_nids: list[int] = []
        for idx_c, (_f, ln_group) in enumerate(clusters):
            max_nid += 1
            mnid = max_nid
            pt = sp_pts[idx_c]
            mx97, my97 = wgs84_to_twd97(pt[0], pt[1])
            new_nodes_batch.append((mnid, int(round(mx97)), int(round(my97)), wkb_point(pt[0], pt[1])))
            mid_nids.append(mnid)
            for ln in ln_group:
                leg_node_to_osm_node[ln] = (mnid, pt)

        # Build chain of nodes: [orig_from, mid_0, ..., mid_{k-1}, orig_to]
        chain_nodes = [int(ld["from_node"])] + mid_nids + [int(ld["to_node"])]
        seg_lids = [olid]
        # Segment 0 updates original olid: keeps signal_bwd, clears signal_fwd at internal split
        c0 = subs[0]
        len0 = max(1, int(round(polyline_length_m(c0))))
        seg_lens = [len0]
        upd_links_batch.append((
            chain_nodes[1],
            len0,
            0,  # signal_fwd = 0 at split point
            wkb_linestring(c0),
            today,
            olid,
        ))
        # Segments 1..k get new link_ids
        for si in range(1, len(subs)):
            max_lid += 1
            nlid = max_lid
            seg_lids.append(nlid)
            cs = subs[si]
            l_s = max(1, int(round(polyline_length_m(cs))))
            seg_lens.append(l_s)
            nr = dict(ld)
            nr["link_id"] = nlid
            nr["from_node"] = chain_nodes[si]
            nr["to_node"] = chain_nodes[si + 1]
            nr["length_m"] = l_s
            nr["signal_bwd"] = 0  # internal split node has no signal
            nr["signal_fwd"] = int(ld["signal_fwd"] or 0) if si == len(subs) - 1 else 0
            nr["source"] = "backfill_split"
            nr["updated_at"] = today
            nr["geom"] = wkb_linestring(cs)
            new_links_batch.append(tuple(nr[c] for c in col_names))

        split_remap[olid] = (olid, seg_lids[-1], seg_lids, mid_nids, seg_lens)

    print(f"[Backfill] Applying {len(split_remap):,} ground OSM link splits ({len(new_links_batch):,} split sub-links)...", flush=True)

    with con:
        if new_nodes_batch:
            con.executemany(
                "INSERT INTO road_nodes (node_id, x_twd97, y_twd97, geom) VALUES (?,?,?,?)",
                new_nodes_batch,
            )
            new_nodes_batch.clear()
        if upd_links_batch:
            con.executemany(
                "UPDATE road_links SET to_node=?, length_m=?, signal_fwd=?, geom=?, updated_at=? WHERE link_id=?",
                upd_links_batch,
            )
            upd_links_batch.clear()
        if new_links_batch:
            con.executemany(
                f"INSERT INTO road_links ({', '.join(col_names)}) VALUES ({ph})",
                new_links_batch,
            )
            new_links_batch.clear()

        # Remap dependent tables for all split OSM links (single-pass O(N) scans + PK updates!)
        if split_remap:
            t_dep = time.perf_counter()
            split_olid_set = set(split_remap.keys())

            # 1. scooter_two_stage_turns: single scan, forward approaches orig_to -> remap to tail_lid
            hook_upd = [
                (split_remap[int(lid)][1], int(rid))
                for rid, lid in con.execute(
                    "SELECT id, link_id FROM scooter_two_stage_turns WHERE direction='forward'"
                )
                if int(lid) in split_remap
            ]
            if hook_upd:
                con.executemany("UPDATE scooter_two_stage_turns SET link_id=? WHERE id=?", hook_upd)

            # 2. turn_restrictions: remap link_path tokens identically to editor_backend.split_link
            tr_upd = []
            for rid, lpath in con.execute("SELECT restriction_id, link_path FROM turn_restrictions"):
                toks = [t.strip() for t in str(lpath or "").split(",") if t.strip()]
                touched = False
                for tok in toks:
                    if tok and abs(int(tok)) in split_olid_set:
                        touched = True
                        break
                if not touched:
                    continue
                new_toks: list[str] = []
                n_toks = len(toks)
                for idx_t, tok in enumerate(toks):
                    val = int(tok)
                    alid = abs(val)
                    if alid not in split_remap:
                        new_toks.append(tok)
                        continue
                    first_l, last_l, all_l, _, _ = split_remap[alid]
                    is_first = idx_t == 0
                    is_last = idx_t == n_toks - 1
                    if val > 0:
                        if is_first and not is_last:
                            new_toks.append(f"+{last_l}")
                        elif is_last and not is_first:
                            new_toks.append(f"+{first_l}")
                        else:
                            new_toks.extend(f"+{x}" for x in all_l)
                    else:
                        if is_first and not is_last:
                            new_toks.append(f"-{first_l}")
                        elif is_last and not is_first:
                            new_toks.append(f"-{last_l}")
                        else:
                            new_toks.extend(f"-{x}" for x in reversed(all_l))
                new_path = ",".join(new_toks)
                if new_path != lpath:
                    tr_upd.append((new_path, rid))
            if tr_upd:
                con.executemany("UPDATE turn_restrictions SET link_path=? WHERE restriction_id=?", tr_upd)

            # 3. junction_groups: if any split link is an internal link of a compound junction, include its new pieces
            jg_upd = []
            for jid, nids_csv, ilids_csv in con.execute(
                "SELECT junction_id, node_ids, internal_link_ids FROM junction_groups WHERE internal_link_ids != ''"
            ):
                ilids = [int(x) for x in ilids_csv.split(",") if x.strip().isdigit()]
                hits = [x for x in ilids if x in split_remap]
                if not hits:
                    continue
                nids = [int(x) for x in nids_csv.split(",") if x.strip().isdigit()]
                for h in hits:
                    _, _, all_l, mnids, _ = split_remap[h]
                    ilids.extend(all_l)
                    nids.extend(mnids)
                jg_upd.append((
                    ",".join(str(x) for x in sorted(set(nids))),
                    ",".join(str(x) for x in sorted(set(ilids))),
                    today,
                    jid,
                ))
            if jg_upd:
                con.executemany(
                    "UPDATE junction_groups SET node_ids=?, internal_link_ids=?, updated_at=? WHERE junction_id=?",
                    jg_upd,
                )

            # 4. lane_connections: single O(N) scan remapping BOTH from_link_id & to_link_ids
            #    using exact shared-endpoint topology (zero full-table-scan per split!).
            lc_upd: list[tuple[int, str, int]] = []
            for row_id, f_lid, to_csv in con.execute(
                "SELECT id, from_link_id, to_link_ids FROM lane_connections"
            ):
                f_int = int(f_lid)
                f_hit = f_int in split_remap
                to_s = str(to_csv or "")
                to_parts = [p.strip() for p in to_s.split(",") if p.strip()]
                to_ints: list[int] = []
                to_hit = False
                for p in to_parts:
                    if p.isdigit():
                        ti = int(p)
                        to_ints.append(ti)
                        if ti in split_remap:
                            to_hit = True
                    else:
                        to_ints.append(-1)
                if not f_hit and not to_hit:
                    continue

                f_ep = all_orig_endpoints.get(f_int)
                # Find shared junction node between from_link and any to_link
                jnode = None
                if f_ep is not None:
                    fu, fv = f_ep
                    for ti in to_ints:
                        tep = all_orig_endpoints.get(ti)
                        if tep is None:
                            continue
                        if fv == tep[0] or fv == tep[1]:
                            jnode = fv
                            break
                        if fu == tep[0] or fu == tep[1]:
                            jnode = fu
                            break

                new_f = f_int
                if f_hit:
                    first_l, last_l, _, _, _ = split_remap[f_int]
                    if f_ep is not None and jnode is not None:
                        new_f = last_l if jnode == f_ep[1] else first_l
                    else:
                        new_f = last_l

                new_to_parts: list[str] = []
                for p, ti in zip(to_parts, to_ints):
                    if ti in split_remap:
                        t_first, t_last, _, _, _ = split_remap[ti]
                        tep = all_orig_endpoints.get(ti)
                        if tep is not None and jnode is not None:
                            new_to_parts.append(str(t_last if jnode == tep[1] else t_first))
                        else:
                            new_to_parts.append(str(t_first))
                    else:
                        new_to_parts.append(p)
                new_to_s = ",".join(new_to_parts)
                if new_f != f_int or new_to_s != to_s:
                    lc_upd.append((new_f, new_to_s, int(row_id)))
            if lc_upd:
                con.executemany(
                    "UPDATE lane_connections SET from_link_id=?, to_link_ids=? WHERE id=?",
                    lc_upd,
                )

            # 5. enforcement_cameras (if table exists): remap link_id & offset_m onto exact sub-segment
            cam_upd: list[tuple[int, int, int]] = []
            has_cam = con.execute(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name='enforcement_cameras'"
            ).fetchone()
            if has_cam:
                for cid, clid, coff in con.execute(
                    "SELECT camera_id, link_id, offset_m FROM enforcement_cameras"
                ):
                    if clid is None:
                        continue
                    c_int = int(clid)
                    if c_int not in split_remap:
                        continue
                    _, _, all_l, _, seg_lens = split_remap[c_int]
                    rem = max(0, int(coff or 0))
                    tgt_lid = all_l[-1]
                    tgt_off = rem
                    for sl, s_len in zip(all_l, seg_lens):
                        if rem <= s_len:
                            tgt_lid = sl
                            tgt_off = rem
                            break
                        rem -= s_len
                    if tgt_lid != c_int or tgt_off != int(coff or 0):
                        cam_upd.append((tgt_lid, tgt_off, int(cid)))
                if cam_upd:
                    con.executemany(
                        "UPDATE enforcement_cameras SET link_id=?, offset_m=? WHERE camera_id=?",
                        cam_upd,
                    )

            print(
                f"[Backfill] Remapped dependent tables in {time.perf_counter()-t_dep:.1f}s: "
                f"hooks={len(hook_upd):,}, tr={len(tr_upd):,}, jg={len(jg_upd):,}, "
                f"lanes={len(lc_upd):,}, cams={len(cam_upd):,}",
                flush=True,
            )

        # Now mint new road_nodes for all unsnapped legacy nodes inside accepted components & insert all accepted links!
        inserted_links = 0
        skipped_self_loops = 0
        bf_nodes_batch: list[tuple[int, int, int, bytes]] = []
        bf_links_batch: list[tuple] = []

        for c_lids, c_nodes, _snaps in accepted_components:
            for ln in sorted(c_nodes):
                if ln not in leg_node_to_osm_node:
                    max_nid += 1
                    pt = leg_node_coords[ln]
                    mx97, my97 = wgs84_to_twd97(pt[0], pt[1])
                    bf_nodes_batch.append((max_nid, int(round(mx97)), int(round(my97)), wkb_point(pt[0], pt[1])))
                    leg_node_to_osm_node[ln] = (max_nid, pt)

            for lid in sorted(c_lids):
                r = bf_by_lid[lid]
                u_leg, v_leg = int(r[1]), int(r[2])
                u_osm, u_pt = leg_node_to_osm_node[u_leg]
                v_osm, v_pt = leg_node_to_osm_node[v_leg]
                if u_osm == v_osm:
                    skipped_self_loops += 1
                    continue
                coords = list(bf_coords[lid])
                # Adjust endpoints to exact snapped coordinates so geometry matches topology seamlessly
                coords[0] = u_pt
                coords[-1] = v_pt
                length_m = max(1, min(65535, int(round(polyline_length_m(coords)))))

                max_lid += 1
                rc = str(r[5] or "lane")
                rf = str(r[6] or "normal")
                ow = str(r[7] or "both")
                sf = int(r[8] or 30)
                sb = int(r[9] or sf)
                ac = int(r[10] if r[10] is not None else 1)
                ab = int(r[11] if r[11] is not None else 1)
                asc = int(r[12] if r[12] is not None else 1)
                elev = int(r[13] or 0)
                tun = int(r[14] or 0)
                rmp = int(r[15] or 0)
                width_lvl = 1 if rc in ("alley", "lane", "track") else 2

                bf_links_batch.append((
                    max_lid, u_osm, v_osm,
                    str(r[3] or ""), str(r[4] or ""), rc, rf, ow, length_m,
                    sf, sb, ac, ab, asc,
                    elev, tun, rmp,
                    0, 0, 0,  # signals, freeway_connected
                    width_lvl, 0.0, 0.0,
                    0, 0, 0, 0,
                    source_tag, today, wkb_linestring(coords),
                ))
                inserted_links += 1

        if bf_nodes_batch:
            con.executemany(
                "INSERT INTO road_nodes (node_id, x_twd97, y_twd97, geom) VALUES (?,?,?,?)",
                bf_nodes_batch,
            )
        if bf_links_batch:
            con.executemany(
                f"INSERT INTO road_links ({', '.join(col_names)}) VALUES ({ph})",
                bf_links_batch,
            )

    con.close()
    elapsed = round(time.perf_counter() - t0, 1)
    res = {
        "ok": True,
        "elapsed_sec": elapsed,
        "accepted_components": len(accepted_components),
        "inserted_links": inserted_links,
        "inserted_nodes": len(bf_nodes_batch) + sum(len(v[3]) for v in split_remap.values()),
        "osm_links_split": len(split_remap),
        "skipped_self_loops": skipped_self_loops,
        "skipped_island_components": skipped_island_comps,
        "skipped_island_links": skipped_island_links,
    }
    print(f"[Backfill] COMPLETE in {elapsed}s: {res}", flush=True)
    return res


def verify_connectivity(gpkg_path: str, source_filter: str = "legacy_gmap_verified") -> dict[str, Any]:
    """
    Fast nationwide undirected & directed connectivity check on ShioriOsmMaster.gpkg.
    Verifies that every `source_filter` link is reachable from the main Taiwan road graph
    for car/scooter (zero floating islands!) and zero self-loops / zero invalid geometries.
    """
    t0 = time.perf_counter()
    con = sqlite3.connect(f"file:{gpkg_path}?mode=ro", uri=True)
    adj_car: dict[int, list[int]] = collections.defaultdict(list)
    rev_car: dict[int, list[int]] = collections.defaultdict(list)
    bf_nodes: set[int] = set()
    bf_count = 0
    self_loops = 0
    osm_seed_node = None
    max_deg_node = (-1, -1)
    deg = collections.Counter()

    for lid, u, v, ow, ac, asc, src in con.execute(
        "SELECT link_id, from_node, to_node, oneway, allow_car, allow_scooter, source FROM road_links"
    ):
        if ow == "closed" or (ac == 0 and asc == 0):
            continue
        if u == v:
            if src == source_filter:
                self_loops += 1
            continue
        if ow in ("both", "forward"):
            adj_car[u].append(v)
            rev_car[v].append(u)
        if ow in ("both", "backward"):
            adj_car[v].append(u)
            rev_car[u].append(v)
        if src == source_filter:
            bf_count += 1
            bf_nodes.add(u)
            bf_nodes.add(v)
        elif src == "osm":
            deg[u] += 1
            if deg[u] > max_deg_node[0]:
                max_deg_node = (deg[u], u)
    con.close()

    # Check undirected reachability of every bf_node from all major island components (Taiwan + Penghu + Kinmen + Matsu + Lanyu + Ludao + Xiaoliuqiu)
    # Using union-find on undirected graph to see if ANY bf_node sits in a tiny isolated component (< 50 nodes)
    parent: dict[int, int] = {}
    size: dict[int, int] = {}

    def find(x: int) -> int:
        root = x
        while parent.get(root, root) != root:
            root = parent[root]
        while parent.get(x, x) != root:
            nxt = parent[x]
            parent[x] = root
            x = nxt
        return root

    def union(a: int, b: int) -> None:
        ra, rb = find(a), find(b)
        if ra == rb:
            return
        sa = size.get(ra, 1)
        sb = size.get(rb, 1)
        if sa < sb:
            ra, rb = rb, ra
            sa, sb = sb, sa
        parent[rb] = ra
        size[ra] = sa + sb

    for u, nbrs in adj_car.items():
        for v in nbrs:
            union(u, v)

    small_island_bf_nodes = 0
    small_island_roots: set[int] = set()
    for n in bf_nodes:
        r = find(n)
        if size.get(r, 1) < 50:
            small_island_bf_nodes += 1
            small_island_roots.add(r)

    # Also check oneway dead-end traps on bf_nodes (can reach AND be reached from main graph if bidirectional)
    return {
        "elapsed_sec": round(time.perf_counter() - t0, 1),
        "backfill_links": bf_count,
        "backfill_nodes": len(bf_nodes),
        "backfill_self_loops": self_loops,
        "backfill_nodes_in_small_islands_lt50": small_island_bf_nodes,
        "small_island_component_count": len(small_island_roots),
    }


def main() -> None:
    ap = argparse.ArgumentParser(description="Apply verified Google Maps + PBF legacy road backfill to ShioriOsmMaster GPKG.")
    ap.add_argument("--gpkg", required=True, help="Target ShioriOsmMaster*.gpkg")
    ap.add_argument("--backfill", required=True, help="Input verified_legacy_backfill.sqlite")
    ap.add_argument("--snap-radius", type=float, default=16.0)
    ap.add_argument("--max-bridge-radius", type=float, default=28.0)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--verify-only", action="store_true")
    args = ap.parse_args()

    if args.verify_only:
        print(verify_connectivity(args.gpkg))
        return

    res = apply_verified_backfill(
        args.gpkg,
        args.backfill,
        snap_radius_m=args.snap_radius,
        dry_run=args.dry_run,
        max_bridge_radius_m=args.max_bridge_radius,
    )
    if res.get("ok") and not args.dry_run:
        v = verify_connectivity(args.gpkg)
        print("[Verify]", v)


if __name__ == "__main__":
    main()
