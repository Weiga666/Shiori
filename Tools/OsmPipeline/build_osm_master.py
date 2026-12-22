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


def normalize_taiwan_display_name(s: str) -> str:
    if not s:
        return ""
    return s.replace("臺", "台").strip()


_FWY_REF_RE = re.compile(r"^(?:國道)?(\d+)([甲乙丙丁])?(?:號)?$")
_PROV_REF_RE = re.compile(r"^(?:台)?(\d+)([甲乙丙丁己])?(?:線)?$")
_COUNTY_REF_RE = re.compile(r"^(?:市道|縣道)?(\d+)([甲乙丙丁])?(?:線)?$")
_TOWN_REF_RE = re.compile(r"^[北桃竹苗中彰投雲嘉南高屏宜花東澎金馬]\d+[甲乙丙丁\-0-9]*$")


def normalize_taiwan_route_ref(raw_ref: str, road_class: str) -> str:
    """Normalize OSM raw ref ('1', '64', '106', '台19甲') into Shiori canonical badges ('國道1號', '台64線', '市道106線')."""
    if not raw_ref:
        return ""
    cleaned = raw_ref.replace("臺", "台").strip()
    tokens = [t.strip() for t in re.split(r"[;,\s/]+", cleaned) if t.strip()]
    best_prio = 99
    best_val = ""
    for tok in tokens:
        if road_class == "freeway":
            m = _FWY_REF_RE.match(tok)
            if m:
                num, br = int(m.group(1)), m.group(2) or ""
                if 1 <= num <= 20:
                    val = f"國道{num}{br}" if br else f"國道{num}號"
                    if 0 < best_prio:
                        best_prio, best_val = 0, val
                    continue
        if tok.startswith("國道"):
            m = _FWY_REF_RE.match(tok)
            if m:
                num, br = int(m.group(1)), m.group(2) or ""
                val = f"國道{num}{br}" if br else f"國道{num}號"
                if 0 < best_prio:
                    best_prio, best_val = 0, val
                continue
        if road_class in ("expressway", "highway", "arterial") or tok.startswith("台"):
            m = _PROV_REF_RE.match(tok)
            if m:
                num, br = int(m.group(1)), m.group(2) or ""
                if 1 <= num <= 99:
                    val = f"台{num}{br}線"
                    prio = 1 if (num >= 61 and not br or tok in TW_EXPRESSWAY_REFS or str(num) in TW_EXPRESSWAY_REFS) else 2
                    if prio < best_prio:
                        best_prio, best_val = prio, val
                    continue
        if road_class in ("major_road", "minor_road", "arterial", "collector") or tok.startswith(("市道", "縣道")):
            m = _COUNTY_REF_RE.match(tok)
            if m:
                num, br = int(m.group(1)), m.group(2) or ""
                if 101 <= num <= 299:
                    val = f"市道{num}{br}線"
                    if 3 < best_prio:
                        best_prio, best_val = 3, val
                    continue
        if road_class not in ("freeway", "expressway") and _TOWN_REF_RE.match(tok):
            if 4 < best_prio:
                best_prio, best_val = 4, tok
    return best_val[:32]


def encode_gpkg_polygons(polys: list[list[list[tuple[float, float]]]]) -> bytes | None:
    """Encode list of polygons (each = list of rings [(lon,lat),...]) as GPB (with 32-byte XY envelope) + WKB."""
    valid_polys = []
    minx, maxx, miny, maxy = 1e18, -1e18, 1e18, -1e18
    for poly in polys:
        vrings = []
        for ring in poly:
            if len(ring) < 3:
                continue
            pts = list(ring)
            if pts[0] != pts[-1]:
                pts.append(pts[0])
            if len(pts) < 4:
                continue
            for lon, lat in pts:
                if lon < minx:
                    minx = lon
                if lon > maxx:
                    maxx = lon
                if lat < miny:
                    miny = lat
                if lat > maxy:
                    maxy = lat
            vrings.append(pts)
        if vrings:
            valid_polys.append(vrings)
    if not valid_polys:
        return None

    # GPB header (8 bytes) + XY envelope (32 bytes)
    # flags: bit0=1 (little-endian), bits1-3=1 (XY envelope) => 0x03
    buf = bytearray()
    buf.extend(struct.pack("<2sBBi4d", b"GP", 0, 0x03, 4326, minx, maxx, miny, maxy))
    if len(valid_polys) == 1:
        vrings = valid_polys[0]
        buf.extend(struct.pack("<BII", 1, 3, len(vrings)))
        for pts in vrings:
            buf.extend(struct.pack("<I", len(pts)))
            for lon, lat in pts:
                buf.extend(struct.pack("<dd", lon, lat))
    else:
        buf.extend(struct.pack("<BII", 1, 6, len(valid_polys)))
        for vrings in valid_polys:
            buf.extend(struct.pack("<BII", 1, 3, len(vrings)))
            for pts in vrings:
                buf.extend(struct.pack("<I", len(pts)))
                for lon, lat in pts:
                    buf.extend(struct.pack("<dd", lon, lat))
    return bytes(buf)


def point_in_ring(lon: float, lat: float, ring: list[tuple[float, float]]) -> bool:
    inside = False
    n = len(ring)
    if n < 3:
        return False
    xj, yj = ring[-1]
    for xi, yi in ring:
        if ((yi > lat) != (yj > lat)) and (lon < (xj - xi) * (lat - yi) / ((yj - yi) + 1e-15) + xi):
            inside = not inside
        xj, yj = xi, yi
    return inside


def point_in_polys(lon: float, lat: float, polys: list[list[list[tuple[float, float]]]]) -> bool:
    for poly in polys:
        if not poly:
            continue
        if point_in_ring(lon, lat, poly[0]):
            in_hole = False
            for hole in poly[1:]:
                if point_in_ring(lon, lat, hole):
                    in_hole = True
                    break
            if not in_hole:
                return True
    return False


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
    "parking_aisle", "emergency_access", "drive-through",
    "driving_learning", "driving_exercise", "agricultural", "slipway",
}

SKIP_SERVICE_ACCESS = {
    "no", "agricultural", "forestry", "delivery", "official",
}

UNPAVED_TRACK_SURFACES = {
    "grass", "dirt", "mud", "sand", "ground", "unpaved", "earth", "woodchips", "pebblestone",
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
    "freeway": 100, "expressway": 70, "highway": 60, "arterial": 50,
    "major_road": 50, "minor_road": 40, "collector": 40, "local": 30,
    "alley": 30, "lane": 30, "track": 30,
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


def parse_width(val: str | None) -> float:
    if not val:
        return 0.0
    low = val.strip().lower()
    m = _HEIGHT_RE.search(low)
    if not m:
        return 0.0
    w = float(m.group(1))
    if "cm" in low:
        w /= 100.0
    elif "ft" in low or "'" in low:
        w *= 0.3048
    return w if 0.3 <= w <= 40.0 else 0.0


def is_way_drivable(tags) -> bool:
    """Include any road/alley passable by motor vehicles (cars, bigbikes, or scooters),
    including private community alleys & driveways (tagged restricted_lane for routing),
    while excluding ways no motor vehicle can enter (footways, stairs, width < 0.9m, access=no, etc.)."""
    hw = tags.get("highway")
    if hw not in DRIVABLE_HIGHWAYS:
        return False
    if tags.get("area") == "yes":
        return False
    acc = tags.get("access", "")
    veh = tags.get("vehicle", "")
    mv = tags.get("motor_vehicle", "")
    mc = tags.get("motorcar", "")
    moto = tags.get("motorcycle", "")
    moped = tags.get("moped", "")
    explicit_motor_ok = (
        mv in ("yes", "permissive", "destination", "private", "permit")
        or mc in ("yes", "permissive", "destination")
        or moto in ("yes", "permissive", "destination")
        or moped in ("yes", "permissive", "destination")
    )
    if acc == "no" and not explicit_motor_ok:
        return False
    if veh == "no" and not explicit_motor_ok:
        return False
    if mv in ("no", "agricultural", "forestry", "delivery", "official") and not (
        mc in ("yes", "permissive", "destination")
        or moto in ("yes", "permissive", "destination")
        or moped in ("yes", "permissive", "destination")
    ):
        return False
    if mc == "no" and moto == "no" and moped != "yes":
        return False
    width_m = parse_width(tags.get("width"))
    if width_m > 0.0 and width_m < 0.9:
        return False

    if hw == "service":
        svc = tags.get("service", "")
        if svc in SKIP_SERVICE_SUBTYPES and acc != "yes":
            return False
        if acc in SKIP_SERVICE_ACCESS and mv != "yes":
            return False
        has_name = bool(tags.get("name:zh-Hant") or tags.get("name:zh") or tags.get("name"))
        if not has_name:
            if tags.get("amenity") == "parking" or tags.get("parking"):
                return False
    if hw == "track":
        if (mc == "no" and moto == "no") or acc in ("private", "no", "agricultural", "forestry", "permit"):
            return False
        if mv in ("no", "private", "agricultural", "forestry"):
            return False
        has_name = bool(tags.get("name:zh-Hant") or tags.get("name:zh") or tags.get("name"))
        if not has_name and mv != "yes":
            if tags.get("tracktype") in ("grade4", "grade5"):
                return False
            if tags.get("surface") in UNPAVED_TRACK_SURFACES:
                return False
    return True


def classify_osm_way(tags) -> dict:
    hw = tags.get("highway", "residential")
    raw_name = tags.get("name:zh-Hant") or tags.get("name:zh") or tags.get("name") or ""
    name = normalize_taiwan_display_name(raw_name)
    raw_ref = (tags.get("ref") or "").replace("臺", "台").strip()
    name_norm = norm_road_name(name)

    is_ramp = 1 if hw.endswith("_link") else 0
    base_hw = hw[:-5] if is_ramp else hw

    # Pre-read speed & elevation so provincial expressways tagged primary (e.g. 台82/84/66 grade-separated) classify accurately
    base_spd = parse_maxspeed(tags.get("maxspeed"))
    spd_fwd = parse_maxspeed(tags.get("maxspeed:forward")) or base_spd
    spd_bwd = parse_maxspeed(tags.get("maxspeed:backward")) or base_spd
    osm_has_speed = (spd_fwd > 0 or spd_bwd > 0)
    max_osm_spd = max(spd_fwd, spd_bwd)

    tunnel_tag = tags.get("tunnel", "")
    bridge_tag = tags.get("bridge", "")
    layer_val = 0
    try:
        layer_val = int(tags.get("layer", "0"))
    except ValueError:
        layer_val = 0
    is_tunnel = 1 if tunnel_tag in ("yes", "building_passage", "avalanche_protector") else 0
    is_bridge_tag = bridge_tag in ("yes", "viaduct", "cantilever", "movable", "trestle")

    ref_tokens = {r.strip() for r in re.split(r"[;,\s/]+", raw_ref) if r.strip()}
    is_side_road = (
        "側車道" in name_norm
        or "平面" in name_norm
        or "慢車道" in name_norm
        or name_norm.startswith("快速路")
    )

    # Determine road_class
    if base_hw == "motorway":
        road_class = "freeway"
    elif base_hw == "trunk":
        # In Taiwan OSM conventions, `highway=trunk` / `trunk_link` exclusively represents
        # Expressways (省道快速公路 & 都會快速道路: 新店環河路/堤頂大道/新北環快/台南北外環/武陵高架/交流道匝道),
        # except explicit frontage/slow side roads.
        road_class = "highway" if is_side_road else "expressway"
    elif base_hw == "primary":
        # Urban viaducts (建國高架/新生高架/市民大道高架) & grade-separated provincial expressway sections (台66/82/84/76)
        is_exp_ref = bool(ref_tokens & TW_EXPRESSWAY_REFS)
        is_exp = not is_side_road and (
            tags.get("expressway") == "yes"
            or tags.get("motorroad") == "yes"
            or any(h in name_norm for h in ("高架道路", "市民大道高架", "建國高架", "新生高架", "環東大道", "水源快速", "洲美快速", "信義快速"))
            or (is_exp_ref and ("快速公路" in name_norm) and (is_bridge_tag or is_tunnel or max_osm_spd >= 70 or tags.get("moped") == "no"))
        )
        road_class = "expressway" if is_exp else "arterial"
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

    # Canonical Taiwan route_ref badge ('國道1號', '台64線', '市道106線') matching SnetRoadGraph & HUD shields!
    ref = normalize_taiwan_route_ref(raw_ref, road_class)

    # Populate missing or bare-numeric name from canonical route_ref
    if (not name or name.isdigit()) and ref:
        name = ref
        name_norm = norm_road_name(name)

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

    is_elevated = 1 if (
        is_bridge_tag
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
    acc_tag = tags.get("access", "")
    mv_tag = tags.get("motor_vehicle", "")
    svc_tag = tags.get("service", "")
    mc_tag = tags.get("motorcar", "")
    moto_tag = tags.get("motorcycle", "")
    moped_tag = tags.get("moped", "")
    motorroad = tags.get("motorroad", "")
    width_m = parse_width(tags.get("width"))

    # Narrow alleys (0.9m..1.9m) or motorcar=no remain visible & navigable for scooters/motorcycles, while blocking cars!
    allow_car = 0 if (mc_tag in ("no", "private") or (width_m > 0.0 and width_m < 1.9)) else 1

    # Private alleys & community driveways are displayed and reachable as destinations,
    # but tagged `restricted_lane` + 15 km/h so through-traffic routing avoids cutting through them.
    is_private_or_driveway = (
        acc_tag in ("private", "permit", "customers")
        or mv_tag in ("private", "permit", "customers")
        or (base_hw == "service" and svc_tag == "driveway")
    )
    if is_private_or_driveway and road_form == "normal" and not is_elevated and not is_ramp:
        road_form = "restricted_lane"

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

    # Speed limits (pre-parsed above; Taiwan standard ramp default = 40, alleys/lanes = 30)
    def_spd = 40 if is_ramp else (15 if is_private_or_driveway else DEFAULT_SPEED.get(road_class, 40))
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
_LEGACY_DAY_ROTATE = {
    "sun": "mon", "mon": "tue", "tue": "wed", "wed": "thu",
    "thu": "fri", "fri": "sat", "sat": "sun",
}
_CANON_DAY_ORDER = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]


def fix_migrated_weekday_shift(days: str | None) -> str:
    """Fix the -1 day ISO bitmask decode shift in legacy ShioriMaster.gpkg (`sun..thu` -> `mon..fri`, `fri,sat` -> `sat,sun`)."""
    if not days or days == "all":
        return "all"
    toks = [t.strip().lower() for t in days.split(",") if t.strip()]
    rotated = {_LEGACY_DAY_ROTATE.get(t, t) for t in toks}
    ordered = [d for d in _CANON_DAY_ORDER if d in rotated]
    if not ordered or len(ordered) == 7:
        return "all"
    return ",".join(ordered)


def parse_osm_time_intervals(raw_val: str) -> tuple[str, list[tuple[str, str]]]:
    """Parse OSM opening_hours / hour_on / hour_off / conditional time expressions into (days, [(HH:MM, HH:MM), ...])."""
    if not raw_val:
        return "all", []
    cl = raw_val.lower()
    # Ignore 24/7 permanent tags and heavy-vehicle dimensional conditionals (weight>6.5t, weightrating>15, height, etc.)
    if any(k in cl for k in ("24/7", "weight", "height", "width", "length", "axle")):
        return "all", []
    days = "all"
    if "mo-fr" in cl or "mon-fri" in cl:
        days = "mon,tue,wed,thu,fri"
    elif "mo-sa" in cl or "mon-sat" in cl:
        days = "mon,tue,wed,thu,fri,sat"
    elif "sa-su" in cl or "sa,su" in cl or "sat-sun" in cl:
        days = "sat,sun"
    elif re.search(r"\b(su|sun)\b", cl) and "mo" not in cl and "sa" not in cl:
        days = "sun"
    intervals: list[tuple[str, str]] = []
    for m in re.finditer(r"(\d{1,2}):(\d{2})\s*[-~～]\s*(\d{1,2}):(\d{2})", raw_val):
        h0, m0, h1, m1 = int(m.group(1)), int(m.group(2)), int(m.group(3)), int(m.group(4))
        if 0 <= h0 <= 24 and 0 <= h1 <= 24 and 0 <= m0 < 60 and 0 <= m1 < 60:
            intervals.append((f"{h0:02d}:{m0:02d}", f"{h1:02d}:{m1:02d}"))
    # Support shorthand integer hour ranges like `7-9`, `7-21`, `6-22`, `17-19`, `07-09,17-19`
    if not intervals:
        for m in re.finditer(r"(?<![:\d])(\d{1,2})\s*[-~～]\s*(\d{1,2})(?![:\d])", raw_val):
            h0, h1 = int(m.group(1)), int(m.group(2))
            if 0 <= h0 < h1 <= 24:
                intervals.append((f"{h0:02d}:00", f"{h1:02d}:00"))
    # Weekday-only conditional (e.g. `Mo-Fr;PH off`, `Sa-Su, PH`, `Su`) -> all-day on those weekdays
    if not intervals and days != "all":
        intervals.append(("00:00", "24:00"))
    return days, intervals


def parse_osm_conditional_restriction(raw_val: str) -> tuple[str, str, list[tuple[str, str]]] | None:
    """Parse OSM restriction:conditional like 'no_left_turn @ (Mo-Fr 07:00-09:00, 17:00-19:00)' -> (rtype, days, [(t0, t1), ...])."""
    if not raw_val or "@" not in raw_val:
        return None
    left, right = raw_val.split("@", 1)
    rtype = left.strip().lower()
    if not (rtype.startswith("no_") or rtype.startswith("only_")):
        return None
    cond = right.strip().strip("()")
    days, intervals = parse_osm_time_intervals(cond)
    if not intervals:
        return None
    return rtype, days, intervals


def parse_osm_hour_on_off(tags) -> tuple[str, list[tuple[str, str]]]:
    """Parse legacy OSM Taiwan restriction tags (`hour_on`/`hour_off`/`opening_hours`/`day_on`/`day_off`)."""
    oh = tags.get("opening_hours") or ""
    if oh:
        days, ivs = parse_osm_time_intervals(oh)
        if ivs:
            return days, ivs
    hon = (tags.get("hour_on") or tags.get("hours_on") or "").strip()
    hoff = (tags.get("hour_off") or tags.get("hours_off") or "").strip()
    if hon:
        # Case 1: hour_on itself holds full ranges like '7:00~9:00,17:00~19:00' or '07:00-09:00,17:00-19:00'
        days, ivs = parse_osm_time_intervals(hon)
        if ivs:
            return days, ivs
        # Case 2: paired hour_on='07:00;17:00' & hour_off='09:00;19:00'
        if hoff:
            ons = [t.strip() for t in re.split(r"[;,\s]+", hon) if t.strip()]
            offs = [t.strip() for t in re.split(r"[;,\s]+", hoff) if t.strip()]
            paired: list[tuple[str, str]] = []
            for a, b in zip(ons, offs):
                ma = re.match(r"^(\d{1,2})(?::(\d{2}))?$", a)
                mb = re.match(r"^(\d{1,2})(?::(\d{2}))?$", b)
                if ma and mb:
                    h0, m0 = int(ma.group(1)), int(ma.group(2) or 0)
                    h1, m1 = int(mb.group(1)), int(mb.group(2) or 0)
                    if 0 <= h0 <= 24 and 0 <= h1 <= 24 and 0 <= m0 < 60 and 0 <= m1 < 60:
                        paired.append((f"{h0:02d}:{m0:02d}", f"{h1:02d}:{m1:02d}"))
            if paired:
                day_str = f"{tags.get('day_on', '')}-{tags.get('day_off', '')}"
                days, _ = parse_osm_time_intervals(day_str)
                return days, paired
    return "all", []


def simplify_ring_deg(ring: list[tuple[float, float]], min_step_deg: float = 0.00004) -> list[tuple[float, float]]:
    """Light vertex thinning for huge OSM polygons (>200 pts) to keep basemap.pmtiles compact (~4m tolerance)."""
    if len(ring) <= 200:
        return ring
    out = [ring[0]]
    lx, ly = ring[0]
    min_d2 = min_step_deg * min_step_deg
    for pt in ring[1:-1]:
        dx, dy = pt[0] - lx, pt[1] - ly
        if dx * dx + dy * dy >= min_d2:
            out.append(pt)
            lx, ly = pt
    if out[-1] != ring[-1]:
        out.append(ring[-1])
    return out if len(out) >= 3 else ring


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

    # 2. C++-filtered highway ways & restriction relations (including restriction:conditional!)
    node_counts = collections.Counter()
    restrictions: list[dict] = []
    cond_restrictions_cnt = 0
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
            cond_raw = (
                obj.tags.get("restriction:conditional")
                or obj.tags.get("restriction:motorcar:conditional")
                or obj.tags.get("restriction:motorcycle:conditional")
                or ""
            )
            days = "all"
            intervals: list[tuple[str, str]] = []
            # Always prefer `restriction:conditional` when present — even if the OSM mapper ALSO tagged a plain
            # `restriction=no_right_turn` alongside `restriction:conditional=no_right_turn@(07:00-09:00; 17:00-19:00)`!
            parsed_c = parse_osm_conditional_restriction(cond_raw) if cond_raw else None
            if parsed_c:
                restr, days, intervals = parsed_c
                cond_restrictions_cnt += 1
            elif restr:
                # Also parse Taiwan OSM `hour_on`/`hours_on`/`hour_off`/`opening_hours` timed restrictions so they
                # are NEVER mistakenly stored as 24/7 permanent bans!
                h_days, h_ivs = parse_osm_hour_on_off(obj.tags)
                if h_ivs:
                    days, intervals = h_days, h_ivs
                    cond_restrictions_cnt += 1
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
            only_car = ("restriction:motorcar" in obj.tags or "restriction:motorcar:conditional" in obj.tags) and "restriction" not in obj.tags and "restriction:conditional" not in obj.tags
            only_moto = ("restriction:motorcycle" in obj.tags or "restriction:motorcycle:conditional" in obj.tags) and "restriction" not in obj.tags and "restriction:conditional" not in obj.tags
            applies_car = 0 if (only_moto or "motorcar" in exc) else 1
            # Taiwan traffic law: BigBike (>=250cc) follows all car turn restrictions!
            applies_bigbike = 1 if applies_car else (0 if ("motorcycle" in exc) else 1)
            applies_scooter = 0 if (only_car or "motorcycle" in exc or "moped" in exc) else 1
            restrictions.append({
                "restriction": restr,
                "from_ways": from_ways,
                "to_ways": to_ways,
                "via_nodes": via_nodes,
                "via_ways": via_ways,
                "applies_car": applies_car,
                "applies_bigbike": applies_bigbike,
                "applies_scooter": applies_scooter,
                "days": days,
                "intervals": intervals,
            })

    split_nodes = {nid for nid, cnt in node_counts.items() if cnt >= 2}
    print(
        f"[Pass 1A] Done in {time.time()-t0:.1f}s: drivable_ways={drivable_way_count:,}, "
        f"split_nodes={len(split_nodes):,}, osm_signals={len(signal_nodes):,}, "
        f"osm_restrictions={len(restrictions):,} (conditional={cond_restrictions_cnt:,})",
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
        # Precompute bounding boxes & fast endpoint arrays (approach = arriving at junction, entry = departing junction)
        self.end_grid: dict[tuple[int, int], list[tuple[int, bool, float, float, float]]] = collections.defaultdict(list)
        self.start_grid: dict[tuple[int, int], list[tuple[int, bool, float, float, float]]] = collections.defaultdict(list)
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

            # Index approach endpoints (arriving at junction) & entry endpoints (departing junction)
            ow = l["oneway"]
            if ow in ("both", "forward"):
                p1, p2 = pts[-2], pts[-1]
                brg = bearing_deg(p1[0], p1[1], p2[0], p2[1])
                self.end_grid[(int(math.floor(p2[0] * inv)), int(math.floor(p2[1] * inv)))].append(
                    (lid, True, p2[0], p2[1], brg)
                )
                s1, s2 = pts[0], pts[1]
                sbrg = bearing_deg(s1[0], s1[1], s2[0], s2[1])
                self.start_grid[(int(math.floor(s1[0] * inv)), int(math.floor(s1[1] * inv)))].append(
                    (lid, True, s1[0], s1[1], sbrg)
                )
            if ow in ("both", "backward"):
                p1, p2 = pts[1], pts[0]
                brg = bearing_deg(p1[0], p1[1], p2[0], p2[1])
                self.end_grid[(int(math.floor(p2[0] * inv)), int(math.floor(p2[1] * inv)))].append(
                    (lid, False, p2[0], p2[1], brg)
                )
                s1, s2 = pts[-1], pts[-2]
                sbrg = bearing_deg(s1[0], s1[1], s2[0], s2[1])
                self.start_grid[(int(math.floor(s1[0] * inv)), int(math.floor(s1[1] * inv)))].append(
                    (lid, False, s1[0], s1[1], sbrg)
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
        forbid_classes: set[str] | None = None,
        prefer_elevated: bool | None = None,
        prefer_tunnel: bool | None = None,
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
                    if forbid_classes is not None and l["road_class"] in forbid_classes:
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
                    layer_pen = 0.0
                    if prefer_elevated is not None and bool(l["is_elevated"]) != prefer_elevated:
                        layer_pen += 16.0
                    if prefer_tunnel is not None and bool(l["is_tunnel"]) != prefer_tunnel:
                        layer_pen += 18.0
                    for d_str, off_m, brg in dirs:
                        adiff = 0.0
                        if heading is not None:
                            adiff = angle_diff_deg(heading, brg)
                            if adiff > max_angle_deg:
                                continue
                        score = dist + 0.45 * adiff - name_bonus + layer_pen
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
        prefer_name: str = "",
        require_name_beyond_m: float = 999.0,
        forbid_elevated_hwy: bool = False,
        prefer_elevated: bool | None = None,
        prefer_tunnel: bool | None = None,
        prefer_ramp: bool | None = None,
        prefer_car: bool | None = None,
    ) -> tuple[int, str] | None:
        inv = 1.0 / self.cell_m
        gx = int(math.floor(x * inv))
        gy = int(math.floor(y * inv))
        pref_norm = norm_road_name(prefer_name) if prefer_name else ""
        best = None
        best_score = 1e18
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for lid, is_fwd, ex, ey, brg in self.end_grid.get((gx + dx, gy + dy), ()):
                    l = self.links[lid]
                    if require_scooter is not None and bool(l["allow_scooter"]) != require_scooter:
                        continue
                    if forbid_elevated_hwy:
                        if l["road_class"] == "freeway" and not l["is_ramp"]:
                            continue
                        if l["road_class"] == "expressway" and l["is_elevated"] and not l["is_ramp"]:
                            continue
                        if l["is_tunnel"]:
                            continue
                    dist = math.hypot(x - ex, y - ey)
                    if dist > max_dist_m:
                        continue
                    adiff = angle_diff_deg(heading, brg)
                    if adiff > max_angle_deg:
                        continue
                    name_match = bool(pref_norm and l["name_norm"] and (pref_norm in l["name_norm"] or l["name_norm"] in pref_norm))
                    if dist > require_name_beyond_m and not name_match:
                        continue
                    layer_pen = 0.0
                    if prefer_elevated is not None and bool(l["is_elevated"]) != prefer_elevated:
                        layer_pen += 18.0
                    if prefer_tunnel is not None and bool(l["is_tunnel"]) != prefer_tunnel:
                        layer_pen += 18.0
                    if prefer_ramp is not None and bool(l["is_ramp"]) != prefer_ramp:
                        layer_pen += 10.0
                    if prefer_car is True and not l["allow_car"]:
                        layer_pen += 24.0
                    score = dist + 0.5 * adiff - (14.0 if name_match else 0.0) + layer_pen
                    if require_scooter is True and l["road_form"] == "slow_lane":
                        score -= 4.0
                    if score < best_score:
                        best_score = score
                        best = (lid, "forward" if is_fwd else "backward")
        return best

    def match_entry_endpoint(
        self,
        x: float,
        y: float,
        heading: float,
        max_dist_m: float = 35.0,
        max_angle_deg: float = 40.0,
        prefer_name: str = "",
        require_name_beyond_m: float = 999.0,
    ) -> tuple[int, bool] | None:
        """Match an OSM link starting near (x, y) departing along heading. Returns (link_id, is_fwd)."""
        inv = 1.0 / self.cell_m
        gx = int(math.floor(x * inv))
        gy = int(math.floor(y * inv))
        pref_norm = norm_road_name(prefer_name) if prefer_name else ""
        best = None
        best_score = 1e18
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for lid, is_fwd, sx, sy, brg in self.start_grid.get((gx + dx, gy + dy), ()):
                    dist = math.hypot(x - sx, y - sy)
                    if dist > max_dist_m:
                        continue
                    adiff = angle_diff_deg(heading, brg)
                    if adiff > max_angle_deg:
                        continue
                    l = self.links[lid]
                    name_match = bool(pref_norm and l["name_norm"] and (pref_norm in l["name_norm"] or l["name_norm"] in pref_norm))
                    if dist > require_name_beyond_m and not name_match:
                        continue
                    score = dist + 0.5 * adiff - (14.0 if name_match else 0.0)
                    if score < best_score:
                        best_score = score
                        best = (lid, is_fwd)
        return best

    def has_parallel_scooter_road(
        self,
        lid: int,
        x: float,
        y: float,
        brg: float,
        radius_m: float = 70.0,
        same_name_norm: str = "",
    ) -> bool:
        """True only if a parallel scooter-allowed carriageway of the SAME boulevard (or explicit slow/frontage lane) exists nearby."""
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
                    # CRITICAL: Never treat a residential street or side alley (巷/弄) as a parallel slow lane!
                    if cl["road_class"] not in ("highway", "arterial", "major_road", "minor_road", "collector"):
                        continue
                    cn = cl["name_norm"]
                    if "巷" in cn or "弄" in cn:
                        continue
                    if same_name_norm:
                        is_same_blvd = bool(cn and (cn == same_name_norm or (cn.startswith(same_name_norm) and ("慢車道" in cn or "側車道" in cn))))
                        is_explicit_slow = cl["road_form"] in ("slow_lane", "frontage_road")
                        if not (is_same_blvd or is_explicit_slow):
                            continue
                    dist, _, cbrg = self._project_point_to_link(x, y, cl["pts97"])
                    if dist <= radius_m:
                        if angle_diff_deg(brg, cbrg) <= 30.0 or (cl["oneway"] == "both" and angle_diff_deg(brg, (cbrg + 180.0) % 360.0) <= 30.0):
                            return True
        return False


# =============================================================================
# Graph Cleanup: Island Pruning, Ramp Access/Ref Inheritance & Under-Viaduct Tagging
# =============================================================================
def prune_disconnected_islands(
    nodes: list[tuple[int, int, float, float]],
    links: list[dict],
    way_to_links: dict[int, list[tuple[int, int, int]]],
    osm_nid_to_id: dict[int, int],
    min_component_nodes: int = 30,
) -> tuple[list[tuple[int, int, float, float]], list[dict], dict[int, list[tuple[int, int, int]]], dict[int, int], dict]:
    """Remove disconnected micro-islands (< min_component_nodes) while keeping Taiwan main island & all major offshore islands."""
    t0 = time.time()
    n_nodes = len(nodes)
    undir: list[list[int]] = [[] for _ in range(n_nodes)]
    for l in links:
        u, v = l["from_node"], l["to_node"]
        undir[u].append(v)
        undir[v].append(u)

    comp_id = [-1] * n_nodes
    comp_sizes: list[int] = []
    cid = 0
    for start in range(n_nodes):
        if comp_id[start] != -1:
            continue
        q = collections.deque([start])
        comp_id[start] = cid
        cnt = 0
        while q:
            cur = q.popleft()
            cnt += 1
            for nb in undir[cur]:
                if comp_id[nb] == -1:
                    comp_id[nb] = cid
                    q.append(nb)
        comp_sizes.append(cnt)
        cid += 1

    keep_comps = {i for i, sz in enumerate(comp_sizes) if sz >= min_component_nodes}
    pruned_comps = len(comp_sizes) - len(keep_comps)

    # Prune ONLY genuine underground/covered unnamed dead-end garage spurs (<= 80m, e.g. Taipei 101 B1 ramp).
    # Keep ALL surface alleys and service lanes intact so real unnamed alleys & driveways are never lost;
    # main-road GPS snap priority over unnamed service lanes is handled cleanly in ShioriMapCore snapToRoad().
    node_deg = [len(nb) for nb in undir]
    dropped_spurs: set[int] = set()
    for l in links:
        if l["road_class"] != "lane" or l["name_norm"]:
            continue
        u, v = l["from_node"], l["to_node"]
        du, dv = node_deg[u], node_deg[v]
        if (du == 1) == (dv == 1):  # not a single-ended dead-end spur
            continue
        if l["is_tunnel"] and l["length_m"] <= 80:
            dropped_spurs.add(l["link_id"])

    # Determine surviving nodes (referenced by at least one kept non-spur link)
    used_nodes = [False] * n_nodes
    for l in links:
        if l["link_id"] in dropped_spurs:
            continue
        u, v = l["from_node"], l["to_node"]
        if comp_id[u] in keep_comps and comp_id[v] in keep_comps:
            used_nodes[u] = True
            used_nodes[v] = True

    # Compact surviving nodes & links sequentially
    old_to_new_node = [-1] * n_nodes
    new_nodes: list[tuple[int, int, float, float]] = []
    for i, nd in enumerate(nodes):
        if used_nodes[i]:
            old_to_new_node[i] = len(new_nodes)
            new_nodes.append(nd)

    old_to_new_link = [-1] * len(links)
    new_links: list[dict] = []
    for l in links:
        if l["link_id"] in dropped_spurs:
            continue
        nu = old_to_new_node[l["from_node"]]
        nv = old_to_new_node[l["to_node"]]
        if nu >= 0 and nv >= 0:
            new_lid = len(new_links)
            old_to_new_link[l["link_id"]] = new_lid
            l["link_id"] = new_lid
            l["from_node"] = nu
            l["to_node"] = nv
            new_links.append(l)

    new_osm_nid = {k: old_to_new_node[v] for k, v in osm_nid_to_id.items() if old_to_new_node[v] >= 0}
    new_way_to_links: dict[int, list[tuple[int, int, int]]] = {}
    for wid, items in way_to_links.items():
        mapped = []
        for old_lid, u, v in items:
            nlid = old_to_new_link[old_lid]
            if nlid >= 0:
                mapped.append((nlid, old_to_new_node[u], old_to_new_node[v]))
        if mapped:
            new_way_to_links[wid] = mapped

    kept_sorted = sorted((sz for i, sz in enumerate(comp_sizes) if i in keep_comps), reverse=True)
    pruned_links = len(links) - len(new_links)
    pruned_nodes = len(nodes) - len(new_nodes)
    print(
        f"[Prune] Removed {pruned_comps:,} disconnected islands + {len(dropped_spurs):,} unnamed garage/service spurs "
        f"({pruned_nodes:,} nodes, {pruned_links:,} links) in {time.time()-t0:.1f}s; kept {len(keep_comps)} components (top={kept_sorted[:8]})",
        flush=True,
    )
    return new_nodes, new_links, new_way_to_links, new_osm_nid, {
        "islands_pruned": pruned_comps,
        "spurs_pruned": len(dropped_spurs),
        "nodes_pruned": pruned_nodes,
        "links_pruned": pruned_links,
        "components_kept": len(keep_comps),
    }


def propagate_ramp_access_and_refs(links: list[dict]) -> dict:
    """Propagate freeway/expressway access restrictions & route_ref into connected ramps & unnamed ramps."""
    t0 = time.time()
    node_to_links: dict[int, list[int]] = collections.defaultdict(list)
    for l in links:
        node_to_links[l["from_node"]].append(l["link_id"])
        node_to_links[l["to_node"]].append(l["link_id"])

    def is_ramp_like(l: dict) -> bool:
        return bool(l["is_ramp"] or "匝道" in l["name_norm"])

    # Seed BFS from non-ramp freeway / expressway / scooter-banned viaduct links
    q: collections.deque[tuple[int, str, str, int, int]] = collections.deque()
    visited_tier: dict[int, int] = {}  # lid -> 0=freeway, 1=expressway, 2=viaduct

    for l in links:
        if l["is_ramp"]:
            continue
        lid = l["link_id"]
        if l["road_class"] == "freeway":
            q.append((lid, "freeway", l["route_ref"], l["allow_bigbike"], 0))
            visited_tier[lid] = 0
        elif l["road_class"] == "expressway":
            q.append((lid, "expressway", l["route_ref"], l["allow_bigbike"], 0))
            visited_tier[lid] = 1
        elif l["is_elevated"] and not l["allow_scooter"] and l["road_form"] in ("arterial_viaduct", "expressway_viaduct"):
            q.append((lid, "viaduct", l["route_ref"], l["allow_bigbike"], 0))
            visited_tier[lid] = 2

    ramps_scooter_fixed = 0
    ramps_ref_fixed = 0
    ramps_name_fixed = 0

    while q:
        cur_lid, kind, ref, bigbike_ok, depth = q.popleft()
        if depth >= 14:
            continue
        cl = links[cur_lid]
        cur_tier = 0 if kind == "freeway" else (1 if kind == "expressway" else 2)
        for nd in (cl["from_node"], cl["to_node"]):
            for nlid in node_to_links.get(nd, ()):
                if nlid == cur_lid:
                    continue
                nl = links[nlid]
                if not is_ramp_like(nl):
                    continue
                if visited_tier.get(nlid, 99) <= cur_tier:
                    continue
                visited_tier[nlid] = cur_tier
                if nl["allow_scooter"] == 1:
                    nl["allow_scooter"] = 0
                    ramps_scooter_fixed += 1
                if kind == "freeway":
                    nl["freeway_connected"] = 1
                    nl["allow_bigbike"] = bigbike_ok
                    if nl["road_form"] in ("normal", "interchange_ramp"):
                        nl["road_form"] = "freeway_ramp"
                elif kind in ("expressway", "viaduct"):
                    if nl["road_form"] == "normal":
                        nl["road_form"] = "interchange_ramp"
                if ref and not nl["route_ref"]:
                    nl["route_ref"] = ref
                    ramps_ref_fixed += 1
                if not nl["name"] and (nl["route_ref"] or ref):
                    use_ref = nl["route_ref"] or ref
                    nl["name"] = f"{use_ref}匝道"
                    nl["name_norm"] = norm_road_name(nl["name"])
                    ramps_name_fixed += 1
                q.append((nlid, kind, nl["route_ref"] or ref, bigbike_ok, depth + 1))

    print(
        f"[Ramps] Propagated freeway/expressway rules in {time.time()-t0:.1f}s: "
        f"scooter_blocked={ramps_scooter_fixed:,}, refs_filled={ramps_ref_fixed:,}, names_filled={ramps_name_fixed:,}",
        flush=True,
    )
    return {
        "ramps_scooter_fixed": ramps_scooter_fixed,
        "ramps_ref_fixed": ramps_ref_fixed,
        "ramps_name_fixed": ramps_name_fixed,
    }


def tag_under_viaduct_links(links: list[dict]) -> int:
    """Geometrically tag ground-level roads running directly beneath elevated viaducts/expressways as under_viaduct."""
    t0 = time.time()
    cell = 50.0
    inv = 1.0 / cell
    vgrid: dict[tuple[int, int], list[tuple[float, float, float, float, float]]] = collections.defaultdict(list)
    for l in links:
        if not l["is_elevated"] or l["is_tunnel"]:
            continue
        if l["road_class"] not in ("freeway", "expressway") and l["road_form"] not in ("arterial_viaduct", "freeway_viaduct", "expressway_viaduct"):
            continue
        pts = l["pts97"]
        for i in range(len(pts) - 1):
            x0, y0 = pts[i]
            x1, y1 = pts[i + 1]
            seg_len = math.hypot(x1 - x0, y1 - y0)
            if seg_len < 2.0:
                continue
            brg = bearing_deg(x0, y0, x1, y1)
            gx0 = int(math.floor(min(x0, x1) * inv))
            gx1 = int(math.floor(max(x0, x1) * inv))
            gy0 = int(math.floor(min(y0, y1) * inv))
            gy1 = int(math.floor(max(y0, y1) * inv))
            if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
                seg_rec = (x0, y0, x1, y1, brg)
                for gx in range(gx0, gx1 + 1):
                    for gy in range(gy0, gy1 + 1):
                        vgrid[(gx, gy)].append(seg_rec)

    tagged = 0
    ground_classes = {"highway", "arterial", "major_road", "minor_road", "collector"}
    max_d2 = 28.0 * 28.0
    for l in links:
        if l["is_elevated"] or l["is_tunnel"] or l["is_ramp"]:
            continue
        if l["road_class"] not in ground_classes or l["road_form"] != "normal":
            continue
        pts = l["pts97"]
        mid_i = max(1, len(pts) // 2)
        mx = 0.5 * (pts[mid_i - 1][0] + pts[mid_i][0])
        my = 0.5 * (pts[mid_i - 1][1] + pts[mid_i][1])
        mbrg = bearing_deg(pts[mid_i - 1][0], pts[mid_i - 1][1], pts[mid_i][0], pts[mid_i][1])
        gx = int(math.floor(mx * inv))
        gy = int(math.floor(my * inv))
        hit = False
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                segs = vgrid.get((gx + dx, gy + dy))
                if not segs:
                    continue
                for x0, y0, x1, y1, vbrg in segs:
                    ad = angle_diff_deg(mbrg, vbrg)
                    if ad > 25.0 and abs(180.0 - ad) > 25.0:
                        continue
                    sdx, sdy = x1 - x0, y1 - y0
                    l2 = sdx * sdx + sdy * sdy
                    t = max(0.0, min(1.0, ((mx - x0) * sdx + (my - y0) * sdy) / l2))
                    px, py = x0 + t * sdx, y0 + t * sdy
                    if (mx - px) ** 2 + (my - py) ** 2 <= max_d2:
                        hit = True
                        break
                if hit:
                    break
            if hit:
                break
        if hit:
            l["road_form"] = "under_viaduct"
            tagged += 1

    print(f"[UnderViaduct] Geometrically tagged {tagged:,} under_viaduct surface links in {time.time()-t0:.1f}s", flush=True)
    return tagged


def extract_osm_areas(
    pbf_path: str, legacy_path: str
) -> tuple[list[tuple[int, str, bytes]], list[tuple[str, str, bytes]], list[tuple[tuple[float, float, float, float], list[list[list[tuple[float, float]]]]]]]:
    """Single-pass pyosmium area extractor producing:
      1. Native OSM Taiwan 368 district/township admin_polygons (admin_level 4/7/8)
      2. Native OSM Taiwan detail basemap_polygons (water, park, greenery, sports, school, hospital, urban_area, etc.)
      3. Native OSM highway=services / rest_area polygons for freeway service_area tagging!
    """
    t0 = time.time()
    print("[Areas] Extracting native OSM admin_polygons + detail basemap_polygons + service_areas...", flush=True)
    l4_counties: list[tuple[str, tuple[float, float, float, float], list[list[list[tuple[float, float]]]]]] = []
    l78_towns: list[tuple[str, str, tuple[float, float, float, float], list[list[list[tuple[float, float]]]]]] = []
    service_area_polys: list[tuple[tuple[float, float, float, float], list[list[list[tuple[float, float]]]]]] = []
    basemap_detail_rows: list[tuple[str, str, bytes]] = []
    bm_counts = collections.Counter()

    def area_to_polys(area_obj, simplify: bool = False) -> tuple[tuple[float, float, float, float], list[list[list[tuple[float, float]]]]]:
        polys = []
        minx, maxx, miny, maxy = 1e18, -1e18, 1e18, -1e18
        for outer in area_obj.outer_rings():
            oring = [(n.lon, n.lat) for n in outer if n.location.valid()]
            if len(oring) < 3:
                continue
            if simplify:
                oring = simplify_ring_deg(oring, 0.00004)
            for lon, lat in oring:
                if lon < minx: minx = lon
                if lon > maxx: maxx = lon
                if lat < miny: miny = lat
                if lat > maxy: maxy = lat
            rings = [oring]
            for inner in area_obj.inner_rings(outer):
                iring = [(n.lon, n.lat) for n in inner if n.location.valid()]
                if len(iring) >= 3:
                    if simplify:
                        iring = simplify_ring_deg(iring, 0.00004)
                    rings.append(iring)
            polys.append(rings)
        return (minx, maxx, miny, maxy), polys

    for obj in (
        osmium.FileProcessor(pbf_path)
        .with_locations("flex_mem")
        .with_areas()
        .with_filter(osmium.filter.EntityFilter(osmium.osm.AREA))
        .with_filter(osmium.filter.KeyFilter("boundary", "highway", "natural", "waterway", "leisure", "landuse", "amenity", "aeroway"))
    ):
        tags = obj.tags
        # 1. Administrative boundaries (relations only)
        if tags.get("boundary") == "administrative" and not obj.from_way():
            lvl = tags.get("admin_level", "")
            if lvl in ("4", "7", "8"):
                name = normalize_taiwan_display_name(
                    tags.get("name:zh-Hant") or tags.get("name:zh") or tags.get("name") or ""
                )
                if name:
                    bb, polys = area_to_polys(obj, simplify=False)
                    if polys:
                        cx = 0.5 * (bb[0] + bb[1])
                        cy = 0.5 * (bb[2] + bb[3])
                        if 117.5 <= cx <= 123.0 and 21.5 <= cy <= 26.8:
                            if lvl == "4":
                                l4_counties.append((name, bb, polys))
                            else:
                                is_in = normalize_taiwan_display_name(tags.get("is_in", ""))
                                l78_towns.append((name, is_in, bb, polys))
            continue

        # 2. Freeway service areas / rest areas
        if tags.get("highway") in ("services", "rest_area"):
            bb, polys = area_to_polys(obj, simplify=False)
            if polys:
                cx = 0.5 * (bb[0] + bb[1])
                cy = 0.5 * (bb[2] + bb[3])
                if 117.5 <= cx <= 123.0 and 21.5 <= cy <= 26.8:
                    service_area_polys.append((bb, polys))
            continue

        # 3. Native OSM detail basemap polygons (water, parks, greenery, schools, hospitals, sports, urban, industrial, airports)
        nat = tags.get("natural", "")
        ww = tags.get("waterway", "")
        lei = tags.get("leisure", "")
        lu = tags.get("landuse", "")
        am = tags.get("amenity", "")
        aw = tags.get("aeroway", "")
        land_cls = ""
        if nat == "water" or ww == "riverbank" or lu in ("reservoir", "basin"):
            wtype_tag = tags.get("water", "")
            land_cls = "water_river" if (ww == "riverbank" or wtype_tag in ("river", "canal", "stream", "drain")) else "water_lake"
        elif lei in ("park", "garden", "nature_reserve", "recreation_ground") or lu == "recreation_ground":
            land_cls = "park"
        elif nat in ("wood", "scrub", "grassland", "wetland") or lu in ("forest", "grass", "meadow", "orchard", "village_green"):
            land_cls = "greenery"
        elif lei in ("pitch", "stadium", "sports_centre", "golf_course", "track"):
            land_cls = "sports"
        elif am in ("school", "university", "college", "kindergarten"):
            land_cls = "school"
        elif am in ("hospital", "clinic"):
            land_cls = "hospital"
        elif am in ("townhall", "courthouse", "police", "fire_station", "public_building"):
            land_cls = "government"
        elif lu in ("commercial", "retail"):
            land_cls = "commercial"
        elif lu == "industrial":
            land_cls = "industrial"
        elif lu == "residential":
            land_cls = "urban_area"
        elif aw in ("aerodrome", "apron", "runway", "terminal"):
            land_cls = "airport"

        if not land_cls:
            continue
        bb, polys = area_to_polys(obj, simplify=True)
        if not polys:
            continue
        cx = 0.5 * (bb[0] + bb[1])
        cy = 0.5 * (bb[2] + bb[3])
        if not (117.5 <= cx <= 123.0 and 21.5 <= cy <= 26.8):
            continue
        # Skip degenerate giant polygons (> 1.2 deg span)
        if (bb[1] - bb[0]) > 1.2 or (bb[3] - bb[2]) > 1.2:
            continue
        blob = encode_gpkg_polygons(polys)
        if blob:
            basemap_detail_rows.append((land_cls, "detail", blob))
            bm_counts[land_cls] += 1

    # Load legacy admin_regions as fallback county lookup (for Kaohsiung L4 gap & coastal islands)
    town_to_fulls: dict[str, list[str]] = collections.defaultdict(list)
    if legacy_path and os.path.exists(legacy_path):
        lcon = sqlite3.connect(f"file:{legacy_path}?mode=ro", uri=True)
        for tname, fname in lcon.execute("SELECT name, full_name FROM admin_regions WHERE level != 'county'"):
            tn = normalize_taiwan_display_name(tname or "")
            fn = normalize_taiwan_display_name(fname or "")
            if tn and fn and fn not in town_to_fulls[tn]:
                town_to_fulls[tn].append(fn)
        lcon.close()

    def pick_interior_point(polys: list[list[list[tuple[float, float]]]]) -> tuple[float, float]:
        best_ring = max((p[0] for p in polys), key=len)
        sx = sum(p[0] for p in best_ring) / len(best_ring)
        sy = sum(p[1] for p in best_ring) / len(best_ring)
        if point_in_polys(sx, sy, polys):
            return sx, sy
        xs = [p[0] for p in best_ring]
        ys = [p[1] for p in best_ring]
        x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
        for fx in (0.5, 0.35, 0.65, 0.25, 0.75):
            for fy in (0.5, 0.35, 0.65, 0.25, 0.75):
                px = x0 + fx * (x1 - x0)
                py = y0 + fy * (y1 - y0)
                if point_in_polys(px, py, polys):
                    return px, py
        return best_ring[0]

    admin_rows: list[tuple[int, str, bytes]] = []
    pid = 0
    for tname, is_in, bb, polys in l78_towns:
        px, py = pick_interior_point(polys)
        county = ""
        for cname, cbb, cpolys in l4_counties:
            if cbb[0] <= px <= cbb[1] and cbb[2] <= py <= cbb[3]:
                if point_in_polys(px, py, cpolys):
                    county = cname
                    break
        if county:
            full_name = f"{county}{tname}" if not tname.startswith(county) else tname
        else:
            cands = town_to_fulls.get(tname, [])
            if len(cands) == 1:
                full_name = cands[0]
            elif is_in:
                m_c = re.search(r"([台臺北新桃竹苗中彰投雲嘉南高屏宜花東澎金連][^\s,]{1,2}[縣市])", is_in)
                full_name = f"{normalize_taiwan_display_name(m_c.group(1))}{tname}" if m_c else (cands[0] if cands else tname)
            elif cands:
                full_name = cands[0]
            else:
                full_name = f"高雄市{tname}" if (22.4 <= py <= 23.5 and 120.1 <= px <= 121.1) else tname

        blob = encode_gpkg_polygons(polys)
        if not blob:
            continue
        pid += 1
        admin_rows.append((pid, full_name, blob))

    print(
        f"[Areas] Extracted in {time.time()-t0:.1f}s: admin_polygons={len(admin_rows):,}, "
        f"detail_basemap_polygons={len(basemap_detail_rows):,} ({dict(bm_counts)}), service_areas={len(service_area_polys):,}",
        flush=True,
    )
    return admin_rows, basemap_detail_rows, service_area_polys


def tag_osm_service_area_links(
    links: list[dict],
    service_area_polys: list[tuple[tuple[float, float, float, float], list[list[list[tuple[float, float]]]]]],
) -> int:
    """Tag OSM road links inside highway=services / rest_area polygons as road_form='service_area' (enables 300s bypass penalty!)."""
    if not service_area_polys:
        return 0
    tagged = 0
    for l in links:
        # Never tag mainline freeway itself as service_area (only ramps/internal service roads!)
        if l["road_class"] == "freeway" and not l["is_ramp"]:
            continue
        c = l["coords"]
        mid_i = max(1, len(c) // 2)
        mx = 0.5 * (c[mid_i - 1][0] + c[mid_i][0])
        my = 0.5 * (c[mid_i - 1][1] + c[mid_i][1])
        for bb, polys in service_area_polys:
            if bb[0] <= mx <= bb[1] and bb[2] <= my <= bb[3]:
                if point_in_polys(mx, my, polys):
                    l["road_form"] = "service_area"
                    tagged += 1
                    break
    print(f"[ServiceArea] Tagged {tagged:,} OSM links inside {len(service_area_polys)} freeway service/rest areas", flush=True)
    return tagged


def smooth_road_forms_and_traffic(links: list[dict]) -> dict:
    """Fill 1-2 link OSM crosswalk/alley split gaps in fast_lane, slow_lane, under_viaduct, service_area & 15-min offline traffic."""
    t0 = time.time()
    node_links: dict[int, list[int]] = collections.defaultdict(list)
    for l in links:
        node_links[l["from_node"]].append(l["link_id"])
        node_links[l["to_node"]].append(l["link_id"])

    form_filled = collections.Counter()
    target_forms = ("fast_lane", "slow_lane", "under_viaduct", "service_area")
    for _pass in range(2):
        updates: list[tuple[int, str]] = []
        for l in links:
            if l["road_form"] != "normal" or l["is_elevated"] or l["is_tunnel"]:
                continue
            if l["length_m"] > 150:
                continue
            u, v = l["from_node"], l["to_node"]
            nm = l["name_norm"]
            # Check forms touching u and v with matching road name & scooter access
            u_forms = set()
            for nb_id in node_links[u]:
                if nb_id == l["link_id"]:
                    continue
                nb = links[nb_id]
                if nb["road_form"] in target_forms and (nb["road_form"] == "service_area" or (nm and nb["name_norm"] == nm and nb["allow_scooter"] == l["allow_scooter"])):
                    u_forms.add(nb["road_form"])
            if not u_forms:
                continue
            for nb_id in node_links[v]:
                if nb_id == l["link_id"]:
                    continue
                nb = links[nb_id]
                if nb["road_form"] in u_forms and (nb["road_form"] == "service_area" or (nm and nb["name_norm"] == nm and nb["allow_scooter"] == l["allow_scooter"])):
                    updates.append((l["link_id"], nb["road_form"]))
                    break
        for lid, rf in updates:
            links[lid]["road_form"] = rf
            form_filled[rf] += 1

    # Smooth 15-min offline traffic gaps on OSM-split major corridors (same road name or same freeway/expressway ref)
    major_classes = {"freeway", "expressway", "highway", "arterial", "major_road", "minor_road", "collector"}
    traffic_filled = 0
    for _pass in range(2):
        t_updates: list[tuple[int, int, int, int, int]] = []
        for l in links:
            if (l["traffic_tracked_fwd"] or l["traffic_tracked_bwd"]) or l["road_class"] not in major_classes:
                continue
            if l["length_m"] > 350:
                continue
            u, v = l["from_node"], l["to_node"]
            nm = l["name_norm"]
            ref = l["route_ref"]
            if not nm and not ref:
                continue
            u_src = None
            for nb_id in node_links[u]:
                if nb_id == l["link_id"]:
                    continue
                nb = links[nb_id]
                if (nb["traffic_tracked_fwd"] or nb["traffic_tracked_bwd"]) and (
                    (nm and nb["name_norm"] == nm) or (ref and nb["route_ref"] == ref)
                ):
                    u_src = nb
                    break
            if u_src is None:
                continue
            v_ok = False
            for nb_id in node_links[v]:
                if nb_id == l["link_id"]:
                    continue
                nb = links[nb_id]
                if (nb["traffic_tracked_fwd"] or nb["traffic_tracked_bwd"]) and (
                    (nm and nb["name_norm"] == nm) or (ref and nb["route_ref"] == ref)
                ):
                    v_ok = True
                    break
            if v_ok:
                tf = 1 if l["oneway"] in ("both", "forward") and (u_src["traffic_tracked_fwd"] or u_src["traffic_tracked_bwd"]) else 0
                tb = 1 if l["oneway"] in ("both", "backward") and (u_src["traffic_tracked_bwd"] or u_src["traffic_tracked_fwd"]) else 0
                if tf or tb:
                    t_updates.append((l["link_id"], tf, tb, u_src["traffic_region_tier"], u_src["traffic_profile_slot"]))
        for lid, tf, tb, tier, slot in t_updates:
            links[lid]["traffic_tracked_fwd"] = tf
            links[lid]["traffic_tracked_bwd"] = tb
            links[lid]["traffic_region_tier"] = tier
            links[lid]["traffic_profile_slot"] = slot
            traffic_filled += 1

    print(
        f"[Smooth] Filled OSM split gaps in {time.time()-t0:.1f}s: "
        f"road_forms={dict(form_filled)}, traffic_links+{traffic_filled:,}",
        flush=True,
    )
    return {"road_forms_smoothed": dict(form_filled), "traffic_links_smoothed": traffic_filled}


def estimate_building_height_from_area(area_m2: float, bclass: str, fid: int) -> float:
    """Calibrate missing Overture 3D building heights using planar footprint area (m2) & building class."""
    is_ind = (bclass == "industrial")
    if area_m2 < 45.0:
        base = 4.2
    elif area_m2 < 95.0:
        base = 6.8
    elif area_m2 < 170.0:
        base = 9.6 if not is_ind else 7.5
    elif area_m2 < 320.0:
        base = 13.5 if not is_ind else 9.0
    elif area_m2 < 650.0:
        base = 16.8 if not is_ind else 10.5
    elif area_m2 < 1500.0:
        base = 22.0 if not is_ind else 11.5
    else:
        base = 26.5 if not is_ind else 12.5
    # Subtle deterministic variation (+/- 0.6m) for organic roof skylines
    jitter = ((fid % 5) - 2) * 0.3
    return round(max(3.5, base + jitter), 1)


def load_legacy_building_heights(legacy_path: str) -> dict[int, list[tuple[float, float, float]]]:
    """Load legacy basemap_buildings centroids & real heights into a fast 0.0005-deg (~55m) spatial grid for Overture height fusion."""
    t0 = time.time()
    print(f"[Buildings] Indexing legacy building heights from {legacy_path}...", flush=True)
    lcon = sqlite3.connect(f"file:{legacy_path}?mode=ro", uri=True)
    lcur = lcon.cursor()
    grid: dict[int, list[tuple[float, float, float]]] = collections.defaultdict(list)
    unpack_i = struct.unpack_from
    count = 0
    for hm, gblob in lcur.execute("SELECT height_m, geom FROM basemap_buildings WHERE height_m > 0"):
        if not gblob or len(gblob) < 29:
            continue
        pos = skip_gpkg_hdr(gblob)
        if pos + 29 > len(gblob):
            continue
        wtype = unpack_i("<I", gblob, pos + 1)[0]
        if wtype == 3:
            npts = unpack_i("<I", gblob, pos + 9)[0]
            ring_off = pos + 13
        elif wtype == 6 and pos + 22 <= len(gblob):
            # MultiPolygon -> read first polygon outer ring
            npts = unpack_i("<I", gblob, pos + 18)[0]
            ring_off = pos + 22
        else:
            continue
        if npts < 3 or ring_off + npts * 16 > len(gblob):
            continue
        k_end = npts - 1 if npts > 3 else npts
        sx, sy = 0.0, 0.0
        off = ring_off
        for _ in range(k_end):
            vx, vy = unpack_i("<dd", gblob, off)
            sx += vx
            sy += vy
            off += 16
        cx = sx / k_end
        cy = sy / k_end
        key = (int(cx * 2000.0) << 20) | int(cy * 2000.0)
        grid[key].append((cx, cy, float(hm)))
        count += 1
    lcon.close()
    print(f"[Buildings] Indexed {count:,} legacy building heights ({len(grid):,} cells) in {time.time()-t0:.1f}s", flush=True)
    return grid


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
    time_window_pool: list[tuple[int, str, str, str, str]],
) -> tuple[list[tuple], int]:
    """Resolve OSM native turn restrictions including restriction:conditional & via_ways!"""
    out_rows = []
    seen_keys = set()
    cond_resolved = 0

    # Index existing time windows by (date_from, date_to, time_from, time_to)
    tw_map: dict[tuple[str, str, str, str], int] = {
        (d0, d1, t0, t1): wid for wid, d0, d1, t0, t1 in time_window_pool
    }
    next_wid = max((w[0] for w in time_window_pool), default=0) + 1

    def intern_intervals(intervals: list[tuple[str, str]]) -> str:
        nonlocal next_wid
        if not intervals:
            return ""
        wids = []
        for t0, t1 in intervals[:4]:
            key = ("01-01", "12-31", t0, t1)
            wid = tw_map.get(key)
            if wid is None:
                wid = next_wid
                next_wid += 1
                tw_map[key] = wid
                time_window_pool.append((wid, "01-01", "12-31", t0, t1))
            if wid not in wids:
                wids.append(wid)
        return ",".join(str(x) for x in wids)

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
        days = r.get("days") or "all"
        tw_ids = intern_intervals(r.get("intervals") or [])
        is_cond = bool(tw_ids)

        if r["via_nodes"]:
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
                    if tlid == flid:
                        continue
                    # Guard against bad OSM permanent same-road straight-ahead blocks on non-turn-bay links
                    if not is_cond and days in ("", "all"):
                        l0, l1 = links[flid], links[tlid]
                        if l0["road_form"] != "turn_bay" and l0["name_norm"] and l0["name_norm"] == l1["name_norm"]:
                            p0, p1 = l0["pts97"], l1["pts97"]
                            b0 = bearing_deg(p0[-2][0], p0[-2][1], p0[-1][0], p0[-1][1]) if ffwd else bearing_deg(p0[1][0], p0[1][1], p0[0][0], p0[0][1])
                            b1 = bearing_deg(p1[0][0], p1[0][1], p1[1][0], p1[1][1]) if tfwd else bearing_deg(p1[-1][0], p1[-1][1], p1[-2][0], p1[-2][1])
                            if abs((b1 - b0 + 540.0) % 360.0 - 180.0) < 35.0:
                                continue
                    t_tok = f"{'+' if tfwd else '-'}{tlid}"
                    path = f"{f_tok},{t_tok}"
                    key = (path, r["applies_car"], r["applies_bigbike"], r["applies_scooter"], days, tw_ids)
                    if key not in seen_keys:
                        seen_keys.add(key)
                        out_rows.append(("no_turn", path, r["applies_car"], r["applies_bigbike"], r["applies_scooter"], days, tw_ids, "osm"))
                        if is_cond:
                            cond_resolved += 1
            elif is_only:
                allowed_to = {(tlid, tfwd) for tlid, tfwd in to_matches}
                for olid, ofwd, _, _ in adj.get(via_id, ()):
                    if (olid, ofwd) in allowed_to or olid == flid:
                        continue
                    if not is_cond and days in ("", "all"):
                        l0, l1 = links[flid], links[olid]
                        if l0["road_form"] != "turn_bay" and l0["name_norm"] and l0["name_norm"] == l1["name_norm"]:
                            p0, p1 = l0["pts97"], l1["pts97"]
                            b0 = bearing_deg(p0[-2][0], p0[-2][1], p0[-1][0], p0[-1][1]) if ffwd else bearing_deg(p0[1][0], p0[1][1], p0[0][0], p0[0][1])
                            b1 = bearing_deg(p1[0][0], p1[0][1], p1[1][0], p1[1][1]) if ofwd else bearing_deg(p1[-1][0], p1[-1][1], p1[-2][0], p1[-2][1])
                            if abs((b1 - b0 + 540.0) % 360.0 - 180.0) < 35.0:
                                continue
                    t_tok = f"{'+' if ofwd else '-'}{olid}"
                    path = f"{f_tok},{t_tok}"
                    key = (path, r["applies_car"], r["applies_bigbike"], r["applies_scooter"], days, tw_ids)
                    if key not in seen_keys:
                        seen_keys.add(key)
                        out_rows.append(("no_turn", path, r["applies_car"], r["applies_bigbike"], r["applies_scooter"], days, tw_ids, "osm"))
                        if is_cond:
                            cond_resolved += 1
        elif r["via_ways"] and is_no:
            # Support multi-link via_ways restrictions (e.g. divided-boulevard median crossings!)
            via_links = []
            for vw in r["via_ways"]:
                for lid, u, v in way_to_links.get(vw, ()):
                    via_links.append((lid, u, v))
            if not via_links or len(via_links) > 4:
                continue
            via_nodes_set = {u for _, u, _ in via_links} | {v for _, _, v in via_links}
            from_match = None
            for fw in r["from_ways"]:
                for vn in via_nodes_set:
                    from_match = find_link_ending_at(fw, vn)
                    if from_match:
                        break
                if from_match:
                    break
            if not from_match:
                continue
            to_matches = []
            for tw in r["to_ways"]:
                for vn in via_nodes_set:
                    tm = find_link_starting_at(tw, vn)
                    if tm and tm not in to_matches:
                        to_matches.append(tm)
            flid, ffwd = from_match
            for tlid, tfwd in to_matches:
                if tlid == flid:
                    continue
                seq = find_short_directed_path(flid, ffwd, tlid, tfwd, links, adj, max_hops=4, max_mid_len_m=150.0)
                if seq and 2 <= len(seq) <= 6:
                    path = ",".join(f"{'+' if f else '-'}{lid}" for lid, f in seq)
                    key = (path, r["applies_car"], r["applies_bigbike"], r["applies_scooter"], days, tw_ids)
                    if key not in seen_keys:
                        seen_keys.add(key)
                        out_rows.append(("no_turn", path, r["applies_car"], r["applies_bigbike"], r["applies_scooter"], days, tw_ids, "osm"))
                        if is_cond:
                            cond_resolved += 1
    return out_rows, cond_resolved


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
                    # Emit one clean row per single outgoing target link (to_link_ids is a sequential path in SNET, NOT sibling CSV!)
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
                        for t_lid in sorted(set(tgts)):
                            lane_rows.append((lid, first_lane, lane_cnt, sub_arrows, str(t_lid), "osm"))
                        emitted_dir = True
                    if not emitted_dir:
                        for t_lid in all_tgts:
                            lane_rows.append((lid, 1, len(arrows), arrows_str, str(t_lid), "osm"))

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
    max_mid_len_m: float = 0.0,
) -> list[tuple[int, bool]] | None:
    if start_lid == end_lid:
        return None
    s_end_node = links[start_lid]["to_node"] if start_fwd else links[start_lid]["from_node"]
    # Fast 1-hop direct check first (covers >60% of queries with zero deque allocation!)
    for olid, ofwd, _, _ in adj.get(s_end_node, ()):
        if olid == end_lid and ofwd == end_fwd:
            return [(start_lid, start_fwd), (olid, ofwd)]
    if max_hops <= 1:
        return None
    q = collections.deque([([(start_lid, start_fwd)], s_end_node, 0.0)])
    visited = {(start_lid, start_fwd)}
    while q:
        path, cur_node, mid_len = q.popleft()
        if len(path) >= max_hops + 1:
            continue
        path_lids = {p[0] for p in path}
        for olid, ofwd, nxt_node, _ in adj.get(cur_node, ()):
            if olid == end_lid and ofwd == end_fwd:
                if olid not in path_lids:
                    return path + [(olid, ofwd)]
                continue
            if olid in path_lids or (olid, ofwd) in visited:
                continue
            new_mid = mid_len + links[olid]["length_m"]
            if max_mid_len_m > 0.0 and new_mid > max_mid_len_m:
                continue
            visited.add((olid, ofwd))
            if len(path) + 1 <= max_hops:
                q.append((path + [(olid, ofwd)], nxt_node, new_mid))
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
    time_window_pool: list[tuple[int, str, str, str, str]],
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
    legacy_cache: dict[int, tuple[list[tuple[float, float]], str, str, str]] = {}
    leg_to_osm: dict[int, tuple[int, bool]] = {}
    # leg_geom_mini: lid -> (u_x, u_y, v_x, v_y, brg_at_u_depart, brg_at_v_arrive, name_norm)
    leg_geom_mini: dict[int, tuple[float, float, float, float, float, float, str]] = {}
    leg_oneway: dict[int, str] = {}
    leg_layer: dict[int, tuple[int, int]] = {}  # lid -> (is_elevated, is_tunnel)
    leg_lane_flags: dict[int, tuple[int, int, int, int]] = {}  # lid -> (is_elevated, is_tunnel, is_ramp, allow_car)
    leg_cam_meta: dict[int, tuple[str, str, int, int]] = {}  # lid -> (name, rclass, is_elevated, is_tunnel)

    sig_added = 0
    spd_migrated = 0
    hgt_migrated = 0
    fastlane_migrated = 0
    slowlane_migrated = 0
    lane_conn_form_migrated = 0
    divided_migrated = 0
    underpass_surf_migrated = 0
    service_area_migrated = 0
    turn_bay_migrated = 0
    mountain_road_migrated = 0
    ramp_oneway_fixed = 0
    traffic_migrated = 0
    SPECIAL_FORMS = {
        "fast_lane", "slow_lane", "lane_connector", "divided_road",
        "under_viaduct", "underpass_surface", "service_area", "turn_bay", "mountain_road",
    }

    for (
        lid, name, rclass, rform, ow, spd_f, spd_b, allow_car_l, allow_sc, is_rmp, is_elev, is_tun, sig_f, sig_b, hlim,
        tt_f, tt_b, t_tier, t_slot, gblob
    ) in lcur.execute(
        "SELECT link_id, name, road_class, road_form, oneway, speed_fwd_kmh, speed_bwd_kmh,"
        " allow_car, allow_scooter, is_ramp, is_elevated, is_tunnel, signal_fwd, signal_bwd, height_limit_m,"
        " traffic_tracked_fwd, traffic_tracked_bwd, traffic_region_tier, traffic_profile_slot, geom FROM road_links"
    ):
        if not gblob:
            continue
        is_major = rclass in MAJOR_CLASSES
        has_traffic = bool(tt_f or tt_b)
        is_special_form = rform in SPECIAL_FORMS
        need_full = (
            lid in needed_lids
            or is_major
            or has_traffic
            or is_special_form
            or bool(is_rmp)
            or sig_f or sig_b
            or (hlim and hlim > 0)
        )
        wgs = decode_linestring(gblob)
        if len(wgs) < 2:
            continue
        nm_norm = norm_road_name(name or "")
        leg_oneway[lid] = ow or "both"
        leg_layer[lid] = (int(is_elev or 0), int(is_tun or 0))
        leg_lane_flags[lid] = (int(is_elev or 0), int(is_tun or 0), int(is_rmp or 0), int(allow_car_l if allow_car_l is not None else 1))
        leg_cam_meta[lid] = (name or "", rclass or "", int(is_elev or 0), int(is_tun or 0))
        if not need_full:
            u_x, u_y = wgs84_to_twd97(wgs[0][0], wgs[0][1])
            v_x, v_y = wgs84_to_twd97(wgs[-1][0], wgs[-1][1])
            p1_x, p1_y = wgs84_to_twd97(wgs[1][0], wgs[1][1])
            pm_x, pm_y = wgs84_to_twd97(wgs[-2][0], wgs[-2][1])
            # Store departing bearing at u (u->p1) and arriving bearing at v (pm->v)
            leg_geom_mini[lid] = (u_x, u_y, v_x, v_y, bearing_deg(u_x, u_y, p1_x, p1_y), bearing_deg(pm_x, pm_y, v_x, v_y), nm_norm)
            continue

        pts97 = [wgs84_to_twd97(lon, lat) for lon, lat in wgs]
        u_x, u_y = pts97[0]
        v_x, v_y = pts97[-1]
        leg_geom_mini[lid] = (
            u_x, u_y, v_x, v_y,
            bearing_deg(u_x, u_y, pts97[1][0], pts97[1][1]),
            bearing_deg(pts97[-2][0], pts97[-2][1], v_x, v_y),
            nm_norm,
        )
        if lid in needed_lids:
            legacy_cache[lid] = (pts97, rclass, name or "", ow)

        # 1. Traffic signals (merge onto OSM approach endpoints; forbid elevated freeway/expressway mainline leakage!)
        if sig_f and rclass != "freeway" and not (rclass == "expressway" and is_elev and not is_rmp):
            p1, p2 = pts97[-2], pts97[-1]
            m = sidx.match_approach_endpoint(
                p2[0], p2[1], bearing_deg(p1[0], p1[1], p2[0], p2[1]),
                max_dist_m=24.0, max_angle_deg=38.0, prefer_name=name or "",
                forbid_elevated_hwy=True, prefer_elevated=bool(is_elev),
            )
            if m:
                olid, odir = m
                if odir == "forward" and not links[olid]["signal_fwd"]:
                    links[olid]["signal_fwd"] = 1
                    sig_added += 1
                elif odir == "backward" and not links[olid]["signal_bwd"]:
                    links[olid]["signal_bwd"] = 1
                    sig_added += 1
        if sig_b and rclass != "freeway" and not (rclass == "expressway" and is_elev and not is_rmp):
            p1, p2 = pts97[1], pts97[0]
            m = sidx.match_approach_endpoint(
                p2[0], p2[1], bearing_deg(p1[0], p1[1], p2[0], p2[1]),
                max_dist_m=24.0, max_angle_deg=38.0, prefer_name=name or "",
                forbid_elevated_hwy=True, prefer_elevated=bool(is_elev),
            )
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

        m = sidx.match_link(mx, my, mbrg, max_dist_m=26.0, max_angle_deg=32.0, allowed_classes=cls_set, prefer_name=name or "")
        if not m and (hlim and hlim > 0 or rform in ("slow_lane", "lane_connector")):
            m = sidx.match_link(mx, my, mbrg, max_dist_m=30.0, max_angle_deg=38.0, prefer_name=name or "")

        if m:
            olid, odir, _, _ = m
            ol = links[olid]
            same_dir = (odir == "forward")
            if is_major:
                leg_to_osm[lid] = (olid, same_dir)

            if hlim and hlim > 0 and ol["height_limit_m"] == 0.0:
                ol["height_limit_m"] = float(hlim)
                hgt_migrated += 1

            # Fix OSM ramps mistakenly left oneway='both' (e.g. 敦化南路匝道) when legacy ramp is strictly oneway
            if is_rmp and ow in ("forward", "backward") and (ol["is_ramp"] or "匝道" in ol["name_norm"]) and ol["oneway"] == "both":
                # Determine OSM travel direction aligned with legacy oneway
                leg_travel_brg = mbrg if ow == "forward" else (mbrg + 180.0) % 360.0
                op = ol["pts97"]
                osm_fwd_brg = bearing_deg(op[0][0], op[0][1], op[-1][0], op[-1][1])
                if angle_diff_deg(leg_travel_brg, osm_fwd_brg) <= 35.0:
                    ol["oneway"] = "forward"
                    ramp_oneway_fixed += 1
                elif angle_diff_deg(leg_travel_brg, (osm_fwd_brg + 180.0) % 360.0) <= 35.0:
                    ol["oneway"] = "backward"
                    ramp_oneway_fixed += 1

            # Migrate Taiwan special road forms (fast_lane, slow_lane, lane_connector, divided_road, under_viaduct, underpass_surface)
            if rform == "fast_lane" and allow_sc == 0 and rclass in ("highway", "arterial", "major_road") and ol["allow_scooter"]:
                if ol["oneway"] != "both" and sidx.has_parallel_scooter_road(olid, mx, my, mbrg, radius_m=70.0, same_name_norm=ol["name_norm"]):
                    ol["allow_scooter"] = 0
                    if ol["road_form"] == "normal":
                        ol["road_form"] = "fast_lane"
                    fastlane_migrated += 1
            elif rform == "slow_lane" and ol["allow_scooter"] and not ol["is_elevated"] and not ol["is_tunnel"] and not ol["is_ramp"]:
                if ol["road_form"] in ("normal", "divided_road"):
                    ol["road_form"] = "slow_lane"
                    slowlane_migrated += 1
            elif rform == "lane_connector" and not ol["is_elevated"] and not ol["is_tunnel"] and ol["length_m"] <= 130:
                if ol["road_form"] in ("normal", "divided_road"):
                    ol["road_form"] = "lane_connector"
                    lane_conn_form_migrated += 1
            elif rform == "under_viaduct" and not ol["is_elevated"] and not ol["is_tunnel"] and not ol["is_ramp"]:
                if ol["road_form"] == "normal":
                    ol["road_form"] = "under_viaduct"
            elif rform == "underpass_surface" and not ol["is_elevated"] and not ol["is_tunnel"] and not ol["is_ramp"]:
                if ol["road_form"] == "normal":
                    ol["road_form"] = "underpass_surface"
                    underpass_surf_migrated += 1
            elif rform == "service_area" and not (ol["road_class"] == "freeway" and not ol["is_ramp"]):
                if ol["road_form"] != "service_area":
                    ol["road_form"] = "service_area"
                    service_area_migrated += 1
            elif rform == "turn_bay" and not ol["is_elevated"] and not ol["is_tunnel"] and not ol["is_ramp"]:
                if ol["road_form"] in ("normal", "divided_road"):
                    ol["road_form"] = "turn_bay"
                    turn_bay_migrated += 1
            elif rform == "mountain_road" and not ol["is_elevated"] and not ol["is_tunnel"] and not ol["is_ramp"]:
                if ol["road_form"] == "normal":
                    ol["road_form"] = "mountain_road"
                    mountain_road_migrated += 1
            elif rform == "divided_road" and not ol["is_elevated"] and not ol["is_tunnel"] and not ol["is_ramp"]:
                if ol["road_form"] == "normal" and ol["road_class"] in ("highway", "arterial", "major_road"):
                    ol["road_form"] = "divided_road"
                    divided_migrated += 1

            # Note: Speed limits are migrated in a dedicated OSM->Legacy primary pass
            # (`migrate_speeds_from_legacy_primary`) covering ALL road classes with strict vertical-layer lock.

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

    # Auto-detect geometric lane_connector links connecting a fast_lane node to a slow_lane node of the same road
    fast_nodes: dict[int, set[str]] = collections.defaultdict(set)
    slow_nodes: dict[int, set[str]] = collections.defaultdict(set)
    for l in links:
        if l["road_form"] == "fast_lane" and l["name_norm"]:
            fast_nodes[l["from_node"]].add(l["name_norm"])
            fast_nodes[l["to_node"]].add(l["name_norm"])
        elif l["road_form"] == "slow_lane" and l["name_norm"]:
            slow_nodes[l["from_node"]].add(l["name_norm"])
            slow_nodes[l["to_node"]].add(l["name_norm"])
    for l in links:
        if l["road_form"] != "normal" or l["is_elevated"] or l["is_tunnel"] or l["is_ramp"] or l["length_m"] > 65:
            continue
        u, v = l["from_node"], l["to_node"]
        if (u in fast_nodes and v in slow_nodes and (fast_nodes[u] & slow_nodes[v])) or (
            v in fast_nodes and u in slow_nodes and (fast_nodes[v] & slow_nodes[u])
        ):
            l["road_form"] = "lane_connector"
            lane_conn_form_migrated += 1

    # Strip any ghost traffic signals on freeway mainline or elevated expressway mainline (OSM node-sharing / surface bleed)
    for l in links:
        if (l["signal_fwd"] or l["signal_bwd"]) and not l["is_ramp"] and (
            l["road_class"] == "freeway" or (l["road_class"] == "expressway" and l["is_elevated"])
        ):
            l["signal_fwd"] = 0
            l["signal_bwd"] = 0

    stats["signals_migrated"] = sig_added
    stats["speeds_migrated"] = spd_migrated
    stats["heights_migrated"] = hgt_migrated
    stats["fastlanes_migrated"] = fastlane_migrated
    stats["slowlanes_migrated"] = slowlane_migrated
    stats["lane_connectors_migrated"] = lane_conn_form_migrated
    stats["divided_roads_migrated"] = divided_migrated
    stats["underpass_surface_migrated"] = underpass_surf_migrated
    stats["service_area_migrated"] = service_area_migrated
    stats["turn_bay_migrated"] = turn_bay_migrated
    stats["mountain_road_migrated"] = mountain_road_migrated
    stats["ramp_oneway_fixed"] = ramp_oneway_fixed
    stats["traffic_links_migrated"] = traffic_migrated
    stats["major_links_matched"] = len(leg_to_osm)
    print(
        f"[Migrate] Link attributes done ({time.time()-t0:.1f}s): matched_major={len(leg_to_osm):,}, "
        f"signals+{sig_added:,}, speeds={spd_migrated:,}, traffic={traffic_migrated:,}, "
        f"fast={fastlane_migrated:,}, slow={slowlane_migrated:,}, lconn={lane_conn_form_migrated:,}, "
        f"divided={divided_migrated:,}, ramp_ow={ramp_oneway_fixed:,}",
        flush=True,
    )

    # 5. Enforcement cameras (re-bind link_id, direction, offset_m to OSM with vertical layer + road class lock!)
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
        # Look up legacy link's real road name, class & vertical layer (legacy enforcement_cameras.road_name is empty!)
        lmeta = leg_cam_meta.get(old_lid)
        leg_name = lmeta[0] if lmeta else ""
        leg_rclass = lmeta[1] if lmeta else ""
        leg_elev = bool(lmeta[2]) if lmeta else None
        leg_tun = bool(lmeta[3]) if lmeta else None
        eff_name = rname or leg_name

        allowed_cls = None
        forbid_cls = None
        if leg_rclass == "freeway":
            allowed_cls = {"freeway", "expressway", "highway"}
        elif leg_rclass == "expressway":
            allowed_cls = {"expressway", "freeway", "highway", "arterial"}
        elif leg_rclass:
            # Surface / city cameras (red_light_speed, ai_enforcement, etc.) must NOT jump onto overhead freeway/expressway!
            is_elev_viaduct_name = bool(leg_elev and any(k in eff_name for k in ("高架", "快速", "聯絡道", "聯外", "交流道", "端")))
            if not is_elev_viaduct_name:
                forbid_cls = {"freeway", "expressway"}

        m = sidx.match_link(
            x97, y97, h_arg, max_dist_m=48.0, max_angle_deg=45.0,
            allowed_classes=allowed_cls, forbid_classes=forbid_cls,
            prefer_name=eff_name, prefer_elevated=leg_elev, prefer_tunnel=leg_tun,
        )
        if not m:
            m = sidx.match_link(
                x97, y97, h_arg, max_dist_m=60.0, max_angle_deg=55.0,
                prefer_name=eff_name, prefer_elevated=leg_elev, prefer_tunnel=leg_tun,
            )
        if not m:
            m = sidx.match_link(
                x97, y97, None, max_dist_m=80.0, max_angle_deg=180.0,
                prefer_name=eff_name, prefer_elevated=leg_elev, prefer_tunnel=leg_tun,
            )
        if m:
            new_lid, new_dir, new_off, _ = m
            cam_rebound += 1
        else:
            new_lid, new_dir, new_off = 0, old_dir or "forward", old_off or 0
        cameras_out.append((
            cid, ctype, new_lid, new_dir, int(round(new_off)), spd, slen, paired,
            hdg, eff_name, tags or "", label or "", src or "migrated", upd or "", gblob
        ))
    stats["cameras_total"] = len(cameras_out)
    stats["cameras_rebound"] = cam_rebound

    # 6. Scooter 2-stage left turns (20,515 legacy rows -> OSM scooter-allowed approach links, 3-tier matching!)
    hook_set: set[tuple[int, str]] = set()
    for (old_lid, old_dir) in lcur.execute("SELECT link_id, direction FROM scooter_two_stage_turns"):
        info = legacy_cache.get(old_lid)
        if not info:
            continue
        pts97, _, rname, old_ow = info
        # Legacy GeoPackage stored inverted bit31 on ALL scooter_two_stage_turns rows (13,250 oneway + 7,217 twoway):
        # forward<->backward is flipped, so enforce legal direction on oneway links and un-flip on two-way links!
        if old_ow == "forward":
            use_bwd = False
        elif old_ow == "backward":
            use_bwd = True
        else:
            use_bwd = (old_dir == "forward")
        if use_bwd:
            p1, p2 = pts97[1], pts97[0]
        else:
            p1, p2 = pts97[-2], pts97[-1]
        brg = bearing_deg(p1[0], p1[1], p2[0], p2[1])
        # Pass 1: tight 36m endpoint match (prefer same road name & slow_lane)
        m = sidx.match_approach_endpoint(
            p2[0], p2[1], brg, max_dist_m=36.0, max_angle_deg=42.0, require_scooter=True, prefer_name=rname
        )
        # Pass 2: wider 58m match for wide divided boulevards (require road name match beyond 36m)
        if not m and rname:
            m = sidx.match_approach_endpoint(
                p2[0], p2[1], brg, max_dist_m=58.0, max_angle_deg=45.0,
                require_scooter=True, prefer_name=rname, require_name_beyond_m=36.0
            )
        # Pass 3: match link 12m upstream of intersection (handles OSM crosswalk/offset split)
        if not m:
            rad_b = math.radians(brg)
            ux = p2[0] - 12.0 * math.sin(rad_b)
            uy = p2[1] - 12.0 * math.cos(rad_b)
            ml = sidx.match_link(ux, uy, brg, max_dist_m=42.0, max_angle_deg=40.0, require_scooter=True, prefer_name=rname)
            if ml:
                cand_lid, cand_dir = ml[0], ml[1]
                # If this link ends >18m before p2, follow 1 straight hop along same road to junction
                cl = links[cand_lid]
                end_pt = cl["pts97"][-1] if cand_dir == "forward" else cl["pts97"][0]
                if math.hypot(end_pt[0] - p2[0], end_pt[1] - p2[1]) > 18.0:
                    enode = cl["to_node"] if cand_dir == "forward" else cl["from_node"]
                    best_nxt = None
                    best_nd = math.hypot(end_pt[0] - p2[0], end_pt[1] - p2[1])
                    for olid, ofwd, _, obrg in adj.get(enode, ()):
                        if olid == cand_lid or not links[olid]["allow_scooter"]:
                            continue
                        if angle_diff_deg(brg, obrg) > 35.0:
                            continue
                        ep2 = links[olid]["pts97"][-1] if ofwd else links[olid]["pts97"][0]
                        d2 = math.hypot(ep2[0] - p2[0], ep2[1] - p2[1])
                        if d2 < best_nd and d2 <= 35.0:
                            best_nd = d2
                            best_nxt = (olid, "forward" if ofwd else "backward")
                    m = best_nxt if best_nxt else (cand_lid, cand_dir)
                else:
                    m = (cand_lid, cand_dir)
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
    # Drop any signpost whose link_path violates final link oneway (e.g. after ramp_oneway_fixed)
    def _sp_oneway_ok(lpath: str) -> bool:
        for tk in lpath.split(","):
            tk = tk.strip()
            if not tk:
                continue
            bwd = tk.startswith("-")
            lid = int(tk.lstrip("+-"))
            ow = links[lid]["oneway"]
            if (ow == "forward" and bwd) or (ow == "backward" and not bwd):
                return False
        return True
    signposts_out = [r for r in signposts_out if _sp_oneway_ok(r[0])]
    stats["signposts_migrated"] = sp_migrated

    # 12. Junction views (verified connected in OSM graph using endpoint matching + up to 5 hops!)
    jv_out = []
    seen_jv: set[tuple[str, str, str]] = set()
    for (vkind, lids_csv, img_key, night_key) in lcur.execute(
        "SELECT view_kind, link_ids, image_key, night_image_key FROM junction_views"
    ):
        toks = [t.strip() for t in lids_csv.split(",") if t.strip()]
        if len(toks) < 2:
            continue
        i0 = legacy_cache.get(int(toks[0]))
        i1 = legacy_cache.get(int(toks[-1]))
        if not i0 or not i1:
            continue
        p0, p1 = i0[0], i1[0]
        d_ff = math.hypot(p0[-1][0] - p1[0][0], p0[-1][1] - p1[0][1])
        d_fb = math.hypot(p0[-1][0] - p1[-1][0], p0[-1][1] - p1[-1][1])
        d_bf = math.hypot(p0[0][0] - p1[0][0], p0[0][1] - p1[0][1])
        d_bb = math.hypot(p0[0][0] - p1[-1][0], p0[0][1] - p1[-1][1])
        best_c = min((d_ff, False, False), (d_fb, False, True), (d_bf, True, False), (d_bb, True, True))
        bwd0, bwd1 = best_c[1], best_c[2]
        # Match start link near its exit end & end link near its entry end (fallback to midpoint)
        s_pt = p0[0] if bwd0 else p0[-1]
        s_brg = bearing_deg(p0[1][0], p0[1][1], p0[0][0], p0[0][1]) if bwd0 else bearing_deg(p0[-2][0], p0[-2][1], p0[-1][0], p0[-1][1])
        ms_ep = sidx.match_approach_endpoint(s_pt[0], s_pt[1], s_brg, max_dist_m=42.0, max_angle_deg=42.0, prefer_name=i0[2])
        ms = (ms_ep[0], ms_ep[1] == "forward") if ms_ep else map_legacy_directed(f"{'-' if bwd0 else '+'}{toks[0]}", 45.0)
        e_pt = p1[-1] if bwd1 else p1[0]
        e_brg = bearing_deg(p1[-1][0], p1[-1][1], p1[-2][0], p1[-2][1]) if bwd1 else bearing_deg(p1[0][0], p1[0][1], p1[1][0], p1[1][1])
        me = sidx.match_entry_endpoint(e_pt[0], e_pt[1], e_brg, max_dist_m=42.0, max_angle_deg=42.0, prefer_name=i1[2])
        if not me:
            me = map_legacy_directed(f"{'-' if bwd1 else '+'}{toks[-1]}", 45.0)
        if not ms or not me or ms[0] == me[0]:
            continue
        osm_seq = find_short_directed_path(ms[0], ms[1], me[0], me[1], links, adj, max_hops=5)
        if osm_seq and len(osm_seq) >= 2:
            seq_str = ",".join(str(lid) for lid, _ in osm_seq)
            jkey = (vkind, seq_str, img_key)
            if jkey not in seen_jv:
                seen_jv.add(jkey)
                jv_out.append((vkind, seq_str, img_key, night_key or "", "migrated"))
    stats["junction_views_migrated"] = len(jv_out)

    # Cached helpers to map any legacy directed link's EXIT end (arriving at junction) or ENTRY end (departing junction) to OSM!
    exit_end_cache: dict[tuple[int, bool], tuple[int, bool] | None] = {}
    entry_end_cache: dict[tuple[int, bool], tuple[int, bool] | None] = {}

    def map_legacy_exit_end(old_lid: int, leg_fwd: bool, wide_named: bool = False) -> tuple[int, bool] | None:
        key = (old_lid, leg_fwd, wide_named)
        if key in exit_end_cache:
            return exit_end_cache[key]
        gm = leg_geom_mini.get(old_lid)
        res = None
        if gm:
            ux, uy, vx, vy, brg_u_dep, brg_v_arr, rname = gm
            if leg_fwd:
                ep_x, ep_y, arr_brg = vx, vy, brg_v_arr
            else:
                ep_x, ep_y, arr_brg = ux, uy, (brg_u_dep + 180.0) % 360.0
            max_d = 52.0 if (wide_named and rname) else 38.0
            req_nm_beyond = 38.0 if (wide_named and rname) else 999.0
            lf = leg_lane_flags.get(old_lid)
            p_elev = bool(lf[0]) if lf else None
            p_tun = bool(lf[1]) if lf else None
            p_rmp = bool(lf[2]) if lf else None
            p_car = bool(lf[3]) if lf else None
            m = sidx.match_approach_endpoint(
                ep_x, ep_y, arr_brg, max_dist_m=max_d, max_angle_deg=42.0,
                prefer_name=rname, require_name_beyond_m=req_nm_beyond,
                prefer_elevated=p_elev, prefer_tunnel=p_tun, prefer_ramp=p_rmp, prefer_car=p_car,
            )
            if m:
                res = (m[0], m[1] == "forward")
            else:
                rad_b = math.radians(arr_brg)
                ml = sidx.match_link(
                    ep_x - 10.0 * math.sin(rad_b), ep_y - 10.0 * math.cos(rad_b),
                    arr_brg, max_dist_m=38.0, max_angle_deg=38.0, prefer_name=rname,
                    prefer_elevated=p_elev, prefer_tunnel=p_tun,
                )
                if ml:
                    res = (ml[0], ml[1] == "forward")
        exit_end_cache[key] = res
        return res

    def map_legacy_entry_end(old_lid: int, leg_fwd: bool, wide_named: bool = False) -> tuple[int, bool] | None:
        key = (old_lid, leg_fwd, wide_named)
        if key in entry_end_cache:
            return entry_end_cache[key]
        gm = leg_geom_mini.get(old_lid)
        res = None
        if gm:
            ux, uy, vx, vy, brg_u_dep, brg_v_arr, rname = gm
            if leg_fwd:
                sp_x, sp_y, dep_brg = ux, uy, brg_u_dep
            else:
                sp_x, sp_y, dep_brg = vx, vy, (brg_v_arr + 180.0) % 360.0
            max_d = 52.0 if (wide_named and rname) else 38.0
            req_nm_beyond = 38.0 if (wide_named and rname) else 999.0
            res = sidx.match_entry_endpoint(
                sp_x, sp_y, dep_brg, max_dist_m=max_d, max_angle_deg=42.0,
                prefer_name=rname, require_name_beyond_m=req_nm_beyond,
            )
            if not res:
                rad_b = math.radians(dep_brg)
                ml = sidx.match_link(
                    sp_x + 10.0 * math.sin(rad_b), sp_y + 10.0 * math.cos(rad_b),
                    dep_brg, max_dist_m=38.0, max_angle_deg=38.0, prefer_name=rname,
                )
                if ml:
                    res = (ml[0], ml[1] == "forward")
        entry_end_cache[key] = res
        return res

    # 13. Lane connections migration — LEGACY-PRIMARY (true sequential multi-hop walking + vertical-layer lock;
    #     OSM turn:lanes used strictly as fallback ONLY for links with zero legacy lane connections!)
    t_lc = time.time()
    lanes_out: list[tuple] = []
    legacy_lane_links: set[int] = set()
    seen_lane_keys: set[tuple[int, int, int, str, str]] = set()
    migrated_lanes = 0
    migrated_multihop = 0
    for (old_from, first_lane, lane_cnt, arrows, to_csv) in lcur.execute(
        "SELECT from_link_id, first_lane, lane_count, lane_arrows, to_link_ids FROM lane_connections"
    ):
        gm_from = leg_geom_mini.get(old_from)
        if not gm_from:
            continue
        f_ux, f_uy, f_vx, f_vy, f_brg_u, f_brg_v, f_name = gm_from

        # Determine which end of old_from touches the first target link
        to_lids = [int(t.strip()) for t in to_csv.split(",") if t.strip().isdigit()]
        if not to_lids:
            continue
        gm_t0 = leg_geom_mini.get(to_lids[0])
        if gm_t0:
            tux, tuy, tvx, tvy = gm_t0[0], gm_t0[1], gm_t0[2], gm_t0[3]
            d_v = min((f_vx - tux) ** 2 + (f_vy - tuy) ** 2, (f_vx - tvx) ** 2 + (f_vy - tvy) ** 2)
            d_u = min((f_ux - tux) ** 2 + (f_uy - tuy) ** 2, (f_ux - tvx) ** 2 + (f_uy - tvy) ** 2)
            leg_fwd = (d_v <= d_u)
        else:
            leg_fwd = True

        fm = map_legacy_exit_end(old_from, leg_fwd, wide_named=bool(f_name))
        if not fm:
            fm_mid = leg_to_osm.get(old_from)
            if not fm_mid:
                continue
            osm_from, osm_fwd = fm_mid[0], (fm_mid[1] if leg_fwd else (not fm_mid[1]))
        else:
            osm_from, osm_fwd = fm

        ol = links[osm_from]
        cur_lid = osm_from
        cur_node = ol["to_node"] if osm_fwd else ol["from_node"]
        cur_pt = ol["pts97"][-1] if osm_fwd else ol["pts97"][0]

        # Walk sequentially along `to_lids` so 2-hop divided-intersection targets (e.g. `334,316` vs `334,331`)
        # resolve BOTH the intersection crossover link AND the outgoing turn leg accurately!
        mapped_tgts: list[int] = []
        for step_idx, old_to in enumerate(to_lids):
            cur_outs = [o for o in adj.get(cur_node, ()) if o[0] != cur_lid]
            if not cur_outs:
                break
            cx, cy = cur_pt[0], cur_pt[1]
            gm = leg_geom_mini.get(old_to)
            tlf = leg_lane_flags.get(old_to)
            matched_step: list[tuple[int, bool, int]] = []  # [(olid, ofwd, next_node), ...]

            if gm:
                ux, uy, vx, vy, brg_u_dep, brg_v_arr, tname = gm
                du = (ux - cx) ** 2 + (uy - cy) ** 2
                dv = (vx - cx) ** 2 + (vy - cy) ** 2
                max_d2 = 3600.0 if step_idx == 0 else 4900.0  # 60m first hop, 70m subsequent hop
                if min(du, dv) <= max_d2:
                    dep_brg = brg_u_dep if du <= dv else (brg_v_arr + 180.0) % 360.0
                    best_ad = 36.0
                    best_1hop = None
                    for olid, ofwd, onxt, obrg in cur_outs:
                        ad = angle_diff_deg(dep_brg, obrg)
                        if tname and links[olid]["name_norm"] and (tname in links[olid]["name_norm"] or links[olid]["name_norm"] in tname):
                            ad -= 6.0
                        if tlf:
                            if bool(links[olid]["is_elevated"]) != bool(tlf[0]):
                                ad += 14.0
                            if bool(links[olid]["is_tunnel"]) != bool(tlf[1]):
                                ad += 14.0
                        if ad < best_ad:
                            best_ad = ad
                            best_1hop = (olid, ofwd, onxt)
                    if best_1hop is not None:
                        matched_step = [best_1hop]
                    else:
                        # 2-hop through short median-crossover / intersection link (<= 65m)
                        best_ad2 = 32.0
                        best_2hop = None
                        for o1_lid, o1_fwd, o1_nxt, _ in cur_outs:
                            if links[o1_lid]["length_m"] <= 65:
                                for o2_lid, o2_fwd, o2_nxt, o2_brg in adj.get(o1_nxt, ()):
                                    if o2_lid == o1_lid or o2_lid == cur_lid:
                                        continue
                                    ad = angle_diff_deg(dep_brg, o2_brg)
                                    if tname and links[o2_lid]["name_norm"] and (tname in links[o2_lid]["name_norm"] or links[o2_lid]["name_norm"] in tname):
                                        ad -= 6.0
                                    if tlf:
                                        if bool(links[o2_lid]["is_elevated"]) != bool(tlf[0]):
                                            ad += 14.0
                                        if bool(links[o2_lid]["is_tunnel"]) != bool(tlf[1]):
                                            ad += 14.0
                                    if ad < best_ad2:
                                        best_ad2 = ad
                                        best_2hop = [(o1_lid, o1_fwd, o1_nxt), (o2_lid, o2_fwd, o2_nxt)]
                        if best_2hop is not None:
                            matched_step = best_2hop

            if not matched_step:
                tm = leg_to_osm.get(old_to)
                if tm:
                    cand_olid = tm[0]
                    for olid, ofwd, onxt, _ in cur_outs:
                        if olid == cand_olid:
                            matched_step = [(olid, ofwd, onxt)]
                            break

            if not matched_step:
                break
            for olid, ofwd, onxt in matched_step:
                if olid not in mapped_tgts:
                    mapped_tgts.append(olid)
                cur_lid = olid
                cur_node = onxt
                cur_pt = links[olid]["pts97"][-1] if ofwd else links[olid]["pts97"][0]

        if mapped_tgts:
            tgt_str = ",".join(str(x) for x in mapped_tgts)
            lkey = (osm_from, int(first_lane), int(lane_cnt), arrows, tgt_str)
            if lkey not in seen_lane_keys:
                seen_lane_keys.add(lkey)
                lanes_out.append((osm_from, int(first_lane), int(lane_cnt), arrows, tgt_str, "migrated"))
                legacy_lane_links.add(osm_from)
                migrated_lanes += 1
                if len(mapped_tgts) >= 2:
                    migrated_multihop += 1

    # Append OSM turn:lanes strictly as fallback ONLY for links with zero legacy lane connections
    osm_fallback_lanes = 0
    for row in osm_lanes:
        if row[0] not in legacy_lane_links:
            lkey = (row[0], int(row[1]), int(row[2]), row[3], row[4])
            if lkey not in seen_lane_keys:
                seen_lane_keys.add(lkey)
                lanes_out.append(row)
                osm_fallback_lanes += 1

    stats["lane_connections_migrated"] = migrated_lanes
    stats["lane_connections_multihop"] = migrated_multihop
    stats["lane_connections_osm_fallback"] = osm_fallback_lanes
    print(
        f"[Migrate] Legacy-primary lane connections: migrated={migrated_lanes:,} "
        f"(multi-hop={migrated_multihop:,}, links={len(legacy_lane_links):,}), "
        f"osm_fallback=+{osm_fallback_lanes:,}, total={len(lanes_out):,} in {time.time()-t_lc:.1f}s",
        flush=True,
    )

    # 14. Time windows (legacy 288 + OSM conditional windows), traffic_time_overrides (105), and FULL turn_restrictions
    t_tr = time.time()
    time_windows_out = list(time_window_pool)

    traffic_td_out = []
    for (old_lid, old_dir, spd, d_from, d_to, t_from, t_to, days, xflags) in lcur.execute(
        "SELECT link_id, direction, speed_kmh, date_from, date_to, time_from, time_to, days, extra_day_flags FROM traffic_time_overrides"
    ):
        fm = leg_to_osm.get(old_lid)
        if not fm:
            continue
        osm_lid, same_dir = fm
        new_dir = old_dir if same_dir else ("backward" if old_dir != "backward" else "forward")
        ow_osm = links[osm_lid]["oneway"]
        if (ow_osm == "forward" and new_dir == "backward") or (ow_osm == "backward" and new_dir == "forward"):
            continue
        fixed_days = fix_migrated_weekday_shift(days)
        traffic_td_out.append((osm_lid, new_dir, int(spd), d_from, d_to, t_from, t_to, fixed_days, int(xflags)))

    # Identify all-day 24/7 time windows (e.g. window_id=26: 01-01..12-31, 00:00..24:00) so permanent 24/7 rules
    # are NEVER misclassified as rush-hour/timed restrictions (which previously disabled straight-ahead protection!)
    all_day_wids = {
        wid for wid, d0, d1, t0, t1 in time_windows_out
        if d0 == "01-01" and d1 == "12-31" and t0 == "00:00" and t1 in ("23:59", "24:00")
    }

    tr_out = list(osm_turn_restrictions)
    seen_tr = {(r[1], r[2], r[3], r[4], r[5], r[6]) for r in tr_out}
    tr_migrated = 0
    tr_timed_migrated = 0
    tr_multihop_migrated = 0
    tr_rejected_angle = 0
    tr_skipped_wrong_way = 0

    def signed_turn_deg(brg_in: float, brg_out: float) -> float:
        d = (brg_out - brg_in + 540.0) % 360.0 - 180.0
        return d

    for (rtype, lpath, ac, ab, asc, days, tw_ids) in lcur.execute(
        "SELECT rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions"
    ):
        toks = [t.strip() for t in lpath.split(",") if t.strip()]
        if len(toks) < 2 or len(toks) > 8:
            continue
        # Skip legacy wrong-way one-way guards (where ANY leg traverses a one-way link against its legal direction):
        # OSM enforces oneway natively on its own geometry; spatially matching a reversed wrong-way bearing onto
        # OSM matches the LEGAL opposite carriageway across a median, fabricating fake "no left turn" bans!
        has_wrong_way = False
        for tk in toks:
            tk_bwd = tk.startswith("-")
            tk_s = tk.lstrip("+-")
            if not tk_s.isdigit():
                has_wrong_way = True
                break
            ow_tk = leg_oneway.get(int(tk_s), "both")
            if (ow_tk == "forward" and tk_bwd) or (ow_tk == "backward" and not tk_bwd):
                has_wrong_way = True
                break
        if has_wrong_way:
            tr_skipped_wrong_way += 1
            continue

        t0_s, t1_s = toks[0], toks[-1]
        bwd0 = t0_s.startswith("-")
        bwd1 = t1_s.startswith("-")
        s0, s1 = t0_s.lstrip("+-"), t1_s.lstrip("+-")
        old0, old1 = int(s0), int(s1)
        # Skip legacy self-link U-turns (old0 == old1); ShioriRouter natively handles U-turn costs & one-way rules
        if old0 == old1:
            continue

        gm0 = leg_geom_mini.get(old0)
        gm1 = leg_geom_mini.get(old1)
        if not gm0 or not gm1:
            continue
        leg_arr_brg = gm0[5] if not bwd0 else (gm0[4] + 180.0) % 360.0
        leg_dep_brg = gm1[4] if not bwd1 else (gm1[5] + 180.0) % 360.0
        leg_turn = signed_turn_deg(leg_arr_brg, leg_dep_brg)

        wids = [int(x) for x in (tw_ids or "").split(",") if x.isdigit()]
        is_timed = bool(wids and not all(w in all_day_wids for w in wids)) or (days not in ("", "all", None))
        m0 = map_legacy_exit_end(old0, not bwd0, wide_named=is_timed)
        m1 = map_legacy_entry_end(old1, not bwd1, wide_named=is_timed)
        if not m0 or not m1 or m0[0] == m1[0]:
            continue
        osm0, fwd0 = m0
        osm1, fwd1 = m1

        # Never migrate legacy turn restrictions onto freeways, expressways, or roundabouts.
        # On surface slip ramps (*_link on non-freeway/non-expressway), ONLY allow sharp hairpin/V-turn bans
        # (|turn| >= 95 deg) so normal right-turn/merge slip ramps can never be accidentally sealed off while
        # illegal acute V-turns into opposite-facing slip lanes (e.g. Ankeng Xianghe Rd) are properly blocked!
        ol0 = links[osm0]
        ol1 = links[osm1]
        if (
            ol0["road_class"] in ("freeway", "expressway")
            or ol1["road_class"] in ("freeway", "expressway")
            or ol0["road_form"] == "roundabout"
            or ol1["road_form"] == "roundabout"
        ):
            tr_rejected_angle += 1
            continue

        # Verify OSM turn angle matches legacy turn angle (prevents U-turns / offset lanes creating fatal straight-ahead blocks!)
        p0 = ol0["pts97"]
        p1 = ol1["pts97"]
        osm_arr_brg = bearing_deg(p0[-2][0], p0[-2][1], p0[-1][0], p0[-1][1]) if fwd0 else bearing_deg(p0[1][0], p0[1][1], p0[0][0], p0[0][1])
        osm_dep_brg = bearing_deg(p1[0][0], p1[0][1], p1[1][0], p1[1][1]) if fwd1 else bearing_deg(p1[-1][0], p1[-1][1], p1[-2][0], p1[-2][1])
        osm_turn = signed_turn_deg(osm_arr_brg, osm_dep_brg)

        allow_surface_slip = (abs(leg_turn) >= 95.0 and abs(osm_turn) >= 95.0)
        is_leg_fast_lane_turn = (leg_form.get(old0, "") == "fast_lane" and abs(leg_turn) >= 35.0 and abs(osm_turn) >= 35.0)
        if (ol0["is_ramp"] or ol1["is_ramp"]) and not allow_surface_slip and not is_leg_fast_lane_turn:
            tr_rejected_angle += 1
            continue

        if angle_diff_deg(leg_turn % 360.0, osm_turn % 360.0) > 32.0:
            tr_rejected_angle += 1
            continue
        # Never block going straight along the same road unless legacy ALSO prohibited straight-ahead AND has a time window!
        if abs(osm_turn) < 35.0:
            same_osm_name = bool(ol0["name_norm"] and ol0["name_norm"] == ol1["name_norm"])
            if same_osm_name and not (is_timed and abs(leg_turn) < 25.0):
                tr_rejected_angle += 1
                continue
            if abs(leg_turn) >= 35.0:
                tr_rejected_angle += 1
                continue

        # Bounded BFS (1..5 hops for timed/multi-link, 1..3 hops for regular) bridges OSM divided-boulevard median splits cleanly!
        max_h = 5 if (is_timed or len(toks) > 2) else 3
        max_m = 180.0 if (is_timed or len(toks) > 2) else 110.0
        osm_seq = find_short_directed_path(osm0, fwd0, osm1, fwd1, links, adj, max_hops=max_h, max_mid_len_m=max_m)
        if not osm_seq or len(osm_seq) < 2 or len(osm_seq) > 8:
            continue
        if any(
            links[slid]["road_class"] in ("freeway", "expressway")
            or (links[slid]["is_ramp"] and not (allow_surface_slip and len(osm_seq) == 2))
            or links[slid]["road_form"] == "roundabout"
            for slid, _ in osm_seq
        ):
            tr_rejected_angle += 1
            continue
        # Prevent multi-hop cross-layer jumps (elevated/tunnel mismatch) when both legacy legs were on the same vertical layer
        leg_ly0 = leg_layer.get(old0, (0, 0))
        leg_ly1 = leg_layer.get(old1, (0, 0))
        if len(osm_seq) >= 3 and leg_ly0 == leg_ly1:
            if (ol0["is_elevated"] != ol1["is_elevated"]) or (ol0["is_tunnel"] != ol1["is_tunnel"]):
                tr_rejected_angle += 1
                continue
        new_path = ",".join(f"{'+' if f else '-'}{lid}" for lid, f in osm_seq)
        fixed_days = fix_migrated_weekday_shift(days)
        eff_car = int(ac)
        eff_bigbike = 1 if eff_car else int(ab)
        eff_scooter = int(asc)
        tkey = (new_path, eff_car, eff_bigbike, eff_scooter, fixed_days, tw_ids or "")
        if tkey not in seen_tr:
            seen_tr.add(tkey)
            tr_out.append((rtype, new_path, eff_car, eff_bigbike, eff_scooter, fixed_days, tw_ids or "", "migrated"))
            tr_migrated += 1
            if is_timed:
                tr_timed_migrated += 1
            if len(osm_seq) > 2:
                tr_multihop_migrated += 1

    # Deduplicate: if a maneuver has a genuine timed restriction (non-all-day window or specific weekdays),
    # drop any conflicting 24/7 permanent duplicate whose link_path is identical OR a contiguous subpath/superpath
    # with the same entry/exit maneuver bearings (<=35 deg) and same vehicle class so timed rules are never shadowed!
    def _tr_path_brgs(lp: str) -> tuple[tuple[str, ...], float, float] | None:
        toks = tuple(t.strip() for t in lp.split(",") if t.strip())
        if len(toks) < 2:
            return None
        l0, f0 = int(toks[0].lstrip("+-")), not toks[0].startswith("-")
        l1, f1 = int(toks[-1].lstrip("+-")), not toks[-1].startswith("-")
        p0, p1 = links[l0]["pts97"], links[l1]["pts97"]
        b0 = bearing_deg(p0[-2][0], p0[-2][1], p0[-1][0], p0[-1][1]) if f0 else bearing_deg(p0[1][0], p0[1][1], p0[0][0], p0[0][1])
        b1 = bearing_deg(p1[0][0], p1[0][1], p1[1][0], p1[1][1]) if f1 else bearing_deg(p1[-1][0], p1[-1][1], p1[-2][0], p1[-2][1])
        return toks, b0, b1

    def _is_contig_sub(a: tuple[str, ...], b: tuple[str, ...]) -> bool:
        la, lb = len(a), len(b)
        if la > lb:
            return False
        return any(b[i : i + la] == a for i in range(lb - la + 1))

    timed_by_2g: dict[tuple[str, str], list[tuple[tuple[str, ...], float, float, int, int]]] = collections.defaultdict(list)
    perm_mig_by_2g: dict[tuple[str, str], list[tuple[tuple[str, ...], float, float, int, int]]] = collections.defaultdict(list)
    for r in tr_out:
        if r[7] != "migrated":
            continue
        is_t = bool(r[6] and not all(int(x) in all_day_wids for x in r[6].split(",") if x.isdigit())) or (r[5] not in ("", "all"))
        info = _tr_path_brgs(r[1])
        if not info:
            continue
        toks, b0, b1 = info
        target_idx = timed_by_2g if is_t else perm_mig_by_2g
        for i in range(len(toks) - 1):
            target_idx[(toks[i], toks[i + 1])].append((toks, b0, b1, int(r[2]), int(r[4])))

    if timed_by_2g or perm_mig_by_2g:
        before_dedup = len(tr_out)
        filtered_tr = []
        osm_timed_overridden = 0
        for r in tr_out:
            is_perm = (r[5] in ("", "all")) and (not r[6] or all(int(x) in all_day_wids for x in r[6].split(",") if x.isdigit()))
            shadowed = False
            # 1) Authoritative migrated timed TR unshadows stale OSM 24/7 permanent TR (NEVER drop migrated 24/7 TRs for OSM timed TRs!)
            if is_perm and r[7] != "migrated" and timed_by_2g:
                info = _tr_path_brgs(r[1])
                if info:
                    ptoks, pb0, pb1 = info
                    pcar, psc = int(r[2]), int(r[4])
                    for i in range(len(ptoks) - 1):
                        for ttoks, tb0, tb1, tcar, tsc in timed_by_2g.get((ptoks[i], ptoks[i + 1]), ()):
                            if not (_is_contig_sub(ptoks, ttoks) or _is_contig_sub(ttoks, ptoks)):
                                continue
                            if angle_diff_deg(pb0, tb0) > 35.0 or angle_diff_deg(pb1, tb1) > 35.0:
                                continue
                            if (pcar == 1 and tcar == 1) or (pcar == 0 and tcar == 0 and psc == 1 and tsc == 1):
                                shadowed = True
                                break
                        if shadowed:
                            break
            # 2) Authoritative migrated 24/7 permanent TR overrides stale OSM timed TR (e.g. Jianguo N Rd x Changan E Rd)
            elif (not is_perm) and r[7] != "migrated" and perm_mig_by_2g:
                info = _tr_path_brgs(r[1])
                if info:
                    otoks, ob0, ob1 = info
                    ocar, osc = int(r[2]), int(r[4])
                    for i in range(len(otoks) - 1):
                        for ptoks, pb0, pb1, pcar, psc in perm_mig_by_2g.get((otoks[i], otoks[i + 1]), ()):
                            if not (_is_contig_sub(otoks, ptoks) or _is_contig_sub(ptoks, otoks)):
                                continue
                            if angle_diff_deg(ob0, pb0) > 35.0 or angle_diff_deg(ob1, pb1) > 35.0:
                                continue
                            if (ocar == 1 and pcar == 1) or (ocar == 0 and pcar == 0 and osc == 1 and psc == 1):
                                shadowed = True
                                osm_timed_overridden += 1
                                break
                        if shadowed:
                            break
            if not shadowed:
                filtered_tr.append(r)
        tr_out = filtered_tr
        stats["turn_restrictions_unshadowed"] = before_dedup - len(tr_out)
        stats["osm_timed_tr_overridden_by_legacy_24_7"] = osm_timed_overridden

    stats["turn_restrictions_migrated"] = tr_migrated
    stats["turn_restrictions_timed"] = tr_timed_migrated
    stats["turn_restrictions_multihop"] = tr_multihop_migrated
    stats["turn_restrictions_rejected_angle"] = tr_rejected_angle
    stats["turn_restrictions_skipped_wrong_way"] = tr_skipped_wrong_way
    stats["time_windows_migrated"] = len(time_windows_out)
    stats["traffic_td_migrated"] = len(traffic_td_out)
    print(
        f"[Migrate] Turn restrictions & time rules migrated in {time.time()-t_tr:.1f}s: "
        f"turn_restr+{tr_migrated:,} (timed={tr_timed_migrated:,}, multihop={tr_multihop_migrated:,}, "
        f"skipped_wrong_way={tr_skipped_wrong_way:,}, rejected_angle={tr_rejected_angle:,}), "
        f"time_windows={len(time_windows_out)}, traffic_td={len(traffic_td_out)}",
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
# + Automatic Taiwan Alley / Street Name Backfill for Unnamed OSM Links
# =============================================================================
_ALLEY_PREFIX_RE = re.compile(
    r"^([0-9０-９一二三四五六七八九十百千甲乙丙丁]+巷(?:[0-9０-９一二三四五六七八九十百千甲乙丙丁]+弄)?"
    r"|[\u4e00-\u9fff]{1,5}巷(?:[0-9０-９一二三四五六七八九十百千]+弄)?)"
)
_LANE_ONLY_RE = re.compile(r"^([0-9０-９一二三四五六七八九十百千甲乙丙丁]+巷|[\u4e00-\u9fff]{1,5}巷)")
_VALID_ROAD_SUFFIX_RE = re.compile(r"(路|街|道|段|巷|弄|公路)$")
_FW_DIGITS_TRANS = str.maketrans("０１２３４５６７８９", "0123456789")


def rebind_link_addresses(dst: sqlite3.Connection, links: list[dict]) -> tuple[int, dict]:
    t0 = time.time()
    print("[Addresses] Building fast WGS84 0.001-deg link grid for doorplate re-binding...", flush=True)
    # Use 0.001 deg (~100m) grid in WGS84 degrees with cos(24 deg)=0.9135 scaling -> ~200k pts/sec in Python!
    COS_LAT = 0.9135
    grid: dict[int, list[tuple[int, float, float, float, float, int, str]]] = collections.defaultdict(list)
    unnamed_lids: set[int] = set()
    # Key = (gx << 20) | gy where gx = int(lon*1000), gy = int(lat*1000)
    for l in links:
        lid = l["link_id"]
        if not l["name_norm"] and l["road_class"] in ("lane", "alley", "local", "collector", "minor_road", "track"):
            unnamed_lids.add(lid)
        coords = l["coords"]
        x0, y0 = coords[0]
        x1, y1 = coords[-1]
        gx0 = int(min(x0, x1) * 1000.0)
        gx1 = int(max(x0, x1) * 1000.0)
        gy0 = int(min(y0, y1) * 1000.0)
        gy1 = int(max(y0, y1) * 1000.0)
        if gx1 - gx0 > 20 or gy1 - gy0 > 20:
            continue
        item = (lid, x0, y0, x1, y1, l["length_m"], l["name_norm"])
        for gx in range(gx0, gx1 + 1):
            base = gx << 20
            for gy in range(gy0, gy1 + 1):
                grid[base | gy].append(item)

    print(f"[Addresses] Grid ready ({len(grid):,} cells, {len(unnamed_lids):,} unnamed links) in {time.time()-t0:.1f}s. Snapping doorplates...", flush=True)
    sel_cur = dst.cursor()
    ins_cur = dst.cursor()
    sel_cur.execute("SELECT address_id, road_name, doorplate, geom FROM doorplates")

    batch = []
    bound = 0
    bound_fallback = 0
    total = 0
    max_d2_deg = (0.0007) ** 2    # ~75m primary snap radius
    max_d2_rural = (0.00165) ** 2  # ~180m fallback radius for rural/mountain/deep-alley doorplates
    unpack_dd = struct.unpack_from
    grid_get = grid.get
    alley_re_match = _ALLEY_PREFIX_RE.match
    lane_re_match = _LANE_ONLY_RE.match
    valid_suffix_search = _VALID_ROAD_SUFFIX_RE.search
    link_name_votes: dict[int, collections.Counter] = collections.defaultdict(collections.Counter)

    while True:
        rows = sel_cur.fetchmany(100000)
        if not rows:
            break
        for aid, rname, dp_text, gblob in rows:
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
            rn = rname.replace("臺", "台").strip() if rname else ""
            dp_norm = dp_text.translate(_FW_DIGITS_TRANS).strip() if dp_text else ""
            alley_pref = ""
            lane_token = ""
            if dp_norm:
                m_al = alley_re_match(dp_norm)
                if m_al:
                    alley_pref = m_al.group(1)
                    m_ln = lane_re_match(alley_pref)
                    lane_token = m_ln.group(1) if m_ln else alley_pref

            best_lid = -1
            best_off = 0
            best_score = 1e9
            best_d2 = 1e9
            # Pass 1: 3x3 cells (~75m), center cell first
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
                        # If the doorplate sits inside a specific alley (e.g. 78巷8弄), ONLY grant the name bonus
                        # to links whose name also contains that alley token (prevents main road from stealing alley doorplates!).
                        if rn and lname:
                            if lane_token:
                                name_match = (rn in lname and lane_token in lname)
                            else:
                                name_match = (rn in lname or lname in rn)
                        else:
                            name_match = False
                        score = d2 * 0.04 if name_match else d2
                        if score < best_score:
                            best_score = score
                            best_d2 = d2
                            best_lid = lid
                            best_off = int(t * l_len)
                if dgx == 0 and best_lid >= 0 and best_score < (0.00015 ** 2):
                    break  # Early exit when we already nailed an exact match < 16m

            # Pass 2 fallback: 5x5 ring (~180m) ONLY for the ~1.1% unbound rural/mountain doorplates
            if best_lid < 0:
                for dgx in (-2, -1, 0, 1, 2):
                    base = (gx + dgx) << 20
                    for dgy in (-2, -1, 0, 1, 2):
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
                            if d2 > max_d2_rural:
                                continue
                            if rn and lname:
                                if lane_token:
                                    name_match = (rn in lname and lane_token in lname)
                                else:
                                    name_match = (rn in lname or lname in rn)
                            else:
                                name_match = False
                            score = d2 * 0.04 if name_match else d2
                            if score < best_score:
                                best_score = score
                                best_d2 = d2
                                best_lid = lid
                                best_off = int(t * l_len)
                if best_lid >= 0:
                    bound_fallback += 1

            if best_lid >= 0:
                batch.append((best_lid, best_off, aid))
                bound += 1
                # Accumulate road/alley name votes for nearby (<= 45m) doorplates on unnamed OSM links
                if best_lid in unnamed_lids and rn and best_d2 <= (0.00042 ** 2):
                    cand_name = (rn + alley_pref) if (alley_pref and alley_pref not in rn) else rn
                    if valid_suffix_search(cand_name):
                        link_name_votes[best_lid][cand_name] += 1

        if len(batch) >= 200000:
            ins_cur.executemany("INSERT INTO link_addresses (link_id, offset_m, address_id) VALUES (?,?,?)", batch)
            batch.clear()
            if total % 1000000 < 100000:
                print(f"[Addresses] Processed {total:,} doorplates -> {bound:,} bound (+{bound_fallback:,} rural) ({time.time()-t0:.1f}s)...", flush=True)

    if batch:
        ins_cur.executemany("INSERT INTO link_addresses (link_id, offset_m, address_id) VALUES (?,?,?)", batch)
        batch.clear()
    dst.commit()
    print(f"[Addresses] Done! {bound:,} / {total:,} doorplates bound (+{bound_fallback:,} rural fallback) in {time.time()-t0:.1f}s", flush=True)

    # Backfill real Taiwan alley / street names onto unnamed OSM links via doorplate consensus voting
    tb = time.time()
    node_named_roads: dict[int, set[str]] = collections.defaultdict(set)
    for l in links:
        if l["name_norm"]:
            node_named_roads[l["from_node"]].add(l["name_norm"])
            node_named_roads[l["to_node"]].add(l["name_norm"])

    updates: list[tuple[str, str, str, int]] = []
    stats_by_class: collections.Counter = collections.Counter()
    alley_backfilled = 0
    street_backfilled = 0
    promoted_lane_to_alley = 0

    for lid, votes in link_name_votes.items():
        l = links[lid]
        total_v = sum(votes.values())
        if total_v < 2:
            continue
        best_name, best_cnt = votes.most_common(1)[0]
        ratio = best_cnt / total_v
        is_alley_name = ("巷" in best_name or "弄" in best_name)
        best_disp = normalize_taiwan_display_name(best_name)
        best_norm = norm_road_name(best_disp)
        if not best_norm:
            continue

        rc = l["road_class"]
        new_rc = rc
        if is_alley_name:
            if best_cnt < 2 or ratio < 0.55:
                continue
            alley_backfilled += 1
            if rc == "lane":
                new_rc = "alley"
                promoted_lane_to_alley += 1
        else:
            if rc == "track":
                continue
            # Never copy an adjacent named main road's bare name (without 巷/弄) onto a side service lane/driveway!
            adj_names = node_named_roads.get(l["from_node"], set()) | node_named_roads.get(l["to_node"], set())
            if rc == "lane" and best_norm in adj_names:
                continue
            if not ((best_cnt >= 2 and ratio >= 0.70) or (best_cnt >= 3 and ratio >= 0.60)):
                continue
            street_backfilled += 1

        l["name"] = best_disp
        l["name_norm"] = best_norm
        l["road_class"] = new_rc
        stats_by_class[rc] += 1
        updates.append((best_disp, new_rc, lid))

    if updates:
        dst.executemany(
            "UPDATE road_links SET name = ?, road_class = ? WHERE link_id = ?",
            updates,
        )
        dst.commit()
    backfill_stats = {
        "total_backfilled": len(updates),
        "alley_names": alley_backfilled,
        "street_names": street_backfilled,
        "promoted_lane_to_alley": promoted_lane_to_alley,
        "by_original_class": dict(stats_by_class),
    }
    print(
        f"[NameBackfill] Backfilled {len(updates):,} unnamed OSM links from Taiwan doorplates "
        f"(alleys={alley_backfilled:,}, streets={street_backfilled:,}, lane->alley={promoted_lane_to_alley:,}) "
        f"in {time.time()-tb:.1f}s",
        flush=True,
    )
    return bound, backfill_stats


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
            min_height_m REAL NOT NULL DEFAULT 0.0,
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


def _arc_point_and_bearing(pts: list[tuple[float, float]], frac: float = 0.5) -> tuple[float, float, float]:
    """Returns exact arc-length interpolated (x, y, forward_bearing_deg) at fraction `frac` along TWD97 polyline."""
    if len(pts) < 2:
        return (pts[0][0], pts[0][1], 0.0) if pts else (0.0, 0.0, 0.0)
    seg_lens = [math.hypot(pts[i + 1][0] - pts[i][0], pts[i + 1][1] - pts[i][1]) for i in range(len(pts) - 1)]
    total = sum(seg_lens)
    if total < 1e-6:
        return pts[0][0], pts[0][1], 0.0
    target = total * max(0.0, min(1.0, frac))
    acc = 0.0
    for i, sl in enumerate(seg_lens):
        if acc + sl >= target or i == len(seg_lens) - 1:
            t = max(0.0, min(1.0, (target - acc) / sl)) if sl > 1e-6 else 0.0
            x0, y0 = pts[i]
            x1, y1 = pts[i + 1]
            return x0 + t * (x1 - x0), y0 + t * (y1 - y0), bearing_deg(x0, y0, x1, y1)
        acc += sl
    x0, y0 = pts[-2]
    x1, y1 = pts[-1]
    return x1, y1, bearing_deg(x0, y0, x1, y1)


def _project_point_to_pts97(x: float, y: float, pts: list[tuple[float, float]]) -> tuple[float, float]:
    """Returns (min_dist_m, forward_bearing_deg) from (x, y) to TWD97 polyline."""
    best_d2 = 1e18
    best_brg = 0.0
    for i in range(len(pts) - 1):
        x0, y0 = pts[i]
        x1, y1 = pts[i + 1]
        dx = x1 - x0
        dy = y1 - y0
        l2 = dx * dx + dy * dy
        if l2 < 1e-6:
            continue
        t = ((x - x0) * dx + (y - y0) * dy) / l2
        if t < 0.0:
            t = 0.0
        elif t > 1.0:
            t = 1.0
        px = x0 + t * dx
        py = y0 + t * dy
        d2 = (x - px) ** 2 + (y - py) ** 2
        if d2 < best_d2:
            best_d2 = d2
            best_brg = bearing_deg(x0, y0, x1, y1)
    return math.sqrt(best_d2), best_brg


def migrate_speeds_from_legacy_primary(legacy_path: str, links: list[dict]) -> dict:
    """
    Legacy-Primary Speed Limit Matcher (OSM -> Legacy ShioriMaster.gpkg):
    Prioritizes verified speed limits from `legacy_path` across ALL road classes (freeways,
    expressways, ramps, arterials, collectors, locals, alleys, lanes), falling back to OSM
    `maxspeed` / road-class defaults ONLY when no geometrically compatible legacy link exists.
    Strict vertical-layer, ramp, and road-class guards prevent cross-layer speed leakage.
    """
    t0 = time.time()
    print(f"[Speeds] Loading legacy road_links from {legacy_path} for legacy-primary speed matching...", flush=True)
    lcon = sqlite3.connect(f"file:{legacy_path}?mode=ro", uri=True)
    lcur = lcon.cursor()

    cell_m = 100.0
    inv = 1.0 / cell_m
    leg_records: list[tuple] = []
    leg_grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)

    for (
        rclass, rform, ow, spd_f, spd_b, allow_car_l, is_rmp, is_elev, is_tun, name, gblob
    ) in lcur.execute(
        "SELECT road_class, road_form, oneway, speed_fwd_kmh, speed_bwd_kmh, allow_car, "
        "is_ramp, is_elevated, is_tunnel, name, geom "
        "FROM road_links WHERE speed_fwd_kmh > 0 OR speed_bwd_kmh > 0"
    ):
        if not gblob:
            continue
        wgs = decode_linestring(gblob)
        if len(wgs) < 2:
            continue
        pts97 = [wgs84_to_twd97(lon, lat) for lon, lat in wgs]
        xs = [p[0] for p in pts97]
        ys = [p[1] for p in pts97]
        minx, maxx = min(xs), max(xs)
        miny, maxy = min(ys), max(ys)
        sf = int(spd_f or 0)
        sb = int(spd_b or 0)
        if sf <= 0 and sb <= 0:
            continue
        if sf <= 0:
            sf = sb
        if sb <= 0:
            sb = sf
        rec_idx = len(leg_records)
        leg_records.append((
            pts97,
            rclass or "local",
            rform or "normal",
            ow or "both",
            sf,
            sb,
            1 if (allow_car_l is None or allow_car_l) else 0,
            1 if is_rmp else 0,
            1 if is_elev else 0,
            1 if is_tun else 0,
            norm_road_name(name or ""),
            minx, maxx, miny, maxy,
        ))

        gx0 = int(math.floor(minx * inv))
        gx1 = int(math.floor(maxx * inv))
        gy0 = int(math.floor(miny * inv))
        gy1 = int(math.floor(maxy * inv))
        if gx1 - gx0 <= 20 and gy1 - gy0 <= 20:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    leg_grid[(gx, gy)].append(rec_idx)
        else:
            # Long freeway/tunnel links (>2 km): step every 75m along polyline so every segment is indexed!
            cells_added: set[tuple[int, int]] = set()
            for i in range(len(pts97) - 1):
                x0, y0 = pts97[i]
                x1, y1 = pts97[i + 1]
                slen = math.hypot(x1 - x0, y1 - y0)
                steps = max(1, int(math.ceil(slen / 75.0)))
                for st in range(steps + 1):
                    f = st / steps
                    cx = x0 + f * (x1 - x0)
                    cy = y0 + f * (y1 - y0)
                    key = (int(math.floor(cx * inv)), int(math.floor(cy * inv)))
                    if key not in cells_added:
                        cells_added.add(key)
                        leg_grid[key].append(rec_idx)

    lcon.close()
    print(f"[Speeds] Indexed {len(leg_records):,} legacy links across {len(leg_grid):,} cells in {time.time()-t0:.1f}s", flush=True)

    t1 = time.time()
    matched_total = 0
    changed_total = 0
    fallback_osm_total = 0
    matched_by_class: collections.Counter[str] = collections.Counter()
    total_by_class: collections.Counter[str] = collections.Counter()

    SURFACE_MAJOR = {"highway", "arterial", "major_road", "minor_road", "collector"}
    LOCAL_CLASSES = {"local", "alley", "lane", "track"}

    def _match_at_point(
        ol: dict, x: float, y: float, mbrg: float
    ) -> tuple[int, int] | None:
        ocls = ol["road_class"]
        oform = ol.get("road_form", "normal")
        o_car = int(ol.get("allow_car", 1))
        o_rmp = 1 if ol["is_ramp"] else 0
        o_elev = 1 if ol["is_elevated"] else 0
        o_tun = 1 if ol["is_tunnel"] else 0
        o_ow = ol["oneway"]
        o_nm = ol["name_norm"]

        if ocls == "freeway" and not o_rmp:
            max_dist, max_ang = 34.0, 35.0
            min_spd, max_spd = 50, 110
            group = 0
        elif ocls == "expressway" and not o_rmp:
            max_dist, max_ang = 32.0, 35.0
            min_spd, max_spd = 40, 100
            group = 1
        elif o_rmp:
            max_dist, max_ang = 32.0, 42.0
            min_spd, max_spd = 30, 70
            group = 2
        elif ocls in SURFACE_MAJOR:
            max_dist, max_ang = 28.0, 36.0
            min_spd = 15
            max_spd = 70 if ocls in ("minor_road", "collector") else 90
            group = 3
        else:
            max_dist, max_ang = 22.0, 36.0
            min_spd = 10
            max_spd = 60 if ocls == "local" else 50
            group = 4

        gx = int(math.floor(x * inv))
        gy = int(math.floor(y * inv))
        seen: set[int] = set()
        best_score = 1e18
        best_pair: tuple[int, int] | None = None

        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                cands = leg_grid.get((gx + dx, gy + dy))
                if not cands:
                    continue
                for idx in cands:
                    if idx in seen:
                        continue
                    seen.add(idx)
                    lpts, lcls, lform, low, lsf, lsb, lcar, lrmp, lelev, ltun, lnm, minx, maxx, miny, maxy = leg_records[idx]
                    if x < minx - max_dist or x > maxx + max_dist or y < miny - max_dist or y > maxy + max_dist:
                        continue

                    # Prevent motorcycle-only lanes (`allow_car=0`, e.g. 大度橋機車道 40km/h) from leaking onto car mainlines!
                    if o_car == 1 and lcar == 0:
                        continue

                    # Strict class / vertical-layer / road_form compatibility guards
                    class_pen = 0.0
                    layer_pen = 0.0
                    form_pen = 0.0
                    if group == 0:  # Freeway mainline
                        if lcls != "freeway" or lrmp:
                            continue
                        if o_tun != ltun:
                            layer_pen += 22.0
                    elif group == 1:  # Expressway mainline (also match Legacy major_road/collector for riverfront viaducts like 新北環快!)
                        if lrmp:
                            continue
                        if lcls not in ("expressway", "freeway", "highway", "arterial", "major_road", "collector"):
                            continue
                        if lcls in ("expressway", "freeway"):
                            # OSM sometimes omits bridge=yes on elevated viaducts (e.g. 建國快速道路); only minor pen if elev differs
                            if o_elev != lelev:
                                layer_pen += 5.0
                        else:
                            if o_elev and not lelev:
                                layer_pen += 22.0
                            elif not o_elev and lelev:
                                layer_pen += 10.0
                            if lcls == "arterial":
                                class_pen += 7.0
                            elif lcls == "major_road":
                                class_pen += 11.0
                            elif lcls == "collector":
                                class_pen += 14.0
                        if o_tun != ltun:
                            layer_pen += 20.0
                    elif group == 2:  # Ramps
                        if lcls == "freeway" and not lrmp and lsf >= 80:
                            continue
                        if not lrmp:
                            class_pen += 20.0
                        if o_elev != lelev:
                            layer_pen += 8.0
                    elif group == 3:  # Surface arterial / major / minor / collector
                        if not o_elev and lcls in ("freeway", "expressway") and (lelev or lcls == "freeway"):
                            continue
                        if not o_tun and ltun and lcls in ("freeway", "expressway"):
                            continue
                        if lrmp:
                            class_pen += 16.0
                        if o_elev != lelev:
                            layer_pen += 18.0
                        if o_tun != ltun:
                            layer_pen += 18.0
                        if lcls in LOCAL_CLASSES:
                            class_pen += 12.0
                    else:  # Local / alley / lane / track
                        if lcls in ("freeway", "expressway") or lelev or lrmp:
                            continue
                        if ltun and not o_tun:
                            continue
                        if lcls in ("arterial", "major_road", "highway"):
                            class_pen += 14.0

                    # Road-form guard: stop slow_lane / restricted_lane / junction_connector from polluting mainline speeds!
                    if oform == "slow_lane":
                        if lform == "slow_lane":
                            form_pen -= 10.0
                        elif lform == "fast_lane":
                            form_pen += 24.0
                    elif oform == "fast_lane":
                        if lform == "fast_lane":
                            form_pen -= 10.0
                        elif lform in ("slow_lane", "restricted_lane"):
                            form_pen += 30.0
                    else:
                        if lform in ("slow_lane", "restricted_lane"):
                            form_pen += 24.0
                        elif lform == "lane_connector":
                            form_pen += 14.0
                        elif lform == "junction_connector":
                            form_pen += 10.0

                    dist, lbrg = _project_point_to_pts97(x, y, lpts)
                    if dist > max_dist:
                        continue

                    ad_same = angle_diff_deg(mbrg, lbrg)
                    ad_rev = angle_diff_deg(mbrg, (lbrg + 180.0) % 360.0)

                    # Resolve directional speeds respecting oneway flags
                    cand_fwd = 0
                    cand_bwd = 0
                    best_ad = 999.0
                    if o_ow == "forward":
                        if low in ("both", "forward") and ad_same <= max_ang:
                            cand_fwd = lsf
                            cand_bwd = lsf
                            best_ad = ad_same
                        if low in ("both", "backward") and ad_rev <= max_ang and ad_rev < best_ad:
                            cand_fwd = lsb
                            cand_bwd = lsb
                            best_ad = ad_rev
                    elif o_ow == "backward":
                        # OSM travel direction is opposite to geometry
                        if low in ("both", "forward") and ad_rev <= max_ang:
                            cand_fwd = lsf
                            cand_bwd = lsf
                            best_ad = ad_rev
                        if low in ("both", "backward") and ad_same <= max_ang and ad_same < best_ad:
                            cand_fwd = lsb
                            cand_bwd = lsb
                            best_ad = ad_same
                    else:
                        if ad_same <= max_ang:
                            cand_fwd = lsf
                            cand_bwd = lsb if low == "both" else lsf
                            best_ad = ad_same
                        elif ad_rev <= max_ang:
                            cand_fwd = lsb if low == "both" else lsf
                            cand_bwd = lsf
                            best_ad = ad_rev

                    if best_ad > max_ang:
                        continue
                    if not (min_spd <= cand_fwd <= max_spd and min_spd <= cand_bwd <= max_spd):
                        continue

                    name_bonus = 12.0 if (o_nm and lnm and (o_nm in lnm or lnm in o_nm)) else 0.0
                    score = dist + 0.40 * best_ad + class_pen + layer_pen + form_pen - name_bonus
                    if score < best_score:
                        best_score = score
                        best_pair = (cand_fwd, cand_bwd)

        return best_pair

    matched_lids: set[int] = set()
    for ol in links:
        ocls = ol["road_class"]
        total_by_class[ocls] += 1
        # Keep unnamed private driveways (`restricted_lane`) at 15 km/h so through-traffic routing avoids them
        if ol["road_form"] == "restricted_lane" and not ol["name_norm"]:
            fallback_osm_total += 1
            continue
        pts = ol["pts97"]
        if len(pts) < 2:
            fallback_osm_total += 1
            continue

        mx, my, mbrg = _arc_point_and_bearing(pts, 0.5)
        res = _match_at_point(ol, mx, my, mbrg)
        if res is None and ol["length_m"] >= 160:
            for frac in (0.25, 0.75):
                px, py, pbrg = _arc_point_and_bearing(pts, frac)
                res = _match_at_point(ol, px, py, pbrg)
                if res is not None:
                    break

        if res is not None:
            nf, nb = res
            if ol["speed_fwd_kmh"] != nf or ol["speed_bwd_kmh"] != nb:
                ol["speed_fwd_kmh"] = nf
                ol["speed_bwd_kmh"] = nb
                changed_total += 1
            matched_total += 1
            matched_lids.add(ol["link_id"])
            matched_by_class[ocls] += 1
        else:
            fallback_osm_total += 1

    # Pass 2: Topological same-corridor propagation (up to 3 hops) for unmatched OSM splits
    propagated_total = 0
    if any("from_node" in ol for ol in links):
        node_to_links: dict[int, list[dict]] = collections.defaultdict(list)
        for ol in links:
            fn = ol.get("from_node")
            tn = ol.get("to_node")
            if fn is not None:
                node_to_links[fn].append(ol)
            if tn is not None:
                node_to_links[tn].append(ol)

        for _hop in range(3):
            newly_matched: list[tuple[dict, int, int]] = []
            for ol in links:
                lid = ol["link_id"]
                if lid in matched_lids:
                    continue
                if ol["road_form"] == "restricted_lane" and not ol["name_norm"]:
                    continue
                cand_spds: list[int] = []
                for nd in (ol.get("from_node"), ol.get("to_node")):
                    if nd is None:
                        continue
                    for nb in node_to_links.get(nd, ()):
                        if nb["link_id"] == lid or nb["link_id"] not in matched_lids:
                            continue
                        if (
                            nb["road_class"] == ol["road_class"]
                            and nb["is_ramp"] == ol["is_ramp"]
                            and nb["is_elevated"] == ol["is_elevated"]
                            and nb["is_tunnel"] == ol["is_tunnel"]
                        ):
                            if ol["name_norm"] and nb["name_norm"] and ol["name_norm"] != nb["name_norm"]:
                                continue
                            cand_spds.append(nb["speed_fwd_kmh"])
                if cand_spds:
                    # Pick median/mode speed from verified legacy neighbors
                    cand_spds.sort()
                    med = cand_spds[len(cand_spds) // 2]
                    newly_matched.append((ol, med, med))
            if not newly_matched:
                break
            for ol, nf, nb_s in newly_matched:
                if ol["speed_fwd_kmh"] != nf or ol["speed_bwd_kmh"] != nb_s:
                    ol["speed_fwd_kmh"] = nf
                    ol["speed_bwd_kmh"] = nb_s
                    changed_total += 1
                matched_lids.add(ol["link_id"])
                matched_total += 1
                propagated_total += 1
                fallback_osm_total = max(0, fallback_osm_total - 1)
                matched_by_class[ol["road_class"]] += 1

    # Pass 3: Sanitize remaining truly-unmatched OSM fallback speeds to valid Taiwan standards
    # (eliminates non-Taiwan 45 km/h ramps, 20 km/h alleys/lanes, and bogus OSM maxspeed outliers like 100/40 collectors!)
    sanitized_total = 0
    for ol in links:
        if ol["link_id"] in matched_lids:
            continue
        if ol["road_form"] == "restricted_lane":
            continue
        ocls = ol["road_class"]
        o_rmp = ol["is_ramp"]
        sf = int(ol["speed_fwd_kmh"])
        sb = int(ol["speed_bwd_kmh"])

        def _sanitize(v: int) -> int:
            if o_rmp:
                if v == 45 or v < 40:
                    return 40
                if v > 60:
                    return 60
                return v
            if ocls == "freeway":
                return 100 if (v < 60 or v > 110) else v
            if ocls == "expressway":
                if v < 50 or v > 90:
                    return 70
                return v
            if ocls in ("highway", "arterial", "major_road"):
                if v < 40 or v > 70 or v % 10 != 0:
                    return 50
                return v
            if ocls in ("minor_road", "collector"):
                if v < 30 or v > 60 or v % 10 != 0:
                    return 40
                return v
            # local / alley / lane / track (normal Taiwan alleys/lanes = 30 km/h, never 20 km/h default!)
            if v < 30 or v > 50 or v % 10 != 0:
                return 30
            return v

        nsf = _sanitize(sf)
        nsb = _sanitize(sb)
        # Never allow wild >20 km/h asymmetry on unmatched two-way OSM fallbacks (e.g. 100/40 collector)
        if ol["oneway"] == "both" and abs(nsf - nsb) > 10:
            nsf = nsb = min(nsf, nsb)
        if nsf != sf or nsb != sb:
            ol["speed_fwd_kmh"] = nsf
            ol["speed_bwd_kmh"] = nsb
            sanitized_total += 1
            changed_total += 1

    pct = (matched_total * 100.0 / max(1, len(links)))
    print(
        f"[Speeds] Legacy-primary match done in {time.time()-t1:.1f}s: "
        f"matched={matched_total:,}/{len(links):,} ({pct:.1f}%, propagated=+{propagated_total:,}), "
        f"changed={changed_total:,}, osm_fallback={fallback_osm_total:,} (sanitized={sanitized_total:,})",
        flush=True,
    )
    for cls in sorted(total_by_class.keys()):
        tot = total_by_class[cls]
        m = matched_by_class[cls]
        print(f"  [Speeds] {cls:12s}: {m:7,}/{tot:7,} ({m*100.0/max(1,tot):5.1f}%)", flush=True)

    return {
        "speeds_legacy_matched": matched_total,
        "speeds_legacy_propagated": propagated_total,
        "speeds_legacy_changed": changed_total,
        "speeds_osm_fallback": fallback_osm_total,
        "speeds_osm_sanitized": sanitized_total,
        "speeds_matched_pct": round(pct, 2),
        "speeds_matched_by_class": dict(matched_by_class),
    }


def enrich_existing_osm_gpkg_speeds(osm_gpkg: str, legacy_gpkg: str) -> dict:
    """In-place fast legacy-primary speed enrichment on an existing ShioriOsmMaster.gpkg."""
    t0 = time.time()
    print(f"[SpeedsInPlace] Loading OSM road_links from {osm_gpkg}...", flush=True)
    ocon = sqlite3.connect(osm_gpkg)
    ocur = ocon.cursor()
    links: list[dict] = []
    for (
        lid, fn, tn, name, rclass, rform, ow, lm, sf, sb, acar, is_elev, is_tun, is_rmp, gblob
    ) in ocur.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, length_m, "
        "speed_fwd_kmh, speed_bwd_kmh, allow_car, is_elevated, is_tunnel, is_ramp, geom "
        "FROM road_links ORDER BY link_id"
    ):
        wgs = decode_linestring(gblob) if gblob else []
        pts97 = [wgs84_to_twd97(lon, lat) for lon, lat in wgs]
        links.append({
            "link_id": lid,
            "from_node": fn,
            "to_node": tn,
            "name": name or "",
            "name_norm": norm_road_name(name or ""),
            "road_class": rclass or "local",
            "road_form": rform or "normal",
            "oneway": ow or "both",
            "length_m": int(lm or 0),
            "speed_fwd_kmh": int(sf or 0),
            "speed_bwd_kmh": int(sb or 0),
            "allow_car": int(acar if acar is not None else 1),
            "is_elevated": int(is_elev or 0),
            "is_tunnel": int(is_tun or 0),
            "is_ramp": int(is_rmp or 0),
            "pts97": pts97,
        })
    print(f"[SpeedsInPlace] Loaded {len(links):,} OSM links in {time.time()-t0:.1f}s", flush=True)

    orig_speeds = [(l["speed_fwd_kmh"], l["speed_bwd_kmh"]) for l in links]
    res = migrate_speeds_from_legacy_primary(legacy_gpkg, links)

    updates = [
        (l["speed_fwd_kmh"], l["speed_bwd_kmh"], l["link_id"])
        for l, (osf, osb) in zip(links, orig_speeds)
        if l["speed_fwd_kmh"] != osf or l["speed_bwd_kmh"] != osb
    ]
    tw = time.time()
    ocon.execute("PRAGMA synchronous = OFF")
    ocon.execute("PRAGMA journal_mode = WAL")
    ocon.executemany(
        "UPDATE road_links SET speed_fwd_kmh = ?, speed_bwd_kmh = ? WHERE link_id = ?",
        updates,
    )
    ocon.commit()
    ocon.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    ocon.close()
    print(f"[SpeedsInPlace] Updated {len(updates):,} rows in {osm_gpkg} in {time.time()-tw:.1f}s", flush=True)
    return res


def rebuild_existing_osm_gpkg_lanes_and_speeds(osm_gpkg: str, legacy_gpkg: str) -> dict:
    """Fast in-place Legacy-Primary rebuild of BOTH `lane_connections` AND `speed_fwd_kmh/speed_bwd_kmh`."""
    t0 = time.time()
    print(f"[Lanes+Speeds] Loading OSM road_links & existing OSM fallback lanes from {osm_gpkg}...", flush=True)
    ocon = sqlite3.connect(osm_gpkg)
    ocur = ocon.cursor()
    links: list[dict] = []
    for (
        lid, fn, tn, name, rclass, rform, ow, lm, sf, sb, acar, asc, is_elev, is_tun, is_rmp, gblob
    ) in ocur.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, length_m, "
        "speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_scooter, is_elevated, is_tunnel, is_ramp, geom "
        "FROM road_links ORDER BY link_id"
    ):
        wgs = decode_linestring(gblob) if gblob else []
        pts97 = [wgs84_to_twd97(lon, lat) for lon, lat in wgs]
        links.append({
            "link_id": lid,
            "from_node": fn,
            "to_node": tn,
            "name": name or "",
            "name_norm": norm_road_name(name or ""),
            "road_class": rclass or "local",
            "road_form": rform or "normal",
            "oneway": ow or "both",
            "length_m": int(lm or 0),
            "speed_fwd_kmh": int(sf or 0),
            "speed_bwd_kmh": int(sb or 0),
            "allow_car": int(acar if acar is not None else 1),
            "allow_scooter": int(asc if asc is not None else 1),
            "is_elevated": int(is_elev or 0),
            "is_tunnel": int(is_tun or 0),
            "is_ramp": int(is_rmp or 0),
            "pts97": pts97,
        })
    # Preserve existing OSM turn:lanes rows normalized to single-target per row as fallback ONLY
    existing_osm_lanes: list[tuple] = []
    for (flid, flane, lcnt, arrows, to_csv) in ocur.execute(
        "SELECT from_link_id, first_lane, lane_count, lane_arrows, to_link_ids FROM lane_connections WHERE source='osm'"
    ):
        for tok in str(to_csv or "").split(","):
            tok = tok.strip()
            if tok.isdigit():
                existing_osm_lanes.append((int(flid), int(flane), int(lcnt), arrows, tok, "osm"))
    print(
        f"[Lanes+Speeds] Loaded {len(links):,} OSM links + {len(existing_osm_lanes):,} single-target OSM fallback lane rows in {time.time()-t0:.1f}s",
        flush=True,
    )

    # 1. Build adjacency & spatial index
    adj = build_directed_adj(links)
    tsidx = time.time()
    sidx = OsmSpatialIndex(links, cell_m=100.0)
    print(f"[Lanes+Speeds] Spatial index built in {time.time()-tsidx:.1f}s", flush=True)

    # 2. Load legacy link geometry & flags + migrate legacy lane_connections (100% Legacy-Primary!)
    t_leg = time.time()
    lcon = sqlite3.connect(f"file:{legacy_gpkg}?mode=ro", uri=True)
    lcur = lcon.cursor()
    leg_geom_mini: dict[int, tuple[float, float, float, float, float, float, str]] = {}
    leg_lane_flags: dict[int, tuple[int, int, int, int]] = {}
    leg_to_osm: dict[int, tuple[int, bool]] = {}
    MAJOR_CLASSES = {"freeway", "expressway", "highway", "arterial", "major_road", "minor_road", "collector"}
    for (lid, name, rclass, acar, is_rmp, is_elev, is_tun, gblob) in lcur.execute(
        "SELECT link_id, name, road_class, allow_car, is_ramp, is_elevated, is_tunnel, geom FROM road_links"
    ):
        if not gblob:
            continue
        wgs = decode_linestring(gblob)
        if len(wgs) < 2:
            continue
        u_x, u_y = wgs84_to_twd97(wgs[0][0], wgs[0][1])
        v_x, v_y = wgs84_to_twd97(wgs[-1][0], wgs[-1][1])
        p1_x, p1_y = wgs84_to_twd97(wgs[1][0], wgs[1][1])
        pm_x, pm_y = wgs84_to_twd97(wgs[-2][0], wgs[-2][1])
        nm_norm = norm_road_name(name or "")
        leg_geom_mini[lid] = (u_x, u_y, v_x, v_y, bearing_deg(u_x, u_y, p1_x, p1_y), bearing_deg(pm_x, pm_y, v_x, v_y), nm_norm)
        leg_lane_flags[lid] = (int(is_elev or 0), int(is_tun or 0), int(is_rmp or 0), int(acar if acar is not None else 1))
        if rclass in MAJOR_CLASSES:
            mid_i = max(1, len(wgs) // 2)
            mx0, my0 = wgs84_to_twd97(wgs[mid_i - 1][0], wgs[mid_i - 1][1])
            mx1, my1 = wgs84_to_twd97(wgs[mid_i][0], wgs[mid_i][1])
            ml = sidx.match_link(
                0.5 * (mx0 + mx1), 0.5 * (my0 + my1), bearing_deg(mx0, my0, mx1, my1),
                max_dist_m=28.0, max_angle_deg=35.0, prefer_name=name or "",
                prefer_elevated=bool(is_elev), prefer_tunnel=bool(is_tun),
            )
            if ml:
                leg_to_osm[lid] = (ml[0], ml[1] == "forward")
    print(f"[Lanes+Speeds] Loaded {len(leg_geom_mini):,} legacy geometries in {time.time()-t_leg:.1f}s", flush=True)

    exit_end_cache: dict[tuple[int, bool, bool], tuple[int, bool] | None] = {}

    def map_legacy_exit_end(old_lid: int, leg_fwd: bool, wide_named: bool = False) -> tuple[int, bool] | None:
        key = (old_lid, leg_fwd, wide_named)
        if key in exit_end_cache:
            return exit_end_cache[key]
        gm = leg_geom_mini.get(old_lid)
        res = None
        if gm:
            ux, uy, vx, vy, brg_u_dep, brg_v_arr, rname = gm
            if leg_fwd:
                ep_x, ep_y, arr_brg = vx, vy, brg_v_arr
            else:
                ep_x, ep_y, arr_brg = ux, uy, (brg_u_dep + 180.0) % 360.0
            max_d = 52.0 if (wide_named and rname) else 38.0
            req_nm_beyond = 38.0 if (wide_named and rname) else 999.0
            lf = leg_lane_flags.get(old_lid)
            p_elev = bool(lf[0]) if lf else None
            p_tun = bool(lf[1]) if lf else None
            p_rmp = bool(lf[2]) if lf else None
            p_car = bool(lf[3]) if lf else None
            m = sidx.match_approach_endpoint(
                ep_x, ep_y, arr_brg, max_dist_m=max_d, max_angle_deg=42.0,
                prefer_name=rname, require_name_beyond_m=req_nm_beyond,
                prefer_elevated=p_elev, prefer_tunnel=p_tun, prefer_ramp=p_rmp, prefer_car=p_car,
            )
            if m:
                res = (m[0], m[1] == "forward")
            else:
                rad_b = math.radians(arr_brg)
                ml = sidx.match_link(
                    ep_x - 10.0 * math.sin(rad_b), ep_y - 10.0 * math.cos(rad_b),
                    arr_brg, max_dist_m=38.0, max_angle_deg=38.0, prefer_name=rname,
                    prefer_elevated=p_elev, prefer_tunnel=p_tun,
                )
                if ml:
                    res = (ml[0], ml[1] == "forward")
        exit_end_cache[key] = res
        return res

    t_lc = time.time()
    lanes_out: list[tuple] = []
    legacy_lane_links: set[int] = set()
    seen_lane_keys: set[tuple[int, int, int, str, str]] = set()
    migrated_lanes = 0
    migrated_multihop = 0
    for (old_from, first_lane, lane_cnt, arrows, to_csv) in lcur.execute(
        "SELECT from_link_id, first_lane, lane_count, lane_arrows, to_link_ids FROM lane_connections"
    ):
        gm_from = leg_geom_mini.get(old_from)
        if not gm_from:
            continue
        f_ux, f_uy, f_vx, f_vy, f_brg_u, f_brg_v, f_name = gm_from
        to_lids = [int(t.strip()) for t in to_csv.split(",") if t.strip().isdigit()]
        if not to_lids:
            continue
        gm_t0 = leg_geom_mini.get(to_lids[0])
        if gm_t0:
            tux, tuy, tvx, tvy = gm_t0[0], gm_t0[1], gm_t0[2], gm_t0[3]
            d_v = min((f_vx - tux) ** 2 + (f_vy - tuy) ** 2, (f_vx - tvx) ** 2 + (f_vy - tvy) ** 2)
            d_u = min((f_ux - tux) ** 2 + (f_uy - tuy) ** 2, (f_ux - tvx) ** 2 + (f_uy - tvy) ** 2)
            leg_fwd = (d_v <= d_u)
        else:
            leg_fwd = True

        fm = map_legacy_exit_end(old_from, leg_fwd, wide_named=bool(f_name))
        if not fm:
            fm_mid = leg_to_osm.get(old_from)
            if not fm_mid:
                continue
            osm_from, osm_fwd = fm_mid[0], (fm_mid[1] if leg_fwd else (not fm_mid[1]))
        else:
            osm_from, osm_fwd = fm

        ol = links[osm_from]
        cur_lid = osm_from
        cur_node = ol["to_node"] if osm_fwd else ol["from_node"]
        cur_pt = ol["pts97"][-1] if osm_fwd else ol["pts97"][0]

        mapped_tgts: list[int] = []
        for step_idx, old_to in enumerate(to_lids):
            cur_outs = [o for o in adj.get(cur_node, ()) if o[0] != cur_lid]
            if not cur_outs:
                break
            cx, cy = cur_pt[0], cur_pt[1]
            gm = leg_geom_mini.get(old_to)
            tlf = leg_lane_flags.get(old_to)
            matched_step: list[tuple[int, bool, int]] = []
            if gm:
                ux, uy, vx, vy, brg_u_dep, brg_v_arr, tname = gm
                du = (ux - cx) ** 2 + (uy - cy) ** 2
                dv = (vx - cx) ** 2 + (vy - cy) ** 2
                max_d2 = 3600.0 if step_idx == 0 else 4900.0
                if min(du, dv) <= max_d2:
                    dep_brg = brg_u_dep if du <= dv else (brg_v_arr + 180.0) % 360.0
                    best_ad = 36.0
                    best_1hop = None
                    for olid, ofwd, onxt, obrg in cur_outs:
                        ad = angle_diff_deg(dep_brg, obrg)
                        if tname and links[olid]["name_norm"] and (tname in links[olid]["name_norm"] or links[olid]["name_norm"] in tname):
                            ad -= 6.0
                        if tlf:
                            if bool(links[olid]["is_elevated"]) != bool(tlf[0]):
                                ad += 14.0
                            if bool(links[olid]["is_tunnel"]) != bool(tlf[1]):
                                ad += 14.0
                        if ad < best_ad:
                            best_ad = ad
                            best_1hop = (olid, ofwd, onxt)
                    if best_1hop is not None:
                        matched_step = [best_1hop]
                    else:
                        best_ad2 = 32.0
                        best_2hop = None
                        for o1_lid, o1_fwd, o1_nxt, _ in cur_outs:
                            if links[o1_lid]["length_m"] <= 65:
                                for o2_lid, o2_fwd, o2_nxt, o2_brg in adj.get(o1_nxt, ()):
                                    if o2_lid == o1_lid or o2_lid == cur_lid:
                                        continue
                                    ad = angle_diff_deg(dep_brg, o2_brg)
                                    if tname and links[o2_lid]["name_norm"] and (tname in links[o2_lid]["name_norm"] or links[o2_lid]["name_norm"] in tname):
                                        ad -= 6.0
                                    if tlf:
                                        if bool(links[o2_lid]["is_elevated"]) != bool(tlf[0]):
                                            ad += 14.0
                                        if bool(links[o2_lid]["is_tunnel"]) != bool(tlf[1]):
                                            ad += 14.0
                                    if ad < best_ad2:
                                        best_ad2 = ad
                                        best_2hop = [(o1_lid, o1_fwd, o1_nxt), (o2_lid, o2_fwd, o2_nxt)]
                        if best_2hop is not None:
                            matched_step = best_2hop
            if not matched_step:
                tm = leg_to_osm.get(old_to)
                if tm:
                    cand_olid = tm[0]
                    for olid, ofwd, onxt, _ in cur_outs:
                        if olid == cand_olid:
                            matched_step = [(olid, ofwd, onxt)]
                            break
            if not matched_step:
                break
            for olid, ofwd, onxt in matched_step:
                if olid not in mapped_tgts:
                    mapped_tgts.append(olid)
                cur_lid = olid
                cur_node = onxt
                cur_pt = links[olid]["pts97"][-1] if ofwd else links[olid]["pts97"][0]

        if mapped_tgts:
            tgt_str = ",".join(str(x) for x in mapped_tgts)
            lkey = (osm_from, int(first_lane), int(lane_cnt), arrows, tgt_str)
            if lkey not in seen_lane_keys:
                seen_lane_keys.add(lkey)
                lanes_out.append((osm_from, int(first_lane), int(lane_cnt), arrows, tgt_str, "migrated"))
                legacy_lane_links.add(osm_from)
                migrated_lanes += 1
                if len(mapped_tgts) >= 2:
                    migrated_multihop += 1
    lcon.close()

    osm_fallback_lanes = 0
    for row in existing_osm_lanes:
        if row[0] not in legacy_lane_links:
            lkey = (row[0], int(row[1]), int(row[2]), row[3], row[4])
            if lkey not in seen_lane_keys:
                seen_lane_keys.add(lkey)
                lanes_out.append(row)
                osm_fallback_lanes += 1
    print(
        f"[Lanes+Speeds] Legacy-primary lanes rebuilt in {time.time()-t_lc:.1f}s: "
        f"migrated={migrated_lanes:,} (multi-hop={migrated_multihop:,}, links={len(legacy_lane_links):,}), "
        f"osm_fallback={osm_fallback_lanes:,}, total={len(lanes_out):,}",
        flush=True,
    )

    # Free heavy spatial index before speed matching
    del sidx, adj, leg_geom_mini, leg_lane_flags, leg_to_osm, exit_end_cache

    # 3. Run upgraded Legacy-Primary Speed Limit Matcher + neighbor propagation + Taiwan fallback sanitizer
    orig_speeds = [(l["speed_fwd_kmh"], l["speed_bwd_kmh"]) for l in links]
    speed_res = migrate_speeds_from_legacy_primary(legacy_gpkg, links)
    speed_updates = [
        (l["speed_fwd_kmh"], l["speed_bwd_kmh"], l["link_id"])
        for l, (osf, osb) in zip(links, orig_speeds)
        if l["speed_fwd_kmh"] != osf or l["speed_bwd_kmh"] != osb
    ]

    # 4. Write BOTH lane_connections and updated speeds atomically
    tw = time.time()
    ocon.execute("PRAGMA synchronous = OFF")
    ocon.execute("PRAGMA journal_mode = WAL")
    ocon.execute("DELETE FROM lane_connections")
    ocon.executemany(
        "INSERT INTO lane_connections (from_link_id, first_lane, lane_count, lane_arrows, to_link_ids, source) VALUES (?,?,?,?,?,?)",
        lanes_out,
    )
    ocon.executemany(
        "UPDATE road_links SET speed_fwd_kmh = ?, speed_bwd_kmh = ? WHERE link_id = ?",
        speed_updates,
    )
    ocon.commit()
    ocon.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    ocon.close()
    print(
        f"[Lanes+Speeds] Wrote {len(lanes_out):,} lane_connections & updated {len(speed_updates):,} speeds "
        f"in {time.time()-tw:.1f}s (total {time.time()-t0:.1f}s)",
        flush=True,
    )
    speed_res["lane_connections_migrated"] = migrated_lanes
    speed_res["lane_connections_multihop"] = migrated_multihop
    speed_res["lane_connections_osm_fallback"] = osm_fallback_lanes
    speed_res["lane_connections_total"] = len(lanes_out)
    speed_res["speeds_rows_updated"] = len(speed_updates)
    return speed_res


def fix_existing_osm_gpkg_timed_restrictions(osm_gpkg: str, osm_pbf: str = "", legacy_gpkg: str = "") -> dict:
    """In-place fix on ShioriOsmMaster.gpkg for:
      1) Migrated weekday shift (`sun..thu` -> `mon..fri`, `fri,sat` -> `sat,sun`) in turn_restrictions & traffic_time_overrides
      2) Taiwan BigBike car-parity (`applies_car=1` -> `applies_bigbike=1`) in turn_restrictions
      3) Re-attaching timed windows from OSM `hour_on`/`hour_off`/`opening_hours` restriction relations (if --osm provided).
    """
    t0 = time.time()
    con = sqlite3.connect(osm_gpkg)
    cur = con.cursor()

    # 1. Fix migrated weekday shift (idempotent via meta flag!) + BigBike car-parity in turn_restrictions
    already_rotated = bool(cur.execute("SELECT 1 FROM meta WHERE key = 'timed_tr_weekday_fixed'").fetchone())
    tr_updates = []
    days_fixed = 0
    bb_fixed = 0
    for rid, ac, ab, days, src in cur.execute(
        "SELECT restriction_id, applies_car, applies_bigbike, days, source FROM turn_restrictions"
    ):
        new_days = fix_migrated_weekday_shift(days) if (src == "migrated" and not already_rotated) else days
        new_bb = 1 if ac else ab
        if new_days != days or new_bb != ab:
            tr_updates.append((new_bb, new_days, rid))
            if new_days != days:
                days_fixed += 1
            if new_bb != ab:
                bb_fixed += 1
    if tr_updates:
        cur.executemany(
            "UPDATE turn_restrictions SET applies_bigbike = ?, days = ? WHERE restriction_id = ?",
            tr_updates,
        )

    # 2. Fix migrated weekday shift in traffic_time_overrides (idempotent)
    ttd_updates = []
    if not already_rotated:
        for rowid, days in cur.execute("SELECT rowid, days FROM traffic_time_overrides"):
            nd = fix_migrated_weekday_shift(days)
            if nd != days:
                ttd_updates.append((nd, rowid))
        if ttd_updates:
            cur.executemany("UPDATE traffic_time_overrides SET days = ? WHERE rowid = ?", ttd_updates)
        cur.execute("INSERT OR REPLACE INTO meta (key, value) VALUES ('timed_tr_weekday_fixed', '1')")

    # 3. Attach time windows to ALL OSM timed restrictions (via_node AND via_ways, hour_on/hours_on/hour_off/
    #    opening_hours/restriction:conditional) previously saved as permanent, using exact via-junction & from/to bearings!
    osm_hour_fixed = 0
    truck_cond_removed = 0
    node_coords = {nid: (x97, y97) for nid, x97, y97 in cur.execute("SELECT node_id, x_twd97, y_twd97 FROM road_nodes")}
    link_ends = {lid: (fn, tn) for lid, fn, tn in cur.execute("SELECT link_id, from_node, to_node FROM road_links")}
    all_day_wids = {
        wid for wid, t0s, t1s in cur.execute("SELECT window_id, time_from, time_to FROM time_windows")
        if t0s == "00:00" and t1s in ("24:00", "23:59")
    }

    def _lp_geo(lp: str) -> tuple[tuple[str, ...], tuple[float, float], float, float] | None:
        toks = tuple(t.strip() for t in lp.split(",") if t.strip())
        if len(toks) < 2:
            return None
        l0, f0 = int(toks[0].lstrip("+-")), not toks[0].startswith("-")
        l1, f1 = int(toks[-1].lstrip("+-")), not toks[-1].startswith("-")
        e0, e1 = link_ends.get(l0), link_ends.get(l1)
        if not e0 or not e1:
            return None
        s0, t0n = (e0[0], e0[1]) if f0 else (e0[1], e0[0])
        s1, t1n = (e1[0], e1[1]) if f1 else (e1[1], e1[0])
        ps0, pt0, ps1, pt1 = node_coords.get(s0), node_coords.get(t0n), node_coords.get(s1), node_coords.get(t1n)
        if not (ps0 and pt0 and ps1 and pt1):
            return None
        return toks, pt0, bearing_deg(ps0[0], ps0[1], pt0[0], pt0[1]), bearing_deg(ps1[0], ps1[1], pt1[0], pt1[1])

    if osm_pbf and os.path.exists(osm_pbf):
        tw_map: dict[tuple[str, str], int] = {}
        max_wid = 0
        for wid, d0, d1, t0s, t1s in cur.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"):
            if wid > max_wid:
                max_wid = wid
            if d0 == "01-01" and d1 == "12-31":
                tw_map[(t0s, t1s)] = wid

        new_tws: list[tuple[int, str, str, str, str]] = []

        def intern_ivs(ivs: list[tuple[str, str]]) -> str:
            nonlocal max_wid
            wids = []
            for a, b in ivs:
                w = tw_map.get((a, b))
                if w is None:
                    max_wid += 1
                    w = max_wid
                    tw_map[(a, b)] = w
                    new_tws.append((w, "01-01", "12-31", a, b))
                if w not in wids:
                    wids.append(w)
            return ",".join(str(x) for x in wids)

        timed_rels = []
        truck_only_rels = []
        need_ways: set[int] = set()
        need_nodes: set[int] = set()
        for obj in (
            osmium.FileProcessor(osm_pbf)
            .with_filter(osmium.filter.EntityFilter(osmium.osm.RELATION))
            .with_filter(osmium.filter.TagFilter(("type", "restriction")))
        ):
            r_plain = (
                obj.tags.get("restriction")
                or obj.tags.get("restriction:motorcar")
                or obj.tags.get("restriction:motorcycle")
                or ""
            ).strip().lower()
            cond_raw = (
                obj.tags.get("restriction:conditional")
                or obj.tags.get("restriction:motorcar:conditional")
                or obj.tags.get("restriction:motorcycle:conditional")
                or ""
            ).strip()
            fws = [m.ref for m in obj.members if m.role == "from" and m.type == "w"]
            tws_m = [m.ref for m in obj.members if m.role == "to" and m.type == "w"]
            vns = [m.ref for m in obj.members if m.role == "via" and m.type == "n"]
            vws = [m.ref for m in obj.members if m.role == "via" and m.type == "w"]
            if not fws or not tws_m or (not vns and not vws):
                continue

            # Detect heavy-vehicle weight/height-gated conditional-only relations (e.g. `weight>6.5t`)
            if cond_raw and not r_plain and any(k in cond_raw.lower() for k in ("weight", "height", "width", "length", "axle")):
                need_ways.update(fws)
                need_ways.update(tws_m)
                need_ways.update(vws)
                need_nodes.update(vns)
                truck_only_rels.append((fws[0], tws_m[0], vns, vws))
                continue

            h_days, h_ivs = "all", []
            rtype_eff = r_plain
            parsed_c = parse_osm_conditional_restriction(cond_raw) if cond_raw else None
            if parsed_c:
                rtype_eff, h_days, h_ivs = parsed_c
            elif r_plain:
                h_days, h_ivs = parse_osm_hour_on_off(obj.tags)
            if not h_ivs:
                continue
            need_ways.update(fws)
            need_ways.update(tws_m)
            need_ways.update(vws)
            need_nodes.update(vns)
            timed_rels.append((rtype_eff, h_days, h_ivs, fws[0], tws_m[0], vns, vws))

        way_nodes: dict[int, list[int]] = {}
        if need_ways:
            for obj in (
                osmium.FileProcessor(osm_pbf)
                .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
                .with_filter(osmium.filter.IdFilter(need_ways))
            ):
                nds = [nr.ref for nr in obj.nodes]
                way_nodes[obj.id] = nds
                need_nodes.update(nds)

        node_xy: dict[int, tuple[float, float]] = {}
        if need_nodes:
            for obj in (
                osmium.FileProcessor(osm_pbf)
                .with_filter(osmium.filter.EntityFilter(osmium.osm.NODE))
                .with_filter(osmium.filter.IdFilter(need_nodes))
            ):
                if obj.location.valid():
                    node_xy[obj.id] = wgs84_to_twd97(obj.location.lon, obj.location.lat)

        def _rel_anchor_and_brgs(fw: int, tw_w: int, vns: list[int], vws: list[int]):
            fnds = way_nodes.get(fw, [])
            tnds = way_nodes.get(tw_w, [])
            if len(fnds) < 2 or len(tnds) < 2:
                return None
            if vns:
                vn = vns[0]
                if vn not in node_xy or vn not in fnds or vn not in tnds:
                    return None
                tn = vn
            else:
                v_all: set[int] = set()
                for vw in vws:
                    v_all.update(way_nodes.get(vw, []))
                fj = [n for n in fnds if n in v_all]
                tj = [n for n in tnds if n in v_all]
                if not fj or not tj or fj[0] not in node_xy or tj[0] not in node_xy:
                    return None
                vn, tn = fj[0], tj[0]
            fi, ti = fnds.index(vn), tnds.index(tn)
            p_vn, p_tn = node_xy[vn], node_xy[tn]
            f_brgs = []
            if fi > 0 and fnds[fi - 1] in node_xy:
                f_brgs.append(bearing_deg(node_xy[fnds[fi - 1]][0], node_xy[fnds[fi - 1]][1], p_vn[0], p_vn[1]))
            if fi + 1 < len(fnds) and fnds[fi + 1] in node_xy:
                f_brgs.append(bearing_deg(node_xy[fnds[fi + 1]][0], node_xy[fnds[fi + 1]][1], p_vn[0], p_vn[1]))
            t_brgs = []
            if ti > 0 and tnds[ti - 1] in node_xy:
                t_brgs.append(bearing_deg(p_tn[0], p_tn[1], node_xy[tnds[ti - 1]][0], node_xy[tnds[ti - 1]][1]))
            if ti + 1 < len(tnds) and tnds[ti + 1] in node_xy:
                t_brgs.append(bearing_deg(p_tn[0], p_tn[1], node_xy[tnds[ti + 1]][0], node_xy[tnds[ti + 1]][1]))
            return p_vn, f_brgs, t_brgs

        osm_perm_by_cell: dict[tuple[int, int], list[tuple[int, float, float, float, float]]] = collections.defaultdict(list)
        osm_all_by_cell: dict[tuple[int, int], list[tuple[int, float, float, float, float]]] = collections.defaultdict(list)
        for rid, lp, days, tw in cur.execute(
            "SELECT restriction_id, link_path, days, time_window_ids FROM turn_restrictions WHERE source = 'osm'"
        ):
            geo = _lp_geo(lp)
            if not geo:
                continue
            _, xy, b0, b1 = geo
            cell = (int(xy[0] // 30), int(xy[1] // 30))
            osm_all_by_cell[cell].append((rid, xy[0], xy[1], b0, b1))
            wids = [int(x) for x in (tw or "").split(",") if x.isdigit()]
            is_t = bool(wids and not all(w in all_day_wids for w in wids)) or (days not in ("", "all", None))
            if not is_t:
                osm_perm_by_cell[cell].append((rid, xy[0], xy[1], b0, b1))

        # Remove any car-tagged OSM rows mistakenly created from heavy-vehicle `weight>6.5t` conditionals
        truck_del_rids = set()
        for fw, tw_w, vns, vws in truck_only_rels:
            anc = _rel_anchor_and_brgs(fw, tw_w, vns, vws)
            if not anc:
                continue
            xy, f_brgs, t_brgs = anc
            gx, gy = int(xy[0] // 30), int(xy[1] // 30)
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rid, rx, ry, b0, b1 in osm_all_by_cell.get((gx + dx, gy + dy), ()):
                        if math.hypot(xy[0] - rx, xy[1] - ry) <= 2.5:
                            if any(angle_diff_deg(fb, b0) <= 20.0 for fb in f_brgs) and any(angle_diff_deg(tb, b1) <= 20.0 for tb in t_brgs):
                                truck_del_rids.add(rid)
        if truck_del_rids:
            cur.executemany("DELETE FROM turn_restrictions WHERE restriction_id = ?", [(r,) for r in truck_del_rids])
            truck_cond_removed = len(truck_del_rids)

        hour_updates = []
        seen_rids = set()
        for rtype_eff, h_days, h_ivs, fw, tw_w, vns, vws in timed_rels:
            anc = _rel_anchor_and_brgs(fw, tw_w, vns, vws)
            if not anc:
                continue
            xy, f_brgs, t_brgs = anc
            tw_csv = intern_ivs(h_ivs)
            gx, gy = int(xy[0] // 30), int(xy[1] // 30)
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rid, rx, ry, b0, b1 in osm_perm_by_cell.get((gx + dx, gy + dy), ()):
                        if rid in seen_rids or rid in truck_del_rids:
                            continue
                        if math.hypot(xy[0] - rx, xy[1] - ry) <= 2.5:
                            if any(angle_diff_deg(fb, b0) <= 20.0 for fb in f_brgs) and any(angle_diff_deg(tb, b1) <= 20.0 for tb in t_brgs):
                                seen_rids.add(rid)
                                hour_updates.append((h_days, tw_csv, rid))
        if new_tws:
            cur.executemany("INSERT INTO time_windows (window_id, date_from, date_to, time_from, time_to) VALUES (?,?,?,?,?)", new_tws)
        if hour_updates:
            cur.executemany("UPDATE turn_restrictions SET days = ?, time_window_ids = ? WHERE restriction_id = ?", hour_updates)
            osm_hour_fixed = len(hour_updates)

    # 3B. Legacy cross-check: if a non-slow_lane `source='osm'` car permanent TR matches a car-applicable Legacy
    #     timed TR at <=12m with identical entry/exit bearings (<=22 deg) and matching road name, upgrade it to timed!
    legacy_timed_upgraded = 0
    if legacy_gpkg and os.path.exists(legacy_gpkg):
        lcon = sqlite3.connect(f"file:{legacy_gpkg}?mode=ro", uri=True)
        lnodes = {nid: (x, y) for nid, x, y in lcon.execute("SELECT node_id, x_twd97, y_twd97 FROM road_nodes")}
        llinks = {
            lid: (fn, tn, nm or "", rf or "")
            for lid, fn, tn, nm, rf in lcon.execute("SELECT link_id, from_node, to_node, name, road_form FROM road_links")
        }
        lad = {
            w for w, t0s, t1s in lcon.execute("SELECT window_id, time_from, time_to FROM time_windows")
            if t0s == "00:00" and t1s in ("24:00", "23:59")
        }
        ltw_lookup = {
            w: (d0, d1, t0s, t1s)
            for w, d0, d1, t0s, t1s in lcon.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows")
        }
        lgrid: dict[tuple[int, int], list] = collections.defaultdict(list)
        for _lrid, lp, ldays, ltw in lcon.execute(
            "SELECT restriction_id, link_path, days, time_window_ids FROM turn_restrictions WHERE applies_car = 1"
        ):
            wids = [int(x) for x in (ltw or "").split(",") if x.isdigit()]
            is_t = bool(wids and not all(w in lad for w in wids)) or (ldays not in ("", "all", None))
            if not is_t:
                continue
            toks = [t.strip() for t in lp.split(",") if t.strip()]
            if len(toks) < 2:
                continue
            l0, f0 = int(toks[0].lstrip("+-")), not toks[0].startswith("-")
            l1, f1 = int(toks[-1].lstrip("+-")), not toks[-1].startswith("-")
            e0, e1 = llinks.get(l0), llinks.get(l1)
            if not e0 or not e1:
                continue
            s0, t0n = (e0[0], e0[1]) if f0 else (e0[1], e0[0])
            s1, t1n = (e1[0], e1[1]) if f1 else (e1[1], e1[0])
            ps0, pt0, ps1, pt1 = lnodes.get(s0), lnodes.get(t0n), lnodes.get(s1), lnodes.get(t1n)
            if not (ps0 and pt0 and ps1 and pt1):
                continue
            b0 = bearing_deg(ps0[0], ps0[1], pt0[0], pt0[1])
            b1 = bearing_deg(ps1[0], ps1[1], pt1[0], pt1[1])
            fixed_d = fix_migrated_weekday_shift(ldays)
            lgrid[(int(pt0[0] // 30), int(pt0[1] // 30))].append((pt0, b0, b1, e0[2], e1[2], fixed_d, wids))
        lcon.close()

        link_meta = {
            lid: (nm or "", rf or "")
            for lid, nm, rf in cur.execute("SELECT link_id, name, road_form FROM road_links")
        }
        cur_tw_map = {
            (d0, d1, t0s, t1s): wid
            for wid, d0, d1, t0s, t1s in cur.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows")
        }
        max_wid2 = max(cur_tw_map.values(), default=0)
        extra_tws: list[tuple[int, str, str, str, str]] = []
        leg_updates: list[tuple[str, str, int]] = []
        for rid, lp, days, tw in cur.execute(
            "SELECT restriction_id, link_path, days, time_window_ids FROM turn_restrictions WHERE source = 'osm' AND applies_car = 1"
        ):
            wids = [int(x) for x in (tw or "").split(",") if x.isdigit()]
            is_t = bool(wids and not all(w in all_day_wids for w in wids)) or (days not in ("", "all", None))
            if is_t:
                continue
            geo = _lp_geo(lp)
            if not geo:
                continue
            toks, xy, b0, b1 = geo
            l0 = int(toks[0].lstrip("+-"))
            l1 = int(toks[-1].lstrip("+-"))
            onm0, orf0 = link_meta.get(l0, ("", ""))
            onm1, _ = link_meta.get(l1, ("", ""))
            if orf0 == "slow_lane":
                continue
            gx, gy = int(xy[0] // 30), int(xy[1] // 30)
            best = None
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for lpt, lb0, lb1, ln0, ln1, fdays, lwids in lgrid.get((gx + dx, gy + dy), ()):
                        d = math.hypot(xy[0] - lpt[0], xy[1] - lpt[1])
                        if d <= 12.0 and angle_diff_deg(b0, lb0) <= 22.0 and angle_diff_deg(b1, lb1) <= 22.0:
                            name_ok = bool((onm0 and ln0 and onm0 == ln0) or (onm1 and ln1 and onm1 == ln1))
                            if name_ok and (best is None or d < best[0]):
                                best = (d, fdays, lwids)
            if best:
                _, fdays, lwids = best
                mapped_wids = []
                for lw in lwids:
                    spec = ltw_lookup.get(lw)
                    if not spec:
                        continue
                    ow = cur_tw_map.get(spec)
                    if ow is None:
                        max_wid2 += 1
                        ow = max_wid2
                        cur_tw_map[spec] = ow
                        extra_tws.append((ow, spec[0], spec[1], spec[2], spec[3]))
                    if ow not in mapped_wids:
                        mapped_wids.append(ow)
                leg_updates.append((fdays, ",".join(str(x) for x in mapped_wids), rid))
        if extra_tws:
            cur.executemany("INSERT INTO time_windows (window_id, date_from, date_to, time_from, time_to) VALUES (?,?,?,?,?)", extra_tws)
        if leg_updates:
            cur.executemany("UPDATE turn_restrictions SET days = ?, time_window_ids = ? WHERE restriction_id = ?", leg_updates)
            legacy_timed_upgraded = len(leg_updates)

    # 4. Remove 24/7 permanent duplicates shadowing ANY timed restriction on the same maneuver:
    #    contiguous link_path overlap (exact, subpath, or superpath) + matching entry/exit bearings (<=35 deg)
    #    + matching vehicle applicability (car-to-car or scooter-only-to-scooter-only).
    def _is_contig_sub(a: tuple[str, ...], b: tuple[str, ...]) -> bool:
        la, lb = len(a), len(b)
        if la > lb:
            return False
        return any(b[i : i + la] == a for i in range(lb - la + 1))

    all_tr_rows = list(
        cur.execute(
            "SELECT restriction_id, link_path, applies_car, applies_scooter, days, time_window_ids FROM turn_restrictions"
        )
    )
    timed_by_2g: dict[tuple[str, str], list[tuple[tuple[str, ...], float, float, int, int]]] = collections.defaultdict(list)
    perm_items: list[tuple[int, tuple[str, ...], float, float, int, int]] = []
    for rid, lp, ac, asc, days, tw in all_tr_rows:
        geo = _lp_geo(lp)
        if not geo:
            continue
        toks, _, b0, b1 = geo
        wids = [int(x) for x in (tw or "").split(",") if x.isdigit()]
        is_t = bool(wids and not all(w in all_day_wids for w in wids)) or (days not in ("", "all", None))
        if is_t:
            for i in range(len(toks) - 1):
                timed_by_2g[(toks[i], toks[i + 1])].append((toks, b0, b1, int(ac), int(asc)))
        else:
            perm_items.append((rid, toks, b0, b1, int(ac), int(asc)))

    shadow_del_rids = []
    for rid, ptoks, pb0, pb1, pcar, psc in perm_items:
        shadowed = False
        for i in range(len(ptoks) - 1):
            for ttoks, tb0, tb1, tcar, tsc in timed_by_2g.get((ptoks[i], ptoks[i + 1]), ()):
                if not (_is_contig_sub(ptoks, ttoks) or _is_contig_sub(ttoks, ptoks)):
                    continue
                if angle_diff_deg(pb0, tb0) > 35.0 or angle_diff_deg(pb1, tb1) > 35.0:
                    continue
                if (pcar == 1 and tcar == 1) or (pcar == 0 and tcar == 0 and psc == 1 and tsc == 1):
                    shadowed = True
                    break
            if shadowed:
                break
        if shadowed:
            shadow_del_rids.append((rid,))
    if shadow_del_rids:
        cur.executemany("DELETE FROM turn_restrictions WHERE restriction_id = ?", shadow_del_rids)
    unshadowed = len(shadow_del_rids)

    con.commit()
    con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    con.close()
    res = {
        "tr_days_rotated": days_fixed,
        "tr_bigbike_synced": bb_fixed,
        "traffic_td_days_rotated": len(ttd_updates),
        "osm_hour_on_off_fixed": osm_hour_fixed,
        "legacy_timed_upgraded": legacy_timed_upgraded,
        "truck_conditional_removed": truck_cond_removed,
        "tr_permanent_unshadowed": unshadowed,
        "elapsed_sec": round(time.time() - t0, 2),
    }
    print(f"[FixTimedTR] Done: {json.dumps(res, ensure_ascii=False)}", flush=True)
    return res


def harden_existing_osm_gpkg_legacy_primary(osm_gpkg: str, legacy_gpkg: str) -> dict:
    """Comprehensive Legacy-Primary hardening pass on ShioriOsmMaster.gpkg fixing systemic OSM defects:
      1) Split mid-viaduct ghost grade-separation snaps (elevated FW/EXP mainline touching surface lanes/tracks)
      2) Enforce dedicated bus-only & motorcycle-only lane restrictions, restore Legacy car-drivable roads,
         and enforce Taiwan BigBike car-parity (`allow_car=0` -> `allow_bigbike=0`)
      3) Align scooter access (`allow_scooter`) with Legacy on surface/slow-lane roads & divided fast lanes
      4) Correct single-carriageway missing/reversed oneways & bidirectional FW/EXP ramps from Legacy
         using chain-atomic sink/source-free graph validation
      5) Remove uncorroborated OSM-only permanent same-road straight-ahead turn restrictions
      6) Repair disconnected signposts, missed tunnels, ASCII/empty major road names, and arterial/elevated speed leaks.
    """
    t0 = time.time()
    ocon = sqlite3.connect(osm_gpkg)
    ocur = ocon.cursor()
    lcon = sqlite3.connect(f"file:{legacy_gpkg}?mode=ro", uri=True)

    # Load OSM nodes & links into mutable dictionaries
    onodes = {
        nid: [x, y, g]
        for nid, x, y, g in ocur.execute("SELECT node_id, x_twd97, y_twd97, geom FROM road_nodes")
    }
    max_nid = max(onodes.keys(), default=0)
    olinks: dict[int, list] = {}
    # cols: [0:lid, 1:fn, 2:tn, 3:name, 4:rref, 5:rcls, 6:rform, 7:ow, 8:len_m,
    #        9:sp_f, 10:sp_b, 11:ac, 12:ab, 13:asc, 14:elev, 15:tun, 16:ramp, 17:fw_conn]
    for r in ocur.execute("""
        SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway,
               length_m, speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter,
               is_elevated, is_tunnel, is_ramp, freeway_connected
        FROM road_links
    """):
        olinks[r[0]] = list(r)

    # Load Legacy spatial index (40m grid)
    lnodes = {nid: (x, y) for nid, x, y in lcon.execute("SELECT node_id, x_twd97, y_twd97 FROM road_nodes")}
    lgrid: dict[tuple[int, int], list] = collections.defaultdict(list)
    llinks_mini: dict[int, tuple] = {}
    for lr in lcon.execute("""
        SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway,
               length_m, speed_fwd_kmh, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, is_ramp
        FROM road_links
    """):
        p0, p1 = lnodes.get(lr[1]), lnodes.get(lr[2])
        if not p0 or not p1:
            continue
        mx, my = 0.5 * (p0[0] + p1[0]), 0.5 * (p0[1] + p1[1])
        lb = bearing_deg(p0[0], p0[1], p1[0], p1[1])
        llinks_mini[lr[0]] = (lr[1], lr[2], lr[3] or "")
        lgrid[(int(mx // 40), int(my // 40))].append((lr, mx, my, lb))

    # Index Legacy car TRs for Pass 5 corroboration
    ltr_grid: dict[tuple[int, int], list] = collections.defaultdict(list)
    for _rid, lp in lcon.execute("SELECT restriction_id, link_path FROM turn_restrictions WHERE applies_car = 1"):
        toks = [t.strip() for t in lp.split(",") if t.strip()]
        if len(toks) < 2:
            continue
        l0, f0 = int(toks[0].lstrip("+-")), not toks[0].startswith("-")
        l1, f1 = int(toks[-1].lstrip("+-")), not toks[-1].startswith("-")
        e0, e1 = llinks_mini.get(l0), llinks_mini.get(l1)
        if not e0 or not e1:
            continue
        s0, t0n = (e0[0], e0[1]) if f0 else (e0[1], e0[0])
        s1, t1n = (e1[0], e1[1]) if f1 else (e1[1], e1[0])
        ps0, pt0, ps1, pt1 = lnodes.get(s0), lnodes.get(t0n), lnodes.get(s1), lnodes.get(t1n)
        if ps0 and pt0 and ps1 and pt1:
            ltr_grid[(int(pt0[0] // 40), int(pt0[1] // 40))].append(
                (pt0[0], pt0[1], bearing_deg(ps0[0], ps0[1], pt0[0], pt0[1]), bearing_deg(ps1[0], ps1[1], pt1[0], pt1[1]))
            )
    lcon.close()

    # Build OSM spatial index (40m grid)
    ogrid: dict[tuple[int, int], list] = collections.defaultdict(list)
    undir: dict[int, list[int]] = collections.defaultdict(list)
    for lid, r in olinks.items():
        undir[r[1]].append(lid)
        undir[r[2]].append(lid)
        p0, p1 = onodes[r[1]], onodes[r[2]]
        mx, my = 0.5 * (p0[0] + p1[0]), 0.5 * (p0[1] + p1[1])
        ob = bearing_deg(p0[0], p0[1], p1[0], p1[1])
        ogrid[(int(mx // 40), int(my // 40))].append((r, mx, my, ob))

    def _has_parallel_opposite(grid, mx, my, b, nm, own_ow, rad=28.0) -> bool:
        gx, gy = int(mx // 40), int(my // 40)
        own_dir = b if own_ow == "forward" else (b + 180.0) % 360.0
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rec in grid.get((gx + dx, gy + dy), ()):
                    rr, rx, ry, rb = rec
                    if math.hypot(mx - rx, my - ry) > rad:
                        continue
                    if nm and rr[3] and rr[3] != nm:
                        continue
                    if rr[7] == "both":
                        continue
                    r_dir = rb if rr[7] == "forward" else (rb + 180.0) % 360.0
                    if angle_diff_deg(r_dir, (own_dir + 180.0) % 360.0) <= 25.0:
                        return True
        return False

    def _has_parallel_scooter(mx, my, b, nm, rad=25.0) -> bool:
        gx, gy = int(mx // 40), int(my // 40)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rr, rx, ry, rb in ogrid.get((gx + dx, gy + dy), ()):
                    if rr[13] != 1:
                        continue
                    if math.hypot(mx - rx, my - ry) > rad:
                        continue
                    if nm and rr[3] and rr[3] != nm:
                        continue
                    if min(angle_diff_deg(b, rb), angle_diff_deg(b, (rb + 180.0) % 360.0)) <= 22.0:
                        return True
        return False

    def _match_legacy(r, max_d=6.0, same_layer=True, require_name=False, max_ang=18.0):
        p0, p1 = onodes[r[1]], onodes[r[2]]
        mx, my = 0.5 * (p0[0] + p1[0]), 0.5 * (p0[1] + p1[1])
        b = bearing_deg(p0[0], p0[1], p1[0], p1[1])
        gx, gy = int(mx // 40), int(my // 40)
        nm = r[3] or ""
        best = None
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for lr, lmx, lmy, lb in lgrid.get((gx + dx, gy + dy), ()):
                    if same_layer and (lr[13] != r[14] or lr[14] != r[15]):
                        continue
                    d = math.hypot(mx - lmx, my - lmy)
                    if d > max_d:
                        continue
                    ad_f = angle_diff_deg(b, lb)
                    ad_r = angle_diff_deg(b, (lb + 180.0) % 360.0)
                    min_ad = min(ad_f, ad_r)
                    if min_ad > max_ang:
                        continue
                    lnm = lr[3] or ""
                    if require_name and (not nm or not lnm or nm != lnm):
                        continue
                    score = d + min_ad * 0.15 + (0.0 if (nm and nm == lnm) else 2.5)
                    if best is None or score < best[0]:
                        best = (score, d, ad_f <= ad_r, lr, b, mx, my)
        return best

    # -------------------------------------------------------------------------
    # Pass 1: Split Mid-Viaduct Ghost Grade-Separation Snaps (elev_deg >= 2)
    # -------------------------------------------------------------------------
    new_nodes_sql: list[tuple[int, float, float, bytes]] = []
    node_relink_sql: list[tuple[int, int, int]] = []
    ghost_split_nodes = 0
    ghost_detached_links: set[int] = set()
    for nid, lids in list(undir.items()):
        if len(lids) < 3:
            continue
        elev_main = [lid for lid in lids if olinks[lid][14] == 1 and olinks[lid][5] in ("freeway", "expressway") and olinks[lid][16] == 0]
        surf_cross = [lid for lid in lids if olinks[lid][14] == 0 and olinks[lid][15] == 0 and olinks[lid][16] == 0 and olinks[lid][5] in ("lane", "track", "alley", "local")]
        if len(elev_main) < 2 or not surf_cross:
            continue
        enms = {olinks[x][3] for x in elev_main if olinks[x][3]}
        snms = {olinks[x][3] for x in surf_cross if olinks[x][3]}
        if enms & snms:
            continue
        max_nid += 1
        nx_id = max_nid
        x97, y97, gblob = onodes[nid]
        onodes[nx_id] = [x97, y97, gblob]
        new_nodes_sql.append((nx_id, x97, y97, gblob))
        ghost_split_nodes += 1
        for slid in surf_cross:
            sr = olinks[slid]
            if sr[1] == nid:
                sr[1] = nx_id
            if sr[2] == nid:
                sr[2] = nx_id
            node_relink_sql.append((sr[1], sr[2], slid))
            ghost_detached_links.add(slid)

    # -------------------------------------------------------------------------
    # Pass 2 & 3: Bus-only / Moto-only / Legacy Car Restore / BigBike Parity / Scooter Alignment
    # -------------------------------------------------------------------------
    bus_fixed = 0
    moto_fixed = 0
    car_restored = 0
    bigbike_parity_fixed = 0
    scooter_restored = 0
    scooter_fastlane_blocked = 0
    allzero_fixed = 0
    dirty_links: set[int] = set()

    BUS_KWS = ("公車專用", "大客車專用", "BRT專用", "公車道")
    MOTO_STRICT_KWS = ("機車專用", "機車引道", "機車道")

    for lid, r in olinks.items():
        nm = r[3] or ""
        # 2A. Dedicated Bus-Only Lanes
        if any(k in nm for k in BUS_KWS):
            if r[11] != 0 or r[12] != 0 or r[13] != 0:
                r[11], r[12], r[13] = 0, 0, 0
                bus_fixed += 1
                dirty_links.add(lid)
            continue

        # 2B. Dedicated Motorcycle-Only Lanes
        is_moto_strict = ("機車專用" in nm) or ("機車引道" in nm)
        is_moto_name = is_moto_strict or ("機車道" in nm) or ("機慢車道" in nm)
        if is_moto_name:
            leg_car_ok = False
            if not is_moto_strict:
                m = _match_legacy(r, max_d=6.0, same_layer=True, require_name=False, max_ang=20.0)
                leg_car_ok = bool(m and m[3][10] == 1)
            if not leg_car_ok and (r[11] != 0 or r[12] != 0 or r[13] != 1):
                r[11], r[12], r[13] = 0, 0, 1
                moto_fixed += 1
                dirty_links.add(lid)
                continue

        # 2C. All-zero (0,0,0) collector/ramp links (not bus-only)
        if r[11] == 0 and r[12] == 0 and r[13] == 0:
            m = _match_legacy(r, max_d=18.0, same_layer=False, require_name=False, max_ang=25.0)
            if m:
                lr = m[3]
                r[11], r[12], r[13] = int(lr[10]), int(lr[11]), int(lr[12])
                if r[11] == 0 and r[12] == 0 and r[13] == 0:
                    r[13] = 1
                allzero_fixed += 1
                dirty_links.add(lid)
                continue

        # 2D. Legacy-primary Car Access Restoration (e.g. Kaohsiung 楠梓新路 arterial dead-ends & falsely blocked streets)
        if r[11] == 0 and not is_moto_name and r[5] in ("freeway", "expressway", "arterial", "major_road", "minor_road", "collector", "local", "lane", "alley", "track"):
            is_major_cls = r[5] in ("arterial", "major_road")
            m = _match_legacy(r, max_d=(12.5 if is_major_cls else 4.0), same_layer=True, require_name=(not is_major_cls), max_ang=20.0)
            if m and m[3][10] == 1:
                lr = m[3]
                # Require matching class tier for unnamed arterial links so we never copy from a side alley
                if is_major_cls and lr[5] not in ("arterial", "major_road", "expressway"):
                    pass
                else:
                    r[11] = 1
                    r[12] = 0 if (r[17] == 1 and "3甲" not in (r[4] or "") and "3甲" not in nm) else 1
                    r[13] = int(lr[12])
                    car_restored += 1
                    dirty_links.add(lid)

        # 2E. Taiwan BigBike Legal Parity: if car is forbidden, BigBike is ALWAYS forbidden!
        if r[11] == 0 and r[12] == 1:
            r[12] = 0
            bigbike_parity_fixed += 1
            dirty_links.add(lid)

        # 3A. Scooter access restoration on surface/slow-lane roads where OSM wrongly set allow_scooter=0
        if r[11] == 1 and r[13] == 0 and r[5] not in ("freeway", "expressway") and r[17] == 0 and r[15] == 0 and r[6] != "fast_lane":
            m = _match_legacy(r, max_d=4.0, same_layer=True, require_name=True, max_ang=18.0)
            if m and m[3][12] == 1:
                r[13] = 1
                scooter_restored += 1
                dirty_links.add(lid)

        # 3B. Scooter fast_lane restriction alignment (ONLY when parallel scooter-drivable lane exists within 25m!)
        if r[11] == 1 and r[13] == 1 and r[8] >= 20.0:
            m = _match_legacy(r, max_d=4.0, same_layer=True, require_name=True, max_ang=16.0)
            if m and m[3][12] == 0 and m[3][10] == 1 and m[3][6] == "fast_lane":
                _, _, _, _, ob, mx, my = m
                if r[6] == "fast_lane" or _has_parallel_scooter(mx, my, ob, nm, 25.0):
                    r[13] = 0
                    scooter_fastlane_blocked += 1
                    dirty_links.add(lid)

    # -------------------------------------------------------------------------
    # Pass 4: Legacy-Primary One-Way Correction (Chain-Atomic & Sink/Source-Safe!)
    # -------------------------------------------------------------------------
    # Compute baseline car in/out degrees per node
    car_in_cnt: dict[int, int] = collections.Counter()
    car_out_cnt: dict[int, int] = collections.Counter()
    for lid, r in olinks.items():
        if r[11] != 1:
            continue
        fn, tn, ow = r[1], r[2], r[7]
        if ow in ("both", "forward"):
            car_out_cnt[fn] += 1
            car_in_cnt[tn] += 1
        if ow in ("both", "backward"):
            car_out_cnt[tn] += 1
            car_in_cnt[fn] += 1

    def _is_trap(nid: int, cin: int, cout: int) -> bool:
        return (cin > 0 and cout == 0) or (cout > 0 and cin == 0)

    ow_proposals: dict[int, tuple[str, str]] = {}  # lid -> (target_ow, reason)
    for lid, r in olinks.items():
        if r[11] != 1:
            continue
        nm, rcls, ow, l_m, ramp = r[3] or "", r[5], r[7], r[8], r[16]
        # 4A. FW/EXP ramps marked oneway='both' in OSM vs strict oneway in Legacy
        if ramp == 1 and ow == "both" and rcls in ("freeway", "expressway"):
            m = _match_legacy(r, max_d=5.0, same_layer=False, require_name=False, max_ang=20.0)
            if m and m[3][7] in ("forward", "backward"):
                l_ow = m[3][7]
                if not m[2]:
                    l_ow = "backward" if l_ow == "forward" else "forward"
                ow_proposals[lid] = (l_ow, "ramp")
            continue

        # 4B. Single-carriageway streets (NO parallel opposite carriageway in OSM or Legacy within 28m!)
        if l_m < 12.0 or not nm:
            continue
        m = _match_legacy(r, max_d=4.0, same_layer=True, require_name=True, max_ang=16.0)
        if not m:
            continue
        _, d, same_dir, lr, ob, mx, my = m
        l_ow = lr[7]
        if l_ow == "both":
            continue
        if not same_dir:
            l_ow = "backward" if l_ow == "forward" else "forward"
        if ow in ("forward", "backward") and ow != l_ow:
            if not _has_parallel_opposite(ogrid, mx, my, ob, nm, ow, 28.0) and not _has_parallel_opposite(lgrid, mx, my, ob, lr[3], l_ow, 28.0):
                ow_proposals[lid] = (l_ow, "reversed")
        elif ow == "both" and d <= 2.5 and l_m >= 18.0:
            if not _has_parallel_opposite(lgrid, mx, my, ob, lr[3], l_ow, 28.0) and not _has_parallel_opposite(ogrid, mx, my, ob, nm, l_ow, 28.0):
                ow_proposals[lid] = (l_ow, "missing")

    # Group proposed oneway updates into connected components sharing nodes so multi-link streets flip atomically!
    prop_by_node: dict[int, list[int]] = collections.defaultdict(list)
    for lid in ow_proposals:
        prop_by_node[olinks[lid][1]].append(lid)
        prop_by_node[olinks[lid][2]].append(lid)

    visited_prop: set[int] = set()
    ow_ramp_fixed = 0
    ow_rev_fixed = 0
    ow_miss_fixed = 0
    ow_rejected_trap = 0
    flipped_lids: set[int] = set()

    for start_lid in list(ow_proposals.keys()):
        if start_lid in visited_prop:
            continue
        comp = []
        q = [start_lid]
        visited_prop.add(start_lid)
        while q:
            cur_l = q.pop()
            comp.append(cur_l)
            for ep in (olinks[cur_l][1], olinks[cur_l][2]):
                for nb in prop_by_node.get(ep, ()):
                    if nb not in visited_prop:
                        visited_prop.add(nb)
                        q.append(nb)

        # Simulate applying entire component and check for ANY newly-created car sink/source node!
        delta_in: dict[int, int] = collections.Counter()
        delta_out: dict[int, int] = collections.Counter()
        touched_nodes: set[int] = set()
        for clid in comp:
            r = olinks[clid]
            fn, tn, old_ow = r[1], r[2], r[7]
            new_ow = ow_proposals[clid][0]
            touched_nodes.add(fn)
            touched_nodes.add(tn)
            if old_ow in ("both", "forward"):
                delta_out[fn] -= 1
                delta_in[tn] -= 1
            if old_ow in ("both", "backward"):
                delta_out[tn] -= 1
                delta_in[fn] -= 1
            if new_ow in ("both", "forward"):
                delta_out[fn] += 1
                delta_in[tn] += 1
            if new_ow in ("both", "backward"):
                delta_out[tn] += 1
                delta_in[fn] += 1

        creates_new_trap = False
        for tn_id in touched_nodes:
            old_trap = _is_trap(tn_id, car_in_cnt[tn_id], car_out_cnt[tn_id])
            new_trap = _is_trap(tn_id, car_in_cnt[tn_id] + delta_in[tn_id], car_out_cnt[tn_id] + delta_out[tn_id])
            if new_trap and not old_trap:
                creates_new_trap = True
                break

        if creates_new_trap:
            ow_rejected_trap += len(comp)
            continue

        # Accept component atomically!
        for tn_id in touched_nodes:
            car_in_cnt[tn_id] += delta_in[tn_id]
            car_out_cnt[tn_id] += delta_out[tn_id]
        for clid in comp:
            new_ow, reason = ow_proposals[clid]
            olinks[clid][7] = new_ow
            dirty_links.add(clid)
            flipped_lids.add(clid)
            if reason == "ramp":
                ow_ramp_fixed += 1
            elif reason == "reversed":
                ow_rev_fixed += 1
            else:
                ow_miss_fixed += 1

    # -------------------------------------------------------------------------
    # Pass 5: Clean Wrong-Way/Disconnected TRs (from Pass 1/4) + OSM Straight-Ahead Mainline Blocks
    # -------------------------------------------------------------------------
    all_day_wids = {
        w for w, t0s, t1s in ocur.execute("SELECT window_id, time_from, time_to FROM time_windows")
        if t0s == "00:00" and t1s in ("24:00", "23:59")
    }
    tr_del_invalid = []
    tr_del_straight = []
    for rid, lp, ac, days, tw, src in ocur.execute(
        "SELECT restriction_id, link_path, applies_car, days, time_window_ids, source FROM turn_restrictions"
    ):
        toks = [t.strip() for t in lp.split(",") if t.strip()]
        if len(toks) < 2:
            tr_del_invalid.append((rid,))
            continue
        parsed = [(int(t.lstrip("+-")), not t.startswith("-")) for t in toks]
        bad = False
        for idx, (plid, pfwd) in enumerate(parsed):
            pr = olinks.get(plid)
            if not pr:
                bad = True
                break
            if (pfwd and pr[7] == "backward") or (not pfwd and pr[7] == "forward"):
                bad = True
                break
            if idx > 0:
                prev_lid, prev_fwd = parsed[idx - 1]
                prev_r = olinks[prev_lid]
                p_end = prev_r[2] if prev_fwd else prev_r[1]
                c_start = pr[1] if pfwd else pr[2]
                if p_end != c_start:
                    bad = True
                    break
        if bad:
            tr_del_invalid.append((rid,))
            continue

        # Check OSM-only permanent same-road straight-ahead blocks on non-turn-bay links
        if src == "osm" and ac == 1 and len(parsed) == 2:
            wids = [int(x) for x in (tw or "").split(",") if x.isdigit()]
            is_t = bool(wids and not all(w in all_day_wids for w in wids)) or (days not in ("", "all", None))
            if not is_t:
                r0, r1 = olinks[parsed[0][0]], olinks[parsed[1][0]]
                if r0[6] != "turn_bay" and r0[3] and r0[3] == r1[3]:
                    s0, t0n = (r0[1], r0[2]) if parsed[0][1] else (r0[2], r0[1])
                    s1, t1n = (r1[1], r1[2]) if parsed[1][1] else (r1[2], r1[1])
                    ps0, pt0, ps1, pt1 = onodes[s0], onodes[t0n], onodes[s1], onodes[t1n]
                    b0 = bearing_deg(ps0[0], ps0[1], pt0[0], pt0[1])
                    b1 = bearing_deg(ps1[0], ps1[1], pt1[0], pt1[1])
                    delta = (b1 - b0 + 540.0) % 360.0 - 180.0
                    if abs(delta) < 35.0:
                        # Confirm NOT corroborated by Legacy
                        gx, gy = int(pt0[0] // 40), int(pt0[1] // 40)
                        corroborated = False
                        for dx in (-1, 0, 1):
                            for dy in (-1, 0, 1):
                                for lx, ly, lb0, lb1 in ltr_grid.get((gx + dx, gy + dy), ()):
                                    if math.hypot(pt0[0] - lx, pt0[1] - ly) <= 28.0 and angle_diff_deg(b0, lb0) <= 32.0 and angle_diff_deg(b1, lb1) <= 32.0:
                                        corroborated = True
                                        break
                                if corroborated:
                                    break
                        if not corroborated:
                            tr_del_straight.append((rid,))

    # -------------------------------------------------------------------------
    # Pass 6: Signposts + Missed Tunnels + Garbage/Missing Names + Speed Outliers
    # -------------------------------------------------------------------------
    # 6A. Disconnected signposts
    sp_updates = []
    sp_deletes = []
    out_by_node: dict[int, list[tuple[int, bool, int]]] = collections.defaultdict(list)
    for lid, r in olinks.items():
        if r[7] in ("both", "forward"):
            out_by_node[r[1]].append((lid, True, r[2]))
        if r[7] in ("both", "backward"):
            out_by_node[r[2]].append((lid, False, r[1]))

    for sid, lp in ocur.execute("SELECT signpost_id, link_path FROM signposts"):
        toks = [t.strip() for t in (lp or "").split(",") if t.strip()]
        if len(toks) < 2:
            continue
        parsed = [(int(t.lstrip("+-")), not t.startswith("-")) for t in toks]
        bad_hop = False
        for i in range(1, len(parsed)):
            pl, pf = parsed[i - 1]
            cl, cf = parsed[i]
            p_end = olinks[pl][2] if pf else olinks[pl][1]
            c_start = olinks[cl][1] if cf else olinks[cl][2]
            if p_end != c_start:
                bad_hop = True
                break
        if bad_hop:
            # Try to repair 2-link signpost by finding the unique car-drivable outgoing link from first link's end
            fl, ff = parsed[0]
            f_end = olinks[fl][2] if ff else olinks[fl][1]
            cands = [(nl, nf) for nl, nf, _ in out_by_node.get(f_end, ()) if nl != fl and olinks[nl][11] == 1]
            if len(cands) == 1:
                nl, nf = cands[0]
                new_lp = f"{toks[0]},{'+' if nf else '-'}{nl}"
                sp_updates.append((new_lp, sid))
            elif len(cands) > 1:
                # Pick closest to original target link
                orig_t = olinks[parsed[-1][0]]
                tx = 0.5 * (onodes[orig_t[1]][0] + onodes[orig_t[2]][0])
                ty = 0.5 * (onodes[orig_t[1]][1] + onodes[orig_t[2]][1])
                best_c = min(
                    cands,
                    key=lambda c: math.hypot(
                        0.5 * (onodes[olinks[c[0]][1]][0] + onodes[olinks[c[0]][2]][0]) - tx,
                        0.5 * (onodes[olinks[c[0]][1]][1] + onodes[olinks[c[0]][2]][1]) - ty,
                    ),
                )
                new_lp = f"{toks[0]},{'+' if best_c[1] else '-'}{best_c[0]}"
                sp_updates.append((new_lp, sid))
            else:
                sp_deletes.append((sid,))

    # 6B. Missed tunnels + Garbage ASCII names + Unnamed FW/EXP mainlines + Arterial/Elevated speed leaks
    tunnels_fixed = 0
    names_fixed = 0
    speeds_fixed = 0
    for lid, r in olinks.items():
        nm, rref, rcls, l_m, sp_f, ac, elev, tun, ramp = r[3] or "", r[4] or "", r[5], r[8], r[9], r[11], r[14], r[15], r[16]
        # Missed tunnel
        if tun == 0 and l_m >= 30.0 and nm:
            m = _match_legacy(r, max_d=5.0, same_layer=False, require_name=True, max_ang=18.0)
            if m and m[3][14] == 1:
                r[15] = 1
                tunnels_fixed += 1
                dirty_links.add(lid)

        # Garbage ASCII-only name on major+ roads OR unnamed & un-ref'd FW/EXP mainline
        is_ascii_garbage = bool(rcls in ("freeway", "expressway", "arterial", "major_road") and nm and all(ord(c) < 128 for c in nm))
        is_unnamed_hw = bool(rcls in ("freeway", "expressway") and ramp == 0 and not nm.strip() and not rref.strip())
        if is_ascii_garbage or is_unnamed_hw:
            m = _match_legacy(r, max_d=25.0, same_layer=False, require_name=False, max_ang=25.0)
            if m and (m[3][3] or m[3][4]):
                lnm, lref = m[3][3] or "", m[3][4] or ""
                if lnm and not all(ord(c) < 128 for c in lnm):
                    r[3] = lnm
                elif is_ascii_garbage:
                    r[3] = ""
                if not r[4] and lref:
                    r[4] = lref
                names_fixed += 1
                dirty_links.add(lid)
            elif is_ascii_garbage:
                r[3] = ""
                names_fixed += 1
                dirty_links.add(lid)

        # Arterial mainline speed < 35 when Legacy same-name arterial/major mainline >= 40
        if rcls == "arterial" and ramp == 0 and ac == 1 and sp_f < 35:
            m = _match_legacy(r, max_d=20.0, same_layer=False, require_name=bool(nm), max_ang=25.0)
            if m and m[3][5] in ("arterial", "major_road", "expressway") and m[3][15] == 0 and m[3][10] == 1 and m[3][9] >= 40:
                new_sp = int(m[3][9])
                r[9] = new_sp
                r[10] = new_sp
                speeds_fixed += 1
                dirty_links.add(lid)

        # Elevated expressway mainline speed <= 40 leaked from surface road below
        if rcls == "expressway" and elev == 1 and ramp == 0 and ac == 1 and sp_f <= 40:
            m = _match_legacy(r, max_d=15.0, same_layer=True, require_name=False, max_ang=22.0)
            if m and m[3][5] == "expressway" and m[3][9] >= 60:
                new_sp = int(m[3][9])
                r[9] = new_sp
                r[10] = new_sp
                speeds_fixed += 1
                dirty_links.add(lid)
            elif not (m and m[3][5] == "expressway" and m[3][9] <= 40):
                # Inherit from connected elevated same-route expressway neighbors
                nb_spds = []
                for ep in (r[1], r[2]):
                    for nl in undir.get(ep, ()):
                        if nl != lid and olinks[nl][5] == "expressway" and olinks[nl][14] == 1 and olinks[nl][16] == 0 and olinks[nl][9] >= 60:
                            nb_spds.append(olinks[nl][9])
                if nb_spds:
                    nb_spds.sort()
                    new_sp = int(nb_spds[len(nb_spds) // 2])
                    r[9] = new_sp
                    r[10] = new_sp
                    speeds_fixed += 1
                    dirty_links.add(lid)

    # -------------------------------------------------------------------------
    # Commit all changes atomically
    # -------------------------------------------------------------------------
    ocur.execute("PRAGMA synchronous = OFF")
    ocur.execute("PRAGMA journal_mode = WAL")
    if new_nodes_sql:
        ocur.executemany("INSERT INTO road_nodes (node_id, x_twd97, y_twd97, geom) VALUES (?,?,?,?)", new_nodes_sql)
    if node_relink_sql:
        ocur.executemany("UPDATE road_links SET from_node = ?, to_node = ? WHERE link_id = ?", node_relink_sql)
    if dirty_links:
        link_updates = [
            (olinks[lid][3], olinks[lid][4], olinks[lid][7], olinks[lid][9], olinks[lid][10],
             olinks[lid][11], olinks[lid][12], olinks[lid][13], olinks[lid][15], lid)
            for lid in dirty_links
        ]
        ocur.executemany(
            "UPDATE road_links SET name=?, route_ref=?, oneway=?, speed_fwd_kmh=?, speed_bwd_kmh=?, "
            "allow_car=?, allow_bigbike=?, allow_scooter=?, is_tunnel=? WHERE link_id=?",
            link_updates,
        )
    if tr_del_invalid:
        ocur.executemany("DELETE FROM turn_restrictions WHERE restriction_id = ?", tr_del_invalid)
    if tr_del_straight:
        ocur.executemany("DELETE FROM turn_restrictions WHERE restriction_id = ?", tr_del_straight)
    if sp_updates:
        ocur.executemany("UPDATE signposts SET link_path = ? WHERE signpost_id = ?", sp_updates)
    if sp_deletes:
        ocur.executemany("DELETE FROM signposts WHERE signpost_id = ?", sp_deletes)

    ocon.commit()
    ocon.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    ocon.close()
    res = {
        "ghost_viaduct_nodes_split": ghost_split_nodes,
        "ghost_surface_links_detached": len(ghost_detached_links),
        "bus_lanes_blocked": bus_fixed,
        "moto_lanes_car_blocked": moto_fixed,
        "allzero_access_fixed": allzero_fixed,
        "legacy_car_access_restored": car_restored,
        "bigbike_parity_fixed": bigbike_parity_fixed,
        "scooter_surface_restored": scooter_restored,
        "scooter_fastlane_blocked": scooter_fastlane_blocked,
        "oneway_ramps_fixed": ow_ramp_fixed,
        "oneway_reversed_fixed": ow_rev_fixed,
        "oneway_missing_fixed": ow_miss_fixed,
        "oneway_rejected_trap_guard": ow_rejected_trap,
        "tr_invalid_cleaned": len(tr_del_invalid),
        "tr_osm_straight_blocks_removed": len(tr_del_straight),
        "signposts_repaired": len(sp_updates),
        "tunnels_restored": tunnels_fixed,
        "names_repaired": names_fixed,
        "speed_outliers_repaired": speeds_fixed,
        "total_links_updated": len(dirty_links),
        "elapsed_sec": round(time.time() - t0, 2),
    }
    print(f"[HardenLegacyPrimary] Done: {json.dumps(res, ensure_ascii=False)}", flush=True)
    return res


def clean_rogue_buildings_in_gpkg(gpkg_path: str, osm_pbf_path: str = "") -> dict:
    """
    Island-wide surgical purge of rogue 3D building polygons blocking open-sky roads:
      R1: Exact-polygon matches (bbox IoU >= 0.65) against OSM underground structures
          (location=underground, layer<0, negative-only level, tunnel=yes) and skybridges/non-buildings
          (building=bridge/viaduct/tunnel/underground/bunker/tent, bridge=yes/covered/viaduct).
      R2: Non-tunnel major/arterial/viaduct road centerline passing strictly INSIDE a building polygon
          (Point-in-Polygon), capped at area <= 1,500 m^2 (2,500 m^2 for class='other') so giant landmark
          stations/malls with covered drop-off bays are never touched, and buildings over tunnels are preserved.
      R3a: Elevated/viaduct/freeway/expressway/ramp deck clearance (<= 10.5m) for class='other' or small (<220 m^2)
           Overture ML artifacts (including grade-level expressway ramp approaches).
      R3b: Dual-carriageway median trap: small/unclassified ('other' or <160 m^2) ML phantom pillars sandwiched
           between opposing road carriageways on opposite sides within <= 13.5m (e.g. Jinshan S Rd / Xinsheng ramps).
      R4: Tunnel portal clearance (<= 8.5m) strictly for small class='other' (<180 m^2) artifacts blocking portals.
    """
    t0 = time.time()
    print(f"[CleanRogueBuildings] Starting island-wide 3D building audit on {gpkg_path}...", flush=True)

    # 1. Extract OSM underground & skybridge areas (BOTH closed ways AND multipolygon relations!)
    osm_bad_grid: dict[int, list[tuple[float, float, float, float, float, float, str]]] = collections.defaultdict(list)
    osm_bad_total = 0
    if osm_pbf_path and os.path.exists(osm_pbf_path):
        class _BadOsmHandler(osmium.SimpleHandler):
            def __init__(self):
                super().__init__()
                self.bad = []
            def area(self, a):
                t = a.tags
                b = t.get("building", "")
                bp = t.get("building:part", "")
                if not b and not bp:
                    return
                reason = None
                loc = t.get("location", "")
                layer_s = t.get("layer", "")
                level_s = t.get("level", "")
                bridge_s = t.get("bridge", "")
                tunnel_s = t.get("tunnel", "")
                layer_v = None
                if layer_s:
                    try:
                        layer_v = int(layer_s)
                    except ValueError:
                        pass
                if loc == "underground" or (layer_v is not None and layer_v < 0) or tunnel_s == "yes":
                    reason = "osm_underground"
                elif level_s:
                    parts = [p.strip() for p in level_s.replace(",", ";").split(";") if p.strip()]
                    if parts and all(p.startswith("-") for p in parts):
                        reason = "osm_underground"
                if not reason and (
                    b in ("bridge", "viaduct", "tunnel", "underground", "bunker", "tent", "static_caravan")
                    or bridge_s in ("yes", "covered", "viaduct", "boardwalk")
                ):
                    reason = "osm_skybridge_or_nonbld"
                if not reason:
                    return
                xs = []
                ys = []
                try:
                    for outer in a.outer_rings():
                        for n in outer:
                            if n.location.valid():
                                xs.append(n.lon)
                                ys.append(n.lat)
                except Exception:
                    return
                if len(xs) < 3:
                    return
                self.bad.append((min(xs), min(ys), max(xs), max(ys), sum(xs) / len(xs), sum(ys) / len(ys), reason))

        bh = _BadOsmHandler()
        bh.apply_file(osm_pbf_path, locations=True)
        osm_bad_total = len(bh.bad)
        for item in bh.bad:
            minx, miny, maxx, maxy = item[0], item[1], item[2], item[3]
            gx0, gx1 = int((minx - 0.0001) * 2000.0), int((maxx + 0.0001) * 2000.0)
            gy0, gy1 = int((miny - 0.0001) * 2000.0), int((maxy + 0.0001) * 2000.0)
            for gx in range(gx0, gx1 + 1):
                bk = gx << 20
                for gy in range(gy0, gy1 + 1):
                    osm_bad_grid[bk | gy].append(item)
        print(f"  [OSM] Indexed {osm_bad_total:,} underground/skybridge areas (ways + multipolygon relations) ({time.time()-t0:.1f}s)", flush=True)

    con = sqlite3.connect(gpkg_path)
    con.execute("PRAGMA temp_store=MEMORY;")

    # 2. Index non-tunnel major/arterial/viaduct road centerlines & tunnel portals
    MAJOR_CLASSES = {"freeway", "expressway", "arterial", "major_road", "minor_road"}
    road_pts_grid: dict[int, list[tuple[float, float, int]]] = collections.defaultdict(list)
    portal_grid: dict[int, list[tuple[float, float]]] = collections.defaultdict(list)
    node_flags: dict[int, int] = collections.defaultdict(int)
    node_pos: dict[int, tuple[float, float]] = {}

    unpack_i = struct.unpack_from
    for lid, u, v, rcls, relev, rtun, rramp, g in con.execute(
        "SELECT link_id, from_node, to_node, road_class, is_elevated, is_tunnel, is_ramp, geom FROM road_links"
    ):
        if not g or len(g) < 25:
            continue
        if g[:2] == b"GP":
            flags = g[3]
            env_t = (flags >> 1) & 7
            env_sz = (0, 32, 48, 48, 64)[env_t] if env_t < 5 else 0
            wkb = g[8 + env_sz :]
        else:
            wkb = g
        if len(wkb) < 25:
            continue
        en = "<" if wkb[0] == 1 else ">"
        npts = unpack_i(en + "I", wkb, 5)[0]
        if npts < 2 or 9 + npts * 16 > len(wkb):
            continue
        pts = [unpack_i(en + "dd", wkb, 9 + i * 16) for i in range(npts)]
        flag = 2 if rtun else 1
        node_flags[u] |= flag
        node_flags[v] |= flag
        if rtun:
            node_pos[u] = pts[0]
            node_pos[v] = pts[-1]
            continue
        if rcls not in MAJOR_CLASSES and not rramp and not relev:
            continue
        rflag = 2 if (rcls in ("freeway", "expressway") or relev or rramp) else 1
        for i in range(len(pts) - 1):
            x0, y0 = pts[i]
            x1, y1 = pts[i + 1]
            seg_len = math.hypot((x1 - x0) * 0.9135, y1 - y0)
            if seg_len < 1e-9:
                continue
            steps = max(1, int(seg_len / 0.000035))
            for s in range(steps + 1):
                if s == 0 and i > 0:
                    continue
                t = s / steps
                px = x0 + t * (x1 - x0)
                py = y0 + t * (y1 - y0)
                key = (int(px * 2000.0) << 20) | int(py * 2000.0)
                road_pts_grid[key].append((px, py, rflag))

    for nid, fl in node_flags.items():
        if fl == 3 and nid in node_pos:
            px, py = node_pos[nid]
            portal_grid[(int(px * 2000.0) << 20) | int(py * 2000.0)].append((px, py))

    print(f"  [Roads] Indexed {len(road_pts_grid):,} road cells & {len(portal_grid):,} portal cells ({time.time()-t0:.1f}s)", flush=True)

    # 3. Audit all basemap_buildings
    def _pip(px: float, py: float, poly: list[tuple[float, float]]) -> bool:
        inside = False
        n = len(poly)
        j = n - 1
        for i in range(n):
            xi, yi = poly[i]
            xj, yj = poly[j]
            if ((yi > py) != (yj > py)) and (px < (xj - xi) * (py - yi) / (yj - yi + 1e-18) + xi):
                inside = not inside
            j = i
        return inside

    AREA_M2_PER_DEG2 = 111195.0 * (111195.0 * 0.9135)
    r_get = road_pts_grid.get
    o_get = osm_bad_grid.get
    p_get = portal_grid.get
    viaduct_r2 = 0.000095 ** 2     # ~10.5m
    median_r2 = 0.000122 ** 2      # ~13.5m
    portal_r2 = 0.000077 ** 2      # ~8.5m

    to_delete: list[int] = []
    counts = collections.Counter()
    total_blds = 0
    cur = con.execute("SELECT fid, building_class, height_m, geom FROM basemap_buildings")
    while True:
        rows = cur.fetchmany(100000)
        if not rows:
            break
        for fid, bcls, hm, g in rows:
            total_blds += 1
            if not g or len(g) < 29 or g[0] != 1:
                continue
            wtype = unpack_i("<I", g, 1)[0]
            if wtype == 3:
                npts = unpack_i("<I", g, 9)[0]
                off = 13
            elif wtype == 6:
                if g[9] != 1:
                    continue
                npts = unpack_i("<I", g, 18)[0]
                off = 22
            else:
                continue
            if npts < 3 or off + npts * 16 > len(g):
                continue

            x0, y0 = unpack_i("<dd", g, off)
            gx_q = int(x0 * 2000.0)
            gy_q = int(y0 * 2000.0)
            has_near = False
            for dx in (0, -1, 1):
                bk = (gx_q + dx) << 20
                for dy in (0, -1, 1):
                    k = bk | (gy_q + dy)
                    if k in road_pts_grid or k in osm_bad_grid or k in portal_grid:
                        has_near = True
                        break
                if has_near:
                    break
            if not has_near:
                continue

            k_end = npts - 1 if npts > 3 else npts
            pts = [(x0, y0)]
            minx = maxx = x0
            miny = maxy = y0
            sx = x0
            sy = y0
            px_p, py_p = x0, y0
            area2 = 0.0
            o2 = off + 16
            for _ in range(1, k_end):
                vx, vy = unpack_i("<dd", g, o2)
                pts.append((vx, vy))
                if vx < minx:
                    minx = vx
                elif vx > maxx:
                    maxx = vx
                if vy < miny:
                    miny = vy
                elif vy > maxy:
                    maxy = vy
                sx += vx
                sy += vy
                area2 += (px_p - x0) * (vy - y0) - (vx - x0) * (py_p - y0)
                px_p, py_p = vx, vy
                o2 += 16
            cx = sx / k_end
            cy = sy / k_end
            area_m2 = abs(area2) * 0.5 * AREA_M2_PER_DEG2

            reason = None

            # R1: True-IoU exact match against OSM underground / skybridge polygon
            gx = int(cx * 2000.0)
            gy = int(cy * 2000.0)
            ob = o_get((gx << 20) | gy)
            if ob:
                b_bbox_area = max(1e-12, (maxx - minx) * (maxy - miny))
                for bminx, bminy, bmaxx, bmaxy, bcx, bcy, oreason in ob:
                    ix = max(0.0, min(maxx, bmaxx) - max(minx, bminx))
                    iy = max(0.0, min(maxy, bmaxy) - max(miny, bminy))
                    if ix <= 0.0 or iy <= 0.0:
                        continue
                    inter = ix * iy
                    o_bbox_area = max(1e-12, (bmaxx - bminx) * (bmaxy - bminy))
                    iou = inter / (b_bbox_area + o_bbox_area - inter)
                    if iou >= 0.65:
                        reason = f"R1_{oreason}"
                        break

            # R2 / R3 / R4: Roadway carriageway & median & portal checks
            if not reason:
                gx0 = int((minx - 0.00014) * 2000.0)
                gx1 = int((maxx + 0.00014) * 2000.0)
                gy0 = int((miny - 0.00014) * 2000.0)
                gy1 = int((maxy + 0.00014) * 2000.0)
                inside_hi = 0
                inside_maj = 0
                min_d2_hi = 1e9
                near_vecs = []
                for cgx in range(gx0, gx1 + 1):
                    bk = cgx << 20
                    for cgy in range(gy0, gy1 + 1):
                        rpts = r_get(bk | cgy)
                        if not rpts:
                            continue
                        for rx, ry, rflag in rpts:
                            if minx <= rx <= maxx and miny <= ry <= maxy:
                                if _pip(rx, ry, pts):
                                    if rflag == 2:
                                        inside_hi += 1
                                    else:
                                        inside_maj += 1
                            ddx = (rx - cx) * 0.9135
                            ddy = ry - cy
                            d2 = ddx * ddx + ddy * ddy
                            if rflag == 2 and d2 < min_d2_hi:
                                min_d2_hi = d2
                            if d2 <= median_r2:
                                near_vecs.append((ddx, ddy, d2))

                # R2: Non-tunnel road centerline strictly inside polygon (with landmark area cap)
                max_r2_area = 2500.0 if bcls == "other" else 1500.0
                if area_m2 <= max_r2_area:
                    if inside_hi >= 1:
                        reason = "R2a_inside_hi_road"
                    elif inside_maj >= 2:
                        reason = "R2b_inside_major_road"
                    elif inside_maj == 1 and (bcls == "other" or area_m2 < 220.0):
                        reason = "R2c_inside_major_small"
                # R2d: Elevated MRT stations / under-viaduct structures physically straddling open-sky boulevards or expressways
                # (Preserves >7,000 m^2 off-street railway terminals like THSR Taichung/Zuoying & Kaohsiung Main Station)
                if not reason and area_m2 <= 7000.0:
                    if inside_hi >= 3 or (bcls in ("station", "other") and inside_maj >= 6) or (area_m2 <= 6000.0 and inside_maj >= 12):
                        reason = "R2d_road_straddling_station_or_viaduct"

                # R3a: Viaduct / freeway / expressway / ramp deck clearance (<= 10.5m)
                if not reason and min_d2_hi <= viaduct_r2 and (bcls == "other" or area_m2 < 220.0):
                    reason = "R3a_viaduct_clearance"

                # R3b: Dual-carriageway median trap (sandwiched on opposite sides within <= 13.5m)
                if not reason and len(near_vecs) >= 2 and (bcls == "other" or area_m2 < 160.0):
                    near_vecs.sort(key=lambda v: v[2])
                    rx0, ry0, _ = near_vecs[0]
                    l0 = math.hypot(rx0, ry0)
                    if l0 > 1e-7:
                        nx0, ny0 = rx0 / l0, ry0 / l0
                        for rx1, ry1, _ in near_vecs[1:]:
                            l1 = math.hypot(rx1, ry1)
                            if l1 > 1e-7 and (nx0 * (rx1 / l1) + ny0 * (ry1 / l1)) < -0.55:
                                reason = "R3b_median_sandwiched"
                                break

                # R4: Tunnel portal clearance (small unclassified artifacts within <= 8.5m)
                if not reason and bcls == "other" and area_m2 < 180.0:
                    for dpx in (0, -1, 1):
                        bk = (gx + dpx) << 20
                        for dpy in (0, -1, 1):
                            ppts = p_get(bk | (gy + dpy))
                            if not ppts:
                                continue
                            for px_pt, py_pt in ppts:
                                ddx = (cx - px_pt) * 0.9135
                                ddy = cy - py_pt
                                if ddx * ddx + ddy * ddy <= portal_r2:
                                    reason = "R4_tunnel_portal"
                                    break
                            if reason:
                                break
                        if reason:
                            break

            if reason:
                to_delete.append(fid)
                counts[reason] += 1

    # 4. Execute batch delete
    if to_delete:
        con.execute("BEGIN")
        for i in range(0, len(to_delete), 5000):
            chunk = [(f,) for f in to_delete[i : i + 5000]]
            con.executemany("DELETE FROM basemap_buildings WHERE fid = ?", chunk)
        con.commit()
    remaining = con.execute("SELECT COUNT(*) FROM basemap_buildings").fetchone()[0]
    con.close()

    res = {
        "total_scanned": total_blds,
        "deleted_total": len(to_delete),
        "remaining_buildings": remaining,
        "osm_bad_ways_indexed": osm_bad_total,
        "counts_by_rule": dict(counts),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[CleanRogueBuildings] Purged {len(to_delete):,} / {total_blds:,} rogue buildings (remaining: {remaining:,}) in {res['elapsed_sec']}s: {dict(counts)}", flush=True)
    return res


def _parse_osm_meters(val: str) -> float:
    if not val:
        return 0.0
    s = val.strip().lower().replace("meters", "").replace("meter", "").replace("m", "").strip()
    try:
        v = float(s)
        return v if 0.0 < v < 600.0 else 0.0
    except ValueError:
        return 0.0


def _parse_osm_pos_float(val: str) -> float:
    if not val:
        return 0.0
    try:
        v = float(val.strip().split(";")[0].split(",")[0])
        return v if v > 0.0 else 0.0
    except ValueError:
        return 0.0


def apply_floating_building_heights_in_gpkg(gpkg_path: str, osm_pbf_path: str, overture_path: str = "") -> dict:
    """
    Populates `min_height_m` on `basemap_buildings` so skybridges (`building=bridge`), elevated MRT stations
    straddling boulevards, and standalone elevated structures render FLOATING at their true elevation via
    MapLibre `fill-extrusion-base`, while keeping underground stations/passages & ML road ghosts purged.
    """
    t0 = time.time()
    print(f"[FloatingBuildings] Computing real min_height_m elevations on {gpkg_path}...", flush=True)
    con = sqlite3.connect(gpkg_path)
    con.execute("PRAGMA temp_store=MEMORY;")

    cols = {r[1] for r in con.execute("PRAGMA table_info(basemap_buildings)").fetchall()}
    if "min_height_m" not in cols:
        con.execute("ALTER TABLE basemap_buildings ADD COLUMN min_height_m REAL NOT NULL DEFAULT 0.0")
        con.commit()
    else:
        con.execute("UPDATE basemap_buildings SET min_height_m = 0.0 WHERE min_height_m != 0.0")
        con.commit()

    # 1. Index non-tunnel major/arterial/expressway road points so we know which above-ground stations straddle roads
    MAJOR_CLASSES = {"freeway", "expressway", "arterial", "major_road", "minor_road"}
    road_grid: dict[int, list[tuple[float, float]]] = collections.defaultdict(list)
    unpack_i = struct.unpack_from
    for rcls, relev, rtun, rramp, g in con.execute(
        "SELECT road_class, is_elevated, is_tunnel, is_ramp, geom FROM road_links"
    ):
        if rtun or (rcls not in MAJOR_CLASSES and not rramp and not relev):
            continue
        if not g or len(g) < 25:
            continue
        wkb = g[8 + ((0, 32, 48, 48, 64)[(g[3] >> 1) & 7] if ((g[3] >> 1) & 7) < 5 else 0) :] if g[:2] == b"GP" else g
        if len(wkb) < 25:
            continue
        en = "<" if wkb[0] == 1 else ">"
        npts = unpack_i(en + "I", wkb, 5)[0]
        if npts < 2 or 9 + npts * 16 > len(wkb):
            continue
        pts = [unpack_i(en + "dd", wkb, 9 + i * 16) for i in range(npts)]
        for i in range(len(pts) - 1):
            x0, y0 = pts[i]
            x1, y1 = pts[i + 1]
            seg_len = math.hypot((x1 - x0) * 0.9135, y1 - y0)
            if seg_len < 1e-9:
                continue
            steps = max(1, int(seg_len / 0.00005))
            for s in range(steps + 1):
                if s == 0 and i > 0:
                    continue
                t = s / steps
                px = x0 + t * (x1 - x0)
                py = y0 + t * (y1 - y0)
                road_grid[(int(px * 2000.0) << 20) | int(py * 2000.0)].append((px, py))

    def _pip(px: float, py: float, poly: list[tuple[float, float]]) -> bool:
        inside = False
        n = len(poly)
        j = n - 1
        for i in range(n):
            xi, yi = poly[i]
            xj, yj = poly[j]
            if ((yi > py) != (yj > py)) and (px < (xj - xi) * (py - yi) / (yj - yi + 1e-18) + xi):
                inside = not inside
            j = i
        return inside

    def _road_pts_inside(minx: float, miny: float, maxx: float, maxy: float, poly: list[tuple[float, float]]) -> int:
        cnt = 0
        gx0, gx1 = int(minx * 2000.0), int(maxx * 2000.0)
        gy0, gy1 = int(miny * 2000.0), int(maxy * 2000.0)
        for cgx in range(gx0, gx1 + 1):
            bk = cgx << 20
            for cgy in range(gy0, gy1 + 1):
                rpts = road_grid.get(bk | cgy)
                if not rpts:
                    continue
                for rx, ry in rpts:
                    if minx <= rx <= maxx and miny <= ry <= maxy and _pip(rx, ry, poly):
                        cnt += 1
        return cnt

    # 2. Scan OSM PBF areas (ways + multipolygon relations) for underground guards & floating elevation specs
    underground_grid: dict[int, list[tuple[float, float, float, float]]] = collections.defaultdict(list)
    float_grid: dict[int, list[tuple[float, float, float, float, float, float, str, str]]] = collections.defaultdict(list)
    spec_counts = collections.Counter()

    class _FloatOsmHandler(osmium.SimpleHandler):
        def area(self, a):
            t = a.tags
            b = t.get("building", "")
            bp = t.get("building:part", "")
            if not b and not bp:
                return
            loc = t.get("location", "")
            layer_s = t.get("layer", "")
            level_s = t.get("level", "")
            bridge_s = t.get("bridge", "")
            tunnel_s = t.get("tunnel", "")
            layer_v = None
            if layer_s:
                try:
                    layer_v = int(layer_s)
                except ValueError:
                    pass

            is_ug = (loc == "underground") or (layer_v is not None and layer_v < 0) or (tunnel_s == "yes")
            if not is_ug and level_s:
                parts = [p.strip() for p in level_s.replace(",", ";").split(";") if p.strip()]
                if parts and all(p.startswith("-") for p in parts):
                    is_ug = True

            is_skybridge = (b == "bridge") or (bridge_s in ("yes", "covered", "viaduct", "boardwalk"))
            is_station = (b in ("train_station", "transportation")) or (t.get("railway") == "station") or (t.get("public_transport") == "station")
            mh = _parse_osm_meters(t.get("min_height", ""))
            ml = _parse_osm_pos_float(t.get("building:min_level", "") or t.get("min_level", ""))
            h_raw = _parse_osm_meters(t.get("height", ""))
            lv_raw = _parse_osm_pos_float(t.get("building:levels", ""))

            need_geom = is_ug or is_skybridge or is_station or (bool(b) and (mh >= 2.5 or ml >= 1.0))
            if not need_geom:
                return

            poly = []
            try:
                for outer in a.outer_rings():
                    poly = [(n.lon, n.lat) for n in outer if n.location.valid()]
                    if len(poly) >= 3:
                        break
            except Exception:
                return
            if len(poly) < 3:
                return
            xs = [p[0] for p in poly]
            ys = [p[1] for p in poly]
            minx, miny, maxx, maxy = min(xs), min(ys), max(xs), max(ys)

            if is_ug:
                gx0, gx1 = int((minx - 0.0001) * 2000.0), int((maxx + 0.0001) * 2000.0)
                gy0, gy1 = int((miny - 0.0001) * 2000.0), int((maxy + 0.0001) * 2000.0)
                for gx in range(gx0, gx1 + 1):
                    bk = gx << 20
                    for gy in range(gy0, gy1 + 1):
                        underground_grid[bk | gy].append((minx, miny, maxx, maxy))
                return

            kind = None
            min_h = 0.0
            top_h = 0.0
            name = t.get("name", "")

            if is_skybridge:
                kind = "skybridge"
                if mh >= 2.5:
                    min_h = mh
                elif ml >= 1.0:
                    min_h = max(3.2, ml * 3.2)
                elif layer_v is not None and layer_v >= 1:
                    min_h = max(5.5, 4.8 + (layer_v - 1) * 3.2)
                else:
                    min_h = 5.5
                if h_raw > min_h + 2.0:
                    top_h = h_raw
                elif lv_raw > 0:
                    top_h = max(min_h + 3.5, lv_raw * 3.2)
                else:
                    top_h = min_h + 4.2
            elif is_station:
                # Only float stations that explicitly sit elevated OR straddle a non-tunnel major/arterial road!
                # Use TRUE shoelace polygon area so diagonal 140m x 25m MRT stations (Xihu, Taichung City Hall) aren't rejected by AABB!
                r_in = _road_pts_inside(minx, miny, maxx, maxy, poly)
                a2 = 0.0
                for idx_p in range(len(poly) - 1):
                    a2 += poly[idx_p][0] * poly[idx_p + 1][1] - poly[idx_p + 1][0] * poly[idx_p][1]
                poly_area = abs(a2) * 0.5 * 111195.0 * (111195.0 * 0.9135)
                if poly_area <= 9000.0 and (r_in >= 3 or mh >= 2.5 or ml >= 1.0 or (layer_v is not None and layer_v >= 1 and r_in >= 1)):
                    kind = "elevated_station"
                    if mh >= 2.5:
                        min_h = mh
                    elif ml >= 1.0:
                        min_h = max(5.5, ml * 3.2)
                    elif layer_v is not None and layer_v >= 1:
                        min_h = 6.0 if layer_v == 1 else (7.5 if layer_v == 2 else 9.5)
                    else:
                        min_h = 6.5
                    if h_raw >= min_h + 5.0:
                        top_h = h_raw
                    elif lv_raw > 0:
                        top_h = max(min_h + 7.5, lv_raw * 3.2)
                    else:
                        top_h = min_h + 9.5
            elif b and b != "roof" and (mh >= 2.5 or ml >= 1.0):
                # Cap general floating buildings at <= 18m base so skyscraper rooftop penthouses (e.g. min_level=30)
                # never erase the grounded tower underneath!
                cand_min = mh if mh >= 2.5 else (ml * 3.2)
                if 2.5 <= cand_min <= 18.0:
                    kind = "floating_building"
                    min_h = cand_min
                    if h_raw > min_h + 2.0:
                        top_h = min(h_raw, min_h + 18.0)
                    elif lv_raw > 0:
                        top_h = min(max(min_h + 3.2, lv_raw * 3.2), min_h + 18.0)
                    else:
                        top_h = min_h + 4.0

            if kind:
                spec_counts[kind] += 1
                item = (minx, miny, maxx, maxy, round(min_h, 1), round(top_h, 1), kind, name)
                gx0, gx1 = int((minx - 0.0001) * 2000.0), int((maxx + 0.0001) * 2000.0)
                gy0, gy1 = int((miny - 0.0001) * 2000.0), int((maxy + 0.0001) * 2000.0)
                for gx in range(gx0, gx1 + 1):
                    bk = gx << 20
                    for gy in range(gy0, gy1 + 1):
                        float_grid[bk | gy].append(item)

    if osm_pbf_path and os.path.exists(osm_pbf_path):
        fh = _FloatOsmHandler()
        fh.apply_file(osm_pbf_path, locations=True)
    print(f"  [OSM] Indexed floating specs {dict(spec_counts)} across {len(float_grid):,} cells ({time.time()-t0:.1f}s)", flush=True)

    def _geom_bbox(g: bytes):
        if not g or len(g) < 29 or g[0] != 1:
            return None
        wt = unpack_i("<I", g, 1)[0]
        if wt == 3:
            npts = unpack_i("<I", g, 9)[0]
            off = 13
        elif wt == 6:
            if g[9] != 1:
                return None
            npts = unpack_i("<I", g, 18)[0]
            off = 22
        else:
            return None
        if npts < 3 or off + npts * 16 > len(g):
            return None
        x0, y0 = unpack_i("<dd", g, off)
        minx = maxx = x0
        miny = maxy = y0
        o2 = off + 16
        for _ in range(1, npts):
            vx, vy = unpack_i("<dd", g, o2)
            if vx < minx:
                minx = vx
            elif vx > maxx:
                maxx = vx
            if vy < miny:
                miny = vy
            elif vy > maxy:
                maxy = vy
            o2 += 16
        return minx, miny, maxx, maxy

    def _best_float_match(minx: float, miny: float, maxx: float, maxy: float, allowed_kinds: set[str], min_iou: float):
        cx = 0.5 * (minx + maxx)
        cy = 0.5 * (miny + maxy)
        cands = float_grid.get((int(cx * 2000.0) << 20) | int(cy * 2000.0))
        if not cands:
            return None
        b_area = max(1e-12, (maxx - minx) * (maxy - miny))
        best = None
        best_iou = min_iou
        for sminx, sminy, smaxx, smaxy, min_h, top_h, kind, name in cands:
            if kind not in allowed_kinds:
                continue
            ix = max(0.0, min(maxx, smaxx) - max(minx, sminx))
            iy = max(0.0, min(maxy, smaxy) - max(miny, sminy))
            if ix <= 0.0 or iy <= 0.0:
                continue
            inter = ix * iy
            s_area = max(1e-12, (smaxx - sminx) * (smaxy - sminy))
            iou = inter / (b_area + s_area - inter)
            if iou >= best_iou:
                best_iou = iou
                best = (min_h, top_h, kind, name)
        return best

    def _matches_underground(minx: float, miny: float, maxx: float, maxy: float) -> bool:
        cx = 0.5 * (minx + maxx)
        cy = 0.5 * (miny + maxy)
        cands = underground_grid.get((int(cx * 2000.0) << 20) | int(cy * 2000.0))
        if not cands:
            return False
        b_area = max(1e-12, (maxx - minx) * (maxy - miny))
        for uminx, uminy, umaxx, umaxy in cands:
            ix = max(0.0, min(maxx, umaxx) - max(minx, uminx))
            iy = max(0.0, min(maxy, umaxy) - max(miny, uminy))
            if ix <= 0.0 or iy <= 0.0:
                continue
            inter = ix * iy
            u_area = max(1e-12, (umaxx - uminx) * (umaxy - uminy))
            if inter / (b_area + u_area - inter) >= 0.45:
                return True
        return False

    # 3. Pass A: Update existing basemap_buildings in ShioriOsmMaster.gpkg with min_height_m
    updates = []
    updated_kinds = collections.Counter()
    cur = con.execute("SELECT fid, building_class, height_m, geom FROM basemap_buildings")
    while True:
        rows = cur.fetchmany(100000)
        if not rows:
            break
        for fid, bcls, hm, g in rows:
            if not g or len(g) < 29 or g[0] != 1:
                continue
            wt = unpack_i("<I", g, 1)[0]
            off = 13 if wt == 3 else (22 if wt == 6 else -1)
            if off < 0 or off + 16 > len(g):
                continue
            x0, y0 = unpack_i("<dd", g, off)
            gxq, gyq = int(x0 * 2000.0), int(y0 * 2000.0)
            has_spec = False
            for dx in (0, -1, 1):
                bk = (gxq + dx) << 20
                for dy in (0, -1, 1):
                    if (bk | (gyq + dy)) in float_grid:
                        has_spec = True
                        break
                if has_spec:
                    break
            if not has_spec:
                continue
            bb = _geom_bbox(g)
            if not bb:
                continue
            m = _best_float_match(bb[0], bb[1], bb[2], bb[3], {"skybridge", "elevated_station", "floating_building"}, 0.60)
            if m:
                min_h, top_h, kind, _ = m
                new_h = max(top_h, min_h + 3.0)
                updates.append((new_h, min_h, fid))
                updated_kinds[kind] += 1

    if updates:
        con.execute("BEGIN")
        con.executemany("UPDATE basemap_buildings SET height_m = ?, min_height_m = ? WHERE fid = ?", updates)
        con.commit()

    # 4. Pass B: Restore legitimate skybridges & elevated MRT stations from overture_tw_buildings.sqlite
    restored = []
    restored_kinds = collections.Counter()
    if overture_path and os.path.exists(overture_path):
        existing_fids = {r[0] for r in con.execute("SELECT fid FROM basemap_buildings")}
        ov = sqlite3.connect(f"file:{overture_path}?mode=ro", uri=True)
        ov_cur = ov.execute("SELECT fid, building_class, height_m, geom FROM basemap_buildings")
        while True:
            rows = ov_cur.fetchmany(100000)
            if not rows:
                break
            for fid, bcls, hm, g in rows:
                if fid in existing_fids:
                    continue
                bb = _geom_bbox(g)
                if not bb:
                    continue
                if _matches_underground(bb[0], bb[1], bb[2], bb[3]):
                    continue
                m = _best_float_match(bb[0], bb[1], bb[2], bb[3], {"skybridge", "elevated_station"}, 0.50)
                if m:
                    min_h, top_h, kind, _ = m
                    restored.append((fid, bcls, max(top_h, min_h + 3.0), min_h, g))
                    restored_kinds[kind] += 1
        ov.close()
        if restored:
            con.execute("BEGIN")
            con.executemany(
                "INSERT OR REPLACE INTO basemap_buildings (fid, building_class, height_m, min_height_m, geom) VALUES (?, ?, ?, ?, ?)",
                restored,
            )
            con.commit()

    tot_floating = con.execute("SELECT COUNT(*) FROM basemap_buildings WHERE min_height_m > 0").fetchone()[0]
    tot_blds = con.execute("SELECT COUNT(*) FROM basemap_buildings").fetchone()[0]
    con.close()

    res = {
        "updated_existing": len(updates),
        "updated_by_kind": dict(updated_kinds),
        "restored_floating": len(restored),
        "restored_by_kind": dict(restored_kinds),
        "total_floating_buildings": tot_floating,
        "total_buildings": tot_blds,
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[FloatingBuildings] Done in {res['elapsed_sec']}s: updated={len(updates)} {dict(updated_kinds)}, restored={len(restored)} {dict(restored_kinds)}, total_floating={tot_floating}", flush=True)
    return res


def fix_fast_lane_ramps_and_trs_in_gpkg(gpkg_path: str, legacy_gpkg_path: str) -> dict:
    """
    Island-wide in-place fix for two coupled OSM->Taiwan fast-lane defects:
      1) Surface OSM *_link links (is_ramp=1, is_elevated=0, non-freeway/expressway) that actually correspond
         to Legacy surface fast_lanes (or 2-way surface fast-lane connectors like Civic Blvd Sec 3 central fast lane):
         reclassify to is_ramp=0, road_form='fast_lane' (or 'normal' for interior connectors).
      2) Backfill ALL missing legal-direction Legacy fast_lane Left/Right turn restrictions (35..145 deg)
         onto OSM fast-lane links ONLY when a genuine parallel same-direction slow/side lane exists within 3m..35m
         (so slow lanes remain 100% open for legal turns and single-carriageway roads are never falsely sealed!).
    """
    t0 = time.time()
    print(f"[FixFastLaneTRs] Auditing fast-lane ramps & turn restrictions on {gpkg_path}...", flush=True)
    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(f"file:{legacy_gpkg_path}?mode=ro", uri=True)

    def _dec(g: bytes):
        wkb = g[8 + ((0, 32, 48, 48, 64)[(g[3] >> 1) & 7] if ((g[3] >> 1) & 7) < 5 else 0) :] if g[:2] == b"GP" else g
        en = "<" if wkb[0] == 1 else ">"
        n = struct.unpack_from(en + "I", wkb, 5)[0]
        return [struct.unpack_from(en + "dd", wkb, 9 + i * 16) for i in range(n)]

    def _brg(p0, p1) -> float:
        dx = (p1[0] - p0[0]) * 0.9135
        dy = p1[1] - p0[1]
        return (math.degrees(math.atan2(dx, dy)) + 360.0) % 360.0

    def _tdeg(b1: float, b2: float) -> float:
        return (b2 - b1 + 540.0) % 360.0 - 180.0

    # 1. Load Legacy links
    leg_links: dict[int, tuple] = {}
    leg_fast_grid: dict[int, list[int]] = collections.defaultdict(list)
    leg_surf_grid: dict[int, list[int]] = collections.defaultdict(list)
    for lid, u, v, name, rcls, rform, ow, elev, ramp, g in lcon.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, is_elevated, is_ramp, geom FROM road_links"
    ):
        pts = _dec(g)
        if len(pts) < 2:
            continue
        b0, b1 = _brg(pts[0], pts[1]), _brg(pts[-2], pts[-1])
        mx = 0.5 * (pts[0][0] + pts[-1][0])
        my = 0.5 * (pts[0][1] + pts[-1][1])
        leg_links[lid] = (u, v, name or "", rcls, rform, ow, elev, ramp, pts[0], pts[-1], b0, b1, mx, my)
        key = (int(mx * 2000.0) << 20) | int(my * 2000.0)
        if rform == "fast_lane" and elev == 0 and ramp == 0:
            leg_fast_grid[key].append(lid)
        if elev == 0 and ramp == 0 and rcls not in ("freeway", "expressway"):
            leg_surf_grid[key].append(lid)

    # 2. Load OSM links & adjacency
    osm_links: dict[int, list] = {}
    osm_adj: dict[int, list[tuple[int, bool, int]]] = collections.defaultdict(list)
    osm_grid: dict[int, list[int]] = collections.defaultdict(list)
    for lid, u, v, name, rcls, rform, ow, elev, ramp, tun, g in ocon.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, is_elevated, is_ramp, is_tunnel, geom FROM road_links"
    ):
        pts = _dec(g)
        if len(pts) < 2:
            continue
        b0, b1 = _brg(pts[0], pts[1]), _brg(pts[-2], pts[-1])
        length_m = sum(math.hypot((pts[i + 1][0] - pts[i][0]) * 0.9135, pts[i + 1][1] - pts[i][1]) * 111195.0 for i in range(len(pts) - 1))
        mx = 0.5 * (pts[0][0] + pts[-1][0])
        my = 0.5 * (pts[0][1] + pts[-1][1])
        osm_links[lid] = [u, v, name or "", rcls, rform, ow, elev, ramp, tun, pts[0], pts[-1], b0, b1, length_m, mx, my]
        if ow != "backward":
            osm_adj[u].append((lid, True, v))
        if ow != "forward":
            osm_adj[v].append((lid, False, u))
        # Index at BOTH endpoints AND midpoint so long (>100m) boulevards (e.g. Civic Blvd fast lane 1069501)
        # are ALWAYS found by endpoint-based matching!
        seen_cells = set()
        for px_c, py_c in (pts[0], pts[-1], (mx, my)):
            ck = (int(px_c * 2000.0) << 20) | int(py_c * 2000.0)
            if ck not in seen_cells:
                seen_cells.add(ck)
                osm_grid[ck].append(lid)

    # 3. Part 1: Reclassify surface OSM is_ramp=1 links that match Legacy fast_lane (or 2-way surface fast-lane connectors)
    ramp_fixes: list[tuple[str, int, int]] = []
    fixed_ramp_lids: set[int] = set()
    for olid, oi in osm_links.items():
        if oi[7] != 1 or oi[6] != 0 or oi[3] in ("freeway", "expressway"):
            continue
        nm, ow, mx, my, ob0 = oi[2], oi[5], oi[14], oi[15], oi[11]
        gx, gy = int(mx * 2000.0), int(my * 2000.0)
        # 3a) Direct match to Legacy fast_lane (same road name, <=20m, <=20 deg)
        matched_fast = False
        if nm:
            for dx in (0, -1, 1):
                bk = (gx + dx) << 20
                for dy in (0, -1, 1):
                    for llid in leg_fast_grid.get(bk | (gy + dy), ()):
                        li = leg_links[llid]
                        if li[2] != nm:
                            continue
                        d = math.hypot((mx - li[12]) * 0.9135, my - li[13]) * 111195.0
                        ad = min(abs(_tdeg(ob0, li[10])), abs(_tdeg(ob0, (li[10] + 180.0) % 360.0)))
                        if d <= 20.0 and ad <= 20.0:
                            matched_fast = True
                            break
                    if matched_fast:
                        break
                if matched_fast:
                    break
        # 3b) Two-way surface *_link (e.g. Civic Blvd Sec 3 junction interior connectors 1227039/1069502)
        # matching Legacy non-ramp junction_connector/fast_lane with same name
        if not matched_fast and ow == "both" and nm:
            for dx in (0, -1, 1):
                bk = (gx + dx) << 20
                for dy in (0, -1, 1):
                    for llid in leg_surf_grid.get(bk | (gy + dy), ()):
                        li = leg_links[llid]
                        if li[2] == nm and li[4] in ("fast_lane", "junction_connector") and li[5] == "both":
                            d = math.hypot((mx - li[12]) * 0.9135, my - li[13]) * 111195.0
                            ad = min(abs(_tdeg(ob0, li[10])), abs(_tdeg(ob0, (li[10] + 180.0) % 360.0)))
                            if d <= 20.0 and ad <= 22.0:
                                matched_fast = True
                                break
                    if matched_fast:
                        break
                if matched_fast:
                    break
        if matched_fast:
            new_form = "fast_lane"
            oi[4] = new_form
            oi[7] = 0
            ramp_fixes.append((new_form, 0, olid))
            fixed_ramp_lids.add(olid)

    # 4. Part 2: Backfill missing Legacy fast_lane Left/Right turn restrictions with strict parallel-slow-lane guard
    # Idempotent: clear any prior 'migrated_fastlane' rows before regenerating cleanly
    ocon.execute("DELETE FROM turn_restrictions WHERE source = 'migrated_fastlane'")
    osm_tr_seqs: set[tuple[str, ...]] = set()
    for (lp,) in ocon.execute("SELECT link_path FROM turn_restrictions WHERE applies_car = 1"):
        toks = tuple(t.strip() for t in lp.split(",") if t.strip())
        if len(toks) >= 2:
            osm_tr_seqs.add(toks)

    def _match_end(leg_lid: int, fwd: bool, is_exit: bool, prefer_fast: bool):
        info = leg_links.get(leg_lid)
        if not info:
            return None
        tpt = info[9] if (fwd == is_exit) else info[8]
        tbrg = (info[11] if fwd else (info[10] + 180.0) % 360.0) if is_exit else (info[10] if fwd else (info[11] + 180.0) % 360.0)
        gx, gy = int(tpt[0] * 2000.0), int(tpt[1] * 2000.0)
        best = None
        best_sc = 1e9
        for dx in (0, -1, 1):
            bk = (gx + dx) << 20
            for dy in (0, -1, 1):
                for olid in osm_grid.get(bk | (gy + dy), ()):
                    oi = osm_links[olid]
                    if oi[6] != info[6] or oi[3] in ("freeway", "expressway") or oi[4] == "roundabout":
                        continue
                    if prefer_fast and oi[4] in ("slow_lane", "frontage_road"):
                        continue
                    for ofwd in (True, False):
                        if ofwd and oi[5] == "backward":
                            continue
                        if not ofwd and oi[5] == "forward":
                            continue
                        opt = oi[10] if (ofwd == is_exit) else oi[9]
                        obrg = (oi[12] if ofwd else (oi[11] + 180.0) % 360.0) if is_exit else (oi[11] if ofwd else (oi[12] + 180.0) % 360.0)
                        ad = abs(_tdeg(tbrg, obrg))
                        if ad > 30.0:
                            continue
                        dist = math.hypot((opt[0] - tpt[0]) * 0.9135, opt[1] - tpt[1]) * 111195.0
                        if dist > 24.0:
                            continue
                        sc = dist + ad * 0.35 + (0.0 if oi[2] == info[2] else 6.0)
                        if prefer_fast and oi[4] == "fast_lane":
                            sc -= 4.0
                        if sc < best_sc:
                            best_sc = sc
                            best = (olid, ofwd)
        return best

    def _has_parallel_same_dir_lane(olid: int, ofwd: bool) -> bool:
        oi = osm_links[olid]
        mx, my = oi[14], oi[15]
        ob = oi[12] if ofwd else (oi[11] + 180.0) % 360.0
        gx, gy = int(mx * 2000.0), int(my * 2000.0)
        for dx in (0, -1, 1):
            bk = (gx + dx) << 20
            for dy in (0, -1, 1):
                for other in osm_grid.get(bk | (gy + dy), ()):
                    if other == olid:
                        continue
                    oo = osm_links[other]
                    if oo[6] != oi[6] or oo[3] in ("freeway", "expressway", "alley", "lane"):
                        continue
                    if oo[2] != oi[2] and oo[4] not in ("slow_lane", "under_viaduct", "frontage_road"):
                        continue
                    ax, ay = oo[9]
                    bx, by = oo[10]
                    vx = (bx - ax) * 0.9135 * 111195.0
                    vy = (by - ay) * 110540.0
                    px = (mx - ax) * 0.9135 * 111195.0
                    py = (my - ay) * 110540.0
                    l2 = vx * vx + vy * vy
                    if l2 < 1.0:
                        continue
                    t = max(0.0, min(1.0, (px * vx + py * vy) / l2))
                    perp = math.hypot(px - t * vx, py - t * vy)
                    if not (3.0 <= perp <= 35.0):
                        continue
                    for df in (True, False):
                        if df and oo[5] == "backward":
                            continue
                        if not df and oo[5] == "forward":
                            continue
                        oob = oo[12] if df else (oo[11] + 180.0) % 360.0
                        if abs(_tdeg(ob, oob)) <= 22.0:
                            return True
        return False

    def _bfs(lid0: int, fwd0: bool, lid1: int, fwd1: bool, max_hops: int = 5, max_mid_m: float = 140.0):
        start_node = osm_links[lid0][1] if fwd0 else osm_links[lid0][0]
        target_node = osm_links[lid1][0] if fwd1 else osm_links[lid1][1]
        if start_node == target_node:
            return [(lid0, fwd0), (lid1, fwd1)]
        q = collections.deque([(start_node, [(lid0, fwd0)], 0.0, {lid0})])
        visited = {start_node}
        while q:
            node, path, mid_m, used = q.popleft()
            if len(path) >= max_hops:
                continue
            for nl, nfwd, nxt in osm_adj.get(node, ()):
                if nl in used:
                    continue
                if nl == lid1:
                    if nfwd == fwd1:
                        return path + [(lid1, fwd1)]
                    continue
                oi = osm_links[nl]
                if oi[3] in ("freeway", "expressway") or oi[4] == "roundabout" or oi[6] != osm_links[lid0][6]:
                    continue
                nm = mid_m + oi[13]
                if nm > max_mid_m:
                    continue
                if nxt == target_node:
                    return path + [(nl, nfwd), (lid1, fwd1)]
                if nxt not in visited:
                    visited.add(nxt)
                    q.append((nxt, path + [(nl, nfwd)], nm, used | {nl}))
        return None

    new_trs: list[tuple] = []
    seen_new: set[tuple] = set()
    skipped_no_parallel = 0
    for rtype, lp, ac, ab, asc, days, tw_ids in lcon.execute(
        "SELECT rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions WHERE applies_car = 1"
    ):
        toks = [t.strip() for t in lp.split(",") if t.strip()]
        if len(toks) < 2 or len(toks) > 8:
            continue
        wrong = False
        for tk in toks:
            bwd = tk.startswith("-")
            lid = int(tk.lstrip("+-"))
            li = leg_links.get(lid)
            if not li:
                wrong = True
                break
            if (li[5] == "forward" and bwd) or (li[5] == "backward" and not bwd):
                wrong = True
                break
        if wrong:
            continue
        l0 = int(toks[0].lstrip("+-"))
        fwd0 = not toks[0].startswith("-")
        l1 = int(toks[-1].lstrip("+-"))
        fwd1 = not toks[-1].startswith("-")
        if l0 == l1 or leg_links[l0][4] != "fast_lane":
            continue

        b_in = leg_links[l0][11] if fwd0 else (leg_links[l0][10] + 180.0) % 360.0
        b_out = leg_links[l1][10] if fwd1 else (leg_links[l1][11] + 180.0) % 360.0
        leg_td = _tdeg(b_in, b_out)
        if abs(leg_td) < 35.0 or abs(leg_td) > 145.0:
            continue

        m0 = _match_end(l0, fwd0, True, prefer_fast=True)
        m1 = _match_end(l1, fwd1, False, prefer_fast=False)
        if not m0 or not m1 or m0[0] == m1[0]:
            continue
        o0, of0 = m0
        o1, of1 = m1

        # Verify OSM turn angle matches Legacy
        ob_in = osm_links[o0][12] if of0 else (osm_links[o0][11] + 180.0) % 360.0
        ob_out = osm_links[o1][11] if of1 else (osm_links[o1][12] + 180.0) % 360.0
        osm_td = _tdeg(ob_in, ob_out)
        if abs(osm_td) < 35.0 or abs(_tdeg(leg_td, osm_td)) > 32.0:
            continue

        # CRITICAL SAFETY GUARD: Only apply fast-lane turn ban when OSM actually has a parallel same-direction lane!
        if not _has_parallel_same_dir_lane(o0, of0):
            skipped_no_parallel += 1
            continue

        seq = _bfs(o0, of0, o1, of1)
        if not seq or len(seq) < 2 or len(seq) > 6:
            continue
        seq_toks = tuple(f"{'+' if f else '-'}{l}" for l, f in seq)
        # Skip if already blocked by any existing OSM TR on any contiguous subpath
        already = False
        for i in range(len(seq_toks)):
            for j in range(i + 2, len(seq_toks) + 1):
                if seq_toks[i:j] in osm_tr_seqs:
                    already = True
                    break
            if already:
                break
        if already:
            continue

        new_path = ",".join(seq_toks)
        fixed_days = fix_migrated_weekday_shift(days)
        eff_car = int(ac)
        eff_bb = 1 if eff_car else int(ab)
        eff_sc = int(asc)
        tw_s = tw_ids or ""
        tkey = (new_path, eff_car, eff_bb, eff_sc, fixed_days, tw_s)
        if tkey not in seen_new:
            seen_new.add(tkey)
            osm_tr_seqs.add(seq_toks)
            new_trs.append((rtype, new_path, eff_car, eff_bb, eff_sc, fixed_days, tw_s, "migrated_fastlane"))

    # 5. Commit atomically
    if ramp_fixes:
        ocon.executemany("UPDATE road_links SET road_form = ?, is_ramp = ? WHERE link_id = ?", ramp_fixes)
    if new_trs:
        ocon.executemany(
            "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) VALUES (?,?,?,?,?,?,?,?)",
            new_trs,
        )
    ocon.commit()
    ocon.close()
    lcon.close()

    res = {
        "surface_fastlane_ramps_fixed": len(ramp_fixes),
        "fastlane_trs_backfilled": len(new_trs),
        "skipped_single_carriageway_guard": skipped_no_parallel,
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[FixFastLaneTRs] Done in {res['elapsed_sec']}s: {res}", flush=True)
    return res


def fix_tr_shadow_and_uturns_in_gpkg(gpkg_path: str, legacy_path: str) -> dict:
    """
    Fast in-place patch for two authoritative Legacy-primary data issues:
      1. Restore Legacy 24/7 permanent TRs that were previously deleted when shadowed by stale `source='osm'`
         timed TRs (e.g. Taipei Jianguo N Rd NB x Changan E Rd 24/7 no-left-turn, Zhongshan N Rd, Dunhua S Rd, etc.).
      2. Fix unpaired OSM oneway under-viaduct U-turn cutouts (`迴轉道`) where Legacy explicitly marks the cutout
         bidirectional (`oneway='both'`, `road_form='under_viaduct'`), and backfill any Legacy vehicle-specific TRs
         (e.g. scooter-only U-turn ban) on the newly opened reverse direction.
    """
    t0 = time.time()
    print(f"[FixTRShadowUTurn] Patching {gpkg_path} using Legacy {legacy_path}...", flush=True)
    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(legacy_path)

    def _parse_ls_wgs(blob: bytes) -> list[tuple[float, float]]:
        if not blob:
            return []
        off = 8 + {0: 0, 1: 32, 2: 48, 3: 48, 4: 64}.get((blob[3] >> 1) & 7, 0) if blob[:2] == b"GP" else 0
        bo = "<" if blob[off] == 1 else ">"
        gtype = struct.unpack(bo + "I", blob[off + 1 : off + 5])[0]
        base_type = gtype & 0xFF
        has_z = bool((gtype & 0x80000000) or (1000 <= (gtype & 0xFFFF) < 2000) or (3000 <= (gtype & 0xFFFF) < 4000))
        has_m = bool((gtype & 0x40000000) or (2000 <= (gtype & 0xFFFF) < 4000))
        stride = 16 + (8 if has_z else 0) + (8 if has_m else 0)
        pos = off + 5
        if base_type == 5:
            pos += 4
            bo = "<" if blob[pos] == 1 else ">"
            pos += 5
        n = struct.unpack(bo + "I", blob[pos : pos + 4])[0]
        pos += 4
        pts = []
        for _ in range(n):
            x, y = struct.unpack(bo + "dd", blob[pos : pos + 16])
            pts.append((y, x))
            pos += stride
        return pts

    def _hav(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
        r = 6371000.0
        p1, p2 = math.radians(lat1), math.radians(lat2)
        dp, dl = math.radians(lat2 - lat1), math.radians(lon2 - lon1)
        a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
        return 2.0 * r * math.asin(math.sqrt(min(1.0, a)))

    def _brg(p1: tuple[float, float], p2: tuple[float, float]) -> float:
        lat1, lon1 = math.radians(p1[0]), math.radians(p1[1])
        lat2, lon2 = math.radians(p2[0]), math.radians(p2[1])
        dl = lon2 - lon1
        x = math.sin(dl) * math.cos(lat2)
        y = math.cos(lat1) * math.sin(lat2) - math.sin(lat1) * math.cos(lat2) * math.cos(dl)
        return (math.degrees(math.atan2(x, y)) + 360.0) % 360.0

    # --- Part 1: Restore Legacy 24/7 TRs shadowed by stale `source='osm'` timed TRs ---
    all_day_wids = {
        r[0] for r in ocon.execute(
            "SELECT window_id FROM time_windows WHERE date_from='01-01' AND date_to='12-31' AND time_from='00:00' AND time_to IN ('23:59','24:00')"
        )
    }
    leg_all_day_wids = {
        r[0] for r in lcon.execute(
            "SELECT window_id FROM time_windows WHERE date_from='01-01' AND date_to='12-31' AND time_from='00:00' AND time_to IN ('23:59','24:00')"
        )
    }

    mig_timed_paths = set()
    mig_perm_paths = set()
    for lp, days, tw in ocon.execute("SELECT link_path, days, time_window_ids FROM turn_restrictions WHERE source='migrated'"):
        wids = [int(x) for x in (tw or "").split(",") if x.isdigit()]
        is_t = bool(wids and not all(w in all_day_wids for w in wids)) or (days not in ("", "all", None))
        if is_t:
            mig_timed_paths.add(lp)
        else:
            mig_perm_paths.add(lp)

    osm_timed = []
    need_osm_lids = set()
    for row in ocon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids "
        "FROM turn_restrictions WHERE source='osm'"
    ):
        wids = [int(x) for x in (row[7] or "").split(",") if x.isdigit()]
        is_t = bool(wids and not all(w in all_day_wids for w in wids)) or (row[6] not in ("", "all", None))
        if not is_t:
            continue
        # If Legacy ALSO migrated an explicit timed TR on this exact OSM link_path, keep it untouched
        if row[2] in mig_timed_paths:
            continue
        toks = [t.strip() for t in row[2].split(",") if t.strip()]
        if len(toks) < 2:
            continue
        osm_timed.append((row, toks))
        for tk in toks:
            s = tk.lstrip("+-")
            if s.isdigit():
                need_osm_lids.add(int(s))

    osm_link_info = {}
    if need_osm_lids:
        q = f"SELECT link_id, name, is_ramp, is_elevated, geom FROM road_links WHERE link_id IN ({','.join(map(str, need_osm_lids))})"
        for lid, name, is_ramp, is_elev, blob in ocon.execute(q):
            osm_link_info[lid] = (name or "", int(is_ramp), int(is_elev), _parse_ls_wgs(blob))

    interest_cells = set()
    osm_tr_entries = []
    for row, toks in osm_timed:
        l0, f0 = int(toks[0].lstrip("+-")), not toks[0].startswith("-")
        l1, f1 = int(toks[-1].lstrip("+-")), not toks[-1].startswith("-")
        if l0 not in osm_link_info or l1 not in osm_link_info:
            continue
        n0, r0, e0, p0 = osm_link_info[l0]
        n1, r1, e1, p1 = osm_link_info[l1]
        if len(p0) < 2 or len(p1) < 2:
            continue
        pt0 = p0[-1] if f0 else p0[0]
        pt1 = p1[0] if f1 else p1[-1]
        b0 = _brg(p0[-2], p0[-1]) if f0 else _brg(p0[1], p0[0])
        b1 = _brg(p1[0], p1[1]) if f1 else _brg(p1[-1], p1[-2])
        cx, cy = int(pt0[0] * 1000), int(pt0[1] * 1000)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                interest_cells.add((cx + dx, cy + dy))
        osm_tr_entries.append((row, n0, n1, r0, r1, e0, e1, pt0, pt1, b0, b1))

    # Load Legacy links in interest cells AND Legacy bidirectional under_viaduct cutouts
    leg_geom_local = {}
    leg_bidir_uturns = collections.defaultdict(list)
    for lid, name, rclass, rform, ow, is_ramp, is_elev, length_m, blob in lcon.execute(
        "SELECT link_id, name, road_class, road_form, oneway, is_ramp, is_elevated, length_m, geom FROM road_links"
    ):
        pts = _parse_ls_wgs(blob)
        if len(pts) < 2:
            continue
        c0 = (int(pts[0][0] * 1000), int(pts[0][1] * 1000))
        c1 = (int(pts[-1][0] * 1000), int(pts[-1][1] * 1000))
        if c0 in interest_cells or c1 in interest_cells:
            leg_geom_local[lid] = (name or "", ow or "both", int(is_ramp), int(is_elev), pts)
        if is_elev == 0 and ow == "both" and rform == "under_viaduct" and 12.0 <= float(length_m) <= 90.0:
            mid = ((pts[0][0] + pts[-1][0]) / 2.0, (pts[0][1] + pts[-1][1]) / 2.0)
            leg_bidir_uturns[(int(mid[0] * 1000), int(mid[1] * 1000))].append(
                (lid, name or "", float(length_m), mid, _brg(pts[0], pts[-1]), pts)
            )

    leg_trs_by_cell = collections.defaultdict(list)
    for lr in lcon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions"
    ):
        toks = [t.strip() for t in lr[2].split(",") if t.strip()]
        if len(toks) < 2:
            continue
        s0, s1 = toks[0].lstrip("+-"), toks[-1].lstrip("+-")
        if not (s0.isdigit() and s1.isdigit()):
            continue
        l0, l1 = int(s0), int(s1)
        if l0 not in leg_geom_local or l1 not in leg_geom_local:
            continue
        f0, f1 = not toks[0].startswith("-"), not toks[-1].startswith("-")
        n0, ow0, r0, e0, p0 = leg_geom_local[l0]
        n1, ow1, r1, e1, p1 = leg_geom_local[l1]
        if (ow0 == "forward" and not f0) or (ow0 == "backward" and f0):
            continue
        if (ow1 == "forward" and not f1) or (ow1 == "backward" and f1):
            continue
        pt0 = p0[-1] if f0 else p0[0]
        pt1 = p1[0] if f1 else p1[-1]
        b0 = _brg(p0[-2], p0[-1]) if f0 else _brg(p0[1], p0[0])
        b1 = _brg(p1[0], p1[1]) if f1 else _brg(p1[-1], p1[-2])
        wids = [int(x) for x in (lr[7] or "").split(",") if x.isdigit()]
        is_perm = (lr[6] in ("", "all", None)) and (not wids or all(w in leg_all_day_wids for w in wids))
        leg_trs_by_cell[(int(pt0[0] * 1000), int(pt0[1] * 1000))].append(
            (lr, is_perm, n0, n1, r0, r1, e0, e1, pt0, pt1, b0, b1)
        )

    del_osm_tr_ids = []
    ins_perm_trs = []
    seen_ins = set()
    for row, n0, n1, r0, r1, e0, e1, pt0, pt1, b0, b1 in osm_tr_entries:
        ocar, osc = int(row[3]), int(row[5])
        cx, cy = int(pt0[0] * 1000), int(pt0[1] * 1000)
        matched_perm = []
        matched_timed = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for (lr, is_perm, ln0, ln1, lr0, lr1, le0, le1, lpt0, lpt1, lb0, lb1) in leg_trs_by_cell.get((cx + dx, cy + dy), ()):
                    # Match ramp/elevation parity so a surface road never confuses with an adjacent expressway off-ramp!
                    if lr0 != r0 or le0 != e0 or le1 != e1:
                        continue
                    lcar, lsc = int(lr[3]), int(lr[5])
                    if not ((ocar == 1 and lcar == 1) or (ocar == 0 and lcar == 0 and osc == 1 and lsc == 1)):
                        continue
                    d0 = _hav(pt0[0], pt0[1], lpt0[0], lpt0[1])
                    d1 = _hav(pt1[0], pt1[1], lpt1[0], lpt1[1])
                    if d0 > 45.0 or d1 > 45.0:
                        continue
                    if angle_diff_deg(b0, lb0) > 30.0 or angle_diff_deg(b1, lb1) > 30.0:
                        continue
                    if is_perm:
                        matched_perm.append((d0 + d1, lr))
                    else:
                        matched_timed.append((d0 + d1, lr))
        if matched_perm and not matched_timed:
            matched_perm.sort(key=lambda x: x[0])
            lr = matched_perm[0][1]
            del_osm_tr_ids.append((row[0],))
            eff_car = int(lr[3])
            eff_bb = 1 if eff_car else int(lr[4])
            eff_sc = int(lr[5])
            tkey = (row[2], eff_car, eff_bb, eff_sc)
            if row[2] not in mig_perm_paths and tkey not in seen_ins:
                seen_ins.add(tkey)
                ins_perm_trs.append(("no_path", row[2], eff_car, eff_bb, eff_sc, "all", "26", "migrated"))

    # --- Part 2: Fix unpaired OSM oneway under-viaduct `迴轉道` cutouts matching Legacy `oneway='both'` ---
    osm_uturn_grid = collections.defaultdict(list)
    osm_oneway_uturns = []
    for lid, name, rclass, rform, ow, fn, tn, length_m, blob in ocon.execute(
        "SELECT link_id, name, road_class, road_form, oneway, from_node, to_node, length_m, geom "
        "FROM road_links WHERE is_elevated=0 AND length_m <= 100 AND name LIKE '%迴轉%'"
    ):
        pts = _parse_ls_wgs(blob)
        if len(pts) < 2:
            continue
        mid = ((pts[0][0] + pts[-1][0]) / 2.0, (pts[0][1] + pts[-1][1]) / 2.0)
        b = _brg(pts[0], pts[-1])
        rec = (lid, name or "", rclass, rform, ow, fn, tn, float(length_m), mid, b, pts)
        osm_uturn_grid[(int(mid[0] * 1000), int(mid[1] * 1000))].append(rec)
        if ow != "both" and rform != "interchange_ramp":
            osm_oneway_uturns.append(rec)

    uturn_oneway_fixes = []
    uturn_rev_trs = []
    for o in osm_oneway_uturns:
        lid, name, rclass, rform, ow, fn, tn, olen, omid, obrg, opts = o
        cx, cy = int(omid[0] * 1000), int(omid[1] * 1000)
        rev_b = (obrg + 180.0) % 360.0
        has_pair = False
        for dx in (-2, -1, 0, 1, 2):
            for dy in (-2, -1, 0, 1, 2):
                for o2 in osm_uturn_grid.get((cx + dx, cy + dy), ()):
                    if o2[0] == lid:
                        continue
                    if _hav(omid[0], omid[1], o2[8][0], o2[8][1]) <= 120.0:
                        if angle_diff_deg(rev_b, o2[9]) <= 35.0 or o2[4] == "both":
                            has_pair = True
                            break
                if has_pair:
                    break
        if has_pair:
            continue
        best_leg = None
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for l in leg_bidir_uturns.get((cx + dx, cy + dy), ()):
                    dm = _hav(omid[0], omid[1], l[3][0], l[3][1])
                    if dm > 5.0:
                        continue
                    ad = min(angle_diff_deg(obrg, l[4]), angle_diff_deg(rev_b, l[4]))
                    if ad > 20.0 or abs(olen - l[2]) > 15.0:
                        continue
                    if best_leg is None or dm < best_leg[0]:
                        best_leg = (dm, l)
        if best_leg:
            leg_lid = best_leg[1][0]
            uturn_oneway_fixes.append(("both", lid))
            # Mirror any existing scooter-only TR on the forward direction (e.g. +1299549,+279379) onto the newly opened
            # reverse approach if Legacy ALSO bans scooters entering `leg_lid` from both directions!
            leg_sc_bans = lcon.execute(
                "SELECT COUNT(*) FROM turn_restrictions WHERE applies_car=0 AND applies_bigbike=0 AND applies_scooter=1 "
                "AND (link_path LIKE ? OR link_path LIKE ?)",
                (f"%,+{leg_lid}", f"%,-{leg_lid}"),
            ).fetchone()[0]
            if leg_sc_bans >= 2:
                # Find incoming links into `tn` (the newly opened reverse entry node)
                for inc_lid, inc_ow, inc_fn, inc_tn in ocon.execute(
                    "SELECT link_id, oneway, from_node, to_node FROM road_links WHERE is_elevated=0 AND link_id != ? AND (to_node=? OR (from_node=? AND oneway='both'))",
                    (lid, tn, tn),
                ):
                    if inc_tn == tn and inc_ow != "backward":
                        rev_lp = f"+{inc_lid},-{lid}"
                    elif inc_fn == tn and inc_ow == "both":
                        rev_lp = f"-{inc_lid},-{lid}"
                    else:
                        continue
                    exists = ocon.execute(
                        "SELECT 1 FROM turn_restrictions WHERE link_path=? AND applies_scooter=1",
                        (rev_lp,),
                    ).fetchone()
                    if not exists:
                        uturn_rev_trs.append(("no_path", rev_lp, 0, 0, 1, "all", "26", "migrated"))

    if del_osm_tr_ids:
        ocon.executemany("DELETE FROM turn_restrictions WHERE restriction_id = ?", del_osm_tr_ids)
    if ins_perm_trs:
        ocon.executemany(
            "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) VALUES (?,?,?,?,?,?,?,?)",
            ins_perm_trs,
        )
    if uturn_oneway_fixes:
        ocon.executemany("UPDATE road_links SET oneway = ? WHERE link_id = ?", uturn_oneway_fixes)
    if uturn_rev_trs:
        ocon.executemany(
            "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) VALUES (?,?,?,?,?,?,?,?)",
            uturn_rev_trs,
        )
    ocon.commit()
    ocon.close()
    lcon.close()

    res = {
        "stale_osm_timed_trs_deleted": len(del_osm_tr_ids),
        "legacy_24_7_trs_restored": len(ins_perm_trs),
        "uturn_cutouts_opened_bidir": [x[1] for x in uturn_oneway_fixes],
        "uturn_reverse_scooter_trs_added": [x[1] for x in uturn_rev_trs],
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[FixTRShadowUTurn] Done in {res['elapsed_sec']}s: {res}", flush=True)
    return res


def harden_safety_audit_v23_in_gpkg(gpkg_path: str, legacy_path: str) -> dict:
    """
    Comprehensive island-wide safety hardening pass (`v23`):
      1. Detach mid-freeway / elevated-expressway ghost intersections (`n_fwy_main >= 2`) and seal maintenance gates.
      2. Repair expressway/freeway mainline speed outliers (< 50 km/h) from connected mainline neighbors / Reference.
      3. Enforce allow_car=0, allow_bigbike=0 on motorcycle-only roads (named 機車專用道/機車迴轉道 & Reference scooter-only bridges/underpasses/tunnels/alleys).
      4. Enforce allow_scooter=0 on car-only expressways, ramps, underpasses, service areas, and parallel-guarded fast lanes/bridges.
      5. Fix true single-carriageway one-way / opposite one-way errors vs Reference with 45m double-twin + no-dead-end graph invariant.
      6. Node-anchored recovery of missing Reference timed TRs & main-island left/right TRs (`45..135 deg`), plus fix Guanyin Tunnel section camera binding.
    """
    t0 = time.time()
    print(f"[SafetyV23] Running island-wide safety hardening on {gpkg_path}...", flush=True)
    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(legacy_path)

    def _parse_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob:
            return []
        off = 8 + {0: 0, 1: 32, 2: 48, 3: 48, 4: 64}.get((blob[3] >> 1) & 7, 0) if blob[:2] == b"GP" else 0
        bo = "<" if blob[off] == 1 else ">"
        gtype = struct.unpack(bo + "I", blob[off + 1 : off + 5])[0]
        bt = gtype & 0xFF
        has_z = bool((gtype & 0x80000000) or (1000 <= (gtype & 0xFFFF) < 2000) or (3000 <= (gtype & 0xFFFF) < 4000))
        has_m = bool((gtype & 0x40000000) or (2000 <= (gtype & 0xFFFF) < 4000))
        stride = 16 + (8 if has_z else 0) + (8 if has_m else 0)
        pos = off + 5
        if bt == 5:
            pos += 4
            bo = "<" if blob[pos] == 1 else ">"
            pos += 5
        n = struct.unpack(bo + "I", blob[pos : pos + 4])[0]
        pos += 4
        pts = []
        for _ in range(n):
            x, y = struct.unpack(bo + "dd", blob[pos : pos + 16])
            pts.append((y, x))
            pos += stride
        return pts

    def _hav(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
        r = 6371000.0
        p1, p2 = math.radians(lat1), math.radians(lat2)
        dp, dl = math.radians(lat2 - lat1), math.radians(lon2 - lon1)
        a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
        return 2.0 * r * math.asin(math.sqrt(min(1.0, a)))

    def _brg(p1: tuple[float, float], p2: tuple[float, float]) -> float:
        lat1, lon1 = math.radians(p1[0]), math.radians(p1[1])
        lat2, lon2 = math.radians(p2[0]), math.radians(p2[1])
        dl = lon2 - lon1
        x = math.sin(dl) * math.cos(lat2)
        y = math.cos(lat1) * math.sin(lat2) - math.sin(lat1) * math.cos(lat2) * math.cos(dl)
        return (math.degrees(math.atan2(x, y)) + 360.0) % 360.0

    def _signed_turn(b_in: float, b_out: float) -> float:
        return (b_out - b_in + 540.0) % 360.0 - 180.0

    # Load all OSM links & nodes
    osm_links: dict[int, list] = {}
    node_inc: dict[int, list[int]] = collections.defaultdict(list)
    osm_grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
    osm_node_grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
    node_coords: dict[int, tuple[float, float]] = {}

    for row in ocon.execute(
        "SELECT link_id, name, route_ref, road_class, road_form, oneway, from_node, to_node, "
        "is_elevated, is_tunnel, is_ramp, allow_car, allow_bigbike, allow_scooter, "
        "speed_fwd_kmh, speed_bwd_kmh, length_m, geom FROM road_links"
    ):
        lid, name, ref, rcls, rform, ow, fn, tn, elev, tun, ramp, ac, ab, asc, sf, sb, length, blob = row
        pts = _parse_ls(blob)
        if len(pts) < 2:
            continue
        mid = pts[len(pts) // 2]
        b_full = _brg(pts[0], pts[-1])
        b_start = _brg(pts[0], pts[1])
        b_end = _brg(pts[-2], pts[-1])
        # Mutable list for in-memory tracking across passes:
        # [0:lid, 1:name, 2:ref, 3:rcls, 4:rform, 5:ow, 6:fn, 7:tn, 8:elev, 9:tun, 10:ramp,
        #  11:ac, 12:ab, 13:asc, 14:sf, 15:sb, 16:len, 17:p0, 18:p1, 19:mid, 20:b_full, 21:b_start, 22:b_end]
        osm_links[lid] = [
            lid, name or "", ref or "", rcls, rform, ow, fn, tn,
            int(elev), int(tun), int(ramp), int(ac), int(ab), int(asc),
            int(sf), int(sb), float(length), pts[0], pts[-1], mid, b_full, b_start, b_end,
        ]
        node_inc[fn].append(lid)
        node_inc[tn].append(lid)
        if fn not in node_coords:
            node_coords[fn] = pts[0]
            osm_node_grid[(int(pts[0][0] * 1000), int(pts[0][1] * 1000))].append(fn)
        if tn not in node_coords:
            node_coords[tn] = pts[-1]
            osm_node_grid[(int(pts[-1][0] * 1000), int(pts[-1][1] * 1000))].append(tn)
        osm_grid[(int(mid[0] * 500), int(mid[1] * 500))].append(lid)

    max_node_id = ocon.execute("SELECT COALESCE(MAX(node_id), 0) FROM road_nodes").fetchone()[0]
    node_blob_map = {}
    new_nodes_rows = []
    link_node_updates = []  # (fn, tn, lid)
    access_updates: dict[int, tuple[int, int, int]] = {}  # lid -> (ac, ab, asc)
    speed_updates: dict[int, tuple[int, int]] = {}        # lid -> (sf, sb)
    oneway_updates: dict[int, str] = {}                   # lid -> ow

    # --- PASS 1: Seal mid-freeway / elevated-expressway ghost intersections & maintenance gates ---
    ghost_nodes_detached = 0
    maint_gates_closed = 0
    for nid, lids in list(node_inc.items()):
        if len(lids) < 3:
            continue
        fwy_main = [
            l for l in lids
            if osm_links[l][3] in ("freeway", "expressway")
            and osm_links[l][10] == 0
            and (osm_links[l][8] == 1 or osm_links[l][9] == 1 or osm_links[l][3] == "freeway")
        ]
        if len(fwy_main) < 2:
            continue
        surf_low = [
            l for l in lids
            if osm_links[l][3] in ("minor_road", "local", "lane", "alley")
            and osm_links[l][10] == 0 and osm_links[l][8] == 0 and osm_links[l][9] == 0
        ]
        if not surf_low:
            continue
        # Fetch node geometry & TWD97 coords from road_nodes for creating detached surface node
        if nid not in node_blob_map:
            r = ocon.execute("SELECT x_twd97, y_twd97, geom FROM road_nodes WHERE node_id = ?", (nid,)).fetchone()
            node_blob_map[nid] = r
        nr = node_blob_map[nid]
        if not nr:
            continue
        max_node_id += 1
        fresh_nid = max_node_id
        new_nodes_rows.append((fresh_nid, nr[0], nr[1], nr[2]))
        ghost_nodes_detached += 1
        for sl in surf_low:
            o = osm_links[sl]
            if o[6] == nid:
                o[6] = fresh_nid
            if o[7] == nid:
                o[7] = fresh_nid
            link_node_updates.append((o[6], o[7], sl))
            # If it was a freeway maintenance spur (restricted_lane touching a freeway), also close public access
            if o[4] == "restricted_lane" and any(osm_links[fm][3] == "freeway" for fm in fwy_main):
                o[11], o[12], o[13] = 0, 0, 0
                access_updates[sl] = (0, 0, 0)
                maint_gates_closed += 1

    # --- PASS 2: Repair expressway/freeway mainline speed outliers (< 50 km/h) ---
    for lid, o in osm_links.items():
        if o[3] not in ("freeway", "expressway") or o[10] != 0:
            continue
        if o[14] >= 50 and (o[5] != "both" or o[15] >= 50):
            continue
        # Gather connected neighbor speeds of same road_class (non-ramp) within 3 hops
        visited = {lid}
        q = collections.deque([(lid, 0)])
        nbr_spds = []
        while q:
            cur, depth = q.popleft()
            if depth >= 4:
                continue
            co = osm_links[cur]
            for end_n in (co[6], co[7]):
                for nl in node_inc.get(end_n, ()):
                    if nl in visited:
                        continue
                    visited.add(nl)
                    no = osm_links[nl]
                    if no[3] == o[3] and no[10] == 0:
                        if no[14] >= 50:
                            nbr_spds.append(no[14])
                        q.append((nl, depth + 1))
        if nbr_spds:
            nbr_spds.sort()
            fixed_spd = nbr_spds[len(nbr_spds) // 2]
        else:
            fixed_spd = 90 if o[3] == "freeway" else (50 if o[9] == 1 else 60)
        fixed_spd = max(50 if o[9] == 1 else 60, fixed_spd)
        new_sf = fixed_spd if o[14] < 50 else o[14]
        new_sb = fixed_spd if (o[5] == "both" and o[15] < 50) else (new_sf if o[15] < 50 else o[15])
        if new_sf != o[14] or new_sb != o[15]:
            o[14], o[15] = new_sf, new_sb
            speed_updates[lid] = (new_sf, new_sb)

    # --- PASS 3a: Name-based motorcycle-only car ban ---
    car_banned_named = 0
    for lid, o in osm_links.items():
        nm = o[1]
        if o[11] == 1 and nm and "汽車" not in nm and any(k in nm for k in ("機車專用道", "機車引道", "機車迴轉道", "機車道", "機慢車道")):
            o[11], o[12] = 0, 0
            access_updates[lid] = (0, 0, o[13])
            car_banned_named += 1

    # Load Reference links for Passes 3b, 4, 5
    leg_links: dict[int, tuple] = {}
    leg_grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
    for row in lcon.execute(
        "SELECT link_id, name, road_class, road_form, oneway, is_elevated, is_tunnel, is_ramp, "
        "allow_car, allow_bigbike, allow_scooter, length_m, geom FROM road_links WHERE length_m >= 12"
    ):
        llid, lname, lrcls, lrform, low, lelev, ltun, lramp, lac, lab, lasc, llen, lblob = row
        lpts = _parse_ls(lblob)
        if len(lpts) < 2:
            continue
        lmid = lpts[len(lpts) // 2]
        lb = _brg(lpts[0], lpts[-1])
        leg_links[llid] = (
            llid, lname or "", lrcls, lrform, low, int(lelev), int(ltun), int(lramp),
            int(lac), int(lab), int(lasc), float(llen), lpts[0], lpts[-1], lmid, lb,
        )
        leg_grid[(int(lmid[0] * 500), int(lmid[1] * 500))].append(llid)

    def _has_leg_opp_twin(l: tuple, max_dist: float = 45.0) -> bool:
        llid, _, _, _, low, lelev, ltun, _, _, _, _, _, _, _, lmid, lb = l
        if low == "both":
            return True
        eff_b = lb if low == "forward" else (lb + 180.0) % 360.0
        opp_b = (eff_b + 180.0) % 360.0
        cx, cy = int(lmid[0] * 500), int(lmid[1] * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for oid in leg_grid.get((cx + dx, cy + dy), ()):
                    if oid == llid:
                        continue
                    o = leg_links[oid]
                    if o[5] != lelev or o[6] != ltun:
                        continue
                    if _hav(lmid[0], lmid[1], o[14][0], o[14][1]) > max_dist:
                        continue
                    if o[4] == "both":
                        return True
                    ob = o[15] if o[4] == "forward" else (o[15] + 180.0) % 360.0
                    if angle_diff_deg(opp_b, ob) <= 28.0:
                        return True
        return False

    def _has_osm_opp_twin(o: list, target_ow: str, max_dist: float = 45.0) -> bool:
        olid, _, _, _, _, _, _, _, oelev, otun, _, _, _, _, _, _, _, _, _, omid, ob, _, _ = o
        eff_b = ob if target_ow == "forward" else (ob + 180.0) % 360.0
        opp_b = (eff_b + 180.0) % 360.0
        cx, cy = int(omid[0] * 500), int(omid[1] * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for oid2 in osm_grid.get((cx + dx, cy + dy), ()):
                    if oid2 == olid:
                        continue
                    o2 = osm_links[oid2]
                    if o2[8] != oelev or o2[9] != otun or o2[11] == 0:
                        continue
                    dm = _hav(omid[0], omid[1], o2[19][0], o2[19][1])
                    if dm < 3.0 or dm > max_dist:
                        continue
                    if o2[5] == "both":
                        if min(angle_diff_deg(eff_b, o2[20]), angle_diff_deg(opp_b, o2[20])) <= 28.0:
                            return True
                    else:
                        ob2 = o2[20] if o2[5] == "forward" else (o2[20] + 180.0) % 360.0
                        if angle_diff_deg(opp_b, ob2) <= 28.0:
                            return True
        return False

    def _has_osm_parallel_scooter_lane(o: list, max_dist: float = 28.0) -> bool:
        olid, _, _, _, _, _, _, _, oelev, otun, _, _, _, _, _, _, _, _, _, omid, ob, _, _ = o
        cx, cy = int(omid[0] * 500), int(omid[1] * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for oid2 in osm_grid.get((cx + dx, cy + dy), ()):
                    if oid2 == olid:
                        continue
                    o2 = osm_links[oid2]
                    if o2[8] != oelev or o2[9] != otun or o2[13] == 0:
                        continue
                    dm = _hav(omid[0], omid[1], o2[19][0], o2[19][1])
                    if dm < 3.5 or dm > max_dist:
                        continue
                    if min(angle_diff_deg(ob, o2[20]), angle_diff_deg((ob + 180.0) % 360.0, o2[20])) <= 20.0:
                        return True
        return False

    # Precompute directed node in/out degrees for car-drivable graph (for no-dead-end invariant!)
    def _node_car_deg(nid: int, override_lid: int = -1, override_ow: str = "") -> tuple[int, int]:
        indeg, outdeg = 0, 0
        for ll in node_inc.get(nid, ()):
            lo = osm_links[ll]
            if lo[11] == 0:
                continue
            ow = override_ow if ll == override_lid else lo[5]
            if ow == "closed":
                continue
            if lo[6] == nid:
                if ow in ("both", "forward"):
                    outdeg += 1
                if ow in ("both", "backward"):
                    indeg += 1
            if lo[7] == nid:
                if ow in ("both", "forward"):
                    indeg += 1
                if ow in ("both", "backward"):
                    outdeg += 1
        return indeg, outdeg

    car_banned_ref = 0
    scooter_banned_ref = 0
    oneway_flipped_opp = 0
    oneway_restricted_from_both = 0

    for llid, l in leg_links.items():
        _, lname, lrcls, lrform, low, lelev, ltun, lramp, lac, lab, lasc, llen, _, _, lmid, lb = l
        cx, cy = int(lmid[0] * 500), int(lmid[1] * 500)
        best = None
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((cx + dx, cy + dy), ()):
                    o = osm_links[olid]
                    if o[8] != lelev or o[9] != ltun:
                        continue
                    dm = _hav(lmid[0], lmid[1], o[19][0], o[19][1])
                    if dm > 5.0:
                        continue
                    a_same = angle_diff_deg(lb, o[20])
                    a_opp = angle_diff_deg((lb + 180.0) % 360.0, o[20])
                    amin = min(a_same, a_opp)
                    if amin > 15.0:
                        continue
                    sc = dm + amin * 0.3
                    if best is None or sc < best[0]:
                        best = (sc, dm, a_same <= a_opp, o)
        if not best:
            continue
        _, dm, same_dir, o = best
        olid = o[0]

        # Pass 3b: Car banned on Reference scooter-only bridges/underpasses/tunnels/alleys
        if lac == 0 and lasc == 1 and o[11] == 1 and o[3] in ("lane", "alley", "track", "local", "minor_road"):
            is_spec_scooter = lrform in ("bridge", "underpass", "tunnel", "overpass", "interchange_ramp", "freeway_ramp", "restricted_lane")
            is_narrow_alley = (lrcls in ("alley", "lane") and o[3] in ("alley", "lane", "track"))
            if is_spec_scooter or is_narrow_alley:
                o[11], o[12] = 0, 0
                access_updates[olid] = (0, 0, o[13])
                car_banned_ref += 1

        # Pass 4: Scooter banned on car-only roads (hard or parallel-guarded)
        if lac == 1 and lasc == 0 and o[13] == 1:
            is_hard = (lrcls in ("freeway", "expressway") or lrform in ("expressway_viaduct", "freeway_ramp", "interchange_ramp", "underpass", "service_area"))
            is_par = (
                lrform in ("fast_lane", "bridge", "overpass", "restricted_lane")
                and o[4] != "slow_lane"
                and dm <= 3.5
                and _has_osm_parallel_scooter_lane(o)
            )
            if is_hard or is_par:
                o[13] = 0
                access_updates[olid] = (o[11], o[12], 0)
                scooter_banned_ref += 1

        # Pass 5: True One-Way / Opposite One-Way (with 45m double-twin + no-dead-end graph invariant!)
        if low in ("forward", "backward") and o[3] not in ("freeway", "expressway") and dm <= 4.5 and llen >= 20.0 and o[16] >= 20.0:
            a_min = min(angle_diff_deg(lb, o[20]), angle_diff_deg((lb + 180.0) % 360.0, o[20]))
            if a_min <= 12.0:
                want_ow = low if same_dir else ("backward" if low == "forward" else "forward")
                if o[5] != want_ow and not _has_leg_opp_twin(l, 45.0) and not _has_osm_opp_twin(o, want_ow, 45.0):
                    # Verify no-dead-end invariant on both endpoints BEFORE changing oneway!
                    u, v = o[6], o[7]
                    u_in0, u_out0 = _node_car_deg(u)
                    v_in0, v_out0 = _node_car_deg(v)
                    u_in1, u_out1 = _node_car_deg(u, olid, want_ow)
                    v_in1, v_out1 = _node_car_deg(v, olid, want_ow)
                    ok_u = (u_in0 == 0 or u_in1 > 0) and (u_out0 == 0 or u_out1 > 0)
                    ok_v = (v_in0 == 0 or v_in1 > 0) and (v_out0 == 0 or v_out1 > 0)
                    if ok_u and ok_v:
                        was_both = (o[5] == "both")
                        o[5] = want_ow
                        oneway_updates[olid] = want_ow
                        if was_both:
                            oneway_restricted_from_both += 1
                        else:
                            oneway_flipped_opp += 1

    # --- PASS 6: Node-Anchored Recovery of Missing Reference Timed & Left/Right TRs ---
    all_day_wids = {
        r[0] for r in ocon.execute(
            "SELECT window_id FROM time_windows WHERE date_from='01-01' AND date_to='12-31' AND time_from='00:00' AND time_to IN ('23:59','24:00')"
        )
    }
    leg_all_day_wids = {
        r[0] for r in lcon.execute(
            "SELECT window_id FROM time_windows WHERE date_from='01-01' AND date_to='12-31' AND time_from='00:00' AND time_to IN ('23:59','24:00')"
        )
    }

    osm_tr_grid: dict[tuple[int, int], list[tuple]] = collections.defaultdict(list)
    existing_tr_paths = set()
    existing_mig_timed_paths = set()
    osm_perm_by_path: dict[str, list[int]] = collections.defaultdict(list)
    for rid, lp, ac, ab, asc, days, tw, src in ocon.execute(
        "SELECT restriction_id, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source FROM turn_restrictions"
    ):
        existing_tr_paths.add((lp, int(ac), int(ab), int(asc), days or "", tw or ""))
        wids = [int(x) for x in (tw or "").split(",") if x.isdigit()]
        is_t = bool(wids and not all(w in all_day_wids for w in wids)) or (days not in ("", "all", None))
        if src == "migrated" and is_t:
            existing_mig_timed_paths.add(lp)
        if src == "osm" and not is_t:
            osm_perm_by_path[lp].append(rid)
        toks = [t.strip() for t in lp.split(",") if t.strip()]
        if len(toks) < 2:
            continue
        l0, f0 = int(toks[0].lstrip("+-")), not toks[0].startswith("-")
        l1, f1 = int(toks[-1].lstrip("+-")), not toks[-1].startswith("-")
        if l0 not in osm_links or l1 not in osm_links:
            continue
        o0, o1 = osm_links[l0], osm_links[l1]
        pt0 = o0[18] if f0 else o0[17]
        pt1 = o1[17] if f1 else o1[18]
        b0 = o0[22] if f0 else (o0[21] + 180.0) % 360.0
        b1 = o1[21] if f1 else (o1[22] + 180.0) % 360.0
        osm_tr_grid[(int(pt0[0] * 1000), int(pt0[1] * 1000))].append((int(ac), int(asc), pt0, pt1, b0, b1))

    # Load ALL legacy links referenced by TRs (including < 12m junction connectors!)
    leg_tr_rows = lcon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids "
        "FROM turn_restrictions WHERE applies_car = 1"
    ).fetchall()
    need_leg_tr = {int(tk.strip().lstrip("+-")) for r in leg_tr_rows for tk in r[2].split(",") if tk.strip().lstrip("+-").isdigit()}
    leg_tr_geom = {}
    for lid, name, rcls, rform, ow, elev, tun, blob in lcon.execute(
        "SELECT link_id, name, road_class, road_form, oneway, is_elevated, is_tunnel, geom FROM road_links"
    ):
        if lid in need_leg_tr:
            pts = _parse_ls(blob)
            if len(pts) >= 2:
                leg_tr_geom[lid] = (name or "", rcls, rform, ow, int(elev), int(tun), pts)

    # Ensure time_windows in OSM has every legacy window_id used by recovered timed TRs
    existing_tw_ids = {r[0] for r in ocon.execute("SELECT window_id FROM time_windows")}
    leg_tw_rows = {r[0]: r for r in lcon.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows")}
    new_tw_rows = []
    recovered_trs = []
    unshadow_osm_perm_ids = []
    rec_timed = 0
    rec_perm = 0

    for rid, rtype, lp, ac, ab, asc, days, tw in leg_tr_rows:
        toks = [t.strip() for t in lp.split(",") if t.strip()]
        if len(toks) < 2 or len(toks) > 8:
            continue
        bad = False
        for tk in toks:
            s = tk.lstrip("+-")
            if not s.isdigit() or int(s) not in leg_tr_geom:
                bad = True
                break
            ow = leg_tr_geom[int(s)][3]
            if (ow == "forward" and tk.startswith("-")) or (ow == "backward" and not tk.startswith("-")) or ow == "closed":
                bad = True
                break
        if bad:
            continue
        l0, f0 = int(toks[0].lstrip("+-")), not toks[0].startswith("-")
        l1, f1 = int(toks[-1].lstrip("+-")), not toks[-1].startswith("-")
        if l0 == l1:
            continue
        n0, c0, fm0, _, e0, t0_l, p0 = leg_tr_geom[l0]
        n1, c1, fm1, _, e1, t1_l, p1 = leg_tr_geom[l1]
        if c0 in ("freeway", "expressway") or c1 in ("freeway", "expressway"):
            continue
        pt0 = p0[-1] if f0 else p0[0]
        if pt0[1] < 120.0:
            continue  # Main island focus
        pt1 = p1[0] if f1 else p1[-1]
        b0 = _brg(p0[-2], p0[-1]) if f0 else _brg(p0[1], p0[0])
        b1 = _brg(p1[0], p1[1]) if f1 else _brg(p1[-1], p1[-2])
        leg_td = _signed_turn(b0, b1)
        wids = [int(x) for x in (tw or "").split(",") if x.isdigit()]
        is_timed = bool(wids and not all(w in leg_all_day_wids for w in wids)) or (days not in ("", "all", None))
        if is_timed:
            if abs(leg_td) < 35.0:
                continue
        else:
            if c0 not in ("arterial", "major_road", "collector", "minor_road") or not (45.0 <= abs(leg_td) <= 135.0):
                continue

        # Already covered in OSM?
        cx, cy = int(pt0[0] * 1000), int(pt0[1] * 1000)
        covered = False
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for (oac, oasc, opt0, opt1, ob0, ob1) in osm_tr_grid.get((cx + dx, cy + dy), ()):
                    if oac != 1:
                        continue
                    if _hav(pt0[0], pt0[1], opt0[0], opt0[1]) <= 48.0 and _hav(pt1[0], pt1[1], opt1[0], opt1[1]) <= 48.0:
                        if angle_diff_deg(b0, ob0) <= 35.0 and angle_diff_deg(b1, ob1) <= 35.0:
                            covered = True
                            break
                if covered:
                    break
        if covered:
            continue

        # Node-anchored search: find OSM node within 28m of pt0 where aligned legal incoming o0 meets aligned legal outgoing o1!
        best_pair = None
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for nid in osm_node_grid.get((cx + dx, cy + dy), ()):
                    npt = node_coords[nid]
                    dn = _hav(pt0[0], pt0[1], npt[0], npt[1])
                    if dn > 28.0:
                        continue
                    inc_cands = []
                    out_cands = []
                    for lid_n in node_inc.get(nid, ()):
                        ol = osm_links[lid_n]
                        if ol[3] == "freeway" or (ol[3] == "expressway" and ol[8] == 1) or ol[4] == "roundabout" or ol[10] == 1:
                            continue
                        if ol[8] != e0 or ol[9] != t0_l or ol[11] == 0:
                            continue
                        # Incoming into nid?
                        if ol[7] == nid and ol[5] in ("both", "forward"):
                            ab0 = angle_diff_deg(b0, ol[22])
                            if ab0 <= 26.0:
                                inc_cands.append((ab0, lid_n, True, ol[22], ol))
                        elif ol[6] == nid and ol[5] in ("both", "backward"):
                            rb0 = (ol[21] + 180.0) % 360.0
                            ab0 = angle_diff_deg(b0, rb0)
                            if ab0 <= 26.0:
                                inc_cands.append((ab0, lid_n, False, rb0, ol))
                        # Outgoing from nid?
                        if ol[8] == e1 and ol[9] == t1_l:
                            if ol[6] == nid and ol[5] in ("both", "forward"):
                                ab1 = angle_diff_deg(b1, ol[21])
                                if ab1 <= 26.0:
                                    out_cands.append((ab1, lid_n, True, ol[21], ol))
                            elif ol[7] == nid and ol[5] in ("both", "backward"):
                                rb1 = (ol[22] + 180.0) % 360.0
                                ab1 = angle_diff_deg(b1, rb1)
                                if ab1 <= 26.0:
                                    out_cands.append((ab1, lid_n, False, rb1, ol))
                    for ab0, lid0, fwd0, ob0, ol0 in inc_cands:
                        for ab1, lid1, fwd1, ob1, ol1 in out_cands:
                            if lid0 == lid1:
                                continue
                            osm_td = _signed_turn(ob0, ob1)
                            if abs(osm_td) < 42.0 or abs(_signed_turn(leg_td, osm_td)) > 26.0:
                                continue
                            # Safety guard: fast_lane bans require parallel same-dir lane in OSM!
                            if fm0 == "fast_lane" and not _has_osm_parallel_scooter_lane(ol0):
                                continue
                            sc = dn + ab0 + ab1
                            if best_pair is None or sc < best_pair[0]:
                                best_pair = (sc, lid0, fwd0, lid1, fwd1, npt, ob0, ob1)

        if not best_pair:
            continue
        _, lid0, fwd0, lid1, fwd1, npt, ob0, ob1 = best_pair
        new_lp = f"{'+' if fwd0 else '-'}{lid0},{'+' if fwd1 else '-'}{lid1}"
        fixed_days = fix_migrated_weekday_shift(days)
        eff_car = int(ac)
        eff_bb = 1 if eff_car else int(ab)
        eff_sc = int(asc)
        tw_s = tw or ""
        if not is_timed and new_lp in existing_mig_timed_paths:
            continue
        tkey = (new_lp, eff_car, eff_bb, eff_sc, fixed_days, tw_s)
        if tkey in existing_tr_paths:
            continue
        for w in wids:
            if w not in existing_tw_ids and w in leg_tw_rows:
                existing_tw_ids.add(w)
                new_tw_rows.append(leg_tw_rows[w])
        existing_tr_paths.add(tkey)
        osm_tr_grid[(int(npt[0] * 1000), int(npt[1] * 1000))].append((eff_car, eff_sc, npt, npt, ob0, ob1))
        recovered_trs.append(("no_path", new_lp, eff_car, eff_bb, eff_sc, fixed_days, tw_s, "migrated"))
        if is_timed:
            rec_timed += 1
            for orid in osm_perm_by_path.get(new_lp, ()):
                unshadow_osm_perm_ids.append((orid,))
        else:
            rec_perm += 1

    # --- PASS 6b: Fix Guanyin Tunnel section_start camera#3911 binding (bound to surface 台9丁 instead of tunnel 台9線!) ---
    cam_rebound_tunnel = 0
    for cid, old_lid, rname, cblob in ocon.execute(
        "SELECT camera_id, link_id, road_name, geom FROM enforcement_cameras WHERE camera_type IN ('section_start','section_end') AND road_name LIKE '%觀音隧道%'"
    ):
        cur_o = osm_links.get(old_lid)
        if cur_o and cur_o[9] == 0 and cblob:
            off_c = 8 + {0: 0, 1: 32, 2: 48, 3: 48, 4: 64}.get((cblob[3] >> 1) & 7, 0) if cblob[:2] == b"GP" else 0
            bo_c = "<" if cblob[off_c] == 1 else ">"
            lon, lat = struct.unpack(bo_c + "dd", cblob[off_c + 5 : off_c + 21])
            # Find nearest is_tunnel=1 link within 350m
            best_t = None
            for lid_t, ot in osm_links.items():
                if ot[9] == 1 and ot[3] in ("arterial", "major_road", "expressway"):
                    d = min(_hav(lat, lon, ot[17][0], ot[17][1]), _hav(lat, lon, ot[18][0], ot[18][1]), _hav(lat, lon, ot[19][0], ot[19][1]))
                    if d <= 350.0 and (best_t is None or d < best_t[0]):
                        best_t = (d, lid_t)
            if best_t:
                ocon.execute("UPDATE enforcement_cameras SET link_id = ? WHERE camera_id = ?", (best_t[1], cid))
                cam_rebound_tunnel += 1

    # Commit all updates atomically
    if new_nodes_rows:
        ocon.executemany("INSERT INTO road_nodes (node_id, x_twd97, y_twd97, geom) VALUES (?,?,?,?)", new_nodes_rows)
    if link_node_updates:
        ocon.executemany("UPDATE road_links SET from_node = ?, to_node = ? WHERE link_id = ?", link_node_updates)
    if access_updates:
        ocon.executemany(
            "UPDATE road_links SET allow_car = ?, allow_bigbike = ?, allow_scooter = ? WHERE link_id = ?",
            [(ac, ab, asc, lid) for lid, (ac, ab, asc) in access_updates.items()],
        )
    if speed_updates:
        ocon.executemany(
            "UPDATE road_links SET speed_fwd_kmh = ?, speed_bwd_kmh = ? WHERE link_id = ?",
            [(sf, sb, lid) for lid, (sf, sb) in speed_updates.items()],
        )
    if oneway_updates:
        ocon.executemany(
            "UPDATE road_links SET oneway = ? WHERE link_id = ?",
            [(ow, lid) for lid, ow in oneway_updates.items()],
        )
    if new_tw_rows:
        ocon.executemany(
            "INSERT OR IGNORE INTO time_windows (window_id, date_from, date_to, time_from, time_to) VALUES (?,?,?,?,?)",
            new_tw_rows,
        )
    if unshadow_osm_perm_ids:
        ocon.executemany("DELETE FROM turn_restrictions WHERE restriction_id = ?", unshadow_osm_perm_ids)
    if recovered_trs:
        ocon.executemany(
            "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) VALUES (?,?,?,?,?,?,?,?)",
            recovered_trs,
        )
    ocon.commit()
    ocon.close()
    lcon.close()

    res = {
        "ghost_freeway_nodes_detached": ghost_nodes_detached,
        "freeway_maint_gates_closed": maint_gates_closed,
        "expressway_speed_outliers_fixed": len(speed_updates),
        "car_banned_named_scooter_roads": car_banned_named,
        "car_banned_ref_scooter_only": car_banned_ref,
        "scooter_banned_ref_car_only": scooter_banned_ref,
        "oneway_flipped_opposite": oneway_flipped_opp,
        "oneway_restricted_from_both": oneway_restricted_from_both,
        "missing_trs_recovered_perm": rec_perm,
        "missing_trs_recovered_timed": rec_timed,
        "osm_perm_trs_unshadowed": len(unshadow_osm_perm_ids),
        "tunnel_section_cams_rebound": cam_rebound_tunnel,
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[SafetyV23] Done in {res['elapsed_sec']}s: {res}", flush=True)
    return res


def harden_hook_speed_prohibitions_v25_in_gpkg(gpkg_path: str, legacy_path: str) -> dict:
    """Island-wide non-overfitting v25 data fix pass against Reference ground truth:
    1. Rebuild scooter_two_stage_turns un-flipping the inverted bit31 on all 7,217 two-way links
       (+ parallel scooter-legal slow-lane/crosswalk-stub alignment & stripping allow_scooter=0).
    2. Recover genuine routable Reference turn restrictions (perm + timed) using multi-candidate
       endpoint matching with strict angle, layer, and straight-ahead protection.
    3. Fix systemic speed limit outliers vs Reference (normal roads <=15 km/h, under-speed freeway/
       expressway mainlines, and same-name arterial/major/minor/collector severe under-speed drops).
    4. Restrict verified single-carriageway missing oneway streets with strict no-twin & degree safety.
    """
    t0 = time.time()
    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(legacy_path)
    ocon.execute("PRAGMA journal_mode=WAL;")
    ocon.execute("PRAGMA synchronous=NORMAL;")

    def _dec_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob or len(blob) < 10:
            return []
        off = 0
        if blob[:2] == b"GP":
            off = 8 + {0: 0, 1: 32, 2: 48, 3: 48, 4: 64}.get((blob[3] >> 1) & 0x7, 0)
        bo = "<" if blob[off] == 1 else ">"
        gtype, n = struct.unpack_from(bo + "II", blob, off + 1)
        if (gtype & 0xFF) != 2 or n < 2:
            return []
        pts = []
        pos = off + 9
        for _ in range(n):
            pts.append(struct.unpack_from(bo + "dd", blob, pos))
            pos += 16
        return pts

    def _hav(p0: tuple[float, float], p1: tuple[float, float]) -> float:
        dx = (p1[0] - p0[0]) * math.cos(math.radians((p0[1] + p1[1]) * 0.5)) * 111320.0
        dy = (p1[1] - p0[1]) * 110540.0
        return math.hypot(dx, dy)

    def _brg_wgs(p0: tuple[float, float], p1: tuple[float, float]) -> float:
        dx = (p1[0] - p0[0]) * math.cos(math.radians((p0[1] + p1[1]) * 0.5)) * 111320.0
        dy = (p1[1] - p0[1]) * 110540.0
        if dx * dx + dy * dy < 1e-4:
            return -1.0
        return (math.degrees(math.atan2(dx, dy)) + 360.0) % 360.0

    def _signed_turn(b1: float, b2: float) -> float:
        return (b2 - b1 + 540.0) % 360.0 - 180.0

    # Load all OSM links & adjacency & endpoint/midpoint spatial grids
    osm_links: dict[int, list] = {}
    osm_adj: dict[int, list[tuple[int, bool, int]]] = collections.defaultdict(list)
    osm_ep_grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
    osm_mid_grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
    for r in ocon.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, length_m, "
        "speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter, "
        "is_elevated, is_tunnel, is_ramp, geom FROM road_links"
    ):
        pts = _dec_ls(r[16])
        if len(pts) < 2:
            continue
        b_start = _brg_wgs(pts[0], pts[1])
        b_end = _brg_wgs(pts[-2], pts[-1])
        b_chord = _brg_wgs(pts[0], pts[-1])
        mid = pts[len(pts) // 2]
        nn = norm_road_name(r[3] or "")
        # [0:lid, 1:u, 2:v, 3:name, 4:nn, 5:rc, 6:rf, 7:ow, 8:len, 9:sf, 10:sb, 11:car, 12:bb, 13:sc, 14:elev, 15:tun, 16:ramp, 17:p0, 18:p1, 19:mid, 20:bs, 21:be, 22:bc]
        rec = [r[0], r[1], r[2], r[3] or "", nn, r[4], r[5], r[6], r[7], r[8], r[9], r[10], r[11], r[12], r[13], r[14], r[15], pts[0], pts[-1], mid, b_start, b_end, b_chord]
        osm_links[r[0]] = rec
        if r[6] in ("both", "forward"):
            osm_adj[r[1]].append((r[0], True, r[2]))
        if r[6] in ("both", "backward"):
            osm_adj[r[2]].append((r[0], False, r[1]))
        for ep in (pts[0], pts[-1]):
            osm_ep_grid[(int(ep[0] * 1000), int(ep[1] * 1000))].append(r[0])
        osm_mid_grid[(int(mid[0] * 1000), int(mid[1] * 1000))].append(r[0])

    # Load all Reference links & midpoint spatial grid
    ref_links: dict[int, tuple] = {}
    ref_mid_grid: dict[tuple[int, int], list[tuple]] = collections.defaultdict(list)
    for r in lcon.execute(
        "SELECT link_id, name, road_class, road_form, oneway, length_m, speed_fwd_kmh, speed_bwd_kmh, "
        "is_elevated, is_tunnel, is_ramp, geom FROM road_links"
    ):
        pts = _dec_ls(r[11])
        if len(pts) < 2:
            continue
        b_start = _brg_wgs(pts[0], pts[1])
        b_end = _brg_wgs(pts[-2], pts[-1])
        b_chord = _brg_wgs(pts[0], pts[-1])
        mid = pts[len(pts) // 2]
        nn = norm_road_name(r[1] or "")
        # (0:lid, 1:name, 2:nn, 3:rc, 4:rf, 5:ow, 6:len, 7:sf, 8:sb, 9:elev, 10:tun, 11:ramp, 12:p0, 13:p1, 14:mid, 15:bs, 16:be, 17:bc)
        info = (r[0], r[1] or "", nn, r[2], r[3], r[4], r[5], r[6], r[7], r[8], r[9], r[10], pts[0], pts[-1], mid, b_start, b_end, b_chord)
        ref_links[r[0]] = info
        ref_mid_grid[(int(mid[0] * 1000), int(mid[1] * 1000))].append(info)

    # ------------------------------------------------------------------
    # [1/4] Rebuild scooter_two_stage_turns (un-flipping inverted bit31 on ALL 20,515 rows!)
    # ------------------------------------------------------------------
    new_hooks: set[tuple[int, str]] = set()
    hooks_ref_total = 0
    hooks_ref_matched = 0
    for (old_lid, old_dir) in lcon.execute("SELECT link_id, direction FROM scooter_two_stage_turns"):
        ri = ref_links.get(old_lid)
        if not ri:
            continue
        hooks_ref_total += 1
        old_ow = ri[5]
        # Un-flip migrator_main.cpp:1069 bit31 inversion on BOTH one-way AND two-way links!
        if old_ow == "forward":
            use_bwd = False
        elif old_ow == "backward":
            use_bwd = True
        else:
            use_bwd = (old_dir == "forward")
        end_pt = ri[12] if use_bwd else ri[13]
        ref_brg = ((ri[15] + 180.0) % 360.0) if use_bwd else ri[16]
        if ref_brg < 0:
            ref_brg = ((ri[17] + 180.0) % 360.0) if use_bwd else ri[17]
        if ref_brg < 0:
            continue
        r_nn = ri[2]
        gx, gy = int(end_pt[0] * 1000), int(end_pt[1] * 1000)

        cands: list[tuple[float, float, int, bool, bool]] = []
        seen_ids: set[int] = set()
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_ep_grid.get((gx + dx, gy + dy), ()):
                    if olid in seen_ids:
                        continue
                    seen_ids.add(olid)
                    o = osm_links[olid]
                    if not o[13] or o[14] or o[16] or o[5] in ("freeway", "expressway"):
                        continue
                    for fwd in (True, False):
                        if fwd and o[7] == "backward":
                            continue
                        if not fwd and o[7] == "forward":
                            continue
                        ep = o[18] if fwd else o[17]
                        d = _hav(end_pt, ep)
                        if d > 48.0:
                            continue
                        ob = o[21] if fwd else ((o[20] + 180.0) % 360.0)
                        if ob < 0:
                            ob = o[22] if fwd else ((o[22] + 180.0) % 360.0)
                        ad = angle_diff_deg(ref_brg, ob)
                        if ad > 42.0:
                            continue
                        same_nm = bool(r_nn and o[4] == r_nn)
                        if d > 34.0 and not same_nm:
                            continue
                        sc = d + ad * 0.25 - (8.0 if same_nm else 0.0) - (4.0 if o[6] == "slow_lane" else 0.0)
                        cands.append((sc, d, olid, fwd, same_nm))

        if not cands:
            continue
        cands.sort(key=lambda x: x[0])
        hooks_ref_matched += 1
        best_sc, best_d, best_lid, best_fwd, best_sn = cands[0]
        picked = [(best_lid, best_fwd)]
        # Also include a parallel scooter-legal slow/curb lane of the SAME road within 20m of the junction
        # (handles divided boulevards where Reference drew 1 centerline and OSM drew 2 parallel lanes!)
        for sc2, d2, lid2, fwd2, sn2 in cands[1:5]:
            if lid2 == best_lid:
                continue
            if d2 <= 22.0 and sn2 and (osm_links[lid2][6] == "slow_lane" or osm_links[best_lid][6] == "slow_lane"):
                picked.append((lid2, fwd2))
        # If picked link ends 10..32m upstream of the junction (e.g. OSM crosswalk split), follow 1 straight hop!
        for plid, pfwd in list(picked):
            po = osm_links[plid]
            new_hooks.add((plid, "forward" if pfwd else "backward"))
            ep = po[18] if pfwd else po[17]
            d_ep = _hav(end_pt, ep)
            if 10.0 <= d_ep <= 34.0:
                end_nd = po[2] if pfwd else po[1]
                for nl, nf, _ in osm_adj.get(end_nd, ()):
                    if nl == plid:
                        continue
                    no = osm_links[nl]
                    if not no[13] or no[14] or no[16] or no[8] > 35:
                        continue
                    nb = no[21] if nf else ((no[20] + 180.0) % 360.0)
                    if angle_diff_deg(ref_brg, nb) <= 28.0:
                        ep2 = no[18] if nf else no[17]
                        if _hav(end_pt, ep2) < d_ep:
                            new_hooks.add((nl, "forward" if nf else "backward"))

    ocon.execute("DELETE FROM scooter_two_stage_turns")
    ocon.executemany(
        "INSERT INTO scooter_two_stage_turns (link_id, direction, source) VALUES (?,?,?)",
        [(lid, d, "migrated") for lid, d in sorted(new_hooks)],
    )

    # ------------------------------------------------------------------
    # [2/4] Recover genuine routable Reference turn restrictions (perm + timed)
    # ------------------------------------------------------------------
    all_day_wids = {
        wid for (wid, d0, d1, t0, t1) in ocon.execute(
            "SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"
        )
        if d0 == "01-01" and d1 == "12-31" and t0 == "00:00" and t1 in ("23:59", "24:00")
    }
    existing_tr_pairs: set[tuple[str, str]] = set()
    existing_tr_exact: set[tuple] = set()
    timed_tr_pairs: set[tuple[str, str]] = set()
    for lp, ac, ab, asc, days, tw in ocon.execute(
        "SELECT link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions"
    ):
        toks = [t.strip() for t in lp.split(",") if t.strip()]
        if len(toks) < 2:
            continue
        existing_tr_pairs.add((toks[0], toks[-1]))
        existing_tr_exact.add((lp, int(ac), int(ab), int(asc), days or "", tw or ""))
        wids = [int(x) for x in (tw or "").split(",") if x.isdigit()]
        if (wids and not all(w in all_day_wids for w in wids)) or (days not in ("", "all", None)):
            timed_tr_pairs.add((toks[0], toks[-1]))

    def _match_end_multi(pt, brg, is_exit, elev, tun, r_nn, max_k=3):
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        cands = []
        seen = set()
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_ep_grid.get((gx + dx, gy + dy), ()):
                    if olid in seen:
                        continue
                    seen.add(olid)
                    o = osm_links[olid]
                    if o[14] != elev or o[15] != tun:
                        continue
                    if o[5] in ("freeway", "expressway") or o[6] == "roundabout":
                        continue
                    for fwd in (True, False):
                        if fwd and o[7] == "backward":
                            continue
                        if not fwd and o[7] == "forward":
                            continue
                        ep = (o[18] if fwd else o[17]) if is_exit else (o[17] if fwd else o[18])
                        d = _hav(pt, ep)
                        if d > 32.0:
                            continue
                        ob = (o[21] if fwd else ((o[20] + 180.0) % 360.0)) if is_exit else (o[20] if fwd else ((o[21] + 180.0) % 360.0))
                        if ob < 0:
                            ob = o[22] if fwd else ((o[22] + 180.0) % 360.0)
                        ad = angle_diff_deg(brg, ob)
                        if ad > 34.0:
                            continue
                        same_nm = bool(r_nn and o[4] == r_nn)
                        sc = d + ad * 0.30 - (6.0 if same_nm else 0.0)
                        cands.append((sc, olid, fwd, ob))
        cands.sort(key=lambda x: x[0])
        return [(c[1], c[2], c[3]) for c in cands[:max_k]]

    def _bfs_path(l0, f0, l1, f1, max_hops=4, max_mid_m=120.0):
        start_nd = osm_links[l0][2] if f0 else osm_links[l0][1]
        target_nd = osm_links[l1][1] if f1 else osm_links[l1][2]
        if start_nd == target_nd:
            return [(l0, f0), (l1, f1)]
        q = collections.deque([(start_nd, [(l0, f0)], 0.0)])
        vis = {start_nd}
        while q:
            nd, path, dist = q.popleft()
            if len(path) >= max_hops:
                continue
            for olid, ofwd, nxt in osm_adj.get(nd, ()):
                if olid == l0 or olid == l1:
                    continue
                o = osm_links[olid]
                if o[5] in ("freeway", "expressway") or o[6] == "roundabout" or o[16]:
                    continue
                if o[14] != osm_links[l0][14] or o[15] != osm_links[l0][15]:
                    continue
                ndist = dist + o[8]
                if ndist > max_mid_m:
                    continue
                if nxt == target_nd:
                    return path + [(olid, ofwd), (l1, f1)]
                if nxt not in vis:
                    vis.add(nxt)
                    q.append((nxt, path + [(olid, ofwd)], ndist))
        return None

    tr_inserts = []
    rec_tr_perm = 0
    rec_tr_timed = 0
    for (rtype, lpath, ac, ab, asc, days, tw_ids) in lcon.execute(
        "SELECT rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids "
        "FROM turn_restrictions WHERE rule_type = 'no_path'"
    ):
        toks = [t.strip() for t in lpath.split(",") if t.strip()]
        if len(toks) < 2 or len(toks) > 8:
            continue
        l0 = int(toks[0].lstrip("+-")); f0 = not toks[0].startswith("-")
        l1 = int(toks[-1].lstrip("+-")); f1 = not toks[-1].startswith("-")
        if l0 == l1:
            continue
        r0 = ref_links.get(l0); r1 = ref_links.get(l1)
        if not r0 or not r1:
            continue
        if (r0[5] == "forward" and not f0) or (r0[5] == "backward" and f0):
            continue
        if (r1[5] == "forward" and not f1) or (r1[5] == "backward" and f1):
            continue
        ep0 = r0[13] if f0 else r0[12]
        ep1 = r1[12] if f1 else r1[13]
        if ep0[0] < 118.0:
            continue
        b0 = r0[16] if f0 else ((r0[15] + 180.0) % 360.0)
        b1 = r1[15] if f1 else ((r1[16] + 180.0) % 360.0)
        if b0 < 0 or b1 < 0:
            continue
        leg_turn = _signed_turn(b0, b1)
        wids = [int(x) for x in (tw_ids or "").split(",") if x.isdigit()]
        is_timed = bool(wids and not all(w in all_day_wids for w in wids)) or (days not in ("", "all", None))
        # Never fabricate straight-ahead blocks on permanent rules (prevents accidental road closures!)
        if abs(leg_turn) < 35.0 and not is_timed:
            continue

        c0s = _match_end_multi(ep0, b0, True, r0[9], r0[10], r0[2], max_k=3)
        c1s = _match_end_multi(ep1, b1, False, r1[9], r1[10], r1[2], max_k=3)
        if not c0s or not c1s:
            continue

        # Check if already covered by any matched candidate pair
        already = False
        for o0, of0, _ in c0s:
            for o1, of1, _ in c1s:
                if (f"{'+' if of0 else '-'}{o0}", f"{'+' if of1 else '-'}{o1}") in existing_tr_pairs:
                    already = True
                    break
            if already:
                break
        if already:
            continue

        # Find shortest real routable leak among candidate pairs with strict turn-angle agreement
        best_seq = None
        for o0, of0, ob0 in c0s:
            for o1, of1, ob1 in c1s:
                if o0 == o1:
                    continue
                ol0, ol1 = osm_links[o0], osm_links[o1]
                osm_turn = _signed_turn(ob0, ob1)
                if angle_diff_deg(leg_turn % 360.0, osm_turn % 360.0) > 30.0:
                    continue
                if abs(osm_turn) < 35.0 and not is_timed:
                    continue
                allow_slip = (abs(leg_turn) >= 95.0 and abs(osm_turn) >= 95.0)
                if (ol0[16] or ol1[16]) and not allow_slip and r0[4] != "fast_lane":
                    continue
                # Never let a permanent rule shadow an existing timed rule
                pair_key = (f"{'+' if of0 else '-'}{o0}", f"{'+' if of1 else '-'}{o1}")
                if not is_timed and pair_key in timed_tr_pairs:
                    continue
                seq = _bfs_path(o0, of0, o1, of1, max_hops=4 if is_timed else 3, max_mid_m=120.0 if is_timed else 95.0)
                if seq and (best_seq is None or len(seq) < len(best_seq)):
                    best_seq = seq
        if not best_seq:
            continue
        new_lp = ",".join(f"{'+' if f else '-'}{lid}" for lid, f in best_seq)
        fixed_days = fix_migrated_weekday_shift(days)
        eff_car = int(ac)
        eff_bb = 1 if eff_car else int(ab)
        eff_sc = int(asc)
        tkey = (new_lp, eff_car, eff_bb, eff_sc, fixed_days, tw_ids or "")
        if tkey not in existing_tr_exact:
            existing_tr_exact.add(tkey)
            existing_tr_pairs.add((f"{'+' if best_seq[0][1] else '-'}{best_seq[0][0]}", f"{'+' if best_seq[-1][1] else '-'}{best_seq[-1][0]}"))
            tr_inserts.append(("no_path", new_lp, eff_car, eff_bb, eff_sc, fixed_days, tw_ids or "", "migrated"))
            if is_timed:
                rec_tr_timed += 1
            else:
                rec_tr_perm += 1

    if tr_inserts:
        ocon.executemany(
            "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) "
            "VALUES (?,?,?,?,?,?,?,?)",
            tr_inserts,
        )

    # ------------------------------------------------------------------
    # [3/4] Systemic speed-limit outlier fixes against Reference
    # ------------------------------------------------------------------
    spd_updates = []
    spd_fix_low15 = 0
    spd_fix_hwy_low = 0
    spd_fix_surf_low = 0
    for lid, o in osm_links.items():
        rc, rf, sf, sb = o[5], o[6], o[9], o[10]
        need_check_low15 = (rf == "normal" and rc in ("arterial", "major_road", "minor_road", "collector", "local") and (sf <= 15 or sb <= 15))
        need_check_hwy = (rc in ("freeway", "expressway") and o[16] == 0 and sf <= 70)
        need_check_surf = (rc in ("arterial", "major_road", "minor_road", "collector") and rf == "normal" and o[16] == 0 and o[4] != "" and sf <= 30)
        if not (need_check_low15 or need_check_hwy or need_check_surf):
            continue
        mid, ob = o[19], o[22]
        if ob < 0:
            continue
        gx, gy = int(mid[0] * 1000), int(mid[1] * 1000)
        best_r, best_d, best_sd = None, 999.0, True
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for r in ref_mid_grid.get((gx + dx, gy + dy), ()):
                    if r[9] != o[14] or r[10] != o[15] or r[11] != o[16]:
                        continue
                    if rc == "freeway" and r[3] != "freeway":
                        continue
                    if rc == "expressway" and r[3] not in ("expressway", "highway"):
                        continue
                    if need_check_surf and not need_check_low15 and (r[2] != o[4] or r[3] in ("lane", "alley", "track")):
                        continue
                    d = _hav(mid, r[14])
                    if d > (30.0 if need_check_hwy else 22.0):
                        continue
                    ad = angle_diff_deg(ob, r[17])
                    if ad <= 22.0 and d < best_d:
                        best_r, best_d, best_sd = r, d, True
                    elif ad >= 158.0 and d < best_d:
                        best_r, best_d, best_sd = r, d, False
        if not best_r:
            continue
        r_sf = best_r[7] if best_sd else (best_r[8] or best_r[7])
        r_sb = best_r[8] if best_sd else (best_r[7] or best_r[8])
        if r_sb <= 0:
            r_sb = r_sf
        new_sf, new_sb = sf, sb
        if need_check_low15 and 30 <= r_sf <= 70:
            new_sf = r_sf if sf <= 15 else sf
            new_sb = r_sb if sb <= 15 else sb
            spd_fix_low15 += 1
        elif need_check_hwy and r_sf >= sf + 15 and 60 <= r_sf <= 110:
            new_sf = r_sf
            new_sb = r_sb if o[7] == "both" else r_sf
            spd_fix_hwy_low += 1
        elif need_check_surf and r_sf >= sf + 20 and 50 <= r_sf <= 80:
            new_sf = r_sf
            new_sb = r_sb if o[7] == "both" else r_sf
            spd_fix_surf_low += 1
        if new_sf != sf or new_sb != sb:
            spd_updates.append((int(new_sf), int(new_sb), lid))

    if spd_updates:
        ocon.executemany("UPDATE road_links SET speed_fwd_kmh=?, speed_bwd_kmh=? WHERE link_id=?", spd_updates)

    # ------------------------------------------------------------------
    # [4/4] Restrict verified single-carriageway missing oneway streets
    # ------------------------------------------------------------------
    # Precompute car in/out degree per node to guarantee ZERO dead-ends!
    car_in = collections.Counter()
    car_out = collections.Counter()
    for lid, o in osm_links.items():
        if not o[11]:
            continue
        if o[7] in ("both", "forward"):
            car_out[o[1]] += 1; car_in[o[2]] += 1
        if o[7] in ("both", "backward"):
            car_out[o[2]] += 1; car_in[o[1]] += 1

    ow_updates = []
    for lid, o in osm_links.items():
        if o[7] != "both" or o[14] or o[15] or o[16] or not o[11]:
            continue
        if o[5] not in ("arterial", "major_road", "minor_road", "collector", "local") or not o[4]:
            continue
        mid, ob = o[19], o[22]
        if ob < 0:
            continue
        gx, gy = int(mid[0] * 1000), int(mid[1] * 1000)
        # Check REF links within 45m: must have same-name oneway match <=10m and ZERO opposite REF twin within 45m!
        best_r, best_d, best_sd = None, 999.0, True
        has_ref_fwd, has_ref_bwd = False, False
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for r in ref_mid_grid.get((gx + dx, gy + dy), ()):
                    if r[9] != 0 or r[10] != 0:
                        continue
                    d = _hav(mid, r[14])
                    if d > 45.0:
                        continue
                    ad = angle_diff_deg(ob, r[17])
                    if ad <= 22.0:
                        sd = True
                    elif ad >= 158.0:
                        sd = False
                    else:
                        continue
                    eff_ow = r[5] if sd else ("backward" if r[5] == "forward" else ("forward" if r[5] == "backward" else "both"))
                    if eff_ow in ("both", "forward"):
                        has_ref_fwd = True
                    if eff_ow in ("both", "backward"):
                        has_ref_bwd = True
                    if d <= 10.0 and r[2] == o[4] and eff_ow in ("forward", "backward") and d < best_d:
                        best_r, best_d, best_sd = r, d, sd
        if not best_r or (has_ref_fwd and has_ref_bwd):
            continue
        target_ow = best_r[5] if best_sd else ("backward" if best_r[5] == "forward" else "forward")
        # Also verify NO parallel OSM twin within 45m
        has_osm_twin = False
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for ol2 in osm_mid_grid.get((gx + dx, gy + dy), ()):
                    if ol2 == lid:
                        continue
                    o2 = osm_links[ol2]
                    if o2[14] != 0 or o2[15] != 0 or o2[4] != o[4]:
                        continue
                    if _hav(mid, o2[19]) <= 45.0 and (angle_diff_deg(ob, o2[22]) <= 22.0 or angle_diff_deg(ob, o2[22]) >= 158.0):
                        has_osm_twin = True
                        break
                if has_osm_twin:
                    break
            if has_osm_twin:
                break
        if has_osm_twin:
            continue
        # Degree safety check: removing the disallowed direction must leave both u and v with >=1 in and >=1 out!
        u, v = o[1], o[2]
        if target_ow == "forward":
            # Removing v -> u
            if car_out[v] <= 1 or car_in[u] <= 1:
                continue
            car_out[v] -= 1; car_in[u] -= 1
        else:
            # Removing u -> v
            if car_out[u] <= 1 or car_in[v] <= 1:
                continue
            car_out[u] -= 1; car_in[v] -= 1
        ow_updates.append((target_ow, lid))

    if ow_updates:
        ocon.executemany("UPDATE road_links SET oneway=? WHERE link_id=?", ow_updates)

    # ------------------------------------------------------------------
    # [5/5] Preserve Reference `restricted_lane` (university campuses, hospitals, private compounds)
    # so public through-traffic doesn't cut through restricted campus roads (e.g. NTU Zhoushan Rd)!
    # ------------------------------------------------------------------
    restr_updates = []
    for lid, o in osm_links.items():
        if o[6] != "normal" or o[14] or o[15] or o[16]:
            continue
        if o[5] not in ("collector", "local", "lane", "alley"):
            continue
        mid, ob = o[19], o[22]
        if ob < 0:
            continue
        gx, gy = int(mid[0] * 1000), int(mid[1] * 1000)
        matched_restr = False
        has_normal_major = False
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for r in ref_mid_grid.get((gx + dx, gy + dy), ()):
                    if r[9] != 0 or r[10] != 0:
                        continue
                    d = _hav(mid, r[14])
                    if d > 15.0:
                        continue
                    ad = angle_diff_deg(ob, r[17])
                    if ad > 22.0 and ad < 158.0:
                        continue
                    if r[3] in ("arterial", "major_road", "minor_road") and r[4] != "restricted_lane":
                        has_normal_major = True
                    elif d <= 12.0 and r[4] == "restricted_lane":
                        if (not o[4] and not r[2]) or (o[4] and r[2] == o[4]):
                            matched_restr = True
        if matched_restr and not has_normal_major:
            restr_updates.append((lid,))

    if restr_updates:
        ocon.executemany("UPDATE road_links SET road_form='restricted_lane' WHERE link_id=?", restr_updates)

    ocon.commit()
    ocon.close()
    lcon.close()
    res = {
        "hooks_ref_total": hooks_ref_total,
        "hooks_ref_matched": hooks_ref_matched,
        "hooks_osm_written": len(new_hooks),
        "trs_recovered_perm": rec_tr_perm,
        "trs_recovered_timed": rec_tr_timed,
        "speed_fixed_low15": spd_fix_low15,
        "speed_fixed_hwy_low": spd_fix_hwy_low,
        "speed_fixed_surf_low": spd_fix_surf_low,
        "oneway_fixed_missing": len(ow_updates),
        "restricted_lanes_restored": len(restr_updates),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[HardenV25] Done in {res['elapsed_sec']}s: {res}", flush=True)
    return res


def main() -> None:
    parser = argparse.ArgumentParser(description="Build ShioriOsmMaster.gpkg from OSM PBF + Overture 3D + rule migration.")
    parser.add_argument("--osm", default="", help="Input taiwan-latest.osm.pbf")
    parser.add_argument("--overture", default="", help="Input overture_tw_buildings.sqlite")
    parser.add_argument("--legacy", default="", help="Optional existing ShioriMaster.gpkg for rule/search/polygon migration")
    parser.add_argument("--open-data-dir", default=r"C:\Users\server\.gemini\antigravity\scratch\Shiori_OpenData", help="Directory containing official NLSC, Freeway TISV, and TaiRON open datasets")
    parser.add_argument("--overrides", default="", help="Optional custom_overrides.json")
    parser.add_argument("--out", required=True, help="Output ShioriOsmMaster.gpkg path")
    parser.add_argument("--epoch", default="", help="Network epoch label (default: osm-YYYY.MM.DD)")
    parser.add_argument("--stats-json", default="", help="Optional JSON summary report path")
    parser.add_argument("--enrich-speeds-only", action="store_true", help="Fast in-place legacy-primary speed update on --out using --legacy")
    parser.add_argument("--rebuild-lanes-and-speeds", action="store_true", help="Fast in-place legacy-primary lane_connections + speed_fwd/bwd rebuild on --out using --legacy")
    parser.add_argument("--fix-timed-restrictions-only", action="store_true", help="Fast in-place fix for timed turn restrictions (weekday shift, BigBike parity, OSM hour_on/hour_off)")
    parser.add_argument("--harden-legacy-primary", action="store_true", help="Comprehensive in-place Legacy-primary hardening pass (ghost snaps, access, oneway, TRs, signposts, tunnels, names, speed outliers)")
    parser.add_argument("--clean-rogue-buildings", action="store_true", help="Island-wide in-place purge of underground/skybridge/viaduct/median rogue 3D buildings from basemap_buildings")
    parser.add_argument("--apply-floating-heights", action="store_true", help="Compute min_height_m for skybridges, elevated MRT stations & floating structures (and restore from --overture if provided)")
    parser.add_argument("--fix-fast-lane-trs", action="store_true", help="Fix misclassified surface fast-lane ramps and backfill missing Legacy fast-lane turn restrictions")
    parser.add_argument("--fix-tr-shadow-and-uturns", action="store_true", help="Restore Legacy 24/7 TRs shadowed by stale OSM timed TRs and fix unpaired under-viaduct bidirectional U-turn cutouts")
    parser.add_argument("--harden-safety-audit-v23", action="store_true", help="Comprehensive island-wide safety hardening (ghost freeway nodes, speed outliers, car/scooter access, true oneway, node-anchored TR recovery)")
    parser.add_argument("--harden-v25", action="store_true", help="Island-wide v25 fix: un-flip 2-way scooter hook turns, recover routable TR leaks, fix speed outliers & verified missing oneways")
    args = parser.parse_args()

    if args.harden_v25:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-v25 requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_hook_speed_prohibitions_v25_in_gpkg(args.out, args.legacy)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_safety_audit_v23:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-safety-audit-v23 requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_safety_audit_v23_in_gpkg(args.out, args.legacy)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.fix_tr_shadow_and_uturns:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--fix-tr-shadow-and-uturns requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = fix_tr_shadow_and_uturns_in_gpkg(args.out, args.legacy)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.fix_fast_lane_trs:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--fix-fast-lane-trs requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = fix_fast_lane_ramps_and_trs_in_gpkg(args.out, args.legacy)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.apply_floating_heights:
        if not os.path.exists(args.out) or not args.osm:
            raise SystemExit("--apply-floating-heights requires existing --out (ShioriOsmMaster.gpkg) and --osm (taiwan-latest.osm.pbf)")
        res = apply_floating_building_heights_in_gpkg(args.out, args.osm, args.overture)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.clean_rogue_buildings:
        if not os.path.exists(args.out):
            raise SystemExit("--clean-rogue-buildings requires existing --out (ShioriOsmMaster.gpkg)")
        res = clean_rogue_buildings_in_gpkg(args.out, args.osm)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_legacy_primary:
        if not args.legacy or not os.path.exists(args.legacy) or not os.path.exists(args.out):
            raise SystemExit("--harden-legacy-primary requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_existing_osm_gpkg_legacy_primary(args.out, args.legacy)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.rebuild_lanes_and_speeds:
        if not args.legacy or not os.path.exists(args.legacy) or not os.path.exists(args.out):
            raise SystemExit("--rebuild-lanes-and-speeds requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = rebuild_existing_osm_gpkg_lanes_and_speeds(args.out, args.legacy)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.fix_timed_restrictions_only:
        if not os.path.exists(args.out):
            raise SystemExit("--fix-timed-restrictions-only requires existing --out (ShioriOsmMaster.gpkg)")
        res = fix_existing_osm_gpkg_timed_restrictions(args.out, args.osm, args.legacy)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.enrich_speeds_only:
        if not args.legacy or not os.path.exists(args.legacy) or not os.path.exists(args.out):
            raise SystemExit("--enrich-speeds-only requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = enrich_existing_osm_gpkg_speeds(args.out, args.legacy)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if not args.osm or not args.overture:
        raise SystemExit("--osm and --overture are required for full build mode")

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
    way_to_links = h1b.way_to_links
    osm_nid_to_id = h1b.osm_nid_to_id
    print(f"[Pass 1B] Done in {time.time()-t1b:.1f}s: nodes={len(nodes):,}, links={len(links):,}", flush=True)

    # Prune all disconnected micro-islands (< 30 nodes) + unnamed dead-end garage/service spurs BEFORE building adjacency & rules!
    nodes, links, way_to_links, osm_nid_to_id, prune_stats = prune_disconnected_islands(
        nodes, links, way_to_links, osm_nid_to_id, min_component_nodes=30
    )

    # Propagate freeway/expressway access restrictions, route_ref & names into connected ramps!
    ramp_stats = propagate_ramp_access_and_refs(links)

    # Geometrically tag ground roads beneath elevated expressways/viaducts as under_viaduct!
    under_viaduct_geo = tag_under_viaduct_links(links)

    # Extract native OSM Taiwan admin_polygons (368) + detail basemap_polygons (~163K) + service_area polygons (44)
    osm_admin_polys, osm_basemap_detail, osm_service_area_polys = extract_osm_areas(args.osm, args.legacy)
    service_area_osm = tag_osm_service_area_links(links, osm_service_area_polys)
    del osm_service_area_polys

    # Preload legacy time_windows (288 rows) so OSM restriction:conditional shares & extends window_id cleanly
    time_window_pool: list[tuple[int, str, str, str, str]] = []
    if args.legacy and os.path.exists(args.legacy):
        _tw_con = sqlite3.connect(f"file:{args.legacy}?mode=ro", uri=True)
        time_window_pool = list(_tw_con.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"))
        _tw_con.close()

    # Build directed adjacency & resolve OSM native restrictions (incl. restriction:conditional & via_ways), lanes & signposts
    adj = build_directed_adj(links)
    turn_restrictions, osm_cond_tr = resolve_osm_turn_restrictions(
        raw_restrictions, way_to_links, osm_nid_to_id, links, adj, time_window_pool
    )
    lane_conns, osm_signposts = build_osm_lanes_and_signposts(links, adj)
    print(
        f"[Pass 1B] OSM native metadata: turn_restrictions={len(turn_restrictions):,} (conditional={osm_cond_tr:,}), "
        f"lane_connections={len(lane_conns):,}, osm_signposts={len(osm_signposts):,}",
        flush=True,
    )

    # Free pass-1 temporary maps
    del raw_restrictions, way_to_links, osm_nid_to_id, h1b.way_to_links, h1b.osm_nid_to_id

    # Build 100m TWD97 spatial index
    tsidx = time.time()
    sidx = OsmSpatialIndex(links, cell_m=100.0)
    print(f"[Index] Spatial 100m grid built ({len(sidx.grid):,} cells) in {time.time()-tsidx:.1f}s", flush=True)

    # -------------------------------------------------------------------------
    # Pass 2: Spatial + Bearing Rule Migration from Legacy ShioriMaster.gpkg
    # -------------------------------------------------------------------------
    if args.legacy and os.path.exists(args.legacy):
        mig = migrate_from_legacy(args.legacy, links, adj, sidx, osm_signposts, lane_conns, turn_restrictions, time_window_pool)
        speed_mig_stats = migrate_speeds_from_legacy_primary(args.legacy, links)
        mig["stats"].update(speed_mig_stats)
    else:
        mig = {
            "cameras": [], "hooks": [], "lanes": lane_conns, "turn_restrictions": turn_restrictions,
            "time_windows": time_window_pool, "traffic_td": [], "mileages": [], "facilities": [],
            "wildlife": [], "shoulders": [], "signposts": osm_signposts,
            "junction_views": [], "stats": {},
        }

    # -------------------------------------------------------------------------
    # Pass 2B: Pure Open-Data Replacements (NLSC 1140318, OSM, TISV, TaiRON — Zero TDX!)
    # -------------------------------------------------------------------------
    open_dir = args.open_data_dir or ""
    nlsc_bundle = None
    open_intersections = None
    try:
        sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
        import open_data_builders as odb
        county_zip = os.path.join(open_dir, "moi_county_1140318.zip")
        town_zip = os.path.join(open_dir, "moi_town_1140318.zip")
        vd_xml = os.path.join(open_dir, "tisv_vd.xml")
        etag_xml = os.path.join(open_dir, "tisv_etag.xml")
        dwca_zip = os.path.join(open_dir, "taibif_roadkill_dwca.zip")
        shoulders_json = os.path.join(os.path.dirname(os.path.abspath(__file__)), "open_shoulders_tw_official.json")

        if os.path.exists(county_zip) and os.path.exists(town_zip):
            # Decode OSM detail water polygons for overview water simplification
            detail_water_polys = []
            for lc, _dl, gblob in osm_basemap_detail:
                if lc in ("water_river", "water_lake"):
                    # Keep outer rings from osm_basemap_detail
                    pos_w = skip_gpkg_hdr(gblob)
                    wt = struct.unpack_from("<I", gblob, pos_w + 1)[0]
                    if wt == 3:
                        nr = struct.unpack_from("<I", gblob, pos_w + 5)[0]
                        p = pos_w + 9
                        rings = []
                        for _ in range(nr):
                            npts = struct.unpack_from("<I", gblob, p)[0]; p += 4
                            rings.append([struct.unpack_from("<dd", gblob, p + k * 16) for k in range(npts)])
                            p += npts * 16
                        if rings:
                            detail_water_polys.append((lc, [rings]))
            nlsc_bundle = odb.build_nlsc_admin_and_overview(county_zip, town_zip, detail_water_polys)
            osm_admin_polys = nlsc_bundle["admin_polygons"]
            nodes_wgs_map = {i: (lon, lat) for i, (_x, _y, lon, lat) in enumerate(nodes)}
            open_intersections = odb.build_osm_intersections(nodes_wgs_map, links, nlsc_bundle["town_lookup"])
        if os.path.exists(vd_xml) and os.path.exists(etag_xml):
            mig["mileages"] = odb.build_open_mileage_markers(args.osm, vd_xml, etag_xml, links, sidx, wgs84_to_twd97)
            if os.path.exists(shoulders_json):
                mig["shoulders"] = odb.build_open_shoulders_official(shoulders_json, vd_xml, etag_xml, links, adj, sidx, wgs84_to_twd97)
        mig["facilities"] = odb.build_open_highway_facilities(args.osm, links, sidx, wgs84_to_twd97, bearing_deg)
        if os.path.exists(dwca_zip):
            mig["wildlife"] = odb.build_open_wildlife_zones(dwca_zip, links, sidx, wgs84_to_twd97, target_zones=230)
    except Exception as _odb_err:
        print(f"[OpenData] Warning: fallback to legacy for unavailable open-data module: {_odb_err}", flush=True)

    # Smooth 1-2 link OSM split gaps in fast_lane, slow_lane, under_viaduct, service_area & 15-min traffic!
    smooth_stats = smooth_road_forms_and_traffic(links)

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

    # Load Overture 3D buildings with elevated freeway/expressway viaduct clearance filter + legacy real height fusion!
    t_ov = time.time()
    legacy_bldg_heights: dict[int, list[tuple[float, float, float]]] = {}
    if args.legacy and os.path.exists(args.legacy):
        legacy_bldg_heights = load_legacy_building_heights(args.legacy)

    print(f"[Overture] Loading 3D buildings from {args.overture} with viaduct clearance + height fusion...", flush=True)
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
    bld_height_fused = 0
    bld_height_area_est = 0
    clear_r2 = (0.000095) ** 2
    fuse_r2 = (0.00024) ** 2  # ~26m radius to match Overture footprint to legacy real height
    DEFAULT_OV_HEIGHTS = {9.5, 10.5, 18.0, 9.0, 13.5, 14.0}
    AREA_M2_PER_DEG2 = 111195.0 * (111195.0 * 0.9135)
    v_get = viaduct_pts.get
    h_get = legacy_bldg_heights.get
    has_leg_h = bool(legacy_bldg_heights)
    unpack_i = struct.unpack_from

    while True:
        rows = ov_cur.fetchmany(100000)
        if not rows:
            break
        for fid, bclass, hm, gblob in rows:
            is_default_h = hm in DEFAULT_OV_HEIGHTS
            need_geom = (bclass == "other") or is_default_h
            cx = cy = 0.0
            area_m2 = 0.0
            got_c = False
            if need_geom and len(gblob) >= 29:
                wtype = unpack_i("<I", gblob, 1)[0]
                if wtype == 3:
                    npts = unpack_i("<I", gblob, 9)[0]
                    if 3 <= npts <= 200 and 13 + npts * 16 <= len(gblob):
                        sx, sy = 0.0, 0.0
                        area2 = 0.0
                        k_end = npts - 1 if npts > 3 else npts
                        off = 13
                        x_first, y_first = unpack_i("<dd", gblob, off)
                        px, py = x_first, y_first
                        sx += px
                        sy += py
                        off += 16
                        for _ in range(1, k_end):
                            vx, vy = unpack_i("<dd", gblob, off)
                            sx += vx
                            sy += vy
                            area2 += (px - x_first) * (vy - y_first) - (vx - x_first) * (py - y_first)
                            px, py = vx, vy
                            off += 16
                        cx = sx / k_end
                        cy = sy / k_end
                        area_m2 = abs(area2) * 0.5 * AREA_M2_PER_DEG2
                        got_c = True

            if got_c and bclass == "other":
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

            if got_c and is_default_h:
                fused = False
                if has_leg_h:
                    gx = int(cx * 2000.0)
                    gy = int(cy * 2000.0)
                    best_d2 = fuse_r2
                    best_h = 0.0
                    for dx in (0, -1, 1):
                        bkey = (gx + dx) << 20
                        for dy in (0, -1, 1):
                            hcands = h_get(bkey | (gy + dy))
                            if hcands:
                                for lcx, lcy, lhm in hcands:
                                    ddx = (cx - lcx) * 0.9135
                                    ddy = cy - lcy
                                    d2 = ddx * ddx + ddy * ddy
                                    if d2 < best_d2:
                                        best_d2 = d2
                                        best_h = lhm
                    if best_h > 0.0:
                        hm = best_h
                        bld_height_fused += 1
                        fused = True
                if not fused and area_m2 > 0.0 and hm == 9.5:
                    hm = estimate_building_height_from_area(area_m2, bclass, fid)
                    bld_height_area_est += 1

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
    legacy_bldg_heights.clear()
    print(
        f"[Overture] Loaded {bld_count:,} 3D buildings (filtered {bld_filtered:,} viaduct artifacts, "
        f"fused {bld_height_fused:,} real heights, area-calibrated {bld_height_area_est:,} buildings) in {time.time()-t_ov:.1f}s",
        flush=True,
    )

    # Write native OSM/NLSC administrative regions, polygons, boundary lines, intersections, & overview basemap_polygons
    if osm_admin_polys:
        dst.executemany("INSERT INTO admin_polygons (poly_id, district_name, geom) VALUES (?,?,?)", osm_admin_polys)
        dst.commit()
    if osm_basemap_detail:
        dst.executemany(
            "INSERT INTO basemap_polygons (fid, land_class, detail_level, geom) VALUES (?,?,?,?)",
            ((i + 1, lc, dl, g) for i, (lc, dl, g) in enumerate(osm_basemap_detail)),
        )
        dst.commit()
    osm_bm_count = len(osm_basemap_detail)

    if nlsc_bundle:
        dst.executemany("INSERT INTO admin_regions (region_id, parent_id, level, name, full_name, geom) VALUES (?,?,?,?,?,?)", nlsc_bundle["admin_regions"])
        dst.executemany("INSERT INTO admin_boundary_lines (line_id, boundary_level, geom) VALUES (?,?,?)", nlsc_bundle["admin_boundary_lines"])
        dst.executemany(
            "INSERT INTO basemap_polygons (fid, land_class, detail_level, geom) VALUES (?,?,?,?)",
            ((osm_bm_count + 1000 + i + 1, lc, dl, g) for i, (lc, dl, g) in enumerate(nlsc_bundle["overview_polys"])),
        )
        dst.commit()
    if open_intersections:
        dst.executemany(
            "INSERT INTO intersections (intersection_id, county, town, road_a, road_b, description, geom) VALUES (?,?,?,?,?,?,?)",
            open_intersections,
        )
        dst.commit()

    # Attach legacy DB and bulk-copy ONLY remaining non-open tables (doorplates, POIs, CCTV, section corridors)
    bound_addrs = 0
    backfill_stats: dict = {}
    if args.legacy and os.path.exists(args.legacy):
        t_cp = time.time()
        print("[Copy] Bulk-copying remaining legacy tables (doorplates, POIs, CCTV, section corridors)...", flush=True)
        dst.execute("ATTACH DATABASE ? AS leg", (args.legacy,))
        copy_tables = [
            "doorplates",
            "pois",
            "cctv_stations",
            "section_corridors",
        ]
        if not nlsc_bundle:
            copy_tables.extend(["admin_boundary_lines", "admin_regions"])
        if not open_intersections:
            copy_tables.append("intersections")
        if not osm_admin_polys:
            copy_tables.append("admin_polygons")
        for tbl in copy_tables:
            dst.execute(f"INSERT INTO {tbl} SELECT * FROM leg.{tbl}")
            dst.commit()
        if not nlsc_bundle:
            if osm_bm_count > 0:
                dst.execute(
                    "INSERT INTO basemap_polygons (fid, land_class, detail_level, geom) "
                    "SELECT fid + ?, land_class, detail_level, geom FROM leg.basemap_polygons "
                    "WHERE detail_level = 'overview'",
                    (osm_bm_count + 1000,),
                )
            else:
                dst.execute(
                    "INSERT INTO basemap_polygons SELECT * FROM leg.basemap_polygons "
                    "WHERE land_class NOT IN ('road_surface', 'highway_surface', 'tunnel_surface')"
                )
        dst.commit()
        dst.execute("DETACH DATABASE leg")
        print(f"[Copy] Bulk copy finished in {time.time()-t_cp:.1f}s", flush=True)

        # Spatially re-bind 6.68M doorplates to new OSM link_ids (2-pass: 75m + 180m rural fallback)
        # and backfill real Taiwan alley/street names onto unnamed OSM links!
        bound_addrs, backfill_stats = rebind_link_addresses(dst, links)

    dst.close()
    os.replace(tmp_out, args.out)
    rogue_bld_stats = clean_rogue_buildings_in_gpkg(args.out, args.osm)
    floating_bld_stats = apply_floating_building_heights_in_gpkg(args.out, args.osm, args.overture)

    # Compute road_class & road_form breakdown
    rc_counts = collections.Counter(l["road_class"] for l in links)
    rf_counts = collections.Counter(l["road_form"] for l in links)
    sig_total = sum(1 for l in links if l["signal_fwd"] or l["signal_bwd"])
    traffic_total = sum(1 for l in links if l["traffic_tracked_fwd"] or l["traffic_tracked_bwd"])
    summary = {
        "epoch": epoch,
        "nodes": len(nodes),
        "links": len(links),
        "road_class_counts": dict(rc_counts),
        "road_form_counts": dict(rf_counts),
        "links_with_signals": sig_total,
        "links_with_traffic": traffic_total,
        "turn_restrictions": len(tr_final),
        "osm_conditional_turn_restrictions": osm_cond_tr,
        "lane_connections": len(lanes_final),
        "signposts": len(mig["signposts"]),
        "junction_views": len(mig["junction_views"]),
        "two_stage_left_turns": len(hooks_final),
        "overture_3d_buildings": bld_count,
        "overture_viaduct_filtered": bld_filtered,
        "rogue_buildings_purged": rogue_bld_stats,
        "overture_height_fused": bld_height_fused,
        "overture_height_area_calibrated": bld_height_area_est,
        "osm_admin_polygons": len(osm_admin_polys),
        "osm_detail_basemap_polygons": osm_bm_count,
        "service_area_osm": service_area_osm,
        "under_viaduct_geo": under_viaduct_geo,
        "pruning": prune_stats,
        "ramps": ramp_stats,
        "smoothing": smooth_stats,
        "doorplates_rebound": bound_addrs,
        "doorplate_name_backfill": backfill_stats,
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
