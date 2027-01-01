#!/usr/bin/env python3
"""
Shiori Map v50 Persistent & Idempotent Backfill Module
======================================================
Persists all v50 routing.snet data upgrades that live outside `custom_overrides.json`
so future OSM rebuilds (`build_osm_master.py`) NEVER regress:
  1. 6 official freeway open_shoulders (`v50_backfill_data/open_shoulders_v50.json`)
  2. 108 topologically connected signposts (`v50_backfill_data/signposts_v50.json`, source='migrated_v50_signpost')
  3. Exact-tuple deduplication of `traffic_time_overrides` (keeps MIN(id))
  4. Optional legacy attribute backfill from `ShioriMaster.gpkg` (aligned 100% with
     audited `apply_v50_staging.py` TWD97 point-to-segment reverse projection):
     - `traffic_tracked_fwd` / `traffic_tracked_bwd` + `traffic_region_tier` / `traffic_profile_slot`
       (fill-only 0->1 respecting `oneway`, preserving existing tier/slot if opposite dir already tracked)
     - `weight_limit_t` (fill-only when 0/NULL, rounded to 0.1t within (0, 6553.5])
     - `width_level` (legacy integer meters 1..55 bucketed via <=4/8/14/22/>22 -> 1..5
       WITH mandatory W5 Gate 1 guardrail: `if road_class in FRC_LE6: mapped_wl = max(2, mapped_wl)`)

100% idempotent: running repeatedly on an already-upgraded v50 GPKG performs 0 net writes.
"""
from __future__ import annotations

import argparse
import json
import math
import os
import sqlite3
from collections import defaultdict
from typing import Any

THIS_DIR = os.path.dirname(os.path.abspath(__file__))
DATA_DIR = os.path.join(THIS_DIR, "v50_backfill_data")
OPEN_SHOULDERS_JSON = os.path.join(DATA_DIR, "open_shoulders_v50.json")
SIGNPOSTS_JSON = os.path.join(DATA_DIR, "signposts_v50.json")

FRC_LE6_CLASSES = frozenset({
    "freeway", "expressway", "highway", "arterial", "major_road", "minor_road", "collector"
})


def angle_diff(a: float, b: float) -> float:
    d = abs(a - b) % 360.0
    return 360.0 - d if d > 180.0 else d


def pt_to_seg_dist_brg(
    px: float, py: float, ax: float, ay: float, bx: float, by: float
) -> tuple[float, float]:
    dx, dy = bx - ax, by - ay
    l2 = dx * dx + dy * dy
    if l2 < 1e-6:
        return math.hypot(px - ax, py - ay), 0.0
    t = max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / l2))
    qx, qy = ax + t * dx, ay + t * dy
    return math.hypot(px - qx, py - qy), (math.degrees(math.atan2(dx, dy)) + 360.0) % 360.0


def norm_name(s: str) -> str:
    if not s:
        return ""
    s = s.replace("臺", "台").replace(" ", "").strip()
    for suf in ("快車道", "慢車道", "機車道", "平面", "高架", "橋下"):
        if s.endswith(suf):
            s = s[: -len(suf)]
    return s


def map_wl_1_5(legacy_wl_meters: int) -> int:
    """Bucket legacy road width in integer meters (1..55m) into Shiori OSM width_level 1..5."""
    lwl = int(legacy_wl_meters)
    if lwl <= 4:
        return 1
    if lwl <= 8:
        return 2
    if lwl <= 14:
        return 3
    if lwl <= 22:
        return 4
    return 5


def map_width_level_v50(road_class: str, legacy_wl_meters: int) -> int:
    """Map legacy width_level (integer meters 1..55) to 1..5 with mandatory W5 Gate 1 guardrail: FRC <= 6 never < 2."""
    mapped = map_wl_1_5(legacy_wl_meters)
    if (road_class or "") in FRC_LE6_CLASSES:
        mapped = max(2, mapped)
    return mapped


def _path_is_connected(link_path: str, links_meta: dict[int, tuple[int, int, str]]) -> bool:
    toks = [t.strip() for t in str(link_path or "").split(",") if t.strip()]
    if not toks:
        return False
    prev_out = None
    for tok in toks:
        if tok[0] not in ("+", "-") or not tok[1:].isdigit():
            return False
        lid = int(tok[1:])
        fwd = tok[0] == "+"
        meta = links_meta.get(lid)
        if meta is None:
            return False
        u, v, ow = meta
        if (fwd and ow == "backward") or ((not fwd) and ow == "forward") or ow == "closed":
            return False
        in_nd = u if fwd else v
        out_nd = v if fwd else u
        if prev_out is not None and in_nd != prev_out:
            return False
        prev_out = out_nd
    return True


def deduplicate_traffic_time_overrides(con: sqlite3.Connection, apply: bool = True) -> list[int]:
    """Return duplicate `traffic_time_overrides.id`s (exact 9-column tuple duplicates, keeping MIN(id))."""
    rows = con.execute(
        "SELECT id, link_id, direction, speed_kmh, date_from, date_to, time_from, time_to, days, extra_day_flags "
        "FROM traffic_time_overrides ORDER BY id"
    ).fetchall()
    seen: set[tuple] = set()
    dup_ids: list[int] = []
    for r in rows:
        key = r[1:]
        if key in seen:
            dup_ids.append(int(r[0]))
        else:
            seen.add(key)
    if apply and dup_ids:
        ph = ",".join("?" for _ in dup_ids)
        con.execute(f"DELETE FROM traffic_time_overrides WHERE id IN ({ph})", dup_ids)
    return dup_ids


def apply_open_shoulders_v50(
    con: sqlite3.Connection,
    links_meta: dict[int, tuple[int, int, str]],
    apply: bool = True,
    json_path: str = OPEN_SHOULDERS_JSON,
) -> dict[str, int]:
    if not os.path.exists(json_path):
        return {"loaded": 0, "inserted": 0, "already_present": 0, "skipped_unconnected": 0}
    with open(json_path, "r", encoding="utf-8") as f:
        items = json.load(f)
    existing_paths = {str(r[0]) for r in con.execute("SELECT link_path FROM open_shoulders")}
    max_zid = int(con.execute("SELECT COALESCE(MAX(zone_id), 0) FROM open_shoulders").fetchone()[0])
    inserted = 0
    already = 0
    unconn = 0
    for it in items:
        lp = str(it["osm_link_path"])
        if lp in existing_paths:
            already += 1
            continue
        if not _path_is_connected(lp, links_meta):
            unconn += 1
            continue
        max_zid += 1
        sched_json = json.dumps(it["schedules"], ensure_ascii=False)
        if apply:
            con.execute(
                "INSERT INTO open_shoulders (zone_id, speed_limit_kmh, length_m, link_path, schedules) VALUES (?,?,?,?,?)",
                (max_zid, int(it["speed_limit_kmh"]), float(it["length_m"]), lp, sched_json),
            )
        existing_paths.add(lp)
        inserted += 1
    return {"loaded": len(items), "inserted": inserted, "already_present": already, "skipped_unconnected": unconn}


def apply_signposts_v50(
    con: sqlite3.Connection,
    links_meta: dict[int, tuple[int, int, str]],
    apply: bool = True,
    json_path: str = SIGNPOSTS_JSON,
) -> dict[str, int]:
    if not os.path.exists(json_path):
        return {"loaded": 0, "inserted": 0, "already_present": 0, "skipped_unconnected": 0}
    with open(json_path, "r", encoding="utf-8") as f:
        items = json.load(f)
    existing_paths = {str(r[0]) for r in con.execute("SELECT link_path FROM signposts")}
    inserted = 0
    already = 0
    unconn = 0
    for it in items:
        lp = str(it["v49_link_path"])
        if lp in existing_paths:
            already += 1
            continue
        if not _path_is_connected(lp, links_meta):
            unconn += 1
            continue
        if apply:
            con.execute(
                "INSERT INTO signposts (link_path, exit_label, destination_text, board_style, is_secondary, source) "
                "VALUES (?,?,?,?,?,?)",
                (
                    lp,
                    str(it.get("exit_label") or ""),
                    str(it.get("destination_text") or ""),
                    str(it.get("board_style") or "arterial_blue"),
                    int(it.get("is_secondary") or 0),
                    "migrated_v50_signpost",
                ),
            )
        existing_paths.add(lp)
        inserted += 1
    return {"loaded": len(items), "inserted": inserted, "already_present": already, "skipped_unconnected": unconn}


def apply_legacy_bulk_attributes_v50(
    con: sqlite3.Connection,
    legacy_gpkg: str | None,
    apply: bool = True,
) -> dict[str, Any]:
    """Idempotently backfill traffic_tracked (+ region_tier / profile_slot, respecting oneway),
    weight_limit_t (fill 0), and width_level (integer meters -> 1..5 with Gate 1 frc<=6>=2 guard)
    using exact TWD97 point-to-segment reverse projection aligned with `apply_v50_staging.py`."""
    if not legacy_gpkg or not os.path.exists(legacy_gpkg):
        return {"skipped": True, "reason": "legacy_gpkg_missing"}

    lcon = sqlite3.connect(f"file:{legacy_gpkg}?mode=ro", uri=True)
    try:
        leg_nodes = {
            int(r[0]): (int(r[1]), int(r[2]))
            for r in lcon.execute("SELECT node_id, x_twd97, y_twd97 FROM road_nodes")
        }
        leg_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
        leg_data: dict[int, tuple] = {}
        for row in lcon.execute(
            "SELECT link_id, from_node, to_node, name, is_elevated, is_tunnel, "
            "width_level, weight_limit_t, traffic_tracked_fwd, traffic_tracked_bwd, "
            "traffic_region_tier, traffic_profile_slot FROM road_links"
        ):
            llid, fn, tn, nm, elev, tun, wl, wt, ttf, ttb, trt, tps = row
            u_pt = leg_nodes.get(int(fn))
            v_pt = leg_nodes.get(int(tn))
            if u_pt is None or v_pt is None:
                continue
            ux, uy = u_pt
            vx, vy = v_pt
            dx, dy = vx - ux, vy - uy
            brg = (math.degrees(math.atan2(dx, dy)) + 360.0) % 360.0 if (dx or dy) else 0.0
            llid_i = int(llid)
            leg_data[llid_i] = (
                ux, uy, vx, vy, brg, norm_name((nm or "").strip()),
                int(elev or 0), int(tun or 0), int(wl or 0), float(wt or 0.0),
                int(ttf or 0), int(ttb or 0), int(trt or 0), int(tps or 0),
            )
            gx0, gx1 = int(math.floor(min(ux, vx) / 100.0)), int(math.floor(max(ux, vx) / 100.0))
            gy0, gy1 = int(math.floor(min(uy, vy) / 100.0)), int(math.floor(max(uy, vy) / 100.0))
            if (gx1 - gx0) <= 12 and (gy1 - gy0) <= 12:
                for gx in range(gx0, gx1 + 1):
                    for gy in range(gy0, gy1 + 1):
                        leg_grid[(gx, gy)].append(llid_i)
    finally:
        lcon.close()

    osm_nodes = {
        int(r[0]): (int(r[1]), int(r[2]))
        for r in con.execute("SELECT node_id, x_twd97, y_twd97 FROM road_nodes")
    }

    upd_tt_fwd = 0
    upd_tt_bwd = 0
    upd_ps = 0
    upd_wt = 0
    upd_wl = 0
    clamped_frc_le6 = 0
    updates: list[tuple] = []

    for row in con.execute(
        "SELECT link_id, from_node, to_node, name, road_class, oneway, is_elevated, is_tunnel, "
        "width_level, weight_limit_t, traffic_tracked_fwd, traffic_tracked_bwd, "
        "traffic_region_tier, traffic_profile_slot FROM road_links"
    ):
        lid, fn, tn, nm, rc, ow, el, tun, wl_cur, wt_cur, tf_cur, tb_cur, rt_cur, ps_cur = row
        ow_s = str(ow or "both")
        if ow_s == "closed":
            continue
        u_pt = osm_nodes.get(int(fn))
        v_pt = osm_nodes.get(int(tn))
        if u_pt is None or v_pt is None:
            continue
        ux, uy = u_pt
        vx, vy = v_pt
        mx, my = (ux + vx) * 0.5, (uy + vy) * 0.5
        vbrg = (math.degrees(math.atan2(vx - ux, vy - uy)) + 360.0) % 360.0 if (vx != ux or vy != uy) else 0.0
        vnm = norm_name((nm or "").strip())
        gx, gy = int(math.floor(mx / 100.0)), int(math.floor(my / 100.0))
        el_i, tun_i = int(el or 0), int(tun or 0)

        best = None
        best_sc = 1e9
        for ox in (-1, 0, 1):
            for oy in (-1, 0, 1):
                for llid in leg_grid.get((gx + ox, gy + oy), ()):
                    ld = leg_data[llid]
                    if ld[6] != el_i or ld[7] != tun_i:
                        continue
                    d, lbrg = pt_to_seg_dist_brg(mx, my, ld[0], ld[1], ld[2], ld[3])
                    if d > 18.0:
                        continue
                    adf = angle_diff(vbrg, lbrg)
                    adb = angle_diff(vbrg, (lbrg + 180.0) % 360.0)
                    same_dir = adf <= adb
                    ad = adf if same_dir else adb
                    if ad > 22.0:
                        continue
                    same_nm = bool(vnm and ld[5] and (vnm == ld[5] or vnm in ld[5] or ld[5] in vnm))
                    nm_pen = -5.0 if same_nm else (8.0 if (vnm and ld[5]) else 0.0)
                    sc = d + ad * 0.25 + nm_pen
                    if sc < best_sc:
                        best_sc = sc
                        best = (ld, same_dir)

        if best is None:
            continue
        ld, same_dir = best
        lwl, lwt, lttf, lttb, ltrt, ltps = ld[8], ld[9], ld[10], ld[11], ld[12], ld[13]

        tf_i, tb_i = int(tf_cur or 0), int(tb_cur or 0)
        rt_i, ps_i = int(rt_cur or 0), int(ps_cur or 0)
        new_tf, new_tb, new_rt, new_ps = tf_i, tb_i, rt_i, ps_i

        # (a) Traffic tracked (strictly fill 0 -> 1 respecting oneway; never overwrite existing)
        if lttf > 0 or lttb > 0:
            want_f = (lttf > 0 and same_dir) or (lttb > 0 and not same_dir)
            want_b = (lttb > 0 and same_dir) or (lttf > 0 and not same_dir)
            trf_added = False
            if want_f and tf_i == 0 and ow_s in ("both", "forward"):
                new_tf = 1
                upd_tt_fwd += 1
                trf_added = True
            if want_b and tb_i == 0 and ow_s in ("both", "backward"):
                new_tb = 1
                upd_tt_bwd += 1
                trf_added = True
            if trf_added:
                had_any = (tf_i == 1 or tb_i == 1)
                if 0 <= ltrt <= 3:
                    new_rt = rt_i if (had_any and rt_i > 0) else ltrt
                if 0 <= ltps <= 15:
                    new_ps = ps_i if (had_any and ps_i > 0) else ltps
                if new_ps != ps_i:
                    upd_ps += 1

        # (b) Weight limit (fill-only when 0/NULL, aligned with staging round(lwt, 1))
        wt_f = float(wt_cur or 0.0)
        new_wt = wt_f
        if new_wt <= 0.0 and 0.0 < lwt <= 6553.5:
            new_wt = round(lwt, 1)
            upd_wt += 1

        # (c) Width level: integer meters (1..55) -> 1..5 WITH W5 Gate 1 mandatory frc<=6>=2 guardrail
        wl_i = int(wl_cur or 1)
        new_wl = wl_i
        if lwl > 0:
            raw_mwl = map_wl_1_5(lwl)
            mapped = map_width_level_v50(rc, lwl)
            if (rc or "") in FRC_LE6_CLASSES and raw_mwl < 2:
                clamped_frc_le6 += 1
            if mapped != new_wl:
                new_wl = mapped
                upd_wl += 1

        if (
            new_tf != tf_i
            or new_tb != tb_i
            or new_rt != rt_i
            or new_ps != ps_i
            or new_wt != wt_f
            or new_wl != wl_i
        ):
            updates.append((new_wl, new_wt, new_tf, new_tb, new_rt, new_ps, int(lid)))

    if apply and updates:
        con.executemany(
            "UPDATE road_links SET width_level=?, weight_limit_t=?, traffic_tracked_fwd=?, "
            "traffic_tracked_bwd=?, traffic_region_tier=?, traffic_profile_slot=? WHERE link_id=?",
            updates,
        )
    return {
        "skipped": False,
        "rows_updated": len(updates),
        "traffic_tracked_fwd_added": upd_tt_fwd,
        "traffic_tracked_bwd_added": upd_tt_bwd,
        "traffic_profile_slot_updated": upd_ps,
        "weight_limit_t_filled": upd_wt,
        "width_level_updated": upd_wl,
        "width_level_frc_le6_clamped": clamped_frc_le6,
    }


def apply_v50_persistent_backfill(
    gpkg_path: str,
    legacy_gpkg: str | None = None,
    apply: bool = True,
    include_legacy_bulk: bool = True,
) -> dict[str, Any]:
    con = sqlite3.connect(gpkg_path if apply else f"file:{gpkg_path}?mode=ro", uri=not apply)
    try:
        links_meta = {
            int(r[0]): (int(r[1]), int(r[2]), str(r[3] or "both"))
            for r in con.execute("SELECT link_id, from_node, to_node, oneway FROM road_links")
        }
        os_stats = apply_open_shoulders_v50(con, links_meta, apply=apply)
        sp_stats = apply_signposts_v50(con, links_meta, apply=apply)
        tto_dups = deduplicate_traffic_time_overrides(con, apply=apply)
        bulk_stats = (
            apply_legacy_bulk_attributes_v50(con, legacy_gpkg, apply=apply)
            if include_legacy_bulk
            else {"skipped": True, "reason": "disabled"}
        )
        if apply:
            con.commit()
        return {
            "apply": apply,
            "open_shoulders": os_stats,
            "signposts": sp_stats,
            "traffic_time_overrides_dups_removed": len(tto_dups),
            "traffic_time_overrides_dup_ids": tto_dups,
            "legacy_bulk_attributes": bulk_stats,
        }
    finally:
        con.close()


def main() -> int:
    ap = argparse.ArgumentParser(description="Idempotent Shiori Map v50 persistent backfill")
    ap.add_argument("--gpkg", required=True, help="Target ShioriOsmMaster*.gpkg")
    ap.add_argument("--legacy", default=None, help="Optional legacy ShioriMaster.gpkg for bulk attribute backfill")
    ap.add_argument("--apply", action="store_true", help="Write changes (default is read-only dry-run)")
    ap.add_argument("--no-legacy-bulk", action="store_true", help="Skip legacy bulk attribute scan")
    args = ap.parse_args()
    res = apply_v50_persistent_backfill(
        args.gpkg,
        legacy_gpkg=args.legacy,
        apply=args.apply,
        include_legacy_bulk=not args.no_legacy_bulk,
    )
    print(json.dumps(res, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
