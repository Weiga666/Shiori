#!/usr/bin/env python3
"""
Shiori OSM Master Builder (build_osm_master.py)
===============================================
Builds a complete `ShioriOsmMaster.gpkg` (schema v2, 100% compatible with `shiori_map_builder.exe`) from:
  1. Fresh Taiwan OpenStreetMap PBF (`taiwan-latest.osm.pbf`) via pyosmium
  2. Fresh Overture Maps Foundation Taiwan 3D buildings (`overture_tw_buildings.sqlite`)
  3. Optional spatial + bearing rule migration from an existing `ShioriMaster.gpkg`
     (speed cameras, section corridors, scooter 2-stage left turns, traffic lights,
      speed limits, height limits, fast-lane overrides, mileages, open shoulders,
      highway facilities, wildlife zones, connected signposts/junction views,
      basemap polygons, admin boundaries, doorplates + re-bound link_addresses, POIs, CCTV)
  4. User-editable `custom_overrides.json` permanent Taiwan rule overrides.
"""
import argparse
import collections
import datetime
import json
import math
import os
import re
import sqlite3
import struct
import sys
import time
import osmium


# =============================================================================
# Exact WGS84 -> TWD97 TM2 (EPSG:3826, GRS80, lon0=121E) matching GeoProjection.cpp
# =============================================================================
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


def wkb_point(lon: float, lat: float) -> bytes:
    return struct.pack("<BIdd", 1, 1, lon, lat)


def wkb_linestring(coords: list[tuple[float, float]]) -> bytes:
    n = len(coords)
    buf = bytearray(9 + 16 * n)
    struct.pack_into("<BII", buf, 0, 1, 2, n)
    off = 9
    for lon, lat in coords:
        struct.pack_into("<dd", buf, off, lon, lat)
        off += 16
    return bytes(buf)


def skip_gpkg_hdr(blob: bytes) -> int:
    if len(blob) >= 8 and blob[0] == 71 and blob[1] == 80:  # 'G', 'P'
        env = (blob[3] >> 1) & 7
        hdr = 8 + (32 if env == 1 else (48 if env in (2, 3) else (64 if env == 4 else 0)))
        return hdr if hdr <= len(blob) else len(blob)
    return 0


def decode_point(blob: bytes) -> tuple[float, float] | None:
    if not blob:
        return None
    pos = skip_gpkg_hdr(blob)
    if pos + 21 > len(blob):
        return None
    wtype = struct.unpack_from("<I", blob, pos + 1)[0]
    if wtype != 1:
        return None
    return struct.unpack_from("<dd", blob, pos + 5)


def decode_linestring(blob: bytes) -> list[tuple[float, float]]:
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


def bearing_deg(x1: float, y1: float, x2: float, y2: float) -> float:
    deg = math.degrees(math.atan2(x2 - x1, y2 - y1))
    return deg + 360.0 if deg < 0.0 else deg


def angle_diff_deg(a: float, b: float) -> float:
    d = abs(a - b) % 360.0
    return 360.0 - d if d > 180.0 else d


def norm_road_name(s: str) -> str:
    if not s:
        return ""
    s = s.replace("臺", "台").replace(" ", "").replace("\t", "").strip()
    return s


# =============================================================================
# OSM Tag Classification for Taiwan Roads
# =============================================================================
DRIVABLE_HIGHWAYS = {
    "motorway", "motorway_link",
    "trunk", "trunk_link",
    "primary", "primary_link",
    "secondary", "secondary_link",
    "tertiary", "tertiary_link",
    "unclassified", "residential", "living_street",
    "service", "track",
}

SKIP_SERVICE_SUBTYPES = {
    "parking_aisle", "driveway", "emergency_access", "drive-through",
}

TW_EXPRESSWAY_REFS = {
    "台61", "台61甲", "台62", "台62甲", "台64", "台65", "台66", "台68",
    "台72", "台74", "台74甲", "台76", "台78", "台82", "台84", "台86", "台88",
    "台2己", "台63", "61", "62", "64", "65", "66", "68", "72", "74", "76", "78", "82", "84", "86", "88",
}

TW_EXPRESSWAY_NAME_HINTS = (
    "快速道路", "快速公路", "高架道路", "環東大道", "市民大道高架",
    "建國高架", "新生高架", "洲美快速", "水源快速", "信義快速",
    "環河快速", "新北環河快速", "台北聯絡線", "中投公路", "西濱快速",
)

ROAD_CLASS_RANK = {
    "freeway": 0, "expressway": 1, "highway": 2, "arterial": 3,
    "major_road": 4, "minor_road": 5, "collector": 6, "local": 7,
    "alley": 8, "lane": 9, "track": 10,
}

DEFAULT_SPEED = {
    "freeway": 100, "expressway": 80, "highway": 60, "arterial": 50,
    "major_road": 50, "minor_road": 40, "collector": 40, "local": 30,
    "alley": 20, "lane": 20, "track": 20,
}

_SPEED_RE = re.compile(r"(\d+)")
_HEIGHT_RE = re.compile(r"(\d+(?:\.\d+)?)")


def parse_maxspeed(val: str | None) -> int:
    if not val:
        return 0
    v = val.strip()
    if v in ("TW:urban", "urban"):
        return 50
    if v in ("TW:rural", "rural"):
        return 60
    if v in ("TW:motorway", "motorway"):
        return 100
    m = _SPEED_RE.search(v)
    if not m:
        return 0
    n = int(m.group(1))
    if "mph" in v.lower():
        n = int(round(n * 1.60934))
    return max(15, min(110, n))


def parse_height(val: str | None) -> float:
    if not val:
        return 0.0
    m = _HEIGHT_RE.search(val)
    if not m:
        return 0.0
    h = float(m.group(1))
    return h if 1.5 <= h <= 10.0 else 0.0


def is_way_drivable(tags) -> bool:
    hw = tags.get("highway")
    if hw not in DRIVABLE_HIGHWAYS:
        return False
    acc = tags.get("access", "")
    mv = tags.get("motor_vehicle", "")
    mc = tags.get("motorcar", "")
    if mv in ("no", "private", "agricultural", "forestry"):
        return False
    if acc in ("no", "private") and mv not in ("yes", "permissive", "destination"):
        return False
    if hw == "service":
        svc = tags.get("service", "")
        if svc in SKIP_SERVICE_SUBTYPES and acc != "yes":
            return False
    if hw == "track":
        if mc == "no" or acc in ("private", "no", "agricultural", "forestry"):
            return False
    return True


def classify_osm_way(tags) -> dict:
    hw = tags.get("highway", "residential")
    name = tags.get("name:zh-Hant") or tags.get("name:zh") or tags.get("name") or ""
    ref = (tags.get("ref") or "").replace("臺", "台").strip()
    if len(ref) > 32:
        ref = ref[:32]
    name_norm = norm_road_name(name)

    is_ramp = 1 if hw.endswith("_link") else 0
    base_hw = hw[:-5] if is_ramp else hw

    # Determine road_class
    if base_hw == "motorway":
        road_class = "freeway"
    elif base_hw == "trunk":
        ref_tokens = {r.strip() for r in re.split(r"[;,\s/]+", ref) if r.strip()}
        is_side = ("側車道" in name_norm or "平面" in name_norm or "慢車道" in name_norm)
        is_exp = (
            not is_side
            and (
                bool(ref_tokens & TW_EXPRESSWAY_REFS)
                or tags.get("expressway") == "yes"
                or tags.get("motorroad") == "yes"
                or any(h in name_norm for h in TW_EXPRESSWAY_NAME_HINTS)
            )
        )
        road_class = "expressway" if is_exp else "highway"
    elif base_hw == "primary":
        # Some urban viaducts (e.g. 建國高架 / 新生高架) may be tagged primary + expressway=yes/motorroad=yes
        is_side = ("側車道" in name_norm or "平面" in name_norm or "慢車道" in name_norm)
        if not is_side and (tags.get("expressway") == "yes" or any(h in name_norm for h in ("高架道路", "市民大道高架", "建國高架", "新生高架", "環東大道", "水源快速", "洲美快速", "信義快速"))):
            road_class = "expressway"
        else:
            road_class = "arterial"
    elif base_hw == "secondary":
        road_class = "major_road"
    elif base_hw == "tertiary":
        road_class = "minor_road"
    elif base_hw == "unclassified":
        road_class = "collector"
    elif base_hw == "residential":
        road_class = "local"
    elif base_hw == "living_street":
        road_class = "alley"
    elif base_hw == "service":
        road_class = "lane"
    else:
        road_class = "track"

    # Populate missing name from ref on numbered highways/freeways
    if not name and ref:
        if road_class == "freeway" and ref.isdigit():
            name = f"國道{ref}號"
        elif road_class == "expressway" and ref.isdigit():
            name = f"台{ref}線"
        else:
            name = ref

    # Oneway
    ow_tag = tags.get("oneway", "")
    junc = tags.get("junction", "")
    if ow_tag in ("yes", "1", "true"):
        oneway = "forward"
    elif ow_tag in ("-1", "reverse"):
        oneway = "backward"
    elif ow_tag in ("no", "0", "false"):
        oneway = "both"
    elif junc in ("roundabout", "circular") or base_hw == "motorway":
        oneway = "forward"
    else:
        oneway = "both"

    # Bridge / Tunnel / Elevation / Road Form
    tunnel_tag = tags.get("tunnel", "")
    bridge_tag = tags.get("bridge", "")
    layer_val = 0
    try:
        layer_val = int(tags.get("layer", "0"))
    except ValueError:
        layer_val = 0

    is_tunnel = 1 if tunnel_tag in ("yes", "building_passage", "avalanche_protector") else 0
    is_elevated = 1 if (
        bridge_tag in ("yes", "viaduct", "cantilever", "movable", "trestle")
        or (layer_val >= 1 and road_class in ("freeway", "expressway") and not is_tunnel)
    ) else 0

    if junc in ("roundabout", "circular"):
        road_form = "roundabout"
    elif is_tunnel:
        road_form = "underpass" if "地下道" in name_norm else "tunnel"
    elif is_ramp:
        road_form = "freeway_ramp" if road_class == "freeway" else "interchange_ramp"
    elif is_elevated:
        if road_class == "freeway":
            road_form = "freeway_viaduct"
        elif road_class == "expressway":
            road_form = "expressway_viaduct"
        elif "高架" in name_norm or bridge_tag == "viaduct":
            road_form = "arterial_viaduct"
        elif "陸橋" in name_norm:
            road_form = "overpass"
        else:
            road_form = "bridge"
    elif "服務區" in name_norm or "休息站" in name_norm:
        road_form = "service_area"
    elif "慢車道" in name_norm or "機慢車" in name_norm:
        road_form = "slow_lane"
    elif "快車道" in name_norm:
        road_form = "fast_lane"
    elif "側車道" in name_norm:
        road_form = "frontage_road"
    else:
        road_form = "normal"

    # Taiwan 3-vehicle access rules
    mc_tag = tags.get("motorcar", "")
    moto_tag = tags.get("motorcycle", "")
    moped_tag = tags.get("moped", "")
    motorroad = tags.get("motorroad", "")

    allow_car = 0 if mc_tag in ("no", "private") else 1

    if road_class == "freeway":
        # Taiwan National Freeways: Car only (except Freeway 3A 國3甲 allows red-plate BigBike >=550cc)
        allow_bigbike = 1 if ("3甲" in ref or "3甲" in name_norm or "三號甲" in name_norm) else 0
        allow_scooter = 0
    elif road_class == "expressway":
        # Taiwan Provincial Expressways (台61-88) & Urban Viaducts: Car + BigBike, no white-plate Scooter
        allow_bigbike = 0 if tags.get("motorcycle:heavy") == "no" else 1
        allow_scooter = 1 if moped_tag == "yes" else 0
    else:
        allow_bigbike = 0 if (moto_tag in ("no", "private") and tags.get("motorcycle:heavy") != "yes" and mc_tag == "no") else 1
        if (
            moped_tag in ("no", "private")
            or moto_tag in ("no", "private")
            or motorroad == "yes"
            or "快車道" in name_norm
            or "汽車專用" in name_norm
        ):
            allow_scooter = 0
            if road_form == "normal" and not is_elevated and not is_ramp:
                road_form = "fast_lane"
        else:
            allow_scooter = 1

    # Speed limits
    base_spd = parse_maxspeed(tags.get("maxspeed"))
    spd_fwd = parse_maxspeed(tags.get("maxspeed:forward")) or base_spd
    spd_bwd = parse_maxspeed(tags.get("maxspeed:backward")) or base_spd
    osm_has_speed = (spd_fwd > 0 or spd_bwd > 0)
    def_spd = 45 if is_ramp else DEFAULT_SPEED.get(road_class, 40)
    if spd_fwd == 0:
        spd_fwd = def_spd
    if spd_bwd == 0:
        spd_bwd = def_spd

    # Width level from lanes
    lanes = 0
    try:
        lanes = int(tags.get("lanes", "0").split(";")[0])
    except ValueError:
        lanes = 0
    if lanes <= 0:
        width_level = 3 if road_class in ("freeway", "expressway", "arterial") else (2 if road_class in ("major_road", "minor_road", "highway") else 1)
    elif lanes >= 4:
        width_level = 4
    elif lanes >= 2:
        width_level = 3
    else:
        width_level = 1

    height_limit_m = parse_height(tags.get("maxheight"))
    freeway_connected = 1 if road_class == "freeway" else 0

    return {
        "name": name,
        "name_norm": name_norm,
        "route_ref": ref,
        "road_class": road_class,
        "road_form": road_form,
        "oneway": oneway,
        "speed_fwd_kmh": spd_fwd,
        "speed_bwd_kmh": spd_bwd,
        "osm_has_speed": osm_has_speed,
        "allow_car": allow_car,
        "allow_bigbike": allow_bigbike,
        "allow_scooter": allow_scooter,
        "is_elevated": is_elevated,
        "is_tunnel": is_tunnel,
        "is_ramp": is_ramp,
        "freeway_connected": freeway_connected,
        "width_level": width_level,
        "height_limit_m": height_limit_m,
        "turn_lanes": tags.get("turn:lanes", ""),
        "turn_lanes_fwd": tags.get("turn:lanes:forward", ""),
        "turn_lanes_bwd": tags.get("turn:lanes:backward", ""),
        "dest": tags.get("destination:zh-Hant") or tags.get("destination:zh") or tags.get("destination") or "",
        "dest_ref": tags.get("destination:ref") or "",
        "junction_ref": tags.get("junction:ref") or "",
    }


# =============================================================================
# Pass 1A & 1B: C++-filtered pyosmium Taiwan Road Graph Extraction (25x faster!)
# =============================================================================
def run_pass_1a(pbf_path: str) -> tuple[set[int], set[int], list[dict], int]:
    t0 = time.time()
    # 1. C++-filtered traffic_signals nodes (~4s for full Taiwan)
    signal_nodes: set[int] = set()
    for obj in (
        osmium.FileProcessor(pbf_path)
        .with_filter(osmium.filter.EntityFilter(osmium.osm.NODE))
        .with_filter(osmium.filter.TagFilter(("highway", "traffic_signals")))
    ):
        signal_nodes.add(obj.id)

    # 2. C++-filtered highway ways & restriction relations
    node_counts = collections.Counter()
    restrictions: list[dict] = []
    drivable_way_count = 0
    for obj in (
        osmium.FileProcessor(pbf_path)
        .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY | osmium.osm.RELATION))
        .with_filter(osmium.filter.KeyFilter("highway", "type"))
    ):
        if obj.is_way():
            if len(obj.nodes) < 2 or not is_way_drivable(obj.tags):
                continue
            drivable_way_count += 1
            n_len = len(obj.nodes)
            for i, nr in enumerate(obj.nodes):
                ref = nr.ref
                node_counts[ref] += 2 if (i == 0 or i == n_len - 1) else 1
        elif obj.is_relation():
            if obj.tags.get("type") != "restriction":
                continue
            restr = obj.tags.get("restriction") or obj.tags.get("restriction:motorcar") or obj.tags.get("restriction:motorcycle") or ""
            if not restr:
                continue
            from_ways, to_ways, via_nodes, via_ways = [], [], [], []
            for m in obj.members:
                if m.role == "from" and m.type == "w":
                    from_ways.append(m.ref)
                elif m.role == "to" and m.type == "w":
                    to_ways.append(m.ref)
                elif m.role == "via" and m.type == "n":
                    via_nodes.append(m.ref)
                elif m.role == "via" and m.type == "w":
                    via_ways.append(m.ref)
            if not from_ways or not to_ways or (not via_nodes and not via_ways):
                continue
            exc = (obj.tags.get("except") or "").lower()
            only_car = "restriction:motorcar" in obj.tags and "restriction" not in obj.tags
            only_moto = "restriction:motorcycle" in obj.tags and "restriction" not in obj.tags
            restrictions.append({
                "restriction": restr,
                "from_ways": from_ways,
                "to_ways": to_ways,
                "via_nodes": via_nodes,
                "via_ways": via_ways,
                "applies_car": 0 if (only_moto or "motorcar" in exc) else 1,
                "applies_bigbike": 0 if (only_car or "motorcycle" in exc) else 1,
                "applies_scooter": 0 if (only_car or "motorcycle" in exc or "moped" in exc) else 1,
            })

    split_nodes = {nid for nid, cnt in node_counts.items() if cnt >= 2}
    print(
        f"[Pass 1A] Done in {time.time()-t0:.1f}s: drivable_ways={drivable_way_count:,}, "
        f"split_nodes={len(split_nodes):,}, osm_signals={len(signal_nodes):,}, "
        f"osm_restrictions={len(restrictions):,}",
        flush=True,
    )
    return split_nodes, signal_nodes, restrictions, drivable_way_count


class Pass1BBuilder:
    def __init__(self, split_nodes: set[int], signal_nodes: set[int]):
        self.split_nodes = split_nodes
        self.signal_nodes = signal_nodes
        self.osm_nid_to_id: dict[int, int] = {}
        self.nodes: list[tuple[int, int, float, float]] = []  # (x97, y97, lon, lat)
        self.links: list[dict] = []
        self.way_to_links: dict[int, list[tuple[int, int, int]]] = {}  # osm_way_id -> [(link_id, u_id, v_id)]
        self.max_seg_len_m = 2500.0

    def _intern_node(self, osm_nid: int, lon: float, lat: float) -> int:
        nid = self.osm_nid_to_id.get(osm_nid)
        if nid is not None:
            return nid
        x97, y97 = wgs84_to_twd97(lon, lat)
        nid = len(self.nodes)
        self.nodes.append((int(round(x97)), int(round(y97)), lon, lat))
        if osm_nid > 0:
            self.osm_nid_to_id[osm_nid] = nid
        return nid

    def _emit_segment(self, way_id: int, seg_pts: list[tuple[int, float, float]], meta: dict):
        if len(seg_pts) < 2:
            return
        pts97_all = [wgs84_to_twd97(lon, lat) for _, lon, lat in seg_pts]
        # Iteratively split ultra-long segments (>2.5km) so every link fits cleanly in the 500m spatial grid
        chunks: list[tuple[int, int]] = []
        start_i = 0
        acc = 0.0
        n = len(seg_pts)
        for i in range(1, n):
            acc += math.hypot(pts97_all[i][0] - pts97_all[i - 1][0], pts97_all[i][1] - pts97_all[i - 1][1])
            if acc >= self.max_seg_len_m and i < n - 1:
                chunks.append((start_i, i + 1))
                start_i = i
                acc = 0.0
        chunks.append((start_i, n))

        for s_idx, e_idx in chunks:
            sub_pts = seg_pts[s_idx:e_idx]
            sub_97 = pts97_all[s_idx:e_idx]
            if len(sub_pts) < 2:
                continue
            total_len = 0.0
            for i in range(len(sub_97) - 1):
                total_len += math.hypot(sub_97[i + 1][0] - sub_97[i][0], sub_97[i + 1][1] - sub_97[i][1])

            u_osm, u_lon, u_lat = sub_pts[0]
            v_osm, v_lon, v_lat = sub_pts[-1]
            u_id = self._intern_node(u_osm, u_lon, u_lat)
            v_id = self._intern_node(v_osm, v_lon, v_lat)
            if u_id == v_id and len(sub_pts) < 3:
                continue

            sig_fwd = 1 if v_osm in self.signal_nodes else 0
            sig_bwd = 1 if u_osm in self.signal_nodes else 0
            if meta["oneway"] == "forward":
                sig_bwd = 0
            elif meta["oneway"] == "backward":
                sig_fwd = 0

            lid = len(self.links)
            link = {
                "link_id": lid,
                "from_node": u_id,
                "to_node": v_id,
                "name": meta["name"],
                "name_norm": meta["name_norm"],
                "route_ref": meta["route_ref"],
                "road_class": meta["road_class"],
                "road_form": meta["road_form"],
                "oneway": meta["oneway"],
                "length_m": max(1, min(65535, int(round(total_len)))),
                "speed_fwd_kmh": meta["speed_fwd_kmh"],
                "speed_bwd_kmh": meta["speed_bwd_kmh"],
                "osm_has_speed": meta["osm_has_speed"],
                "allow_car": meta["allow_car"],
                "allow_bigbike": meta["allow_bigbike"],
                "allow_scooter": meta["allow_scooter"],
                "is_elevated": meta["is_elevated"],
                "is_tunnel": meta["is_tunnel"],
                "is_ramp": meta["is_ramp"],
                "signal_fwd": sig_fwd,
                "signal_bwd": sig_bwd,
                "freeway_connected": meta["freeway_connected"],
                "width_level": meta["width_level"],
                "height_limit_m": meta["height_limit_m"],
                "weight_limit_t": 0.0,
                "traffic_tracked_fwd": 0,
                "traffic_tracked_bwd": 0,
                "traffic_region_tier": 0,
                "traffic_profile_slot": 0,
                "coords": [(lon, lat) for _, lon, lat in sub_pts],
                "pts97": sub_97,
                "turn_lanes": meta["turn_lanes"],
                "turn_lanes_fwd": meta["turn_lanes_fwd"],
                "turn_lanes_bwd": meta["turn_lanes_bwd"],
                "dest": meta["dest"],
                "dest_ref": meta["dest_ref"],
                "junction_ref": meta["junction_ref"],
            }
            self.links.append(link)
            self.way_to_links.setdefault(way_id, []).append((lid, u_id, v_id))

    def way(self, w):
        if len(w.nodes) < 2 or not is_way_drivable(w.tags):
            return
        pts: list[tuple[int, float, float]] = []
        for nr in w.nodes:
            if not nr.location.valid():
                continue
            lon = nr.location.lon
            lat = nr.location.lat
            # Taiwan + offshore islands bounds check
            if not (117.5 <= lon <= 123.0 and 21.5 <= lat <= 26.8):
                return
            pts.append((nr.ref, lon, lat))
        if len(pts) < 2:
            return

        meta = classify_osm_way(w.tags)
        seg = [pts[0]]
        for i in range(1, len(pts)):
            seg.append(pts[i])
            osm_nid = pts[i][0]
            if i == len(pts) - 1 or osm_nid in self.split_nodes:
                self._emit_segment(w.id, seg, meta)
                seg = [pts[i]]


# =============================================================================
# Fast Spatial Index over OSM Links (100m TWD97 Grid)
# =============================================================================
class OsmSpatialIndex:
    def __init__(self, links: list[dict], cell_m: float = 100.0):
        self.links = links
        self.cell_m = cell_m
        self.grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
        # Precompute bounding boxes & fast endpoint arrays
        self.end_grid: dict[tuple[int, int], list[tuple[int, bool, float, float, float]]] = collections.defaultdict(list)
        inv = 1.0 / cell_m
        for l in links:
            lid = l["link_id"]
            pts = l["pts97"]
            xs = [p[0] for p in pts]
            ys = [p[1] for p in pts]
            gx0 = int(math.floor(min(xs) * inv))
            gx1 = int(math.floor(max(xs) * inv))
            gy0 = int(math.floor(min(ys) * inv))
            gy1 = int(math.floor(max(ys) * inv))
            if gx1 - gx0 <= 40 and gy1 - gy0 <= 40:
                for gx in range(gx0, gx1 + 1):
                    for gy in range(gy0, gy1 + 1):
                        self.grid[(gx, gy)].append(lid)

            # Index approach endpoints for fast traffic-signal & 2-stage left turn matching
            ow = l["oneway"]
            if ow in ("both", "forward"):
                p1, p2 = pts[-2], pts[-1]
                brg = bearing_deg(p1[0], p1[1], p2[0], p2[1])
                self.end_grid[(int(math.floor(p2[0] * inv)), int(math.floor(p2[1] * inv)))].append(
                    (lid, True, p2[0], p2[1], brg)
                )
            if ow in ("both", "backward"):
                p1, p2 = pts[1], pts[0]
                brg = bearing_deg(p1[0], p1[1], p2[0], p2[1])
                self.end_grid[(int(math.floor(p2[0] * inv)), int(math.floor(p2[1] * inv)))].append(
                    (lid, False, p2[0], p2[1], brg)
                )

    def _project_point_to_link(self, x: float, y: float, pts: list[tuple[float, float]]) -> tuple[float, float, float]:
        """Returns (dist_m, offset_from_u_m, fwd_bearing_deg)."""
        best_d2 = 1e18
        best_off = 0.0
        best_brg = 0.0
        acc = 0.0
        for i in range(len(pts) - 1):
            x0, y0 = pts[i]
            x1, y1 = pts[i + 1]
            dx = x1 - x0
            dy = y1 - y0
            seg_len2 = dx * dx + dy * dy
            if seg_len2 < 1e-6:
                continue
            seg_len = math.sqrt(seg_len2)
            t = ((x - x0) * dx + (y - y0) * dy) / seg_len2
            if t < 0.0:
                t = 0.0
            elif t > 1.0:
                t = 1.0
            px = x0 + t * dx
            py = y0 + t * dy
            d2 = (x - px) ** 2 + (y - py) ** 2
            if d2 < best_d2:
                best_d2 = d2
                best_off = acc + t * seg_len
                best_brg = bearing_deg(x0, y0, x1, y1)
            acc += seg_len
        return math.sqrt(best_d2), best_off, best_brg

    def match_link(
        self,
        x: float,
        y: float,
        heading: float | None = None,
        max_dist_m: float = 35.0,
        max_angle_deg: float = 38.0,
        allowed_classes: set[str] | None = None,
        require_scooter: bool | None = None,
        prefer_name: str = "",
    ) -> tuple[int, str, float, float] | None:
        """Returns (link_id, 'forward'|'backward', offset_m, dist_m) or None."""
        inv = 1.0 / self.cell_m
        gx = int(math.floor(x * inv))
        gy = int(math.floor(y * inv))
        rad = 1 if max_dist_m <= self.cell_m else 2
        seen = set()
        best = None
        best_score = 1e18
        pref_norm = norm_road_name(prefer_name) if prefer_name else ""

        for dx in range(-rad, rad + 1):
            for dy in range(-rad, rad + 1):
                cands = self.grid.get((gx + dx, gy + dy))
                if not cands:
                    continue
                for lid in cands:
                    if lid in seen:
                        continue
                    seen.add(lid)
                    l = self.links[lid]
                    if allowed_classes is not None and l["road_class"] not in allowed_classes:
                        continue
                    if require_scooter is not None and bool(l["allow_scooter"]) != require_scooter:
                        continue
                    dist, off_fwd, brg_fwd = self._project_point_to_link(x, y, l["pts97"])
                    if dist > max_dist_m:
                        continue
                    ow = l["oneway"]
                    dirs = []
                    if ow in ("both", "forward"):
                        dirs.append(("forward", off_fwd, brg_fwd))
                    if ow in ("both", "backward"):
                        brg_bwd = (brg_fwd + 180.0) % 360.0
                        dirs.append(("backward", max(0.0, l["length_m"] - off_fwd), brg_bwd))
                    name_bonus = 12.0 if (pref_norm and l["name_norm"] and (pref_norm in l["name_norm"] or l["name_norm"] in pref_norm)) else 0.0
                    for d_str, off_m, brg in dirs:
                        adiff = 0.0
                        if heading is not None:
                            adiff = angle_diff_deg(heading, brg)
                            if adiff > max_angle_deg:
                                continue
                        score = dist + 0.45 * adiff - name_bonus
                        if score < best_score:
                            best_score = score
                            best = (lid, d_str, off_m, dist)
        return best

    def match_approach_endpoint(
        self,
        x: float,
        y: float,
        heading: float,
        max_dist_m: float = 30.0,
        max_angle_deg: float = 38.0,
        require_scooter: bool | None = None,
    ) -> tuple[int, str] | None:
        inv = 1.0 / self.cell_m
        gx = int(math.floor(x * inv))
        gy = int(math.floor(y * inv))
        best = None
        best_score = 1e18
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for lid, is_fwd, ex, ey, brg in self.end_grid.get((gx + dx, gy + dy), ()):
                    l = self.links[lid]
                    if require_scooter is not None and bool(l["allow_scooter"]) != require_scooter:
                        continue
                    dist = math.hypot(x - ex, y - ey)
                    if dist > max_dist_m:
                        continue
                    adiff = angle_diff_deg(heading, brg)
                    if adiff > max_angle_deg:
                        continue
                    score = dist + 0.5 * adiff
                    if score < best_score:
                        best_score = score
                        best = (lid, "forward" if is_fwd else "backward")
        return best

    def has_parallel_scooter_road(self, lid: int, x: float, y: float, brg: float, radius_m: float = 65.0) -> bool:
        inv = 1.0 / self.cell_m
        gx = int(math.floor(x * inv))
        gy = int(math.floor(y * inv))
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for cand in self.grid.get((gx + dx, gy + dy), ()):
                    if cand == lid:
                        continue
                    cl = self.links[cand]
                    if not cl["allow_scooter"]:
                        continue
                    dist, _, cbrg = self._project_point_to_link(x, y, cl["pts97"])
                    if dist <= radius_m:
                        if angle_diff_deg(brg, cbrg) <= 35.0 or (cl["oneway"] == "both" and angle_diff_deg(brg, (cbrg + 180.0) % 360.0) <= 35.0):
                            return True
        return False


# =============================================================================
# Build Graph Adjacency + OSM Turn Restrictions, Lanes & Signposts
# =============================================================================
def build_directed_adj(links: list[dict]) -> dict[int, list[tuple[int, bool, int, float]]]:
    """node_id -> [(link_id, is_fwd, to_node, start_bearing_deg)]"""
    adj: dict[int, list[tuple[int, bool, int, float]]] = collections.defaultdict(list)
    for l in links:
        lid = l["link_id"]
        u, v = l["from_node"], l["to_node"]
        pts = l["pts97"]
        ow = l["oneway"]
        if ow in ("both", "forward"):
            adj[u].append((lid, True, v, bearing_deg(pts[0][0], pts[0][1], pts[1][0], pts[1][1])))
        if ow in ("both", "backward"):
            adj[v].append((lid, False, u, bearing_deg(pts[-1][0], pts[-1][1], pts[-2][0], pts[-2][1])))
    return adj


def resolve_osm_turn_restrictions(
    raw_restrictions: list[dict],
    way_to_links: dict[int, list[tuple[int, int, int]]],
    osm_nid_to_id: dict[int, int],
    links: list[dict],
    adj: dict[int, list[tuple[int, bool, int, float]]],
) -> list[tuple]:
    out_rows = []
    seen_keys = set()

    def find_link_ending_at(way_id: int, node_id: int) -> tuple[int, bool] | None:
        for lid, u, v in way_to_links.get(way_id, ()):
            ow = links[lid]["oneway"]
            if v == node_id and ow in ("both", "forward"):
                return (lid, True)
            if u == node_id and ow in ("both", "backward"):
                return (lid, False)
        return None

    def find_link_starting_at(way_id: int, node_id: int) -> tuple[int, bool] | None:
        for lid, u, v in way_to_links.get(way_id, ()):
            ow = links[lid]["oneway"]
            if u == node_id and ow in ("both", "forward"):
                return (lid, True)
            if v == node_id and ow in ("both", "backward"):
                return (lid, False)
        return None

    for r in raw_restrictions:
        rtype = r["restriction"]
        is_no = rtype.startswith("no_")
        is_only = rtype.startswith("only_")
        if not (is_no or is_only):
            continue
        if not r["via_nodes"]:
            continue
        via_id = osm_nid_to_id.get(r["via_nodes"][0])
        if via_id is None:
            continue
        from_match = None
        for fw in r["from_ways"]:
            from_match = find_link_ending_at(fw, via_id)
            if from_match:
                break
        if not from_match:
            continue
        to_matches = []
        for tw in r["to_ways"]:
            tm = find_link_starting_at(tw, via_id)
            if tm:
                to_matches.append(tm)
        if not to_matches:
            continue

        flid, ffwd = from_match
        f_tok = f"{'+' if ffwd else '-'}{flid}"

        if is_no:
            for tlid, tfwd in to_matches:
                t_tok = f"{'+' if tfwd else '-'}{tlid}"
                path = f"{f_tok},{t_tok}"
                key = (path, r["applies_car"], r["applies_bigbike"], r["applies_scooter"])
                if key not in seen_keys:
                    seen_keys.add(key)
                    out_rows.append(("no_turn", path, r["applies_car"], r["applies_bigbike"], r["applies_scooter"], "all", "", "osm"))
        elif is_only:
            allowed_to = {(tlid, tfwd) for tlid, tfwd in to_matches}
            for olid, ofwd, _, _ in adj.get(via_id, ()):
                if (olid, ofwd) in allowed_to or olid == flid:
                    continue
                t_tok = f"{'+' if ofwd else '-'}{olid}"
                path = f"{f_tok},{t_tok}"
                key = (path, r["applies_car"], r["applies_bigbike"], r["applies_scooter"])
                if key not in seen_keys:
                    seen_keys.add(key)
                    out_rows.append(("no_turn", path, r["applies_car"], r["applies_bigbike"], r["applies_scooter"], "all", "", "osm"))
    return out_rows


def _osm_lane_token_to_arrows(tok: str) -> str:
    parts = [p.strip().lower() for p in tok.split(";") if p.strip()]
    chars = []
    for p in parts:
        if p in ("left", "slight_left", "sharp_left", "merge_to_left"):
            if "L" not in chars:
                chars.append("L")
        elif p in ("through", "none", ""):
            if "S" not in chars:
                chars.append("S")
        elif p in ("right", "slight_right", "sharp_right", "merge_to_right"):
            if "R" not in chars:
                chars.append("R")
        elif p in ("reverse", "uturn"):
            if "U" not in chars:
                chars.append("U")
    return "".join(chars) if chars else "S"


def build_osm_lanes_and_signposts(
    links: list[dict],
    adj: dict[int, list[tuple[int, bool, int, float]]],
) -> tuple[list[tuple], list[tuple]]:
    lane_rows = []
    signpost_rows = []
    for l in links:
        lid = l["link_id"]
        ow = l["oneway"]
        pts = l["pts97"]

        # 1. Lane connections from OSM turn:lanes
        tl_str = l["turn_lanes_fwd"] or (l["turn_lanes"] if ow in ("forward", "both") else "")
        if tl_str and ow in ("forward", "both"):
            raw_lanes = [x.strip() for x in tl_str.split("|")]
            if 1 <= len(raw_lanes) <= 8:
                arrows = [_osm_lane_token_to_arrows(t) for t in raw_lanes]
                end_node = l["to_node"]
                in_brg = bearing_deg(pts[-2][0], pts[-2][1], pts[-1][0], pts[-1][1])
                outs = [o for o in adj.get(end_node, ()) if o[0] != lid]
                if outs:
                    # Group outgoing links by turn direction relative to in_brg
                    by_dir = {"L": [], "S": [], "R": [], "U": []}
                    for olid, _, _, obrg in outs:
                        delta = (obrg - in_brg + 540.0) % 360.0 - 180.0
                        if abs(delta) <= 35.0:
                            by_dir["S"].append(olid)
                        elif -145.0 <= delta < -35.0:
                            by_dir["L"].append(olid)
                        elif 35.0 < delta <= 145.0:
                            by_dir["R"].append(olid)
                        else:
                            by_dir["U"].append(olid)
                    arrows_str = "|".join(arrows)
                    all_tgts = sorted({o[0] for o in outs})
                    # Emit one clean grouped entry per target direction for Shiori lane guidance
                    emitted_dir = False
                    for dir_code in ("L", "S", "R"):
                        tgts = by_dir[dir_code]
                        if not tgts:
                            continue
                        matching_idx = [i for i, a in enumerate(arrows) if dir_code in a]
                        if not matching_idx:
                            continue
                        first_lane = matching_idx[0] + 1
                        lane_cnt = matching_idx[-1] - matching_idx[0] + 1
                        sub_arrows = "|".join(arrows[matching_idx[0] : matching_idx[-1] + 1])
                        lane_rows.append((lid, first_lane, lane_cnt, sub_arrows, ",".join(str(x) for x in tgts), "osm"))
                        emitted_dir = True
                    if not emitted_dir:
                        lane_rows.append((lid, 1, len(arrows), arrows_str, ",".join(str(x) for x in all_tgts), "osm"))

        # 2. Signposts from OSM destination / destination:ref on ramps & highway exits
        dest = l["dest"]
        if dest and (l["is_ramp"] or l["road_class"] in ("freeway", "expressway")):
            dest_clean = dest.replace(";", " ").strip()
            exit_lbl = l["junction_ref"] or ""
            # Find predecessor link feeding into this ramp
            start_node = l["from_node"] if ow != "backward" else l["to_node"]
            # Look for incoming links (using reverse lookup via adj of neighbors is heavy, so check direct outgoing from ramp's opposite end or emit ramp->next)
            end_node = l["to_node"] if ow != "backward" else l["from_node"]
            outs = [o for o in adj.get(end_node, ()) if o[0] != lid]
            if outs:
                f_tok = f"{'+' if ow != 'backward' else '-'}{lid}"
                olid, ofwd, _, _ = outs[0]
                t_tok = f"{'+' if ofwd else '-'}{olid}"
                style = "freeway_green" if l["road_class"] == "freeway" else ("expressway_blue" if l["road_class"] == "expressway" else "arterial_blue")
                signpost_rows.append((f"{f_tok},{t_tok}", exit_lbl, dest_clean, style, 0, "osm"))

    return lane_rows, signpost_rows


# =============================================================================
# Shortest-path BFS (1..4 hops) for migrating multi-link paths (signposts, JVs)
# =============================================================================
def find_short_directed_path(
    start_lid: int,
    start_fwd: bool,
    end_lid: int,
    end_fwd: bool,
    links: list[dict],
    adj: dict[int, list[tuple[int, bool, int, float]]],
    max_hops: int = 4,
) -> list[tuple[int, bool]] | None:
    if start_lid == end_lid:
        return None
    s_end_node = links[start_lid]["to_node"] if start_fwd else links[start_lid]["from_node"]
    q = collections.deque([([(start_lid, start_fwd)], s_end_node)])
    visited = {(start_lid, start_fwd)}
    while q:
        path, cur_node = q.popleft()
        if len(path) >= max_hops + 1:
            continue
        for olid, ofwd, nxt_node, _ in adj.get(cur_node, ()):
            if olid == end_lid and ofwd == end_fwd:
                return path + [(olid, ofwd)]
            if (olid, ofwd) in visited:
                continue
            visited.add((olid, ofwd))
            if len(path) + 1 <= max_hops:
                q.append((path + [(olid, ofwd)], nxt_node))
    return None


# =============================================================================
# Pass 2: Spatial + Bearing Migration from Legacy ShioriMaster.gpkg
# =============================================================================
def migrate_from_legacy(
    legacy_path: str,
    links: list[dict],
    adj: dict[int, list[tuple[int, bool, int, float]]],
    sidx: OsmSpatialIndex,
    osm_signposts: list[tuple],
    osm_lanes: list[tuple],
    osm_turn_restrictions: list[tuple],
) -> dict:
    t0 = time.time()
    print(f"[Migrate] Opening legacy master (read-only): {legacy_path}", flush=True)
    lcon = sqlite3.connect(f"file:{legacy_path}?mode=ro", uri=True)
    lcur = lcon.cursor()

    stats = collections.Counter()
    MAJOR_CLASSES = {"freeway", "expressway", "highway", "arterial", "major_road", "minor_road", "collector"}

    # Cache legacy road_links geometry endpoints & midpoints ONLY for referenced/attributed links
    needed_lids: set[int] = set()
    for sql in (
        "SELECT DISTINCT link_id FROM scooter_two_stage_turns",
        "SELECT DISTINCT link_id FROM road_mileage_markers",
        "SELECT DISTINCT link_id FROM highway_facilities",
        "SELECT DISTINCT link_id FROM wildlife_zones",
        "SELECT DISTINCT link_id FROM traffic_time_overrides",
    ):
        for (lid,) in lcur.execute(sql):
            needed_lids.add(lid)

    for (lp,) in lcur.execute("SELECT link_path FROM open_shoulders"):
        for tok in lp.split(","):
            tok = tok.strip().lstrip("+-")
            if tok.isdigit():
                needed_lids.add(int(tok))

    for (lp,) in lcur.execute("SELECT link_path FROM signposts"):
        toks = [t.strip() for t in lp.split(",") if t.strip()]
        if len(toks) >= 2:
            for t in (toks[0], toks[-1]):
                s = t.lstrip("+-")
                if s.isdigit():
                    needed_lids.add(int(s))

    for (lids_csv,) in lcur.execute("SELECT link_ids FROM junction_views"):
        toks = [t.strip() for t in lids_csv.split(",") if t.strip()]
        if len(toks) >= 2:
            for t in (toks[0], toks[-1]):
                if t.isdigit():
                    needed_lids.add(int(t))

    print(f"[Migrate] Scanning legacy road_links (needed detailed cache={len(needed_lids):,})...", flush=True)
    legacy_cache: dict[int, tuple[list[tuple[float, float]], str, str, int]] = {}
    leg_to_osm: dict[int, tuple[int, bool]] = {}
    leg_geom_mini: dict[int, tuple[float, float, float, float, float, float]] = {}

    sig_added = 0
    spd_migrated = 0
    hgt_migrated = 0
    fastlane_migrated = 0
    traffic_migrated = 0

    for (
        lid, name, rclass, rform, ow, spd_f, spd_b, allow_sc, sig_f, sig_b, hlim,
        tt_f, tt_b, t_tier, t_slot, gblob
    ) in lcur.execute(
        "SELECT link_id, name, road_class, road_form, oneway, speed_fwd_kmh, speed_bwd_kmh,"
        " allow_scooter, signal_fwd, signal_bwd, height_limit_m,"
        " traffic_tracked_fwd, traffic_tracked_bwd, traffic_region_tier, traffic_profile_slot, geom FROM road_links"
    ):
        if not gblob:
            continue
        is_major = rclass in MAJOR_CLASSES
        has_traffic = bool(tt_f or tt_b)
        need_full = (
            lid in needed_lids
            or is_major
            or has_traffic
            or sig_f or sig_b
            or (hlim and hlim > 0)
            or (rform == "fast_lane" and allow_sc == 0)
        )
        wgs = decode_linestring(gblob)
        if len(wgs) < 2:
            continue
        if not need_full:
            u_x, u_y = wgs84_to_twd97(wgs[0][0], wgs[0][1])
            v_x, v_y = wgs84_to_twd97(wgs[-1][0], wgs[-1][1])
            p1_x, p1_y = wgs84_to_twd97(wgs[1][0], wgs[1][1])
            pm_x, pm_y = wgs84_to_twd97(wgs[-2][0], wgs[-2][1])
            leg_geom_mini[lid] = (u_x, u_y, v_x, v_y, bearing_deg(u_x, u_y, p1_x, p1_y), bearing_deg(v_x, v_y, pm_x, pm_y))
            continue

        pts97 = [wgs84_to_twd97(lon, lat) for lon, lat in wgs]
        u_x, u_y = pts97[0]
        v_x, v_y = pts97[-1]
        leg_geom_mini[lid] = (
            u_x, u_y, v_x, v_y,
            bearing_deg(u_x, u_y, pts97[1][0], pts97[1][1]),
            bearing_deg(v_x, v_y, pts97[-2][0], pts97[-2][1]),
        )
        if lid in needed_lids:
            legacy_cache[lid] = (pts97, rclass, name or "", ow)

        # 1. Traffic signals (merge onto OSM approach endpoints)
        if sig_f:
            p1, p2 = pts97[-2], pts97[-1]
            m = sidx.match_approach_endpoint(p2[0], p2[1], bearing_deg(p1[0], p1[1], p2[0], p2[1]), max_dist_m=24.0, max_angle_deg=38.0)
            if m:
                olid, odir = m
                if odir == "forward" and not links[olid]["signal_fwd"]:
                    links[olid]["signal_fwd"] = 1
                    sig_added += 1
                elif odir == "backward" and not links[olid]["signal_bwd"]:
                    links[olid]["signal_bwd"] = 1
                    sig_added += 1
        if sig_b:
            p1, p2 = pts97[1], pts97[0]
            m = sidx.match_approach_endpoint(p2[0], p2[1], bearing_deg(p1[0], p1[1], p2[0], p2[1]), max_dist_m=24.0, max_angle_deg=38.0)
            if m:
                olid, odir = m
                if odir == "forward" and not links[olid]["signal_fwd"]:
                    links[olid]["signal_fwd"] = 1
                    sig_added += 1
                elif odir == "backward" and not links[olid]["signal_bwd"]:
                    links[olid]["signal_bwd"] = 1
                    sig_added += 1

        mid_i = max(1, len(pts97) // 2)
        mx = 0.5 * (pts97[mid_i - 1][0] + pts97[mid_i][0])
        my = 0.5 * (pts97[mid_i - 1][1] + pts97[mid_i][1])
        mbrg = bearing_deg(pts97[mid_i - 1][0], pts97[mid_i - 1][1], pts97[mid_i][0], pts97[mid_i][1])

        cls_set = None
        if rclass == "freeway":
            cls_set = {"freeway"}
        elif rclass == "expressway":
            cls_set = {"expressway", "highway", "arterial"}
        elif rclass in ("highway", "arterial", "major_road", "minor_road", "collector"):
            cls_set = {"highway", "arterial", "major_road", "minor_road", "collector", "local"}

        m = sidx.match_link(mx, my, mbrg, max_dist_m=25.0, max_angle_deg=32.0, allowed_classes=cls_set, prefer_name=name or "")
        if not m and (hlim and hlim > 0):
            m = sidx.match_link(mx, my, mbrg, max_dist_m=25.0, max_angle_deg=35.0, prefer_name=name or "")

        if m:
            olid, odir, _, _ = m
            ol = links[olid]
            same_dir = (odir == "forward")
            if is_major:
                leg_to_osm[lid] = (olid, same_dir)

            if hlim and hlim > 0 and ol["height_limit_m"] == 0.0:
                ol["height_limit_m"] = float(hlim)
                hgt_migrated += 1

            if rform == "fast_lane" and allow_sc == 0 and rclass in ("highway", "arterial", "major_road") and ol["allow_scooter"]:
                if ol["oneway"] != "both" and sidx.has_parallel_scooter_road(olid, mx, my, mbrg, radius_m=65.0):
                    ol["allow_scooter"] = 0
                    if ol["road_form"] == "normal":
                        ol["road_form"] = "fast_lane"
                    fastlane_migrated += 1

            if is_major and (spd_f > 0 or spd_b > 0) and not ol["osm_has_speed"]:
                if same_dir and spd_f >= 20:
                    ol["speed_fwd_kmh"] = int(spd_f)
                    if ol["oneway"] == "both" and spd_b >= 20:
                        ol["speed_bwd_kmh"] = int(spd_b)
                    spd_migrated += 1
                elif not same_dir and spd_b >= 20:
                    ol["speed_bwd_kmh"] = int(spd_b)
                    if ol["oneway"] == "both" and spd_f >= 20:
                        ol["speed_fwd_kmh"] = int(spd_f)
                    spd_migrated += 1

            if has_traffic:
                tf = int(tt_f or 0)
                tb = int(tt_b or 0)
                if not same_dir:
                    tf, tb = tb, tf
                if ol["oneway"] == "forward":
                    tb = 0
                elif ol["oneway"] == "backward":
                    tf = 0
                if tf or tb:
                    if not (ol["traffic_tracked_fwd"] or ol["traffic_tracked_bwd"]):
                        traffic_migrated += 1
                    ol["traffic_tracked_fwd"] = max(ol["traffic_tracked_fwd"], tf)
                    ol["traffic_tracked_bwd"] = max(ol["traffic_tracked_bwd"], tb)
                    ol["traffic_region_tier"] = int(t_tier or 0)
                    ol["traffic_profile_slot"] = int(t_slot or 0)

    stats["signals_migrated"] = sig_added
    stats["speeds_migrated"] = spd_migrated
    stats["heights_migrated"] = hgt_migrated
    stats["fastlanes_migrated"] = fastlane_migrated
    stats["traffic_links_migrated"] = traffic_migrated
    stats["major_links_matched"] = len(leg_to_osm)
    print(
        f"[Migrate] Link attributes done ({time.time()-t0:.1f}s): matched_major={len(leg_to_osm):,}, "
        f"signals+{sig_added:,}, speeds={spd_migrated:,}, traffic={traffic_migrated:,}, "
        f"heights={hgt_migrated:,}, fastlanes={fastlane_migrated:,}",
        flush=True,
    )

    # 5. Enforcement cameras (re-bind link_id, direction, offset_m to OSM!)
    cameras_out = []
    cam_rebound = 0
    for row in lcur.execute(
        "SELECT camera_id, camera_type, link_id, direction, offset_m, speed_limit_kmh, section_length_m,"
        " paired_camera_id, heading_deg, road_name, enforcement_tags, enforcement_label, source, updated_at, geom"
        " FROM enforcement_cameras"
    ):
        cid, ctype, old_lid, old_dir, old_off, spd, slen, paired, hdg, rname, tags, label, src, upd, gblob = row
        pt = decode_point(gblob)
        if not pt:
            continue
        x97, y97 = wgs84_to_twd97(pt[0], pt[1])
        h_arg = hdg if (hdg is not None and 0.0 <= hdg <= 360.0) else None
        m = sidx.match_link(x97, y97, h_arg, max_dist_m=45.0, max_angle_deg=45.0, prefer_name=rname or "")
        if not m:
            m = sidx.match_link(x97, y97, None, max_dist_m=80.0, max_angle_deg=180.0, prefer_name=rname or "")
        if m:
            new_lid, new_dir, new_off, _ = m
            cam_rebound += 1
        else:
            new_lid, new_dir, new_off = 0, old_dir or "forward", old_off or 0
        cameras_out.append((
            cid, ctype, new_lid, new_dir, int(round(new_off)), spd, slen, paired,
            hdg, rname or "", tags or "", label or "", src or "migrated", upd or "", gblob
        ))
    stats["cameras_total"] = len(cameras_out)
    stats["cameras_rebound"] = cam_rebound

    # 6. Scooter 2-stage left turns (20,515 legacy rows -> OSM scooter-allowed approach links)
    hook_set: set[tuple[int, str]] = set()
    for (old_lid, old_dir) in lcur.execute("SELECT link_id, direction FROM scooter_two_stage_turns"):
        info = legacy_cache.get(old_lid)
        if not info:
            continue
        pts97 = info[0]
        if old_dir == "backward":
            p1, p2 = pts97[1], pts97[0]
        else:
            p1, p2 = pts97[-2], pts97[-1]
        brg = bearing_deg(p1[0], p1[1], p2[0], p2[1])
        m = sidx.match_approach_endpoint(p2[0], p2[1], brg, max_dist_m=32.0, max_angle_deg=40.0, require_scooter=True)
        if m:
            hook_set.add(m)
    hooks_out = [(lid, d, "migrated") for lid, d in sorted(hook_set)]
    stats["two_stage_turns_migrated"] = len(hooks_out)

    # 7. Road mileage markers
    mileages_out = []
    hwy_classes = {"freeway", "expressway", "highway", "arterial"}
    for (old_lid, off_m, km) in lcur.execute("SELECT link_id, offset_m, km_marker FROM road_mileage_markers"):
        info = legacy_cache.get(old_lid)
        if not info:
            continue
        pts97, rclass, rname, _ = info
        # Interpolate point at off_m along pts97
        rem = float(off_m)
        px, py = pts97[0]
        brg = bearing_deg(pts97[0][0], pts97[0][1], pts97[1][0], pts97[1][1])
        for i in range(len(pts97) - 1):
            seg = math.hypot(pts97[i + 1][0] - pts97[i][0], pts97[i + 1][1] - pts97[i][1])
            if rem <= seg or i == len(pts97) - 2:
                t = max(0.0, min(1.0, rem / seg)) if seg > 1e-3 else 0.0
                px = pts97[i][0] + t * (pts97[i + 1][0] - pts97[i][0])
                py = pts97[i][1] + t * (pts97[i + 1][1] - pts97[i][1])
                brg = bearing_deg(pts97[i][0], pts97[i][1], pts97[i + 1][0], pts97[i + 1][1])
                break
            rem -= seg
        m = sidx.match_link(px, py, brg, max_dist_m=45.0, max_angle_deg=40.0, allowed_classes=hwy_classes, prefer_name=rname)
        if m:
            mileages_out.append((m[0], float(m[2]), int(km)))
    stats["mileages_migrated"] = len(mileages_out)

    # 8. Highway facilities
    facilities_out = []
    for (fid, old_lid, old_dir, fname, fcode, gblob) in lcur.execute(
        "SELECT facility_id, link_id, direction, name, facility_code, geom FROM highway_facilities"
    ):
        pt = decode_point(gblob)
        if not pt:
            continue
        x97, y97 = wgs84_to_twd97(pt[0], pt[1])
        h_arg = None
        info = legacy_cache.get(old_lid)
        if info:
            pts97 = info[0]
            h_arg = bearing_deg(pts97[0][0], pts97[0][1], pts97[-1][0], pts97[-1][1])
            if old_dir == "backward":
                h_arg = (h_arg + 180.0) % 360.0
        m = sidx.match_link(x97, y97, h_arg, max_dist_m=70.0, max_angle_deg=50.0, allowed_classes={"freeway", "expressway", "highway"})
        if not m:
            m = sidx.match_link(x97, y97, None, max_dist_m=120.0, max_angle_deg=180.0)
        if m:
            facilities_out.append((fid, m[0], m[1], fname, fcode, gblob))
    stats["facilities_migrated"] = len(facilities_out)

    # 9. Wildlife zones
    wildlife_out = []
    for (zid, old_lid, old_dir, old_off, gblob) in lcur.execute(
        "SELECT zone_id, link_id, direction, offset_m, geom FROM wildlife_zones"
    ):
        pt = decode_point(gblob)
        if not pt:
            continue
        x97, y97 = wgs84_to_twd97(pt[0], pt[1])
        h_arg = None
        info = legacy_cache.get(old_lid)
        if info:
            pts97 = info[0]
            h_arg = bearing_deg(pts97[0][0], pts97[0][1], pts97[-1][0], pts97[-1][1])
            if old_dir == "backward":
                h_arg = (h_arg + 180.0) % 360.0
        m = sidx.match_link(x97, y97, h_arg, max_dist_m=60.0, max_angle_deg=45.0)
        if m:
            wildlife_out.append((zid, m[0], m[1], float(m[2]), gblob))
    stats["wildlife_migrated"] = len(wildlife_out)

    # 10. Open shoulders
    shoulders_out = []
    for (zid, spd, length_m, lpath, scheds) in lcur.execute(
        "SELECT zone_id, speed_limit_kmh, length_m, link_path, schedules FROM open_shoulders"
    ):
        mapped = []
        for tok in lpath.split(","):
            tok = tok.strip()
            if not tok:
                continue
            bwd = tok.startswith("-")
            old_lid = int(tok.lstrip("+-"))
            info = legacy_cache.get(old_lid)
            if not info:
                continue
            pts97 = info[0]
            mid_i = max(1, len(pts97) // 2)
            mx = 0.5 * (pts97[mid_i - 1][0] + pts97[mid_i][0])
            my = 0.5 * (pts97[mid_i - 1][1] + pts97[mid_i][1])
            brg = bearing_deg(pts97[mid_i - 1][0], pts97[mid_i - 1][1], pts97[mid_i][0], pts97[mid_i][1])
            if bwd:
                brg = (brg + 180.0) % 360.0
            m = sidx.match_link(mx, my, brg, max_dist_m=40.0, max_angle_deg=35.0, allowed_classes={"freeway"})
            if m:
                ntok = f"{'+' if m[1] == 'forward' else '-'}{m[0]}"
                if not mapped or mapped[-1] != ntok:
                    mapped.append(ntok)
        if mapped:
            shoulders_out.append((zid, spd, length_m, ",".join(mapped), scheds))
    stats["shoulders_migrated"] = len(shoulders_out)

    # Helper to map a legacy directed link token (+123 / -123) to OSM directed link
    def map_legacy_directed(tok: str, max_d: float = 35.0) -> tuple[int, bool] | None:
        bwd = tok.startswith("-")
        old_lid = int(tok.lstrip("+-"))
        info = legacy_cache.get(old_lid)
        if not info:
            return None
        pts97, _, rname, _ = info
        mid_i = max(1, len(pts97) // 2)
        mx = 0.5 * (pts97[mid_i - 1][0] + pts97[mid_i][0])
        my = 0.5 * (pts97[mid_i - 1][1] + pts97[mid_i][1])
        brg = bearing_deg(pts97[mid_i - 1][0], pts97[mid_i - 1][1], pts97[mid_i][0], pts97[mid_i][1])
        if bwd:
            brg = (brg + 180.0) % 360.0
        m = sidx.match_link(mx, my, brg, max_dist_m=max_d, max_angle_deg=35.0, prefer_name=rname)
        return (m[0], m[1] == "forward") if m else None

    # 11. Signposts (verified connected via 1..4 hop BFS in OSM graph!)
    signposts_out = list(osm_signposts)
    seen_sp_paths = {r[0] for r in signposts_out}
    sp_migrated = 0
    for (lpath, exit_lbl, dest_txt, style, is_sec) in lcur.execute(
        "SELECT link_path, exit_label, destination_text, board_style, is_secondary FROM signposts"
    ):
        toks = [t.strip() for t in lpath.split(",") if t.strip()]
        if len(toks) < 2:
            continue
        m_start = map_legacy_directed(toks[0], 35.0)
        m_end = map_legacy_directed(toks[-1], 35.0)
        if not m_start or not m_end or m_start[0] == m_end[0]:
            continue
        osm_seq = find_short_directed_path(m_start[0], m_start[1], m_end[0], m_end[1], links, adj, max_hops=4)
        if osm_seq and len(osm_seq) >= 2:
            new_path = ",".join(f"{'+' if fwd else '-'}{lid}" for lid, fwd in osm_seq)
            if new_path not in seen_sp_paths:
                seen_sp_paths.add(new_path)
                signposts_out.append((new_path, exit_lbl or "", dest_txt or "", style or "arterial_blue", int(is_sec or 0), "migrated"))
                sp_migrated += 1
    stats["signposts_migrated"] = sp_migrated

    # 12. Junction views (verified connected in OSM graph so existing custom junction art works!)
    jv_out = []
    for (vkind, lids_csv, img_key, night_key) in lcur.execute(
        "SELECT view_kind, link_ids, image_key, night_image_key FROM junction_views"
    ):
        toks = [t.strip() for t in lids_csv.split(",") if t.strip()]
        if len(toks) < 2:
            continue
        # Match first and last legacy link (try both directions to find connected pair)
        i0 = legacy_cache.get(int(toks[0]))
        i1 = legacy_cache.get(int(toks[-1]))
        if not i0 or not i1:
            continue
        p0, p1 = i0[0], i1[0]
        # Determine travel direction from which endpoints are closest between first & last (or chain)
        d_ff = math.hypot(p0[-1][0] - p1[0][0], p0[-1][1] - p1[0][1])
        d_fb = math.hypot(p0[-1][0] - p1[-1][0], p0[-1][1] - p1[-1][1])
        d_bf = math.hypot(p0[0][0] - p1[0][0], p0[0][1] - p1[0][1])
        d_bb = math.hypot(p0[0][0] - p1[-1][0], p0[0][1] - p1[-1][1])
        best_c = min((d_ff, False, False), (d_fb, False, True), (d_bf, True, False), (d_bb, True, True))
        t0_tok = f"{'-' if best_c[1] else '+'}{toks[0]}"
        t1_tok = f"{'-' if best_c[2] else '+'}{toks[-1]}"
        ms = map_legacy_directed(t0_tok, 30.0)
        me = map_legacy_directed(t1_tok, 30.0)
        if not ms or not me or ms[0] == me[0]:
            continue
        osm_seq = find_short_directed_path(ms[0], ms[1], me[0], me[1], links, adj, max_hops=3)
        if osm_seq and len(osm_seq) >= 2:
            jv_out.append((vkind, ",".join(str(lid) for lid, _ in osm_seq), img_key, night_key or "", "migrated"))
    stats["junction_views_migrated"] = len(jv_out)

    # 13. Lane connections migration (spatial + outgoing-bearing matching for major/arterial/collector junctions)
    t_lc = time.time()
    lanes_out = list(osm_lanes)
    osm_native_lane_links = {r[0] for r in osm_lanes}
    seen_lane_keys: set[tuple[int, int, int, str, str]] = set()
    migrated_lanes = 0
    for (old_from, first_lane, lane_cnt, arrows, to_csv) in lcur.execute(
        "SELECT from_link_id, first_lane, lane_count, lane_arrows, to_link_ids FROM lane_connections"
    ):
        fm = leg_to_osm.get(old_from)
        if not fm:
            continue
        osm_from, same_dir = fm
        if osm_from in osm_native_lane_links:
            continue
        ol = links[osm_from]
        exit_node = ol["to_node"] if same_dir else ol["from_node"]
        outs = [o for o in adj.get(exit_node, ()) if o[0] != osm_from]
        if not outs:
            continue
        ex_pt = ol["pts97"][-1] if same_dir else ol["pts97"][0]
        ex_x, ex_y = ex_pt[0], ex_pt[1]

        mapped_tgts: list[int] = []
        for tok in to_csv.split(","):
            tok = tok.strip()
            if not tok.isdigit():
                continue
            old_to = int(tok)
            tm = leg_to_osm.get(old_to)
            matched_olid = -1
            if tm:
                cand_olid = tm[0]
                for olid, _, _, _ in outs:
                    if olid == cand_olid:
                        matched_olid = olid
                        break
            if matched_olid < 0:
                gm = leg_geom_mini.get(old_to)
                if gm:
                    ux, uy, vx, vy, brg_uv, brg_vu = gm
                    du = (ux - ex_x) ** 2 + (uy - ex_y) ** 2
                    dv = (vx - ex_x) ** 2 + (vy - ex_y) ** 2
                    if min(du, dv) <= 1600.0:
                        dep_brg = brg_uv if du <= dv else brg_vu
                        best_ad = 32.0
                        for olid, _, _, obrg in outs:
                            ad = angle_diff_deg(dep_brg, obrg)
                            if ad < best_ad:
                                best_ad = ad
                                matched_olid = olid
            if matched_olid >= 0 and matched_olid not in mapped_tgts:
                mapped_tgts.append(matched_olid)

        if mapped_tgts:
            tgt_str = ",".join(str(x) for x in mapped_tgts)
            lkey = (osm_from, int(first_lane), int(lane_cnt), arrows, tgt_str)
            if lkey not in seen_lane_keys:
                seen_lane_keys.add(lkey)
                lanes_out.append((osm_from, int(first_lane), int(lane_cnt), arrows, tgt_str, "migrated"))
                migrated_lanes += 1
    stats["lane_connections_migrated"] = migrated_lanes
    print(f"[Migrate] Lane connections migrated: +{migrated_lanes:,} (total={len(lanes_out):,}) in {time.time()-t_lc:.1f}s", flush=True)

    # 14. Time windows (288), traffic_time_overrides (105), and high-value turn_restrictions (time-windowed & major-road)
    t_tr = time.time()
    time_windows_out = list(lcur.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"))

    traffic_td_out = []
    for (old_lid, old_dir, spd, d_from, d_to, t_from, t_to, days, xflags) in lcur.execute(
        "SELECT link_id, direction, speed_kmh, date_from, date_to, time_from, time_to, days, extra_day_flags FROM traffic_time_overrides"
    ):
        fm = leg_to_osm.get(old_lid)
        if not fm:
            continue
        osm_lid, same_dir = fm
        new_dir = old_dir if same_dir else ("backward" if old_dir != "backward" else "forward")
        traffic_td_out.append((osm_lid, new_dir, int(spd), d_from, d_to, t_from, t_to, days, int(xflags)))

    tr_out = list(osm_turn_restrictions)
    seen_tr = {(r[1], r[2], r[3], r[4], r[5], r[6]) for r in tr_out}
    tr_migrated = 0
    tr_timed_migrated = 0
    for (rtype, lpath, ac, ab, asc, days, tw_ids) in lcur.execute(
        "SELECT rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions"
    ):
        toks = lpath.split(",")
        if len(toks) != 2:
            continue
        t0_s, t1_s = toks[0].strip(), toks[1].strip()
        if not t0_s or not t1_s:
            continue
        bwd0 = t0_s.startswith("-")
        bwd1 = t1_s.startswith("-")
        s0, s1 = t0_s.lstrip("+-"), t1_s.lstrip("+-")
        if not (s0.isdigit() and s1.isdigit()):
            continue
        old0, old1 = int(s0), int(s1)
        m0 = leg_to_osm.get(old0)
        m1 = leg_to_osm.get(old1)
        if not m0 or not m1 or m0[0] == m1[0]:
            continue
        osm0, same0 = m0
        osm1, same1 = m1
        fwd0 = (not bwd0) if same0 else bwd0
        fwd1 = (not bwd1) if same1 else bwd1
        exit_node = links[osm0]["to_node"] if fwd0 else links[osm0]["from_node"]
        connected = False
        for olid, ofwd, _, _ in adj.get(exit_node, ()):
            if olid == osm1 and ofwd == fwd1:
                connected = True
                break
        if not connected:
            continue
        new_path = f"{'+' if fwd0 else '-'}{osm0},{'+' if fwd1 else '-'}{osm1}"
        tkey = (new_path, int(ac), int(ab), int(asc), days or "all", tw_ids or "")
        if tkey not in seen_tr:
            seen_tr.add(tkey)
            tr_out.append((rtype, new_path, int(ac), int(ab), int(asc), days or "all", tw_ids or "", "migrated"))
            tr_migrated += 1
            if tw_ids:
                tr_timed_migrated += 1

    stats["turn_restrictions_migrated"] = tr_migrated
    stats["turn_restrictions_timed"] = tr_timed_migrated
    stats["time_windows_migrated"] = len(time_windows_out)
    stats["traffic_td_migrated"] = len(traffic_td_out)
    print(
        f"[Migrate] Turn restrictions & time rules migrated in {time.time()-t_tr:.1f}s: "
        f"turn_restr+{tr_migrated:,} (timed={tr_timed_migrated:,}), time_windows={len(time_windows_out)}, traffic_td={len(traffic_td_out)}",
        flush=True,
    )

    lcon.close()
    print(
        f"[Migrate] All rules migrated in {time.time()-t0:.1f}s: "
        f"cams={cam_rebound:,}/{len(cameras_out):,}, 2-stage={len(hooks_out):,}, "
        f"lanes={len(lanes_out):,}, turn_restr={len(tr_out):,}, "
        f"mileages={len(mileages_out):,}, facilities={len(facilities_out):,}, "
        f"wildlife={len(wildlife_out):,}, shoulders={len(shoulders_out):,}, "
        f"signposts={sp_migrated:,}, jv={len(jv_out):,}",
        flush=True,
    )
    return {
        "cameras": cameras_out,
        "hooks": hooks_out,
        "lanes": lanes_out,
        "turn_restrictions": tr_out,
        "time_windows": time_windows_out,
        "traffic_td": traffic_td_out,
        "mileages": mileages_out,
        "facilities": facilities_out,
        "wildlife": wildlife_out,
        "shoulders": shoulders_out,
        "signposts": signposts_out,
        "junction_views": jv_out,
        "stats": dict(stats),
    }


# =============================================================================
# Pass 3: Apply User Custom Overrides (`custom_overrides.json`)
# =============================================================================
def apply_custom_overrides(
    overrides_path: str,
    links: list[dict],
    sidx: OsmSpatialIndex,
    hooks_list: list[tuple],
    turn_restrictions: list[tuple],
) -> tuple[list[tuple], list[tuple], int]:
    if not overrides_path or not os.path.exists(overrides_path):
        return hooks_list, turn_restrictions, 0
    with open(overrides_path, "r", encoding="utf-8") as f:
        cfg = json.load(f)

    applied = 0
    for rule in cfg.get("link_overrides", []):
        if not rule.get("enabled", True):
            continue
        x97, y97 = wgs84_to_twd97(float(rule["lon"]), float(rule["lat"]))
        m = sidx.match_link(
            x97, y97,
            heading=float(rule["heading_deg"]) if "heading_deg" in rule else None,
            max_dist_m=float(rule.get("radius_m", 35.0)),
            max_angle_deg=45.0,
        )
        if not m:
            continue
        l = links[m[0]]
        for k, v in rule.get("set", {}).items():
            if k in ("allow_car", "allow_bigbike", "allow_scooter", "speed_fwd_kmh", "speed_bwd_kmh", "road_class", "road_form", "oneway", "signal_fwd", "signal_bwd", "height_limit_m"):
                l[k] = v
        applied += 1

    hook_map = {(lid, d): src for lid, d, src in hooks_list}
    for rule in cfg.get("two_stage_left_turns", []):
        if not rule.get("enabled", True):
            continue
        x97, y97 = wgs84_to_twd97(float(rule["lon"]), float(rule["lat"]))
        m = sidx.match_approach_endpoint(
            x97, y97,
            heading=float(rule["heading_deg"]),
            max_dist_m=float(rule.get("radius_m", 35.0)),
            max_angle_deg=45.0,
        )
        if not m:
            continue
        action = rule.get("action", "add")
        if action == "remove":
            hook_map.pop(m, None)
        else:
            hook_map[m] = "custom_override"
        applied += 1
    hooks_out = [(lid, d, src) for (lid, d), src in sorted(hook_map.items())]

    for rule in cfg.get("turn_restrictions", []):
        if not rule.get("enabled", True):
            continue
        fx, fy = wgs84_to_twd97(float(rule["from_lon"]), float(rule["from_lat"]))
        tx, ty = wgs84_to_twd97(float(rule["to_lon"]), float(rule["to_lat"]))
        mf = sidx.match_link(fx, fy, float(rule["from_heading_deg"]), max_dist_m=40.0, max_angle_deg=45.0)
        mt = sidx.match_link(tx, ty, float(rule["to_heading_deg"]), max_dist_m=40.0, max_angle_deg=45.0)
        if mf and mt:
            path = f"{'+' if mf[1] == 'forward' else '-'}{mf[0]},{'+' if mt[1] == 'forward' else '-'}{mt[0]}"
            turn_restrictions.append((
                "no_turn", path,
                int(rule.get("applies_car", 1)),
                int(rule.get("applies_bigbike", 1)),
                int(rule.get("applies_scooter", 1)),
                rule.get("days", "all"),
                "",
                "custom_override",
            ))
            applied += 1

    print(f"[Overrides] Applied {applied} active rules from {overrides_path}", flush=True)
    return hooks_out, turn_restrictions, applied


# =============================================================================
# Fast Spatial Re-binding of 6.68M Doorplates -> OSM link_addresses
# =============================================================================
def rebind_link_addresses(dst: sqlite3.Connection, links: list[dict]) -> int:
    t0 = time.time()
    print("[Addresses] Building fast WGS84 0.001-deg link grid for doorplate re-binding...", flush=True)
    # Use 0.001 deg (~100m) grid in WGS84 degrees with cos(24 deg)=0.9135 scaling -> ~200k pts/sec in Python!
    COS_LAT = 0.9135
    M_PER_DEG = 111195.0
    grid: dict[int, list[tuple[int, float, float, float, float, int, str]]] = collections.defaultdict(list)
    # Key = (gx << 20) | gy where gx = int(lon*1000), gy = int(lat*1000)
    for l in links:
        coords = l["coords"]
        x0, y0 = coords[0]
        x1, y1 = coords[-1]
        gx0 = int(min(x0, x1) * 1000.0)
        gx1 = int(max(x0, x1) * 1000.0)
        gy0 = int(min(y0, y1) * 1000.0)
        gy1 = int(max(y0, y1) * 1000.0)
        if gx1 - gx0 > 20 or gy1 - gy0 > 20:
            continue
        item = (l["link_id"], x0, y0, x1, y1, l["length_m"], l["name_norm"])
        for gx in range(gx0, gx1 + 1):
            base = gx << 20
            for gy in range(gy0, gy1 + 1):
                grid[base | gy].append(item)

    print(f"[Addresses] Grid ready ({len(grid):,} cells) in {time.time()-t0:.1f}s. Snapping doorplates...", flush=True)
    sel_cur = dst.cursor()
    ins_cur = dst.cursor()
    sel_cur.execute("SELECT address_id, road_name, geom FROM doorplates")

    batch = []
    bound = 0
    total = 0
    max_d2_deg = (0.0007) ** 2  # ~75m max snap radius
    unpack_dd = struct.unpack_from
    grid_get = grid.get

    while True:
        rows = sel_cur.fetchmany(100000)
        if not rows:
            break
        for aid, rname, gblob in rows:
            total += 1
            if not gblob:
                continue
            # Fast inline GPB/WKB point decode
            if gblob[0] == 71 and gblob[1] == 80:
                env = (gblob[3] >> 1) & 7
                pos = 8 + (32 if env == 1 else (48 if env in (2, 3) else (64 if env == 4 else 0)))
            else:
                pos = 0
            if pos + 21 > len(gblob):
                continue
            lon, lat = unpack_dd("<dd", gblob, pos + 5)
            gx = int(lon * 1000.0)
            gy = int(lat * 1000.0)
            rn = rname.replace("臺", "台") if rname else ""

            best_lid = -1
            best_off = 0
            best_score = 1e9
            # Check center cell first (hits >90% of urban doorplates!)
            for dgx in (0, -1, 1):
                base = (gx + dgx) << 20
                for dgy in (0, -1, 1):
                    cands = grid_get(base | (gy + dgy))
                    if not cands:
                        continue
                    for lid, x0, y0, x1, y1, l_len, lname in cands:
                        dx = (x1 - x0) * COS_LAT
                        dy = y1 - y0
                        seg2 = dx * dx + dy * dy
                        if seg2 > 1e-12:
                            t = ((lon - x0) * COS_LAT * dx + (lat - y0) * dy) / seg2
                            if t < 0.0:
                                t = 0.0
                            elif t > 1.0:
                                t = 1.0
                            px = (lon - x0) * COS_LAT - t * dx
                            py = (lat - y0) - t * dy
                        else:
                            t = 0.0
                            px = (lon - x0) * COS_LAT
                            py = lat - y0
                        d2 = px * px + py * py
                        if d2 > max_d2_deg:
                            continue
                        # Huge preference for exact road name match
                        score = d2 * 0.04 if (rn and lname and (rn in lname or lname in rn)) else d2
                        if score < best_score:
                            best_score = score
                            best_lid = lid
                            best_off = int(t * l_len)
                if dgx == 0 and best_lid >= 0 and best_score < (0.00015 ** 2):
                    break  # Early exit when we already nailed an exact match < 16m

            if best_lid >= 0:
                batch.append((best_lid, best_off, aid))
                bound += 1

        if len(batch) >= 200000:
            ins_cur.executemany("INSERT INTO link_addresses (link_id, offset_m, address_id) VALUES (?,?,?)", batch)
            batch.clear()
            if total % 1000000 < 100000:
                print(f"[Addresses] Processed {total:,} doorplates -> {bound:,} bound ({time.time()-t0:.1f}s)...", flush=True)

    if batch:
        ins_cur.executemany("INSERT INTO link_addresses (link_id, offset_m, address_id) VALUES (?,?,?)", batch)
        batch.clear()
    dst.commit()
    print(f"[Addresses] Done! {bound:,} / {total:,} doorplates bound to OSM links in {time.time()-t0:.1f}s", flush=True)
    return bound


# =============================================================================
# Create ShioriMaster.gpkg Schema v2 & Write Output
# =============================================================================
def create_master_schema(con: sqlite3.Connection) -> None:
    con.executescript("""
        PRAGMA journal_mode = OFF;
        PRAGMA synchronous = OFF;
        PRAGMA temp_store = MEMORY;
        PRAGMA cache_size = -262144;
        PRAGMA page_size = 8192;

        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE road_nodes (
            node_id INTEGER PRIMARY KEY,
            x_twd97 INTEGER NOT NULL,
            y_twd97 INTEGER NOT NULL,
            geom BLOB
        );
        CREATE TABLE road_links (
            link_id INTEGER PRIMARY KEY,
            from_node INTEGER NOT NULL,
            to_node INTEGER NOT NULL,
            name TEXT NOT NULL,
            route_ref TEXT NOT NULL,
            road_class TEXT NOT NULL,
            road_form TEXT NOT NULL,
            oneway TEXT NOT NULL,
            length_m INTEGER NOT NULL,
            speed_fwd_kmh INTEGER NOT NULL,
            speed_bwd_kmh INTEGER NOT NULL,
            allow_car INTEGER NOT NULL,
            allow_bigbike INTEGER NOT NULL,
            allow_scooter INTEGER NOT NULL,
            is_elevated INTEGER NOT NULL,
            is_tunnel INTEGER NOT NULL,
            is_ramp INTEGER NOT NULL,
            signal_fwd INTEGER NOT NULL,
            signal_bwd INTEGER NOT NULL,
            freeway_connected INTEGER NOT NULL,
            width_level INTEGER NOT NULL,
            height_limit_m REAL NOT NULL,
            weight_limit_t REAL NOT NULL,
            traffic_tracked_fwd INTEGER NOT NULL,
            traffic_tracked_bwd INTEGER NOT NULL,
            traffic_region_tier INTEGER NOT NULL,
            traffic_profile_slot INTEGER NOT NULL,
            source TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE time_windows (
            window_id INTEGER PRIMARY KEY,
            date_from TEXT NOT NULL,
            date_to TEXT NOT NULL,
            time_from TEXT NOT NULL,
            time_to TEXT NOT NULL
        );
        CREATE TABLE turn_restrictions (
            restriction_id INTEGER PRIMARY KEY AUTOINCREMENT,
            rule_type TEXT NOT NULL,
            link_path TEXT NOT NULL,
            applies_car INTEGER NOT NULL,
            applies_bigbike INTEGER NOT NULL,
            applies_scooter INTEGER NOT NULL,
            days TEXT NOT NULL,
            time_window_ids TEXT NOT NULL,
            source TEXT NOT NULL
        );
        CREATE TABLE scooter_two_stage_turns (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            link_id INTEGER NOT NULL,
            direction TEXT NOT NULL,
            source TEXT NOT NULL
        );
        CREATE TABLE lane_connections (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            from_link_id INTEGER NOT NULL,
            first_lane INTEGER NOT NULL,
            lane_count INTEGER NOT NULL,
            lane_arrows TEXT NOT NULL,
            to_link_ids TEXT NOT NULL,
            source TEXT NOT NULL
        );
        CREATE TABLE signposts (
            signpost_id INTEGER PRIMARY KEY AUTOINCREMENT,
            link_path TEXT NOT NULL,
            exit_label TEXT NOT NULL,
            destination_text TEXT NOT NULL,
            board_style TEXT NOT NULL,
            is_secondary INTEGER NOT NULL,
            source TEXT NOT NULL
        );
        CREATE TABLE junction_views (
            view_id INTEGER PRIMARY KEY AUTOINCREMENT,
            view_kind TEXT NOT NULL,
            link_ids TEXT NOT NULL,
            image_key TEXT NOT NULL,
            night_image_key TEXT NOT NULL,
            source TEXT NOT NULL
        );
        CREATE TABLE road_mileage_markers (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            link_id INTEGER NOT NULL,
            offset_m REAL NOT NULL,
            km_marker INTEGER NOT NULL
        );
        CREATE TABLE traffic_time_overrides (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            link_id INTEGER NOT NULL,
            direction TEXT NOT NULL,
            speed_kmh INTEGER NOT NULL,
            date_from TEXT NOT NULL,
            date_to TEXT NOT NULL,
            time_from TEXT NOT NULL,
            time_to TEXT NOT NULL,
            days TEXT NOT NULL,
            extra_day_flags INTEGER NOT NULL
        );
        CREATE TABLE open_shoulders (
            zone_id INTEGER PRIMARY KEY,
            speed_limit_kmh INTEGER NOT NULL,
            length_m REAL NOT NULL,
            link_path TEXT NOT NULL,
            schedules TEXT NOT NULL
        );
        CREATE TABLE wildlife_zones (
            zone_id INTEGER PRIMARY KEY,
            link_id INTEGER NOT NULL,
            direction TEXT NOT NULL,
            offset_m REAL NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE highway_facilities (
            facility_id INTEGER PRIMARY KEY,
            link_id INTEGER NOT NULL,
            direction TEXT NOT NULL,
            name TEXT NOT NULL,
            facility_code TEXT NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE enforcement_cameras (
            camera_id INTEGER PRIMARY KEY,
            camera_type TEXT NOT NULL,
            link_id INTEGER NOT NULL,
            direction TEXT NOT NULL,
            offset_m INTEGER NOT NULL,
            speed_limit_kmh INTEGER NOT NULL,
            section_length_m INTEGER NOT NULL,
            paired_camera_id INTEGER NOT NULL,
            heading_deg REAL NOT NULL,
            road_name TEXT NOT NULL,
            enforcement_tags TEXT NOT NULL,
            enforcement_label TEXT NOT NULL,
            source TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE section_corridors (
            start_camera_id INTEGER PRIMARY KEY,
            speed_limit_kmh INTEGER NOT NULL,
            length_m INTEGER NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE cctv_stations (
            cctv_id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            stream_id TEXT NOT NULL,
            mileage_m INTEGER NOT NULL,
            is_exit INTEGER NOT NULL,
            source TEXT NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE basemap_buildings (
            fid INTEGER PRIMARY KEY,
            building_class TEXT NOT NULL,
            height_m REAL NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE basemap_polygons (
            fid INTEGER PRIMARY KEY,
            land_class TEXT NOT NULL,
            detail_level TEXT NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE admin_boundary_lines (
            line_id INTEGER PRIMARY KEY,
            boundary_level TEXT NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE admin_polygons (
            poly_id INTEGER PRIMARY KEY,
            district_name TEXT NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE admin_regions (
            region_id INTEGER PRIMARY KEY,
            parent_id INTEGER,
            level TEXT NOT NULL,
            name TEXT NOT NULL,
            full_name TEXT NOT NULL,
            geom BLOB
        );
        CREATE TABLE doorplates (
            address_id INTEGER PRIMARY KEY,
            county TEXT NOT NULL,
            town TEXT NOT NULL,
            road_name TEXT NOT NULL,
            doorplate TEXT NOT NULL,
            full_address TEXT NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE link_addresses (
            link_id INTEGER NOT NULL,
            offset_m INTEGER NOT NULL,
            address_id INTEGER NOT NULL
        );
        CREATE TABLE pois (
            poi_id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            branch_name TEXT NOT NULL,
            full_address TEXT NOT NULL,
            phone TEXT NOT NULL,
            geom BLOB NOT NULL
        );
        CREATE TABLE intersections (
            intersection_id INTEGER PRIMARY KEY,
            county TEXT NOT NULL,
            town TEXT NOT NULL,
            road_a TEXT NOT NULL,
            road_b TEXT NOT NULL,
            description TEXT NOT NULL,
            geom BLOB NOT NULL
        );
    """)


def main() -> None:
    parser = argparse.ArgumentParser(description="Build ShioriOsmMaster.gpkg from OSM PBF + Overture 3D + rule migration.")
    parser.add_argument("--osm", required=True, help="Input taiwan-latest.osm.pbf")
    parser.add_argument("--overture", required=True, help="Input overture_tw_buildings.sqlite")
    parser.add_argument("--legacy", default="", help="Optional existing ShioriMaster.gpkg for rule/search/polygon migration")
    parser.add_argument("--overrides", default="", help="Optional custom_overrides.json")
    parser.add_argument("--out", required=True, help="Output ShioriOsmMaster.gpkg path")
    parser.add_argument("--epoch", default="", help="Network epoch label (default: osm-YYYY.MM.DD)")
    parser.add_argument("--stats-json", default="", help="Optional JSON summary report path")
    args = parser.parse_args()

    t_start = time.time()
    today = datetime.date.today().strftime("%Y-%m-%d")
    epoch = args.epoch or f"osm-{datetime.date.today().strftime('%Y.%m.%d')}"

    # -------------------------------------------------------------------------
    # Pass 1A: Count node references, collect traffic signals & turn restrictions
    # -------------------------------------------------------------------------
    print(f"[Pass 1A] Scanning {args.osm} with C++ libosmium filters...", flush=True)
    split_nodes, signal_nodes, raw_restrictions, _ = run_pass_1a(args.osm)

    # -------------------------------------------------------------------------
    # Pass 1B: Extract road_nodes & split road_links with exact TWD97 geometry
    # -------------------------------------------------------------------------
    t1b = time.time()
    print(f"[Pass 1B] Extracting Taiwan OSM road graph with pyosmium flex_mem...", flush=True)
    h1b = Pass1BBuilder(split_nodes, signal_nodes)
    for w in (
        osmium.FileProcessor(args.osm)
        .with_locations("flex_mem")
        .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
        .with_filter(osmium.filter.KeyFilter("highway"))
    ):
        h1b.way(w)
    nodes = h1b.nodes
    links = h1b.links
    print(f"[Pass 1B] Done in {time.time()-t1b:.1f}s: nodes={len(nodes):,}, links={len(links):,}", flush=True)

    # Build directed adjacency & resolve OSM native restrictions, lanes & signposts
    adj = build_directed_adj(links)
    turn_restrictions = resolve_osm_turn_restrictions(raw_restrictions, h1b.way_to_links, h1b.osm_nid_to_id, links, adj)
    lane_conns, osm_signposts = build_osm_lanes_and_signposts(links, adj)
    print(
        f"[Pass 1B] OSM native metadata: turn_restrictions={len(turn_restrictions):,}, "
        f"lane_connections={len(lane_conns):,}, osm_signposts={len(osm_signposts):,}",
        flush=True,
    )

    # Free pass-1 temporary maps
    del raw_restrictions, h1b.way_to_links, h1b.osm_nid_to_id

    # Build 100m TWD97 spatial index
    tsidx = time.time()
    sidx = OsmSpatialIndex(links, cell_m=100.0)
    print(f"[Index] Spatial 100m grid built ({len(sidx.grid):,} cells) in {time.time()-tsidx:.1f}s", flush=True)

    # -------------------------------------------------------------------------
    # Pass 2: Spatial + Bearing Rule Migration from Legacy ShioriMaster.gpkg
    # -------------------------------------------------------------------------
    if args.legacy and os.path.exists(args.legacy):
        mig = migrate_from_legacy(args.legacy, links, adj, sidx, osm_signposts, lane_conns, turn_restrictions)
    else:
        mig = {
            "cameras": [], "hooks": [], "lanes": lane_conns, "turn_restrictions": turn_restrictions,
            "time_windows": [], "traffic_td": [], "mileages": [], "facilities": [],
            "wildlife": [], "shoulders": [], "signposts": osm_signposts,
            "junction_views": [], "stats": {},
        }

    # -------------------------------------------------------------------------
    # Pass 3: User Custom Overrides (`custom_overrides.json`)
    # -------------------------------------------------------------------------
    hooks_final, tr_final, ov_count = apply_custom_overrides(
        args.overrides, links, sidx, mig["hooks"], mig["turn_restrictions"]
    )
    lanes_final = mig["lanes"]

    # -------------------------------------------------------------------------
    # Pass 4: Write ShioriOsmMaster.gpkg + Merge Overture 3D + Re-bind Addresses
    # -------------------------------------------------------------------------
    tw = time.time()
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    tmp_out = args.out + ".building"
    if os.path.exists(tmp_out):
        os.remove(tmp_out)

    print(f"[Write] Writing {args.out}...", flush=True)
    dst = sqlite3.connect(tmp_out)
    create_master_schema(dst)

    # Meta
    meta_rows = [
        ("schema_version", "2"),
        ("region", "Taiwan"),
        ("network_epoch", epoch),
        ("id_ordering", "osm_sequential"),
        ("road_source", "OpenStreetMap"),
        ("buildings_source", "OvertureMapsFoundation"),
        ("routing_turn_cost_sec", "10.000000"),
        ("routing_uturn_cost_sec", "60.000000"),
        ("routing_reroute_uturn_cost_dist_m", "100.000000"),
        ("routing_reroute_uturn_cost_add_sec", "115.000000"),
        ("routing_add_cost_freeway_exit_sec", "120.000000"),
        ("routing_add_cost_enter_service_area_sec", "300.000000"),
        ("routing_heuristic_speed_kmh", "200.000000"),
        ("routing_heuristic_speed_scooter_kmh", "120.000000"),
        ("routing_no_highway_mode_speed_kmh", "10.000000"),
    ]
    dst.executemany("INSERT INTO meta (key, value) VALUES (?, ?)", meta_rows)

    # Nodes
    dst.executemany(
        "INSERT INTO road_nodes (node_id, x_twd97, y_twd97, geom) VALUES (?,?,?,?)",
        ((i, x, y, wkb_point(lon, lat)) for i, (x, y, lon, lat) in enumerate(nodes)),
    )

    # Links
    def link_row_gen():
        for l in links:
            yield (
                l["link_id"], l["from_node"], l["to_node"], l["name"], l["route_ref"],
                l["road_class"], l["road_form"], l["oneway"], l["length_m"],
                l["speed_fwd_kmh"], l["speed_bwd_kmh"],
                l["allow_car"], l["allow_bigbike"], l["allow_scooter"],
                l["is_elevated"], l["is_tunnel"], l["is_ramp"],
                l["signal_fwd"], l["signal_bwd"], l["freeway_connected"],
                l["width_level"], l["height_limit_m"], l["weight_limit_t"],
                l["traffic_tracked_fwd"], l["traffic_tracked_bwd"], l["traffic_region_tier"], l["traffic_profile_slot"],
                "osm", today, wkb_linestring(l["coords"]),
            )

    dst.executemany(
        "INSERT INTO road_links VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        link_row_gen(),
    )

    # Routing metadata tables
    dst.executemany(
        "INSERT INTO time_windows (window_id, date_from, date_to, time_from, time_to) VALUES (?,?,?,?,?)",
        mig["time_windows"],
    )
    dst.executemany(
        "INSERT INTO traffic_time_overrides (link_id, direction, speed_kmh, date_from, date_to, time_from, time_to, days, extra_day_flags) VALUES (?,?,?,?,?,?,?,?,?)",
        mig["traffic_td"],
    )
    dst.executemany(
        "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) VALUES (?,?,?,?,?,?,?,?)",
        tr_final,
    )
    dst.executemany(
        "INSERT INTO scooter_two_stage_turns (link_id, direction, source) VALUES (?,?,?)",
        hooks_final,
    )
    dst.executemany(
        "INSERT INTO lane_connections (from_link_id, first_lane, lane_count, lane_arrows, to_link_ids, source) VALUES (?,?,?,?,?,?)",
        lanes_final,
    )
    dst.executemany(
        "INSERT INTO signposts (link_path, exit_label, destination_text, board_style, is_secondary, source) VALUES (?,?,?,?,?,?)",
        mig["signposts"],
    )
    dst.executemany(
        "INSERT INTO junction_views (view_kind, link_ids, image_key, night_image_key, source) VALUES (?,?,?,?,?)",
        mig["junction_views"],
    )
    dst.executemany(
        "INSERT INTO road_mileage_markers (link_id, offset_m, km_marker) VALUES (?,?,?)",
        mig["mileages"],
    )
    dst.executemany(
        "INSERT INTO open_shoulders (zone_id, speed_limit_kmh, length_m, link_path, schedules) VALUES (?,?,?,?,?)",
        mig["shoulders"],
    )
    dst.executemany(
        "INSERT INTO wildlife_zones (zone_id, link_id, direction, offset_m, geom) VALUES (?,?,?,?,?)",
        mig["wildlife"],
    )
    dst.executemany(
        "INSERT INTO highway_facilities (facility_id, link_id, direction, name, facility_code, geom) VALUES (?,?,?,?,?,?)",
        mig["facilities"],
    )
    dst.executemany(
        "INSERT INTO enforcement_cameras VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
        mig["cameras"],
    )
    dst.commit()
    print(f"[Write] Core OSM road network & rules written in {time.time()-tw:.1f}s", flush=True)

    # Load Overture 3D buildings with elevated freeway/expressway viaduct clearance filter
    t_ov = time.time()
    print(f"[Overture] Loading 3D buildings from {args.overture} with viaduct clearance filter...", flush=True)
    viaduct_pts: dict[int, list[tuple[float, float]]] = collections.defaultdict(list)
    for l in links:
        if l["road_class"] in ("freeway", "expressway") and (l["is_elevated"] or l["is_ramp"]):
            c = l["coords"]
            for i in range(len(c) - 1):
                x0, y0 = c[i]
                x1, y1 = c[i + 1]
                steps = max(1, int(math.hypot((x1 - x0) * 0.9135, y1 - y0) / 0.00015))
                for s in range(steps + 1):
                    t = s / steps
                    px = x0 + t * (x1 - x0)
                    py = y0 + t * (y1 - y0)
                    key = (int(px * 2000.0) << 20) | int(py * 2000.0)
                    viaduct_pts[key].append((px, py))

    ov_con = sqlite3.connect(f"file:{args.overture}?mode=ro", uri=True)
    ov_rel = ov_con.execute("SELECT value FROM meta WHERE key='overture_release'").fetchone()
    if ov_rel:
        dst.execute("INSERT OR REPLACE INTO meta VALUES ('overture_release', ?)", (ov_rel[0],))

    ov_cur = ov_con.cursor()
    ov_cur.execute("SELECT fid, building_class, height_m, geom FROM basemap_buildings")
    bld_batch = []
    bld_count = 0
    bld_filtered = 0
    clear_r2 = (0.000095) ** 2
    v_get = viaduct_pts.get
    unpack_i = struct.unpack_from

    while True:
        rows = ov_cur.fetchmany(100000)
        if not rows:
            break
        for fid, bclass, hm, gblob in rows:
            if bclass == "other" and len(gblob) >= 29:
                wtype = unpack_i("<I", gblob, 1)[0]
                if wtype == 3:
                    npts = unpack_i("<I", gblob, 9)[0]
                    if 3 <= npts <= 200 and 13 + npts * 16 <= len(gblob):
                        sx, sy = 0.0, 0.0
                        k_end = npts - 1 if npts > 3 else npts
                        off = 13
                        for _ in range(k_end):
                            vx, vy = unpack_i("<dd", gblob, off)
                            sx += vx
                            sy += vy
                            off += 16
                        cx = sx / k_end
                        cy = sy / k_end
                        gx = int(cx * 2000.0)
                        gy = int(cy * 2000.0)
                        hit = False
                        for dx in (0, -1, 1):
                            bkey = (gx + dx) << 20
                            for dy in (0, -1, 1):
                                pts_c = v_get(bkey | (gy + dy))
                                if pts_c:
                                    for vx, vy in pts_c:
                                        ddx = (cx - vx) * 0.9135
                                        ddy = cy - vy
                                        if ddx * ddx + ddy * ddy <= clear_r2:
                                            hit = True
                                            break
                                if hit:
                                    break
                            if hit:
                                break
                        if hit:
                            bld_filtered += 1
                            continue
            bld_batch.append((fid, bclass, hm, gblob))
            bld_count += 1
        if len(bld_batch) >= 100000:
            dst.executemany("INSERT INTO basemap_buildings (fid, building_class, height_m, geom) VALUES (?,?,?,?)", bld_batch)
            bld_batch.clear()
    if bld_batch:
        dst.executemany("INSERT INTO basemap_buildings (fid, building_class, height_m, geom) VALUES (?,?,?,?)", bld_batch)
        bld_batch.clear()
    dst.commit()
    ov_con.close()
    print(f"[Overture] Loaded {bld_count:,} 3D buildings (filtered {bld_filtered:,} viaduct-overlapping artifacts) in {time.time()-t_ov:.1f}s", flush=True)

    # Attach legacy DB and bulk-copy basemap polygons, admin boundaries, doorplates, POIs, intersections, CCTV, section corridors
    bound_addrs = 0
    if args.legacy and os.path.exists(args.legacy):
        t_cp = time.time()
        print("[Copy] Bulk-copying basemap polygons, admin boundaries, doorplates, POIs, intersections, CCTV...", flush=True)
        dst.execute("ATTACH DATABASE ? AS leg", (args.legacy,))
        for tbl in (
            "admin_boundary_lines",
            "admin_polygons",
            "admin_regions",
            "doorplates",
            "pois",
            "intersections",
            "cctv_stations",
            "section_corridors",
        ):
            dst.execute(f"INSERT INTO {tbl} SELECT * FROM leg.{tbl}")
            dst.commit()
        # Exclude legacy road_surface / highway_surface / tunnel_surface polygons so OSM roads never show offset legacy road ribbons!
        dst.execute(
            "INSERT INTO basemap_polygons SELECT * FROM leg.basemap_polygons "
            "WHERE land_class NOT IN ('road_surface', 'highway_surface', 'tunnel_surface')"
        )
        dst.commit()
        dst.execute("DETACH DATABASE leg")
        print(f"[Copy] Bulk copy finished in {time.time()-t_cp:.1f}s", flush=True)

        # Spatially re-bind 6.68M doorplates to new OSM link_ids!
        bound_addrs = rebind_link_addresses(dst, links)

    dst.close()
    os.replace(tmp_out, args.out)

    # Compute road_class breakdown
    rc_counts = collections.Counter(l["road_class"] for l in links)
    sig_total = sum(1 for l in links if l["signal_fwd"] or l["signal_bwd"])
    summary = {
        "epoch": epoch,
        "nodes": len(nodes),
        "links": len(links),
        "road_class_counts": dict(rc_counts),
        "links_with_signals": sig_total,
        "turn_restrictions": len(tr_final),
        "lane_connections": len(lanes_final),
        "signposts": len(mig["signposts"]),
        "junction_views": len(mig["junction_views"]),
        "two_stage_left_turns": len(hooks_final),
        "overture_3d_buildings": bld_count,
        "overture_viaduct_filtered": bld_filtered,
        "doorplates_rebound": bound_addrs,
        "custom_overrides_applied": ov_count,
        "migration": mig["stats"],
        "elapsed_sec": round(time.time() - t_start, 1),
        "output_size_mb": round(os.path.getsize(args.out) / 1048576.0, 1),
    }
    if args.stats_json:
        with open(args.stats_json, "w", encoding="utf-8") as f:
            json.dump(summary, f, ensure_ascii=False, indent=2)
    print(f"\n[DONE] {json.dumps(summary, ensure_ascii=False, indent=2)}", flush=True)


if __name__ == "__main__":
    main()
