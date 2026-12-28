"""
Real-time 3-vehicle (Car / BigBike / Scooter) local test router running directly
against ShioriOsmMaster.gpkg + sidecar spatial index so edits can be verified
immediately without waiting for a full snet compile.
"""
from __future__ import annotations

import collections
import heapq
import math
import sqlite3
import struct
import time

from geo_utils import decode_linestring, skip_gpkg_hdr, wgs84_to_twd97

_VEHICLES = ("car", "bigbike", "scooter")

_DAY_NAMES = ("mon", "tue", "wed", "thu", "fri", "sat", "sun")


def _day_matches(days_str: str, day_name: str) -> bool:
    if not days_str or days_str == "all":
        return True
    parts = [p.strip().lower() for p in days_str.split(",") if p.strip()]
    return day_name in parts


def _time_matches(tw_ids_str: str, tw_map: dict[int, tuple[str, str]], hhmm: str) -> bool:
    if not tw_ids_str or not tw_ids_str.strip():
        return True
    for tok in tw_ids_str.split(","):
        tok = tok.strip()
        if not tok:
            continue
        try:
            wid = int(tok)
        except ValueError:
            continue
        tw = tw_map.get(wid)
        if not tw:
            continue
        t_from, t_to = tw
        if t_from <= t_to:
            if t_from <= hhmm <= t_to:
                return True
        else:
            # Overnight window e.g. 22:00-06:00
            if hhmm >= t_from or hhmm <= t_to:
                return True
    return False


def _angle_diff(b1: float, b2: float) -> float:
    """Signed turn angle in (-180, 180]: negative = left, positive = right."""
    return (b2 - b1 + 180.0) % 360.0 - 180.0


def _maneuver_label(turn_ang: float, is_two_stage: bool = False) -> str:
    if is_two_stage:
        return "兩段式左轉"
    if abs(turn_ang) >= 145.0:
        return "迴轉"
    if turn_ang <= -40.0:
        return "左轉"
    if turn_ang >= 40.0:
        return "右轉"
    if turn_ang <= -18.0:
        return "微左"
    if turn_ang >= 18.0:
        return "微右"
    return "直行"


def _fast_linestring_ends(blob: bytes | None):
    """Extract only (p0, p1, pm2, pm1) from WKB LineString without decoding all vertices."""
    if not blob:
        return None
    pos = skip_gpkg_hdr(blob)
    if pos + 9 > len(blob):
        return None
    wtype, npts = struct.unpack_from("<II", blob, pos + 1)
    if wtype != 2 or npts < 2 or pos + 9 + npts * 16 > len(blob):
        return None
    base = pos + 9
    p0 = struct.unpack_from("<dd", blob, base)
    p1 = struct.unpack_from("<dd", blob, base + 16)
    if npts == 2:
        return p0, p1, p0, p1
    pm2 = struct.unpack_from("<dd", blob, base + (npts - 2) * 16)
    pm1 = struct.unpack_from("<dd", blob, base + (npts - 1) * 16)
    return p0, p1, pm2, pm1


def _point_to_polyline_dist_m(qx: float, qy: float, coords: list[tuple[float, float]]) -> float:
    pts97 = [wgs84_to_twd97(p[0], p[1]) for p in coords]
    best_d2 = 1e18
    for k in range(len(pts97) - 1):
        x0, y0 = pts97[k]
        x1, y1 = pts97[k + 1]
        dx, dy = x1 - x0, y1 - y0
        l2 = dx * dx + dy * dy
        t = max(0.0, min(1.0, ((qx - x0) * dx + (qy - y0) * dy) / l2)) if l2 > 1e-6 else 0.0
        d2 = (qx - (x0 + t * dx)) ** 2 + (qy - (y0 + t * dy)) ** 2
        if d2 < best_d2:
            best_d2 = d2
    return math.sqrt(best_d2)


def route_three_vehicles(
    gpkg_path: str,
    index_path: str,
    start_lon: float,
    start_lat: float,
    end_lon: float,
    end_lat: float,
    day_name: str = "mon",
    hhmm: str = "12:00",
) -> dict:
    t0 = time.perf_counter()
    day_clean = (day_name or "mon").strip().lower()
    if day_clean not in _DAY_NAMES:
        day_clean = "mon"
    hhmm_clean = (hhmm or "12:00").strip()

    sx, sy = wgs84_to_twd97(start_lon, start_lat)
    ex, ey = wgs84_to_twd97(end_lon, end_lat)
    straight_m = math.hypot(ex - sx, ey - sy)

    # Smart bounding box padding (tight for urban short tests, generous for longer routes)
    pad_deg = max(0.010, min(0.28, (straight_m / 111_000.0) * 0.42 + 0.010))
    min_lon = min(start_lon, end_lon) - pad_deg
    max_lon = max(start_lon, end_lon) + pad_deg
    min_lat = min(start_lat, end_lat) - pad_deg
    max_lat = max(start_lat, end_lat) + pad_deg

    idx_con = sqlite3.connect(f"file:{index_path}?mode=ro", uri=True)
    lids = [
        r[0]
        for r in idx_con.execute(
            "SELECT id FROM links_rtree WHERE maxX >= ? AND minX <= ? AND maxY >= ? AND minY <= ?",
            (min_lon, max_lon, min_lat, max_lat),
        )
    ]

    if not lids:
        idx_con.close()
        return {"error": "起終點範圍內找不到路網資料", "elapsed_ms": int((time.perf_counter() - t0) * 1000)}

    if len(lids) > 280_000:
        idx_con.close()
        return {
            "error": f"測試範圍過大（涵蓋 {len(lids):,} 條路段），請縮短起終點距離至約 35 公里內進行即時測試。",
            "elapsed_ms": int((time.perf_counter() - t0) * 1000),
        }

    # Fast R-Tree snap candidate lookup within 600m (millisecond-level!)
    def _rtree_near_lids(qlon: float, qlat: float, radius_m: float = 600.0) -> list[int]:
        dlat = radius_m / 111_000.0 + 0.0005
        dlon = radius_m / (111_000.0 * max(0.2, math.cos(math.radians(qlat)))) + 0.0005
        return [
            int(r[0])
            for r in idx_con.execute(
                "SELECT id FROM links_rtree WHERE maxX >= ? AND minX <= ? AND maxY >= ? AND minY <= ?",
                (qlon - dlon, qlon + dlon, qlat - dlat, qlat + dlat),
            )
        ]

    start_cand_lids = _rtree_near_lids(start_lon, start_lat, 600.0)
    end_cand_lids = _rtree_near_lids(end_lon, end_lat, 600.0)
    if not start_cand_lids:
        start_cand_lids = _rtree_near_lids(start_lon, start_lat, 1500.0)
    if not end_cand_lids:
        end_cand_lids = _rtree_near_lids(end_lon, end_lat, 1500.0)

    # Query sidecar tr_link_map & hook_link_map ONLY for subgraph links (no full-table scan!)
    chunk_size = 900
    tr_rids: set[int] = set()
    hooks: set[tuple[int, bool]] = set()
    for i in range(0, len(lids), chunk_size):
        chunk = lids[i : i + chunk_size]
        ph = ",".join("?" for _ in chunk)
        for (rid,) in idx_con.execute(
            f"SELECT DISTINCT restriction_id FROM tr_link_map WHERE link_id IN ({ph})",
            chunk,
        ):
            tr_rids.add(int(rid))
        for lid, d in idx_con.execute(
            f"SELECT link_id, direction FROM hook_link_map WHERE link_id IN ({ph})",
            chunk,
        ):
            hooks.add((int(lid), str(d) == "forward"))
    idx_con.close()

    # Ensure snap candidates are included in lids fetch
    lid_set = set(lids)
    for clid in start_cand_lids:
        if clid not in lid_set:
            lid_set.add(clid)
            lids.append(clid)
    for clid in end_cand_lids:
        if clid not in lid_set:
            lid_set.add(clid)
            lids.append(clid)

    con = sqlite3.connect(f"file:{gpkg_path}?mode=ro", uri=True)

    # Load time_windows
    tw_map: dict[int, tuple[str, str]] = {}
    for wid, tf, tt in con.execute("SELECT window_id, time_from, time_to FROM time_windows"):
        tw_map[int(wid)] = (str(tf or "00:00"), str(tt or "24:00"))

    # Fast local metric projection (accurate to <0.1% across 40km, avoids 30k TM2 trig calls)
    ref_lon = (start_lon + end_lon) * 0.5
    ref_lat = (start_lat + end_lat) * 0.5
    kx = 111320.0 * math.cos(math.radians(ref_lat))
    ky = 110574.0
    ex_loc = (end_lon - ref_lon) * kx
    ey_loc = (end_lat - ref_lat) * ky

    # Batch-fetch links & precompute node_xy ONCE for all 3 vehicles
    links: dict[int, dict] = {}
    adj: dict[int, list[tuple[int, bool]]] = collections.defaultdict(list)
    node_xy: dict[int, tuple[float, float]] = {}

    for i in range(0, len(lids), chunk_size):
        chunk = lids[i : i + chunk_size]
        ph = ",".join("?" for _ in chunk)
        rows = con.execute(
            f"SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
            f"length_m, speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter, "
            f"is_elevated, is_tunnel, is_ramp, geom FROM road_links WHERE link_id IN ({ph})",
            chunk,
        ).fetchall()
        for r in rows:
            ends = _fast_linestring_ends(r[17])
            if ends is None:
                continue
            c0, c1, cm2, cm1 = ends
            lid = int(r[0])
            u, v = int(r[1]), int(r[2])
            ow = str(r[7] or "both")
            if u not in node_xy:
                node_xy[u] = ((c0[0] - ref_lon) * kx, (c0[1] - ref_lat) * ky)
            if v not in node_xy:
                node_xy[v] = ((cm1[0] - ref_lon) * kx, (cm1[1] - ref_lat) * ky)

            b_start_fwd = (math.degrees(math.atan2((c1[0] - c0[0]) * kx, (c1[1] - c0[1]) * ky)) + 360.0) % 360.0
            b_end_fwd = (math.degrees(math.atan2((cm1[0] - cm2[0]) * kx, (cm1[1] - cm2[1]) * ky)) + 360.0) % 360.0
            b_start_bwd = (b_end_fwd + 180.0) % 360.0
            b_end_bwd = (b_start_fwd + 180.0) % 360.0

            info = {
                "link_id": lid,
                "u": u,
                "v": v,
                "name": str(r[3] or ""),
                "route_ref": str(r[4] or ""),
                "road_class": str(r[5] or "local"),
                "road_form": str(r[6] or "normal"),
                "oneway": ow,
                "length_m": max(1, int(r[8] or 1)),
                "speed_fwd": max(10, int(r[9] or 40)),
                "speed_bwd": max(10, int(r[10] or 40)),
                "allow_car": int(r[11] or 0),
                "allow_bigbike": int(r[12] or 0),
                "allow_scooter": int(r[13] or 0),
                "is_elevated": int(r[14] or 0),
                "is_tunnel": int(r[15] or 0),
                "is_ramp": int(r[16] or 0),
                "geom": r[17],
                "p_start": c0,
                "p_end": cm1,
                "b_start_fwd": b_start_fwd,
                "b_end_fwd": b_end_fwd,
                "b_start_bwd": b_start_bwd,
                "b_end_bwd": b_end_bwd,
            }
            links[lid] = info
            if ow in ("both", "forward"):
                adj[u].append((lid, True))
            if ow in ("both", "backward"):
                adj[v].append((lid, False))

    # Load ONLY turn_restrictions referenced by tr_link_map in this subgraph
    tr2: dict[str, set[tuple[str, str]]] = {v: set() for v in _VEHICLES}
    tr_multi: dict[str, dict[str, list[tuple[str, ...]]]] = {v: collections.defaultdict(list) for v in _VEHICLES}
    active_tr_count = 0
    active_tr_by_vehicle: dict[str, int] = {v: 0 for v in _VEHICLES}

    tr_rid_list = list(tr_rids)
    for i in range(0, len(tr_rid_list), chunk_size):
        chunk = tr_rid_list[i : i + chunk_size]
        ph = ",".join("?" for _ in chunk)
        for _rid, _rtype, lpath, ac, ab, asc, days_s, tw_s in con.execute(
            f"SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids "
            f"FROM turn_restrictions WHERE restriction_id IN ({ph})",
            chunk,
        ):
            toks = [t.strip() for t in str(lpath or "").split(",") if t.strip()]
            if len(toks) < 2:
                continue
            try:
                first_lid = abs(int(toks[0]))
                last_lid = abs(int(toks[-1]))
            except ValueError:
                continue
            if first_lid not in links or last_lid not in links:
                continue
            if not _day_matches(str(days_s or "all"), day_clean):
                continue
            if not _time_matches(str(tw_s or ""), tw_map, hhmm_clean):
                continue
            any_applied = False
            for veh, flag in (("car", ac), ("bigbike", ab), ("scooter", asc)):
                if not flag:
                    continue
                any_applied = True
                active_tr_by_vehicle[veh] += 1
                if len(toks) == 2:
                    tr2[veh].add((toks[0], toks[1]))
                else:
                    tr_multi[veh][toks[-1]].append(tuple(toks))
            if any_applied:
                active_tr_count += 1

    con.close()

    # Pre-rank snap candidates ONCE using R-Tree candidates (shared across all 3 vehicles!)
    def _get_coords(info: dict) -> list[tuple[float, float]]:
        c = info.get("coords")
        if c is None:
            c = decode_linestring(info["geom"])
            info["coords"] = c
        return c

    def _precompute_snap(cand_lids: list[int], qx: float, qy: float) -> list[tuple[float, int]]:
        ranked: list[tuple[float, int]] = []
        seen: set[int] = set()
        for lid in cand_lids:
            if lid in seen:
                continue
            seen.add(lid)
            info = links.get(lid)
            if not info or info["oneway"] == "closed":
                continue
            d = _point_to_polyline_dist_m(qx, qy, _get_coords(info))
            if d <= 600.0:
                ranked.append((d, lid))
        if not ranked:
            for lid in cand_lids:
                info = links.get(lid)
                if not info or info["oneway"] == "closed":
                    continue
                d = _point_to_polyline_dist_m(qx, qy, _get_coords(info))
                if d <= 1500.0:
                    ranked.append((d, lid))
        ranked.sort(key=lambda x: x[0])
        return ranked

    start_ranked = _precompute_snap(start_cand_lids, sx, sy)
    end_ranked = _precompute_snap(end_cand_lids, ex, ey)

    def _snap_for_vehicle(ranked: list[tuple[float, int]], veh: str) -> list[tuple[int, bool, float]]:
        allow_key = f"allow_{veh}"
        out: list[tuple[int, bool, float]] = []
        for d, lid in ranked:
            info = links[lid]
            if not info[allow_key] or info["oneway"] == "closed":
                continue
            if info["oneway"] in ("both", "forward"):
                out.append((lid, True, d))
            if info["oneway"] in ("both", "backward"):
                out.append((lid, False, d))
            if len(out) >= 8:
                break
        return out[:6]

    def _run_vehicle(veh: str) -> dict:
        allow_key = f"allow_{veh}"
        starts = _snap_for_vehicle(start_ranked, veh)
        ends = _snap_for_vehicle(end_ranked, veh)
        if not starts or not ends:
            return {"found": False, "reason": "起點或終點 600m 內無該車種可通行道路"}
        end_states = {(lid, fwd) for lid, fwd, _ in ends}
        max_spd_mps = (110.0 if veh != "scooter" else 70.0) / 3.6
        inv_max_spd = 1.0 / max_spd_mps

        # State = (lid, fwd)
        dist: dict[tuple[int, bool], float] = {}
        parent: dict[tuple[int, bool], tuple[int, bool] | None] = {}
        pq: list[tuple[float, float, int, bool]] = []

        for lid, fwd, snap_d in starts:
            info = links[lid]
            spd = (info["speed_fwd"] if fwd else info["speed_bwd"]) / 3.6
            g = snap_d * 0.2 + (info["length_m"] * 0.5) / max(2.0, spd)
            st = (lid, fwd)
            if g < dist.get(st, 1e18):
                dist[st] = g
                parent[st] = None
                end_node = info["v"] if fwd else info["u"]
                xy = node_xy.get(end_node)
                h = (math.hypot(ex_loc - xy[0], ey_loc - xy[1]) * inv_max_spd) if xy else 0.0
                heapq.heappush(pq, (g + h, g, lid, fwd))

        goal_state = None
        expansions = 0
        max_expansions = 160_000
        tr2_v = tr2[veh]
        trm_v = tr_multi[veh]

        while pq and expansions < max_expansions:
            _f, g, lid, fwd = heapq.heappop(pq)
            st = (lid, fwd)
            if g > dist.get(st, 1e18) + 1e-6:
                continue
            if st in end_states:
                goal_state = st
                break
            expansions += 1
            info = links[lid]
            curr_node = info["v"] if fwd else info["u"]
            prev_tok = f"{'+' if fwd else '-'}{lid}"
            prev_brg = info["b_end_fwd"] if fwd else info["b_end_bwd"]
            has_hook = (veh == "scooter") and ((lid, fwd) in hooks)

            for nlid, nfwd in adj.get(curr_node, ()):
                ninfo = links[nlid]
                if not ninfo[allow_key] or ninfo["oneway"] == "closed":
                    continue
                # Immediate backtrack U-turn on same link
                if nlid == lid and nfwd != fwd:
                    continue
                next_tok = f"{'+' if nfwd else '-'}{nlid}"
                if (prev_tok, next_tok) in tr2_v:
                    continue
                # Check multi-hop turn restrictions ending at next_tok
                if next_tok in trm_v:
                    blocked = False
                    for seq in trm_v[next_tok]:
                        if seq[-2] != prev_tok:
                            continue
                        cur = parent.get(st)
                        ok = True
                        for k in range(len(seq) - 3, -1, -1):
                            if cur is None:
                                ok = False
                                break
                            ctok = f"{'+' if cur[1] else '-'}{cur[0]}"
                            if ctok != seq[k]:
                                ok = False
                                break
                            cur = parent.get(cur)
                        if ok:
                            blocked = True
                            break
                    if blocked:
                        continue

                next_brg = ninfo["b_start_fwd"] if nfwd else ninfo["b_start_bwd"]
                turn_ang = _angle_diff(prev_brg, next_brg)
                turn_pen = 0.0
                if abs(turn_ang) > 145.0:
                    turn_pen += 55.0
                elif abs(turn_ang) > 40.0:
                    turn_pen += 6.0
                if has_hook and -140.0 <= turn_ang <= -40.0:
                    turn_pen += 22.0
                if ninfo["road_class"] in ("alley", "track"):
                    turn_pen += 4.0

                spd_mps = (ninfo["speed_fwd"] if nfwd else ninfo["speed_bwd"]) / 3.6
                edge_sec = ninfo["length_m"] / max(2.0, spd_mps) + turn_pen
                ng = g + edge_sec
                nst = (nlid, nfwd)
                if ng < dist.get(nst, 1e18):
                    dist[nst] = ng
                    parent[nst] = st
                    next_end_node = ninfo["v"] if nfwd else ninfo["u"]
                    xy = node_xy.get(next_end_node)
                    h = (math.hypot(ex_loc - xy[0], ey_loc - xy[1]) * inv_max_spd) if xy else 0.0
                    heapq.heappush(pq, (ng + h, ng, nlid, nfwd))

        if goal_state is None:
            reason = (
                "搜尋已達上限仍未連通（請縮短距離或檢查單行道／禁轉）"
                if expansions >= max_expansions
                else "找不到可連通路線（可能受單行道、車種禁行或禁轉阻擋）"
            )
            return {"found": False, "reason": reason}

        # Reconstruct path
        chain: list[tuple[int, bool]] = []
        cur = goal_state
        while cur is not None:
            chain.append(cur)
            cur = parent.get(cur)
        chain.reverse()

        coords_out: list[list[float]] = []
        total_m = 0
        total_sec = 0.0
        road_steps: list[str] = []
        turn_steps: list[dict] = []
        two_stage_hits: list[dict] = []

        for idx_c, (lid, fwd) in enumerate(chain):
            info = links[lid]
            total_m += info["length_m"]
            spd = (info["speed_fwd"] if fwd else info["speed_bwd"]) / 3.6
            total_sec += info["length_m"] / max(2.0, spd)
            lcoords = _get_coords(info)
            pts = lcoords if fwd else list(reversed(lcoords))
            for p in pts:
                pt_r = [round(p[0], 6), round(p[1], 6)]
                if not coords_out or coords_out[-1] != pt_r:
                    coords_out.append(pt_r)
            label = info["name"] or info["route_ref"] or f"無名路段 #{lid}"
            if not road_steps or road_steps[-1] != label:
                road_steps.append(label)

            # Turn-by-turn step aggregation
            is_hook_here = False
            maneuver = "出發"
            if idx_c > 0:
                plid, pfwd = chain[idx_c - 1]
                pinfo = links[plid]
                b1 = pinfo["b_end_fwd"] if pfwd else pinfo["b_end_bwd"]
                b2 = info["b_start_fwd"] if fwd else info["b_start_bwd"]
                tang = _angle_diff(b1, b2)
                if veh == "scooter" and (plid, pfwd) in hooks and -140.0 <= tang <= -40.0:
                    is_hook_here = True
                maneuver = _maneuver_label(tang, is_hook_here)

            if not turn_steps:
                turn_steps.append({
                    "road": label,
                    "link_id": lid,
                    "distance_m": info["length_m"],
                    "maneuver": "出發",
                    "is_two_stage": False,
                })
            elif turn_steps[-1]["road"] == label and maneuver in ("直行", "微左", "微右") and not is_hook_here:
                turn_steps[-1]["distance_m"] += info["length_m"]
            else:
                turn_steps.append({
                    "road": label,
                    "link_id": lid,
                    "distance_m": info["length_m"],
                    "maneuver": maneuver,
                    "is_two_stage": is_hook_here,
                })

            if veh == "scooter" and idx_c + 1 < len(chain) and (lid, fwd) in hooks:
                nlid, nfwd = chain[idx_c + 1]
                ninfo = links[nlid]
                b1 = info["b_end_fwd"] if fwd else info["b_end_bwd"]
                b2 = ninfo["b_start_fwd"] if nfwd else ninfo["b_start_bwd"]
                if -140.0 <= _angle_diff(b1, b2) <= -40.0:
                    jpt = info["p_end"] if fwd else info["p_start"]
                    two_stage_hits.append({
                        "link_id": lid,
                        "road": label,
                        "to_road": ninfo["name"] or f"#{nlid}",
                        "lon": round(jpt[0], 6),
                        "lat": round(jpt[1], 6),
                    })

        return {
            "found": True,
            "distance_m": total_m,
            "duration_sec": int(round(total_sec)),
            "link_count": len(chain),
            "link_ids": [lid for lid, _ in chain],
            "road_steps": road_steps[:40],
            "turn_steps": turn_steps[:60],
            "two_stage_turns": two_stage_hits,
            "expansions": expansions,
            "geometry": {"type": "LineString", "coordinates": coords_out},
        }

    results = {veh: _run_vehicle(veh) for veh in _VEHICLES}
    return {
        "day": day_clean,
        "time": hhmm_clean,
        "subgraph_links": len(links),
        "active_tr_count": active_tr_count,
        "active_tr_by_vehicle": active_tr_by_vehicle,
        "elapsed_ms": int((time.perf_counter() - t0) * 1000),
        "routes": results,
    }
