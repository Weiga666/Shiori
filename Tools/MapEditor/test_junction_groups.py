#!/usr/bin/env python3
"""
Automated Verification Suite for Part A:
  - MapEditor Junction Groups (CRUD + Legacy GPKG Compatibility + Overrides + Undo)
  - Unified Traffic Signal Suppression & Display (/api/viewport)
  - R4 Bidirectional Signal Sync (junction_group <-> road_links)
  - R5 Smart 2-Click Turn Restriction Path Resolver (/api/tr/resolve_path + signed_path)
  - R7 Topology Consistency Hooks (split_link ghost-signal fix, merge_nodes, delete_link, update_link_geometry)

SAFETY GUARANTEE:
  - Opens real ShioriOsmMaster_v37.gpkg STRICTLY read-only (URI mode=ro) to extract a tiny
    temporary sub-GPKG in %TEMP%.
  - NEVER touches real ShioriOsmMaster_v37.gpkg or real custom_overrides.json.
  - Cleans up all temporary files on exit.
"""
from __future__ import annotations

import json
import os
import shutil
import sqlite3
import sys
import tempfile
import threading
import urllib.error
import urllib.request

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

from editor_backend import INDEX_SCHEMA_VER, OVERRIDE_SECTIONS, ShioriMapEditorEngine
from geo_utils import decode_linestring, decode_point, wgs84_to_twd97, wkb_linestring, wkb_point
from server import FastThreadingHTTPServer, make_handler
from build_runner import MapBuildRunner
from auth_manager import EditorAuthManager
from reports_store import ReportsStore
from publish_runner import R2PublishRunner

REAL_GPKG = os.path.abspath(
    os.path.join(SCRIPT_DIR, "..", "..", "..", "Shiori_OsmData", "ShioriOsmMaster_v37.gpkg")
)


def extract_sub_gpkg(real_gpkg_path: str, out_gpkg_path: str) -> None:
    """Extract real v37 neighborhoods of test intersections into a lightweight temp GPKG (read-only source)."""
    src = sqlite3.connect(f"file:{real_gpkg_path}?mode=ro", uri=True)
    dst = sqlite3.connect(out_gpkg_path)

    # Copy minimal required table schemas (strictly WITHOUT junction_groups to test legacy compatibility!)
    tables = [
        "road_nodes",
        "road_links",
        "time_windows",
        "turn_restrictions",
        "scooter_two_stage_turns",
        "lane_connections",
        "enforcement_cameras",
    ]
    for tbl in tables:
        row = src.execute(
            "SELECT sql FROM sqlite_master WHERE type='table' AND name=?", (tbl,)
        ).fetchone()
        assert row and row[0], f"Missing table {tbl} in source GPKG"
        dst.execute(row[0])

    # Collect target real seeds + 2-hop neighborhood
    seed_lids = [
        # Jinhe x Liancheng
        484841, 484842, 1263465, 77179, 484820, 1064580, 1100472,
        # Xinyi x Lianyun
        879947, 879948, 309711, 23037, 9689, 1067070, 879949, 1067072,
        # Zhongxiao x Dunhua
        306051, 448795, 485132, 448793, 761753, 761754, 761760, 1261176, 761768, 1287514, 20667, 306039,
    ]
    ph = ",".join("?" for _ in seed_lids)
    nset: set[int] = set()
    for u, v in src.execute(f"SELECT from_node, to_node FROM road_links WHERE link_id IN ({ph})", seed_lids):
        nset.add(int(u))
        nset.add(int(v))

    # Expand 1 hop around seed nodes to include all boundary & nearby links
    nlist = sorted(nset)
    nph = ",".join("?" for _ in nlist)
    link_rows = src.execute(
        f"SELECT * FROM road_links WHERE from_node IN ({nph}) OR to_node IN ({nph})",
        nlist + nlist,
    ).fetchall()
    lset: set[int] = set()
    for lr in link_rows:
        lset.add(int(lr[0]))
        nset.add(int(lr[1]))
        nset.add(int(lr[2]))

    lcols = [d[0] for d in src.execute("SELECT * FROM road_links LIMIT 0").description]
    dst.executemany(
        f"INSERT OR IGNORE INTO road_links ({','.join(lcols)}) VALUES ({','.join('?' for _ in lcols)})",
        link_rows,
    )

    all_nids = sorted(nset)
    nph2 = ",".join("?" for _ in all_nids)
    node_rows = src.execute(f"SELECT * FROM road_nodes WHERE node_id IN ({nph2})", all_nids).fetchall()
    ncols = [d[0] for d in src.execute("SELECT * FROM road_nodes LIMIT 0").description]
    dst.executemany(
        f"INSERT OR IGNORE INTO road_nodes ({','.join(ncols)}) VALUES ({','.join('?' for _ in ncols)})",
        node_rows,
    )

    # Copy time_windows and relevant turn_restrictions / hooks
    tw_rows = src.execute("SELECT * FROM time_windows").fetchall()
    tw_cols = [d[0] for d in src.execute("SELECT * FROM time_windows LIMIT 0").description]
    if tw_rows:
        dst.executemany(
            f"INSERT OR IGNORE INTO time_windows ({','.join(tw_cols)}) VALUES ({','.join('?' for _ in tw_cols)})",
            tw_rows,
        )

    tr_cols = [d[0] for d in src.execute("SELECT * FROM turn_restrictions LIMIT 0").description]
    tr_keep = []
    for tr in src.execute("SELECT * FROM turn_restrictions"):
        toks = [t.strip() for t in str(tr[2] or "").split(",") if t.strip()]
        if any(abs(int(t)) in lset for t in toks if t.lstrip("+-").isdigit()):
            tr_keep.append(tr)
    if tr_keep:
        dst.executemany(
            f"INSERT OR IGNORE INTO turn_restrictions ({','.join(tr_cols)}) VALUES ({','.join('?' for _ in tr_cols)})",
            tr_keep,
        )

    # Inject clean synthetic topology in a separate coordinate area (121.60, 25.10) for deterministic
    # ambiguous multi-path, >60m no_path, closed_link, and >8-link exceeds_limit tests.
    base_nid = 9_000_000
    base_lid = 9_000_000

    def add_node(nid: int, lon: float, lat: float) -> None:
        x, y = wgs84_to_twd97(lon, lat)
        dst.execute(
            "INSERT INTO road_nodes (node_id, x_twd97, y_twd97, geom) VALUES (?,?,?,?)",
            (nid, int(round(x)), int(round(y)), wkb_point(lon, lat)),
        )

    def add_link(lid: int, u: int, v: int, name: str, oneway: str, length_m: int, pts: list[tuple[float, float]]) -> None:
        dst.execute(
            "INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (
                lid, u, v, name, "", "local", "normal", oneway, length_m,
                40, 40, 1, 1, 1, 0, 0, 0, 0, 0, 0, 2, 0.0, 0.0, 0, 0, 0, 0, "test", "2026-12-28",
                wkb_linestring(pts),
            ),
        )

    # Synthetic 1: Ambiguous 2-branch diamond (20m vs 25m, diff=5m <= 15m)
    # 9000001 ->(9000001 from)-> 9000002 ->(9000002 top 20m)-> 9000003 ->(9000004 to)-> 9000004
    #                            9000002 ->(9000003 bot 25m via 9000005)-> 9000003
    p_amb = {
        1: (121.6000, 25.1000),
        2: (121.6002, 25.1000),
        3: (121.6004, 25.1000),
        4: (121.6006, 25.1000),
        5: (121.6003, 25.1001),
    }
    for k, (lo, la) in p_amb.items():
        add_node(base_nid + k, lo, la)
    add_link(base_lid + 1, base_nid + 1, base_nid + 2, "測試起點路", "forward", 20, [p_amb[1], p_amb[2]])
    add_link(base_lid + 2, base_nid + 2, base_nid + 3, "上支線短段", "forward", 20, [p_amb[2], p_amb[3]])
    add_link(base_lid + 3, base_nid + 2, base_nid + 5, "下支線前半", "forward", 12, [p_amb[2], p_amb[5]])
    add_link(base_lid + 4, base_nid + 5, base_nid + 3, "下支線後半", "forward", 13, [p_amb[5], p_amb[3]])
    add_link(base_lid + 5, base_nid + 3, base_nid + 4, "測試終點路", "forward", 20, [p_amb[3], p_amb[4]])

    # Synthetic 2: >60m bridge (75m) -> should return no_path
    add_node(base_nid + 10, 121.6100, 25.1000)
    add_node(base_nid + 11, 121.6102, 25.1000)
    add_node(base_nid + 12, 121.6109, 25.1000)
    add_node(base_nid + 13, 121.6111, 25.1000)
    add_link(base_lid + 10, base_nid + 10, base_nid + 11, "遠距起點", "forward", 20, [(121.6100, 25.1000), (121.6102, 25.1000)])
    add_link(base_lid + 11, base_nid + 11, base_nid + 12, "超距75米段", "forward", 75, [(121.6102, 25.1000), (121.6109, 25.1000)])
    add_link(base_lid + 12, base_nid + 12, base_nid + 13, "遠距終點", "forward", 20, [(121.6109, 25.1000), (121.6111, 25.1000)])

    # Synthetic 3: closed link
    add_link(base_lid + 13, base_nid + 12, base_nid + 13, "封閉終點", "closed", 20, [(121.6109, 25.1000), (121.6111, 25.1000)])

    # Synthetic 4: 9 tiny links (total bridge = 35m <= 60m, total segments = 9 > 8) -> exceeds_limit
    for i in range(10):
        add_node(base_nid + 20 + i, 121.6200 + i * 0.00005, 25.1000)
    for i in range(9):
        add_link(
            base_lid + 20 + i,
            base_nid + 20 + i,
            base_nid + 21 + i,
            f"微段{i}",
            "forward",
            5,
            [(121.6200 + i * 0.00005, 25.1000), (121.6200 + (i + 1) * 0.00005, 25.1000)],
        )

    dst.commit()
    dst.close()
    src.close()


def http_json(base_url: str, path: str, body: dict | None = None) -> tuple[int, dict]:
    url = base_url + path
    if body is not None:
        raw = json.dumps(body).encode("utf-8")
        req = urllib.request.Request(url, data=raw, headers={"Content-Type": "application/json"}, method="POST")
    else:
        req = urllib.request.Request(url, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode("utf-8"))


def run_all_tests() -> None:
    assert os.path.exists(REAL_GPKG), f"Real v37 GPKG not found at {REAL_GPKG}"
    assert INDEX_SCHEMA_VER == "3", f"INDEX_SCHEMA_VER must remain '3', got {INDEX_SCHEMA_VER}"
    assert "junction_groups" in OVERRIDE_SECTIONS, "OVERRIDE_SECTIONS missing 'junction_groups'"

    tmp_dir = tempfile.mkdtemp(prefix="shiori_jg_test_")
    srv = None
    try:
        tmp_gpkg = os.path.join(tmp_dir, "test_v37_sub.gpkg")
        tmp_overrides = os.path.join(tmp_dir, "custom_overrides.json")
        tmp_index = os.path.join(tmp_dir, "test_v37_sub.gpkg.editor_index.sqlite")
        print(f"[Setup] Extracting read-only sub-GPKG from v37 into {tmp_gpkg} ...")
        extract_sub_gpkg(REAL_GPKG, tmp_gpkg)

        engine = ShioriMapEditorEngine(tmp_gpkg, tmp_overrides, index_path=tmp_index)
        engine.build_index_sync()
        assert engine.index_ready, f"Index build failed: {engine.index_error}"

        # Start ephemeral local HTTP server on port 0 (never touches port 8765!)
        builder = MapBuildRunner("dummy.exe", tmp_gpkg, tmp_dir)
        auth = EditorAuthManager(auth_required=False)
        reports = ReportsStore(reports_dir=os.path.join(tmp_dir, "reports"))
        publisher = R2PublishRunner(releases_root=tmp_dir)
        srv = FastThreadingHTTPServer(("127.0.0.1", 0), make_handler(engine, builder, auth=auth, reports=reports, publisher=publisher))
        port = srv.server_address[1]
        th = threading.Thread(target=srv.serve_forever, daemon=True)
        th.start()
        base_url = f"http://127.0.0.1:{port}"
        print(f"[Setup] Ephemeral test HTTP server listening on {base_url}")

        # ---------------------------------------------------------------------
        # TEST 1: Legacy GPKG without junction_groups table
        # ---------------------------------------------------------------------
        con = sqlite3.connect(tmp_gpkg)
        has_jg = con.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='junction_groups'").fetchone()
        assert has_jg is None, "Temp GPKG should start WITHOUT junction_groups table"
        p447790 = decode_point(con.execute("SELECT geom FROM road_nodes WHERE node_id=447790").fetchone()[0])
        p82594 = decode_point(con.execute("SELECT geom FROM road_nodes WHERE node_id=82594").fetchone()[0])
        con.close()
        assert p447790 and p82594

        jl_bbox = (
            min(p447790[0], p82594[0]) - 0.0005,
            min(p447790[1], p82594[1]) - 0.0005,
            max(p447790[0], p82594[0]) + 0.0005,
            max(p447790[1], p82594[1]) + 0.0005,
        )
        st, vp0 = http_json(
            base_url,
            f"/api/viewport?min_lon={jl_bbox[0]}&min_lat={jl_bbox[1]}&max_lon={jl_bbox[2]}&max_lat={jl_bbox[3]}&zoom=17&signals=1&jg=1",
        )
        assert st == 200 and vp0["ready"] is True
        assert vp0["junction_groups"]["features"] == []
        sig_nids_before = {f["properties"]["node_id"] for f in vp0["signals"]["features"]}
        assert 447790 in sig_nids_before and 82594 in sig_nids_before, f"Expected both signal nodes before grouping, got {sig_nids_before}"
        st404, _ = http_json(base_url, "/api/junction_group/1")
        assert st404 == 404
        print(f"[PASS 1] Legacy GPKG compat: 0 errors, signals before grouping contain {{447790, 82594}} (count={len(sig_nids_before)})")

        # ---------------------------------------------------------------------
        # TEST 2: Jinhe x Liancheng (#484841, 447790/82594, 1263465 -> 484842)
        # ---------------------------------------------------------------------
        st, cr_res = http_json(
            base_url,
            "/api/junction_group/create",
            {"node_ids": [447790, 82594], "name": "錦和路 × 連城路", "note": "test create"},
        )
        assert st == 200 and cr_res["ok"] is True, cr_res
        jid_jl = cr_res["junction_id"]
        jg_jl = cr_res["junction_group"]
        assert jg_jl["node_ids"] == [82594, 447790], jg_jl["node_ids"]
        assert jg_jl["internal_link_ids"] == [484841], jg_jl["internal_link_ids"]
        assert jg_jl["has_signal"] == 1

        # Verify idx_jg_center created
        con = sqlite3.connect(tmp_gpkg)
        has_idx = con.execute("SELECT 1 FROM sqlite_master WHERE type='index' AND name='idx_jg_center'").fetchone()
        con.close()
        assert has_idx is not None, "idx_jg_center index missing"

        # Overlap check without replace_existing, plus replace_existing=True + undo
        st_ov, ov_err = http_json(base_url, "/api/junction_group/create", {"node_ids": [447790, 82594]})
        assert st_ov == 400 and ov_err.get("ok") is False and ov_err.get("code") == "overlap", ov_err
        st_rep, rep_ok = http_json(
            base_url,
            "/api/junction_group/create",
            {"node_ids": [447790, 82594], "name": "錦和×連城(取代測試)", "replace_existing": True},
        )
        assert st_rep == 200 and rep_ok["ok"] is True and rep_ok["replaced_count"] == 1
        assert engine.undo_last()["ok"] is True
        assert engine.get_junction_group_detail(jid_jl)["name"] == "錦和路 × 連城路"

        # Span > 90m check (Jinhe node 447790 vs Xinyi node 11096 -> several km apart)
        st_span, span_err = http_json(base_url, "/api/junction_group/create", {"node_ids": [447790, 11096]})
        assert st_span == 400 and span_err.get("ok") is False and span_err.get("code") == "span_exceeded", span_err

        # Viewport signal suppression: 447790 & 82594 suppressed, 1 unified signal in junction_groups!
        st, vp1 = http_json(
            base_url,
            f"/api/viewport?min_lon={jl_bbox[0]}&min_lat={jl_bbox[1]}&max_lon={jl_bbox[2]}&max_lat={jl_bbox[3]}&zoom=17&signals=1&jg=1",
        )
        assert st == 200
        sig_nids_after = {f["properties"]["node_id"] for f in vp1["signals"]["features"]}
        assert 447790 not in sig_nids_after and 82594 not in sig_nids_after, f"Member signals were NOT suppressed: {sig_nids_after}"
        jg_feats = vp1["junction_groups"]["features"]
        assert len(jg_feats) == 1 and jg_feats[0]["properties"]["has_signal"] == 1
        assert len(jg_feats[0]["properties"]["node_coords"]) == 2
        print(
            f"[PASS 2a] Jinhe x Liancheng create & viewport: jid={jid_jl}, internal={jg_jl['internal_link_ids']}, "
            f"individual signals for {{447790,82594}}=0, unified junction signals=1"
        )

        # Smart 2-click resolve_path: 1263465 -> 484842
        st, rp_ok = http_json(base_url, "/api/tr/resolve_path", {"from_link_id": 1263465, "to_link_id": 484842})
        assert st == 200 and rp_ok["ok"] is True and rp_ok["status"] == "resolved", rp_ok
        assert rp_ok["signed_path"] == ["+1263465", "+484841", "+484842"], rp_ok["signed_path"]
        assert rp_ok["bridge_length_m"] == 11, rp_ok["bridge_length_m"]
        assert rp_ok["junction_id"] == jid_jl

        # Reverse resolve_path: 484842 -> 1263465 -> no_path
        st_rev, rp_rev = http_json(base_url, "/api/tr/resolve_path", {"from_link_id": 484842, "to_link_id": 1263465})
        assert rp_rev["ok"] is False and rp_rev["code"] == "no_path", rp_rev

        # turn_restriction/add with signed_path
        st_tr, tr_add = http_json(
            base_url,
            "/api/turn_restriction/add",
            {"signed_path": rp_ok["signed_path"], "note": "test smart tr"},
        )
        assert st_tr == 200 and tr_add["ok"] is True and tr_add["link_path"] == "+1263465,+484841,+484842", tr_add
        # Undo the added TR so DB stays clean
        assert engine.undo_last()["ok"] is True

        # Reject reverse oneway in turn_restriction/add
        st_bad_ow, bad_ow = http_json(
            base_url,
            "/api/turn_restriction/add",
            {"signed_path": ["-1263465", "+484841"]},
        )
        assert st_bad_ow == 400 and bad_ow["ok"] is False, bad_ow

        # Reject > 8 segments in turn_restriction/add
        st_bad_len, bad_len = http_json(
            base_url,
            "/api/turn_restriction/add",
            {"signed_path": [f"+{9_000_020 + i}" for i in range(9)]},
        )
        assert st_bad_len == 400 and bad_len["ok"] is False, bad_len
        print(
            f"[PASS 2b] Jinhe x Liancheng TR: resolve_path(1263465,484842)={rp_ok['signed_path']} ({rp_ok['bridge_length_m']}m), "
            f"reverse={rp_rev['code']}, signed_path add OK, illegal oneway & >8 links rejected"
        )

        # ---------------------------------------------------------------------
        # TEST 3: Xinyi x Lianyun (L#879947/879948) + ambiguous + >60m + closed + exceeds_limit
        # ---------------------------------------------------------------------
        st, cr_xy = http_json(
            base_url,
            "/api/junction_group/create",
            {"node_ids": [11096, 743399, 25869], "name": "信義路二段 × 連雲街"},
        )
        assert st == 200 and cr_xy["ok"] is True
        jid_xy = cr_xy["junction_id"]
        assert cr_xy["junction_group"]["internal_link_ids"] == [879947, 879948]

        st, rp_xy1 = http_json(base_url, "/api/tr/resolve_path", {"from_link_id": 309711, "to_link_id": 23037})
        assert st == 200 and rp_xy1["status"] == "resolved"
        assert rp_xy1["signed_path"] == ["+309711", "+879948", "+879947", "+23037"], rp_xy1

        st, rp_xy2 = http_json(base_url, "/api/tr/resolve_path", {"from_link_id": 1067070, "to_link_id": 9689})
        assert st == 200 and rp_xy2["status"] == "resolved"
        assert rp_xy2["signed_path"] == ["+1067070", "-879947", "-879948", "+9689"], rp_xy2

        st, rp_xy3 = http_json(base_url, "/api/tr/resolve_path", {"from_link_id": 23037, "to_link_id": 9689})
        assert st == 200 and rp_xy3["status"] == "resolved"
        assert rp_xy3["signed_path"] == ["-23037", "-879947", "-879948", "+9689"], rp_xy3

        st, rp_xy4 = http_json(base_url, "/api/tr/resolve_path", {"from_link_id": 9689, "to_link_id": 23037})
        assert st == 200 and rp_xy4["status"] == "resolved"
        assert rp_xy4["signed_path"] == ["-9689", "+879948", "+879947", "+23037"], rp_xy4

        # Ambiguous multi-path (20m vs 25m)
        st, rp_amb = http_json(base_url, "/api/tr/resolve_path", {"from_link_id": 9_000_001, "to_link_id": 9_000_005})
        assert st == 200 and rp_amb["ok"] is True and rp_amb["status"] == "ambiguous", rp_amb
        assert len(rp_amb["candidates"]) == 2, rp_amb["candidates"]

        # >60m bridge -> no_path
        _, rp_far = http_json(base_url, "/api/tr/resolve_path", {"from_link_id": 9_000_010, "to_link_id": 9_000_012})
        assert rp_far["ok"] is False and rp_far["code"] == "no_path", rp_far

        # closed link -> closed_link
        _, rp_cls = http_json(base_url, "/api/tr/resolve_path", {"from_link_id": 9_000_010, "to_link_id": 9_000_013})
        assert rp_cls["ok"] is False and rp_cls["code"] == "closed_link", rp_cls

        # >8 links within 60m -> exceeds_limit
        _, rp_lim = http_json(base_url, "/api/tr/resolve_path", {"from_link_id": 9_000_020, "to_link_id": 9_000_028})
        assert rp_lim["ok"] is False and rp_lim["code"] == "exceeds_limit", rp_lim
        print(
            f"[PASS 3] Xinyi x Lianyun bidirectional signs verified (+879948,+879947 & -879947,-879948); "
            f"ambiguous={len(rp_amb['candidates'])} cands, >60m={rp_far['code']}, closed={rp_cls['code']}, >8seg={rp_lim['code']}"
        )

        # ---------------------------------------------------------------------
        # TEST 4: R4 Bidirectional Signal Sync + Full Undo + Ungroup
        # ---------------------------------------------------------------------
        def snapshot_state() -> tuple:
            c = sqlite3.connect(tmp_gpkg)
            sigs = c.execute(
                "SELECT link_id, signal_fwd, signal_bwd, source, updated_at FROM road_links ORDER BY link_id"
            ).fetchall()
            jgs = c.execute("SELECT * FROM junction_groups ORDER BY junction_id").fetchall()
            c.close()
            with open(tmp_overrides, "r", encoding="utf-8") as f:
                ov = json.load(f)
            return sigs, jgs, ov

        snap_before_sig0 = snapshot_state()
        st, upd0 = http_json(
            base_url,
            "/api/junction_group/update",
            {"junction_id": jid_jl, "has_signal": 0, "note": "turn off unified signal"},
        )
        assert st == 200 and upd0["ok"] is True and upd0["junction_group"]["has_signal"] == 0
        assert upd0["modified_links_count"] >= 3

        # Verify road_links signals on 447790/82594 are ALL 0
        con = sqlite3.connect(tmp_gpkg)
        rem_sigs = con.execute(
            "SELECT link_id, signal_fwd, signal_bwd FROM road_links "
            "WHERE (to_node IN (447790, 82594) AND signal_fwd != 0) OR (from_node IN (447790, 82594) AND signal_bwd != 0)"
        ).fetchall()
        con.close()
        assert rem_sigs == [], f"Expected all signals cleared, found {rem_sigs}"

        # Undo -> 100% restore road_links, junction_groups, custom_overrides.json
        st_u, u_res = http_json(base_url, "/api/undo", {})
        assert st_u == 200 and u_res["ok"] is True and u_res["undone_kind"] == "update_junction_group"
        assert snapshot_state() == snap_before_sig0, "Undo after update(has_signal=0) did NOT 100% restore!"

        # Reverse sync: turn off group signal, then turn ON single link signal_fwd=1, then turn OFF signal_fwd=0 -> undo
        assert engine.update_junction_group(jid_jl, has_signal=0)["ok"] is True
        snap_before_link_on = snapshot_state()
        st_l1, l1_res = http_json(base_url, "/api/link/update", {"link_id": 1263465, "updates": {"signal_fwd": 1}})
        assert st_l1 == 200 and l1_res["ok"] is True
        assert engine.get_junction_group_detail(jid_jl)["has_signal"] == 1
        snap_after_link_on = snapshot_state()
        st_l0, l0_res = http_json(base_url, "/api/link/update", {"link_id": 1263465, "updates": {"signal_fwd": 0}})
        assert st_l0 == 200 and l0_res["ok"] is True
        assert engine.get_junction_group_detail(jid_jl)["has_signal"] == 0
        # Undo link off -> back to has_signal=1
        assert engine.undo_last()["ok"] is True
        assert snapshot_state() == snap_after_link_on
        # Undo link on -> back to has_signal=0
        assert engine.undo_last()["ok"] is True
        assert snapshot_state() == snap_before_link_on
        # Undo group has_signal=0 -> back to original has_signal=1
        assert engine.undo_last()["ok"] is True
        assert snapshot_state() == snap_before_sig0

        # Test ungroup on manual_edit & auto_cluster + undo
        snap_before_ungroup = snapshot_state()
        st_ug, ug_res = http_json(base_url, "/api/junction_group/ungroup", {"junction_id": jid_jl})
        assert st_ug == 200 and ug_res["ok"] is True
        assert engine.get_junction_group_detail(jid_jl) is None
        assert engine.undo_last()["ok"] is True
        assert snapshot_state() == snap_before_ungroup

        # Simulate auto_cluster source -> ungroup writes action:"ungroup" -> undo restores
        con = sqlite3.connect(tmp_gpkg)
        con.execute("UPDATE junction_groups SET source='auto_cluster' WHERE junction_id=?", (jid_jl,))
        con.commit()
        con.close()
        snap_auto = snapshot_state()
        st_ug2, ug_res2 = http_json(base_url, "/api/junction_group/ungroup", {"junction_id": jid_jl})
        assert st_ug2 == 200 and ug_res2["ok"] is True
        with open(tmp_overrides, "r", encoding="utf-8") as f:
            ov_ug = json.load(f)
        assert any(r.get("action") == "ungroup" and r.get("junction_id_hint") == jid_jl for r in ov_ug["junction_groups"])
        assert engine.undo_last()["ok"] is True
        assert snapshot_state() == snap_auto
        print("[PASS 4] R4 bidirectional signal sync (group->links & link->group), ungroup (manual & auto_cluster), and 100% Undo verified")

        # ---------------------------------------------------------------------
        # TEST 5: R7 Topology Hooks (split_link ghost-signal fix, merge_nodes, delete_link, update_link_geometry)
        # ---------------------------------------------------------------------
        # 5a. split_link on #484841 (11m internal link of jid_jl, signal_fwd=1)
        snap_before_split = snapshot_state()
        con = sqlite3.connect(tmp_gpkg)
        c484841 = decode_linestring(con.execute("SELECT geom FROM road_links WHERE link_id=484841").fetchone()[0])
        con.close()
        mid_lon = (c484841[0][0] + c484841[-1][0]) / 2.0
        mid_lat = (c484841[0][1] + c484841[-1][1]) / 2.0
        sp_res = engine.split_link(484841, mid_lon, mid_lat, note="test split internal link")
        assert sp_res["ok"] is True, sp_res
        mid_nid = sp_res["mid_node_id"]
        new_lid = sp_res["link_b"]
        # Ghost signal check: first half signal_fwd=0, second half signal_bwd=0, second half retains signal_fwd=1
        assert sp_res["detail_a"]["signal_fwd"] == 0, f"Ghost signal on first half: {sp_res['detail_a']['signal_fwd']}"
        assert sp_res["detail_b"]["signal_bwd"] == 0, f"Ghost signal on second half: {sp_res['detail_b']['signal_bwd']}"
        assert sp_res["detail_b"]["signal_fwd"] == 1
        # Junction group updated with mid_nid and new_lid
        jg_after_split = engine.get_junction_group_detail(jid_jl)
        assert mid_nid in jg_after_split["node_ids"], jg_after_split["node_ids"]
        assert new_lid in jg_after_split["internal_link_ids"], jg_after_split["internal_link_ids"]
        # Undo split -> 100% restore
        assert engine.undo_last()["ok"] is True
        assert snapshot_state() == snap_before_split

        # 5b. merge_nodes on 3-node group (Xinyi x Lianyun: merge 11096 & 743399 -> survives with 2 nodes, no dangling IDs)
        snap_before_merge3 = snapshot_state()
        m3 = engine.merge_nodes([11096, 743399], target_mode="first")
        assert m3["ok"] is True, m3
        jg_xy_m3 = engine.get_junction_group_detail(jid_xy)
        assert jg_xy_m3 is not None
        assert jg_xy_m3["node_ids"] == [11096, 25869], jg_xy_m3["node_ids"]
        assert 879948 not in jg_xy_m3["internal_link_ids"] and 879947 in jg_xy_m3["internal_link_ids"]
        assert engine.undo_last()["ok"] is True
        assert snapshot_state() == snap_before_merge3

        # 5c. merge_nodes on 2-node group (Jinhe x Liancheng: merge 447790 & 82594 -> degenerate group auto-deleted -> undo restores)
        snap_before_merge2 = snapshot_state()
        m2 = engine.merge_nodes([447790, 82594], target_mode="centroid")
        assert m2["ok"] is True, m2
        assert engine.get_junction_group_detail(jid_jl) is None, "Degenerate <2 node junction group was NOT auto-deleted!"
        assert engine.undo_last()["ok"] is True
        assert snapshot_state() == snap_before_merge2

        # 5d. delete_link(hard_delete=True) on internal link #484841 -> removed from internal_link_ids -> undo restores
        snap_before_del = snapshot_state()
        dl = engine.delete_link(484841, hard_delete=True)
        assert dl["ok"] is True
        assert 484841 not in engine.get_junction_group_detail(jid_jl)["internal_link_ids"]
        assert engine.undo_last()["ok"] is True
        assert snapshot_state() == snap_before_del

        # 5e. update_link_geometry snapping #484841's end out of group -> internal_link_ids updated -> undo restores
        snap_before_geom = snapshot_state()
        ug_geom = engine.update_link_geometry(
            484841,
            [[c484841[0][0], c484841[0][1]], [c484841[-1][0] + 0.0001, c484841[-1][1]]],
            snap_end_node=447803,
            note="test snap out of group",
        )
        assert ug_geom["ok"] is True, ug_geom
        assert 484841 not in engine.get_junction_group_detail(jid_jl)["internal_link_ids"]
        assert engine.undo_last()["ok"] is True
        assert snapshot_state() == snap_before_geom

        print(
            "[PASS 5] R7 topology hooks verified: split_link (mid_nid/new_lid added + 0 ghost signals), "
            "merge_nodes (3->2 node remap & 2->1 auto-prune), delete_link(hard_delete), update_link_geometry, all 100% Undo-restored"
        )
        print("\n=== ALL PART A TESTS PASSED (5/5) ===")
    finally:
        if srv is not None:
            srv.shutdown()
            srv.server_close()
        shutil.rmtree(tmp_dir, ignore_errors=True)


if __name__ == "__main__":
    run_all_tests()
