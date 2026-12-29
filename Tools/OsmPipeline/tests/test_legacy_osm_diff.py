import os
import sqlite3
import struct
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import analyze_legacy_osm_diff as diff_mod


def _wkb_ls(coords):
    buf = bytearray(struct.pack("<BII", 1, 2, len(coords)))
    for lon, lat in coords:
        buf.extend(struct.pack("<dd", lon, lat))
    return bytes(buf)


def _mk_link(
    lid, name="測試路", rc="arterial", rf="normal", ow="both", length_m=80,
    sf_spd=50, sb_spd=50, car=1, bb=1, sc=1, elev=0, tun=0, rmp=0,
):
    return {
        "link_id": lid,
        "tier": diff_mod.compute_tier(rc, rmp),
        "name": name,
        "route_ref": "",
        "road_class": rc,
        "road_form": rf,
        "oneway": ow,
        "length_m": length_m,
        "speed_fwd_kmh": sf_spd,
        "speed_bwd_kmh": sb_spd,
        "allow_car": car,
        "allow_bigbike": bb,
        "allow_scooter": sc,
        "is_elevated": elev,
        "is_tunnel": tun,
        "is_ramp": rmp,
        "signal_fwd": 0,
        "signal_bwd": 0,
    }


class TestLegacyOsmDiffEngine(unittest.TestCase):
    def test_1_to_many_split_no_false_missing(self):
        # Legacy 100m arterial link split into 3 OSM segments -> coverage_ratio == 1.0, NO diff
        idx = diff_mod.OsmSpatialDiffIndex()
        idx.add_link(_mk_link(1, "忠孝東路", length_m=35), [(121.5000, 25.0400), (121.50035, 25.0400)])
        idx.add_link(_mk_link(2, "忠孝東路", length_m=35), [(121.50035, 25.0400), (121.50070, 25.0400)])
        idx.add_link(_mk_link(3, "忠孝東路", length_m=30), [(121.50070, 25.0400), (121.50100, 25.0400)])

        leg = _mk_link(100, "忠孝東路", length_m=100)
        samples, _, _ = diff_mod.sample_polyline([(121.5000, 25.0400), (121.50100, 25.0400)], 100.0)
        ev = diff_mod.OsmSpatialDiffIndex.evaluate_legacy_link(idx, leg, samples)
        self.assertGreaterEqual(ev["same_layer_coverage"], 0.99)
        d = diff_mod.classify_legacy_diff(leg, ev, idx.links[ev["matched_osm_idx"]], 0)
        self.assertIsNone(d, "1-to-many split MUST NOT emit false missing_major_or_ramp")

    def test_elevated_never_mis_matches_surface_under_viaduct(self):
        # Civic Blvd Elevated (elev=1, scooter=0, 80km/h) vs Surface under_viaduct (elev=0, scooter=1, 50km/h)
        idx = diff_mod.OsmSpatialDiffIndex()
        idx.add_link(
            _mk_link(10, "市民大道", rc="arterial", rf="under_viaduct", sf_spd=50, sc=1, elev=0, length_m=100),
            [(121.5200, 25.0450), (121.5210, 25.0450)],
        )
        idx.add_link(
            _mk_link(11, "市民大道高架", rc="expressway", rf="expressway_viaduct", sf_spd=80, sc=0, elev=1, length_m=100),
            [(121.5200, 25.04505), (121.5210, 25.04505)],
        )
        leg_elev = _mk_link(200, "市民大道高架", rc="expressway", rf="expressway_viaduct", sf_spd=80, sc=0, elev=1, length_m=100)
        samples, _, _ = diff_mod.sample_polyline([(121.5200, 25.04502), (121.5210, 25.04502)], 100.0)
        ev = idx.evaluate_legacy_link(leg_elev, samples)
        self.assertEqual(idx.links[ev["matched_osm_idx"]]["link_id"], 11)
        d = diff_mod.classify_legacy_diff(leg_elev, ev, idx.links[ev["matched_osm_idx"]], 0)
        self.assertIsNone(d, "Elevated highway MUST match elevated OSM, never surface under_viaduct")

    def test_divided_dual_oneway_no_false_oneway_conflict(self):
        # Legacy single bidirectional centerline vs OSM parallel eastbound + westbound one-way pair (12m apart)
        idx = diff_mod.OsmSpatialDiffIndex()
        idx.add_link(_mk_link(20, "敦化南路", ow="forward", length_m=100), [(121.5490, 25.0300), (121.5500, 25.0300)])
        idx.add_link(_mk_link(21, "敦化南路", ow="forward", length_m=100), [(121.5500, 25.03011), (121.5490, 25.03011)])

        leg = _mk_link(300, "敦化南路", ow="both", length_m=100)
        samples, _, _ = diff_mod.sample_polyline([(121.5490, 25.03005), (121.5500, 25.03005)], 100.0)
        ev = idx.evaluate_legacy_link(leg, samples)
        self.assertTrue(ev["osm_corridor_pos"] and ev["osm_corridor_neg"])
        d = diff_mod.classify_legacy_diff(leg, ev, idx.links[ev["matched_osm_idx"]], 0)
        self.assertIsNone(d, "Divided dual-oneway corridor MUST NOT emit oneway_direction_conflict")

    def test_parallel_fast_slow_lane_no_false_scooter_conflict(self):
        # Legacy single line allow_scooter=1 vs OSM fast_lane(sc=0) + parallel slow_lane(sc=1) 10m away
        idx = diff_mod.OsmSpatialDiffIndex()
        idx.add_link(_mk_link(30, "仁愛路", rf="fast_lane", ow="forward", sc=0, length_m=100), [(121.5400, 25.0370), (121.5410, 25.0370)])
        idx.add_link(_mk_link(31, "仁愛路慢車道", rf="slow_lane", ow="forward", sc=1, length_m=100), [(121.5400, 25.03691), (121.5410, 25.03691)])

        leg = _mk_link(400, "仁愛路", ow="forward", sc=1, length_m=100)
        samples, _, _ = diff_mod.sample_polyline([(121.5400, 25.0370), (121.5410, 25.0370)], 100.0)
        ev = idx.evaluate_legacy_link(leg, samples)
        self.assertEqual(ev["union_scooter"], 1)
        d = diff_mod.classify_legacy_diff(leg, ev, idx.links[ev["matched_osm_idx"]], 0)
        self.assertIsNone(d, "Parallel slow_lane with allow_scooter=1 MUST prevent false vehicle_access_mismatch")

    def test_true_positives_missing_ramp_reversed_oneway_and_bigbike_access(self):
        # 1) Missing ramp -> missing_major_or_ramp (high)
        idx = diff_mod.OsmSpatialDiffIndex()
        leg_ramp = _mk_link(500, "台64出口匝道", rc="expressway", rf="interchange_ramp", ow="forward", rmp=1, length_m=80)
        s_ramp, _, _ = diff_mod.sample_polyline([(121.4800, 25.0200), (121.4808, 25.0200)], 80.0)
        ev_ramp = idx.evaluate_legacy_link(leg_ramp, s_ramp)
        d_ramp = diff_mod.classify_legacy_diff(leg_ramp, ev_ramp, None, 0)
        self.assertIsNotNone(d_ramp)
        self.assertEqual(d_ramp["category"], "missing_major_or_ramp")
        self.assertEqual(d_ramp["severity"], "high")

        # 2) Reversed oneway -> oneway_direction_conflict (high)
        idx.add_link(_mk_link(40, "測試單行道", ow="backward", length_m=80), [(121.5100, 25.0500), (121.5108, 25.0500)])
        leg_ow = _mk_link(501, "測試單行道", ow="forward", length_m=80)
        s_ow, _, _ = diff_mod.sample_polyline([(121.5100, 25.0500), (121.5108, 25.0500)], 80.0)
        ev_ow = idx.evaluate_legacy_link(leg_ow, s_ow)
        d_ow = diff_mod.classify_legacy_diff(leg_ow, ev_ow, idx.links[ev_ow["matched_osm_idx"]], 0)
        self.assertIsNotNone(d_ow)
        self.assertEqual(d_ow["category"], "oneway_direction_conflict")
        self.assertEqual(d_ow["severity"], "high")

        # 3) BigBike access mismatch -> vehicle_access_mismatch (high)
        idx.add_link(_mk_link(41, "快速道路", rc="expressway", ow="forward", bb=0, sc=0, length_m=80), [(121.5300, 25.0600), (121.5308, 25.0600)])
        leg_bb = _mk_link(502, "快速道路", rc="expressway", ow="forward", bb=1, sc=0, length_m=80)
        s_bb, _, _ = diff_mod.sample_polyline([(121.5300, 25.0600), (121.5308, 25.0600)], 80.0)
        ev_bb = idx.evaluate_legacy_link(leg_bb, s_bb)
        d_bb = diff_mod.classify_legacy_diff(leg_bb, ev_bb, idx.links[ev_bb["matched_osm_idx"]], 0)
        self.assertIsNotNone(d_bb)
        self.assertEqual(d_bb["category"], "vehicle_access_mismatch")
        self.assertEqual(d_bb["severity"], "high")

    def test_v2_divided_oneway_long_tunnel_and_highway_embankment_no_false_positives(self):
        # 1) Divided dual-oneway: leg:forward + OSM forward + OSM opposite 12m away -> MUST NOT emit oneway_direction_conflict
        idx = diff_mod.OsmSpatialDiffIndex()
        idx.add_link(_mk_link(60, "敦化南路", ow="forward", length_m=100), [(121.5490, 25.0300), (121.5500, 25.0300)])
        idx.add_link(_mk_link(61, "敦化南路", ow="forward", length_m=100), [(121.5500, 25.03011), (121.5490, 25.03011)])
        leg_fwd = _mk_link(600, "敦化南路", ow="forward", length_m=100)
        s_fwd, _, _ = diff_mod.sample_polyline([(121.5490, 25.0300), (121.5500, 25.0300)], 100.0)
        ev_fwd = idx.evaluate_legacy_link(leg_fwd, s_fwd)
        self.assertEqual(idx.links[ev_fwd["matched_osm_idx"]]["link_id"], 60)
        d_fwd = diff_mod.classify_legacy_diff(leg_fwd, ev_fwd, idx.links[ev_fwd["matched_osm_idx"]], 0, leg_has_opposite_oneway=True)
        self.assertIsNone(d_fwd, "Divided dual-oneway leg:forward MUST NOT emit oneway_direction_conflict")

        # 2) 3km straight 2-vertex tunnel: dense 20m sampling -> 100% coverage, NO grid gaps
        idx_tun = diff_mod.OsmSpatialDiffIndex()
        coords_3km = [(121.7000, 24.9000), (121.7300, 24.9000)]  # ~3.05km
        idx_tun.add_link(_mk_link(70, "雪山隧道", rc="freeway", rf="tunnel", ow="forward", tun=1, length_m=3050), coords_3km)
        leg_tun = _mk_link(700, "雪山隧道", rc="freeway", rf="tunnel", ow="forward", tun=1, length_m=3050)
        s_tun, _, _ = diff_mod.sample_polyline(coords_3km, 3050.0, step_m=35.0, max_pts=80)
        ev_tun = idx_tun.evaluate_legacy_link(leg_tun, s_tun)
        self.assertGreaterEqual(ev_tun["same_layer_coverage"], 0.99, "3km straight 2-vertex tunnel MUST have ~100% coverage")
        self.assertIsNone(diff_mod.classify_legacy_diff(leg_tun, ev_tun, idx_tun.links[ev_tun["matched_osm_idx"]], 0))

        # 3) Freeway/expressway embankment: legacy elev=1 vs OSM elev=0 -> compatible corridor, NO missing_major_or_ramp
        idx_emb = diff_mod.OsmSpatialDiffIndex()
        idx_emb.add_link(_mk_link(80, "西部濱海快速公路", rc="expressway", rf="normal", ow="forward", elev=0, length_m=200), [(120.2000, 23.6000), (120.2020, 23.6000)])
        leg_emb = _mk_link(800, "西部濱海快速公路", rc="expressway", rf="expressway_viaduct", ow="forward", elev=1, length_m=200)
        s_emb, _, _ = diff_mod.sample_polyline([(120.2000, 23.6000), (120.2020, 23.6000)], 200.0)
        ev_emb = idx_emb.evaluate_legacy_link(leg_emb, s_emb)
        self.assertGreaterEqual(ev_emb["same_layer_coverage"], 0.99)
        self.assertIsNone(diff_mod.classify_legacy_diff(leg_emb, ev_emb, idx_emb.links[ev_emb["matched_osm_idx"]], 0))

    def test_v21_fast_lane_exact_match_and_pedestrian_bridge_excluded(self):
        # 1) leg fast_lane(1,1,0) vs osm fast_lane(1,1,0) + parallel osm slow_lane(1,1,1) -> MUST NOT report scooter mismatch
        idx = diff_mod.OsmSpatialDiffIndex()
        idx.add_link(_mk_link(90, "忠孝東路", rf="fast_lane", ow="forward", car=1, bb=1, sc=0, length_m=100), [(121.5400, 25.0410), (121.5410, 25.0410)])
        idx.add_link(_mk_link(91, "忠孝東路慢車道", rf="slow_lane", ow="forward", car=1, bb=1, sc=1, length_m=100), [(121.5400, 25.04091), (121.5410, 25.04091)])
        leg_fl = _mk_link(900, "忠孝東路", rf="fast_lane", ow="forward", car=1, bb=1, sc=0, length_m=100)
        s_fl, _, _ = diff_mod.sample_polyline([(121.5400, 25.0410), (121.5410, 25.0410)], 100.0)
        ev_fl = idx.evaluate_legacy_link(leg_fl, s_fl)
        self.assertEqual(idx.links[ev_fl["matched_osm_idx"]]["link_id"], 90)
        self.assertIsNone(diff_mod.classify_legacy_diff(leg_fl, ev_fl, idx.links[ev_fl["matched_osm_idx"]], 0))

        # 2) Pedestrian bridge (0/0/0) and closed road (oneway='closed') -> MUST NOT report missing_major_or_ramp
        idx_empty = diff_mod.OsmSpatialDiffIndex()
        leg_ped = _mk_link(901, "公園天橋", rc="local", rf="bridge", ow="both", car=0, bb=0, sc=0, length_m=60)
        s_ped, _, _ = diff_mod.sample_polyline([(121.5400, 25.0410), (121.5406, 25.0410)], 60.0)
        ev_ped = idx_empty.evaluate_legacy_link(leg_ped, s_ped)
        self.assertIsNone(diff_mod.classify_legacy_diff(leg_ped, ev_ped, None, 0))

        leg_closed = _mk_link(902, "封閉舊線", rc="expressway", rf="normal", ow="closed", car=1, bb=1, sc=0, length_m=120)
        self.assertIsNone(diff_mod.classify_legacy_diff(leg_closed, ev_ped, None, 0))

    def test_v3_nearby_rebinding_tunnels_curves_offsets_and_precision_guards(self):
        # 1) Dual-bore tunnel with elev=1/0 mismatch and 42m lateral offset (e.g. Xueshan/Fude Tunnel) -> MUST rebind, NO missing
        idx = diff_mod.OsmSpatialDiffIndex()
        idx.add_link(
            _mk_link(1001, "福德隧道", rc="freeway", rf="tunnel", ow="forward", elev=0, tun=1, length_m=400),
            [(121.6000, 25.0000), (121.6040, 25.0000)],
        )
        leg_tun = _mk_link(2001, "福德隧道", rc="freeway", rf="tunnel", ow="forward", elev=1, tun=1, length_m=400)
        # 42m north (~0.000377 deg lat)
        s_tun, _, _ = diff_mod.sample_polyline([(121.6000, 25.00038), (121.6040, 25.00038)], 400.0, step_m=35.0, max_pts=20)
        ev_tun = idx.evaluate_legacy_link(leg_tun, s_tun)
        self.assertEqual(idx.links[ev_tun["matched_osm_idx"]]["link_id"], 1001)
        self.assertGreaterEqual(ev_tun["same_layer_coverage"], 0.95)
        self.assertIsNone(diff_mod.classify_legacy_diff(leg_tun, ev_tun, idx.links[ev_tun["matched_osm_idx"]], 0))

        # 2) Same-name curved road with 40 deg bearing difference at 8m distance -> MUST rebind cleanly
        idx.add_link(
            _mk_link(1002, "過溝巷", rc="minor_road", rf="normal", ow="both", length_m=60),
            [(120.5000, 24.1000), (120.5006, 24.1000)],
        )
        leg_curve = _mk_link(2002, "過溝巷", rc="minor_road", rf="normal", ow="both", length_m=20)
        # ~39 deg angle right over the road
        s_curve, _, _ = diff_mod.sample_polyline([(120.5002, 24.09996), (120.50036, 24.10008)], 20.0)
        ev_curve = idx.evaluate_legacy_link(leg_curve, s_curve)
        self.assertEqual(idx.links[ev_curve["matched_osm_idx"]]["link_id"], 1002)
        self.assertGreaterEqual(ev_curve["same_layer_coverage"], 0.95)

        # 3) Shifted parallel corridor (36m offset, aligned <=10 deg, different speed/oneway) -> MUST rebind
        #    to eliminate false 'missing', AND MUST NOT emit false attribute conflict (strict_same_coverage == 0)
        idx.add_link(
            _mk_link(1003, "旗津一路", rc="minor_road", rf="normal", ow="both", sf_spd=50, length_m=200),
            [(120.2700, 22.6000), (120.2720, 22.6000)],
        )
        leg_off = _mk_link(2003, "旗津一路", rc="collector", rf="normal", ow="forward", sf_spd=30, length_m=200)
        s_off, _, _ = diff_mod.sample_polyline([(120.2700, 22.60032), (120.2720, 22.60032)], 200.0)
        ev_off = idx.evaluate_legacy_link(leg_off, s_off)
        self.assertEqual(idx.links[ev_off["matched_osm_idx"]]["link_id"], 1003)
        self.assertGreaterEqual(ev_off["same_layer_coverage"], 0.95)
        self.assertEqual(ev_off["strict_same_coverage"], 0.0)
        self.assertIsNone(diff_mod.classify_legacy_diff(leg_off, ev_off, idx.links[ev_off["matched_osm_idx"]], 0))

        # 4) Precision guard: genuinely missing perpendicular 100m road (ang=90 deg) MUST remain unmatched!
        idx.add_link(
            _mk_link(1004, "橫向主路", rc="arterial", rf="normal", ow="both", length_m=200),
            [(121.3000, 24.8000), (121.3020, 24.8000)],
        )
        leg_perp = _mk_link(2004, "缺漏南北向路", rc="arterial", rf="normal", ow="both", length_m=120)
        s_perp, _, _ = diff_mod.sample_polyline([(121.3010, 24.7995), (121.3010, 24.8006)], 120.0)
        ev_perp = idx.evaluate_legacy_link(leg_perp, s_perp)
        self.assertIsNone(ev_perp["matched_osm_idx"])
        d_perp = diff_mod.classify_legacy_diff(leg_perp, ev_perp, None, 0)
        self.assertIsNotNone(d_perp)
        self.assertEqual(d_perp["category"], "missing_major_or_ramp")

    def test_v4_exact_segment_corner_aliasing_and_short_perpendicular_stubs(self):
        # 1) Sharp L-shaped OSM alley (臨江路150巷 corner-aliasing regression):
        #    Straight 35m legacy leg along the horizontal arm right next to a 90-deg corner -> MUST match 100%
        idx = diff_mod.OsmSpatialDiffIndex()
        idx.add_link(
            _mk_link(3001, "臨江路150巷", rc="lane", rf="normal", ow="both", length_m=80),
            [(120.9000, 24.5000), (120.90035, 24.5000), (120.90035, 24.50040)],
        )
        leg_arm = _mk_link(4001, "臨江路150巷", rc="alley", rf="normal", ow="both", length_m=35)
        s_arm, _, _ = diff_mod.sample_polyline([(120.90002, 24.50001), (120.90033, 24.50001)], 35.0)
        ev_arm = idx.evaluate_legacy_link(leg_arm, s_arm)
        self.assertEqual(idx.links[ev_arm["matched_osm_idx"]]["link_id"], 3001)
        self.assertGreaterEqual(ev_arm["same_layer_coverage"], 0.99)

        # 2) 10m perpendicular under_viaduct/lane_connector stub crossing main road at 89 deg -> MUST match
        idx.add_link(
            _mk_link(3002, "中山路", rc="arterial", rf="normal", ow="both", length_m=150),
            [(121.1000, 24.9000), (121.1015, 24.9000)],
        )
        leg_stub = _mk_link(4002, "中山路", rc="arterial", rf="under_viaduct", ow="both", length_m=10)
        s_stub, _, _ = diff_mod.sample_polyline([(121.1007, 24.89996), (121.1007, 24.90005)], 10.0)
        ev_stub = idx.evaluate_legacy_link(leg_stub, s_stub)
        self.assertEqual(idx.links[ev_stub["matched_osm_idx"]]["link_id"], 3002)
        self.assertGreaterEqual(ev_stub["same_layer_coverage"], 0.99)

        # 3) Elevated junction_connector (山崎陸橋) directly over same-name OSM elev=0 road -> NO false missing_turnbay
        idx.add_link(
            _mk_link(3003, "山崎陸橋", rc="arterial", rf="normal", ow="forward", elev=0, length_m=80),
            [(121.0000, 24.8700), (121.0008, 24.8700)],
        )
        leg_ovp = _mk_link(4003, "山崎陸橋", rc="arterial", rf="junction_connector", ow="forward", elev=1, length_m=45)
        s_ovp, _, _ = diff_mod.sample_polyline([(121.0001, 24.8700), (121.00055, 24.8700)], 45.0)
        ev_ovp = idx.evaluate_legacy_link(leg_ovp, s_ovp)
        self.assertEqual(idx.links[ev_ovp["matched_osm_idx"]]["link_id"], 3003)
        self.assertIsNone(diff_mod.classify_legacy_diff(leg_ovp, ev_ovp, idx.links[ev_ovp["matched_osm_idx"]], 0))

        # 4) Unnamed Tier 3 rural lane culvert bridge MUST NOT emit missing_major_or_ramp
        idx_empty = diff_mod.OsmSpatialDiffIndex()
        leg_culv = _mk_link(4004, "", rc="lane", rf="bridge", ow="both", elev=1, length_m=24)
        s_culv, _, _ = diff_mod.sample_polyline([(120.5000, 23.5000), (120.50024, 23.5000)], 24.0)
        ev_culv = idx_empty.evaluate_legacy_link(leg_culv, s_culv)
        self.assertIsNone(diff_mod.classify_legacy_diff(leg_culv, ev_culv, None, 0))


if __name__ == "__main__":
    unittest.main()
