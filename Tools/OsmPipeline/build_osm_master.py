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
    # Also mark service/track/living_street ways with access=permissive/destination (e.g. university campuses).
    has_restricted_access_tag = (
        acc_tag in ("private", "permit", "customers", "destination", "permissive", "delivery")
        or mv_tag in ("private", "permit", "customers", "destination", "permissive", "delivery")
    )
    is_private_or_driveway = (
        acc_tag in ("private", "permit", "customers", "destination")
        or mv_tag in ("private", "permit", "customers", "destination")
        or (base_hw in ("service", "track", "living_street") and (acc_tag == "permissive" or mv_tag == "permissive"))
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
        "osm_highway": base_hw,
        "osm_access_restricted": has_restricted_access_tag,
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


_HEAVY_OR_DIM_KEYWORDS = (
    "weight", "height", "width", "length", "axle",
    "hgv", "bus", "psv", "goods", "hazmat", "trailer", "caravan",
)

_NON_TARGET_RESTRICTION_KEYS = (
    "restriction:hgv", "restriction:hgv:conditional",
    "restriction:bus", "restriction:bus:conditional",
    "restriction:psv", "restriction:psv:conditional",
    "restriction:caravan", "restriction:caravan:conditional",
    "restriction:goods", "restriction:goods:conditional",
    "restriction:hazmat", "restriction:hazmat:conditional",
    "restriction:trailer", "restriction:trailer:conditional",
    "restriction:bicycle", "restriction:bicycle:conditional",
    "hgv", "hgv:conditional", "bus", "bus:conditional",
    "psv", "psv:conditional", "goods", "goods:conditional",
    "maxweight:hgv", "maxweightrating:hgv",
)

_PASSENGER_CONDITIONAL_KEYS = (
    "restriction:conditional",
    "restriction:motor_vehicle:conditional",
    "restriction:motorcar:conditional",
    "restriction:motorcycle:conditional",
    "restriction:moped:conditional",
    "motor_vehicle:conditional",
    "vehicle:conditional",
    "access:conditional",
    "motorcar:conditional",
    "motorcycle:conditional",
    "moped:conditional",
)

# Gate 1 Condition #6: Physical vehicle-blocking barriers ONLY (strictly EXCLUDES `kerb`!).
HARD_BLOCK_BARRIERS = {
    "bollard", "block", "jersey_barrier", "planter", "chain",
    "stile", "cycle_barrier", "kissing_gate", "turnstile",
}

SOFT_GATE_BARRIERS = {
    "gate", "lift_gate", "swing_gate", "sally_port", "entrance",
}


def classify_barrier_node(tags) -> str:
    """Classify an OSM barrier node as 'hard' (disconnect graph), 'soft' (tag restricted_lane), or 'none'."""
    b = (tags.get("barrier") or "").strip().lower()
    if not b:
        return "none"
    acc = (tags.get("access") or "").strip().lower()
    mv = (tags.get("motor_vehicle") or "").strip().lower()
    bollard_sub = (tags.get("bollard") or "").strip().lower()
    explicit_pass = (acc == "yes" or mv == "yes" or bollard_sub == "rising")
    if b in HARD_BLOCK_BARRIERS:
        return "none" if explicit_pass else "hard"
    if b in SOFT_GATE_BARRIERS:
        if (acc == "no" or mv == "no") and not explicit_pass:
            return "hard"
        if acc == "private" or mv == "private":
            return "soft"
        return "soft"
    return "none"


def audit_way_conditionals(tags) -> dict:
    """Verify way-level `:conditional` tags never cause a drivable road to be falsely dropped 24/7."""
    tdict = dict(tags) if not isinstance(tags, dict) else tags
    cond_keys = [k for k in tdict if ":conditional" in k]
    if not cond_keys:
        return {"has_conditional": False, "drivable": is_way_drivable(tdict), "blocked_24x7_regression": False}
    drivable_with = is_way_drivable(tdict)
    without_cond = {k: v for k, v in tdict.items() if ":conditional" not in k}
    drivable_without = is_way_drivable(without_cond)
    return {
        "has_conditional": True,
        "conditional_keys": cond_keys,
        "drivable": drivable_with,
        "blocked_24x7_regression": bool(drivable_without and not drivable_with),
    }


def _cond_is_heavy_or_dimensional(cond_text: str) -> bool:
    cl = cond_text.lower()
    return any(re.search(rf"\b{kw}\b", cl) or (kw in ("weight", "height", "width", "length", "axle") and kw in cl) for kw in _HEAVY_OR_DIM_KEYWORDS)


def parse_osm_conditional_restriction(raw_val: str, fallback_verb: str = "") -> tuple[str, str, list[tuple[str, str]]] | None:
    """Parse OSM conditional restriction like:
      - 'no_left_turn @ (Mo-Fr 07:00-09:00, 17:00-19:00)'
      - 'no_left_turn @ (07:00-09:00; 17:00-19:00)'
      - 'no @ Mo-Fr 17:20-19:30' (paired with fallback_verb='no_left_turn')
    Returns (rtype, days, [(t0, t1), ...]) or None if not a valid passenger-vehicle timed restriction.
    """
    if not raw_val or "@" not in raw_val:
        return None
    left, right = raw_val.split("@", 1)
    rtype = left.strip().lower()
    if rtype == "no":
        fb = (fallback_verb or "").strip().lower()
        if fb.startswith("no_") or fb.startswith("only_"):
            rtype = fb
        else:
            return None
    elif not (rtype.startswith("no_") or rtype.startswith("only_")):
        return None
    cond = right.strip().strip("()")
    if _cond_is_heavy_or_dimensional(cond):
        return None
    days, intervals = parse_osm_time_intervals(cond)
    if not intervals:
        return None
    return rtype, days, intervals


def extract_restriction_from_relation(tags) -> dict:
    """Unified single-source-of-truth parser for OSM `type=restriction` relations.
    Shared by Pass 1A AND post-build QA/migration so conditional or HGV/bus-only rules can NEVER
    be silently downgraded into 24/7 all-vehicle car/bigbike/scooter prohibitions!

    Returns dict with keys:
      status: 'ok' | 'skip_non_target_vehicle' | 'skip_no_restriction' | 'qa_unparsed_conditional'
      restriction, days, intervals, is_conditional, applies_car, applies_bigbike, applies_scooter, reason
    """
    tdict = {k: v for k, v in tags.items()} if isinstance(tags, dict) else {k: v for k, v in tags}

    def _res(status: str, reason: str = "", restriction: str = "", days: str = "all",
             intervals: list[tuple[str, str]] | None = None, is_cond: bool = False,
             car: int = 0, bigbike: int = 0, scooter: int = 0) -> dict:
        return {
            "status": status,
            "reason": reason,
            "restriction": restriction,
            "days": days,
            "intervals": intervals or [],
            "is_conditional": is_cond,
            "applies_car": car,
            "applies_bigbike": bigbike,
            "applies_scooter": scooter,
        }

    # 1. Detect explicit passenger-vehicle keys vs heavy/bus-only qualifiers
    has_non_target_key = any(k in tdict for k in _NON_TARGET_RESTRICTION_KEYS)
    explicit_passenger_keys = (
        "restriction:motor_vehicle", "restriction:motor_vehicle:conditional",
        "restriction:motorcar", "restriction:motorcar:conditional",
        "restriction:motorcycle", "restriction:motorcycle:conditional",
        "restriction:moped", "restriction:moped:conditional",
        "motor_vehicle:conditional", "vehicle:conditional", "access:conditional",
        "motorcar:conditional", "motorcycle:conditional", "moped:conditional",
    )
    has_explicit_passenger_key = any(k in tdict for k in explicit_passenger_keys) or (
        (tdict.get("motorcar") or "").strip().lower() == "no"
    )

    # Heavy-vehicle / bus / caravan / bicycle only relation (even if mapper also wrote plain `restriction=no_left_turn`!)
    if has_non_target_key and not has_explicit_passenger_key:
        return _res("skip_non_target_vehicle", "heavy_vehicle_or_bus_scoped_relation")

    # 2. Extract base restriction verb (passenger-applicable keys only)
    r_plain = (
        tdict.get("restriction")
        or tdict.get("restriction:motor_vehicle")
        or tdict.get("restriction:motorcar")
        or tdict.get("restriction:motorcycle")
        or tdict.get("restriction:moped")
        or ""
    ).strip().lower()
    if r_plain and not (r_plain.startswith("no_") or r_plain.startswith("only_")):
        r_plain = ""

    # 3. Inspect ALL `:conditional` keys (Gate 1 Condition #1: NEVER silently downgrade to 24/7!)
    all_cond_keys = [k for k in tdict if k.endswith(":conditional")]
    passenger_cond_pairs = [(k, (tdict.get(k) or "").strip()) for k in _PASSENGER_CONDITIONAL_KEYS if (tdict.get(k) or "").strip()]
    unknown_cond_pairs = [
        (k, (tdict.get(k) or "").strip())
        for k in all_cond_keys
        if k not in _PASSENGER_CONDITIONAL_KEYS and k not in _NON_TARGET_RESTRICTION_KEYS and (tdict.get(k) or "").strip()
    ]

    restr = r_plain
    days = "all"
    intervals: list[tuple[str, str]] = []
    is_cond = False

    if passenger_cond_pairs or unknown_cond_pairs:
        chosen_pairs = passenger_cond_pairs if passenger_cond_pairs else unknown_cond_pairs
        parsed_any = False
        saw_heavy_dim = False
        for ck, cval in chosen_pairs:
            # Check if conditional is purely heavy-vehicle / dimensional (e.g. `@ (weight>6.5)`)
            if "@" in cval and _cond_is_heavy_or_dimensional(cval.split("@", 1)[1]):
                saw_heavy_dim = True
                continue
            parsed_c = parse_osm_conditional_restriction(cval, fallback_verb=r_plain)
            if parsed_c:
                restr, days, intervals = parsed_c
                is_cond = True
                parsed_any = True
                break
        if not parsed_any:
            if saw_heavy_dim:
                return _res("skip_non_target_vehicle", "heavy_vehicle_or_dimensional_conditional")
            return _res("qa_unparsed_conditional", f"unparsed_conditional:{chosen_pairs[0][0]}={chosen_pairs[0][1]}")
    else:
        # 4. Check legacy time tags (`opening_hours` / `hour_on` / `hours_on` / `hour_off` / `day_on` / `day_off`)
        oh_raw = (tdict.get("opening_hours") or "").strip()
        has_legacy_time = any(
            (tdict.get(k) or "").strip()
            for k in ("hour_on", "hours_on", "hour_off", "hours_off", "day_on", "day_off")
        ) or (bool(oh_raw) and oh_raw.lower() != "24/7")

        if has_legacy_time:
            if not restr:
                return _res("skip_no_restriction", "no_passenger_restriction_verb")
            h_days, h_ivs = parse_osm_hour_on_off(tdict)
            if h_ivs:
                days, intervals = h_days, h_ivs
                is_cond = True
            else:
                return _res("qa_unparsed_conditional", f"unparsed_legacy_time:oh={oh_raw!r},hour_on={tdict.get('hour_on')!r}")

    if not restr:
        return _res("skip_no_restriction", "no_restriction_verb")

    # 5. Compute exact 3-vehicle applicability (fixes Gate 1 Bug A `except` tokens & Bug B `applies_bigbike`!)
    exc_raw = (tdict.get("except") or "").lower()
    exc_tokens = {tok for tok in re.split(r"[;,\s]+", exc_raw) if tok}
    car_exempt = bool(exc_tokens & {"motorcar", "motor_vehicle", "vehicle", "cars", "car"})
    scooter_exempt = bool(exc_tokens & {"motorcycle", "moped", "mofa", "motor_vehicle", "vehicle"})

    has_general_restr = any(
        k in tdict
        for k in (
            "restriction", "restriction:conditional",
            "restriction:motor_vehicle", "restriction:motor_vehicle:conditional",
            "motor_vehicle:conditional", "vehicle:conditional", "access:conditional",
        )
    )
    has_car_key = any(
        k in tdict for k in ("restriction:motorcar", "restriction:motorcar:conditional", "motorcar:conditional")
    ) or ((tdict.get("motorcar") or "").strip().lower() == "no")
    has_moto_key = any(
        k in tdict
        for k in (
            "restriction:motorcycle", "restriction:motorcycle:conditional",
            "restriction:moped", "restriction:moped:conditional",
            "motorcycle:conditional", "moped:conditional",
        )
    )

    only_car = has_car_key and not has_moto_key and (
        ((tdict.get("motorcar") or "").strip().lower() == "no") or not has_general_restr
    )
    only_moto = has_moto_key and not has_car_key and not has_general_restr

    applies_car = 0 if (only_moto or car_exempt) else 1
    # Gate 1 Bug B Fix: Taiwan law — BigBike (>=250cc) follows passenger car turn rules (NOT white-plate-only bans!).
    applies_bigbike = applies_car
    applies_scooter = 0 if (only_car or scooter_exempt) else 1

    if applies_car == 0 and applies_bigbike == 0 and applies_scooter == 0:
        return _res("skip_non_target_vehicle", "all_target_vehicles_exempt")

    return _res(
        "ok",
        reason="ok",
        restriction=restr,
        days=days,
        intervals=intervals,
        is_cond=is_cond,
        car=applies_car,
        bigbike=applies_bigbike,
        scooter=applies_scooter,
    )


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


def run_pass_1a(pbf_path: str) -> tuple[set[int], set[int], set[int], set[int], list[dict], int, dict]:
    t0 = time.time()
    # 1. C++-filtered traffic_signals & barrier nodes in ONE single pass (~4s for full Taiwan)
    signal_nodes: set[int] = set()
    hard_barrier_nodes: set[int] = set()
    soft_barrier_nodes: set[int] = set()
    for obj in (
        osmium.FileProcessor(pbf_path)
        .with_filter(osmium.filter.EntityFilter(osmium.osm.NODE))
        .with_filter(osmium.filter.KeyFilter("highway", "barrier"))
    ):
        if obj.tags.get("highway") == "traffic_signals":
            signal_nodes.add(obj.id)
        if "barrier" in obj.tags:
            bcls = classify_barrier_node(obj.tags)
            if bcls == "hard":
                hard_barrier_nodes.add(obj.id)
            elif bcls == "soft":
                soft_barrier_nodes.add(obj.id)

    # 2. C++-filtered highway ways & restriction relations (unified zero-leak conditional parser!)
    node_counts = collections.Counter()
    restrictions: list[dict] = []
    cond_restrictions_cnt = 0
    drivable_way_count = 0
    qa_stats: dict = {
        "conditional_downgraded_to_24x7": 0,
        "unparsed_conditional_relations": [],
        "hgv_bus_skipped": 0,
        "way_conditional_audited": 0,
        "way_conditional_blocked_24x7": 0,
    }
    for obj in (
        osmium.FileProcessor(pbf_path)
        .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY | osmium.osm.RELATION))
        .with_filter(osmium.filter.KeyFilter("highway", "type"))
    ):
        if obj.is_way():
            if len(obj.nodes) < 2:
                continue
            w_audit = audit_way_conditionals(obj.tags)
            if w_audit["has_conditional"]:
                qa_stats["way_conditional_audited"] += 1
                if w_audit["blocked_24x7_regression"]:
                    qa_stats["way_conditional_blocked_24x7"] += 1
            if not w_audit["drivable"]:
                continue
            drivable_way_count += 1
            n_len = len(obj.nodes)
            for i, nr in enumerate(obj.nodes):
                ref = nr.ref
                node_counts[ref] += 2 if (i == 0 or i == n_len - 1) else 1
        elif obj.is_relation():
            if obj.tags.get("type") != "restriction":
                continue
            parsed = extract_restriction_from_relation(obj.tags)
            if parsed["status"] == "qa_unparsed_conditional":
                qa_stats["conditional_downgraded_to_24x7"] += 1
                qa_stats["unparsed_conditional_relations"].append((obj.id, parsed["reason"]))
                continue
            if parsed["status"] == "skip_non_target_vehicle":
                qa_stats["hgv_bus_skipped"] += 1
                continue
            if parsed["status"] != "ok":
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
            if parsed["is_conditional"]:
                cond_restrictions_cnt += 1
            restrictions.append({
                "restriction": parsed["restriction"],
                "from_ways": from_ways,
                "to_ways": to_ways,
                "via_nodes": via_nodes,
                "via_ways": via_ways,
                "applies_car": parsed["applies_car"],
                "applies_bigbike": parsed["applies_bigbike"],
                "applies_scooter": parsed["applies_scooter"],
                "days": parsed["days"],
                "intervals": parsed["intervals"],
            })

    # Include barrier nodes on drivable ways in split_nodes so links split cleanly at barriers
    barrier_on_roads = {nid for nid in (hard_barrier_nodes | soft_barrier_nodes) if node_counts.get(nid, 0) >= 1}
    split_nodes = {nid for nid, cnt in node_counts.items() if cnt >= 2} | barrier_on_roads
    print(
        f"[Pass 1A] Done in {time.time()-t0:.1f}s: drivable_ways={drivable_way_count:,}, "
        f"split_nodes={len(split_nodes):,}, osm_signals={len(signal_nodes):,}, "
        f"barriers(hard={len(hard_barrier_nodes):,}, soft={len(soft_barrier_nodes):,}), "
        f"osm_restrictions={len(restrictions):,} (conditional={cond_restrictions_cnt:,}, "
        f"hgv_bus_skipped={qa_stats['hgv_bus_skipped']:,}, qa_unparsed={qa_stats['conditional_downgraded_to_24x7']:,})",
        flush=True,
    )
    return split_nodes, signal_nodes, hard_barrier_nodes, soft_barrier_nodes, restrictions, drivable_way_count, qa_stats


class Pass1BBuilder:
    def __init__(
        self,
        split_nodes: set[int],
        signal_nodes: set[int],
        hard_barrier_nodes: set[int] | None = None,
        soft_barrier_nodes: set[int] | None = None,
    ):
        self.split_nodes = split_nodes
        self.signal_nodes = signal_nodes
        self.hard_barrier_nodes = hard_barrier_nodes or set()
        self.soft_barrier_nodes = soft_barrier_nodes or set()
        self.osm_nid_to_id: dict[int, int] = {}
        self.nodes: list[tuple[int, int, float, float]] = []  # (x97, y97, lon, lat)
        self.links: list[dict] = []
        self.way_to_links: dict[int, list[tuple[int, int, int]]] = {}  # osm_way_id -> [(link_id, u_id, v_id)]
        self.max_seg_len_m = 2500.0

    def _intern_node(self, osm_nid: int, lon: float, lat: float) -> int:
        nid = self.osm_nid_to_id.get(osm_nid) if osm_nid > 0 else None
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
            # Gate 1 Condition #6: Hard physical barriers (bollard/block/locked gate — NOT kerb!) disconnect
            # graph topology by minting unshared endpoint node IDs, while keeping both sides reachable as dead ends.
            u_id = self._intern_node(-1 if u_osm in self.hard_barrier_nodes else u_osm, u_lon, u_lat)
            v_id = self._intern_node(-1 if v_osm in self.hard_barrier_nodes else v_osm, v_lon, v_lat)
            if u_id == v_id and len(sub_pts) < 3:
                continue

            sig_fwd = 1 if v_osm in self.signal_nodes else 0
            sig_bwd = 1 if u_osm in self.signal_nodes else 0
            if meta["oneway"] == "forward":
                sig_bwd = 0
            elif meta["oneway"] == "backward":
                sig_fwd = 0

            road_form_eff = meta["road_form"]
            spd_fwd_eff = meta["speed_fwd_kmh"]
            spd_bwd_eff = meta["speed_bwd_kmh"]
            touches_soft_gate = (u_osm in self.soft_barrier_nodes) or (v_osm in self.soft_barrier_nodes)
            if (
                touches_soft_gate
                and meta["road_class"] in ("lane", "track", "alley")
                and road_form_eff == "normal"
                and not meta["is_elevated"]
                and not meta["is_ramp"]
            ):
                road_form_eff = "restricted_lane"
                spd_fwd_eff = min(spd_fwd_eff, 15)
                spd_bwd_eff = min(spd_bwd_eff, 15)

            lid = len(self.links)
            link = {
                "link_id": lid,
                "from_node": u_id,
                "to_node": v_id,
                "name": meta["name"],
                "name_norm": meta["name_norm"],
                "route_ref": meta["route_ref"],
                "road_class": meta["road_class"],
                "road_form": road_form_eff,
                "oneway": meta["oneway"],
                "length_m": max(1, min(65535, int(round(total_len)))),
                "speed_fwd_kmh": spd_fwd_eff,
                "speed_bwd_kmh": spd_bwd_eff,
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
                "osm_highway": meta.get("osm_highway", ""),
                "osm_access_restricted": meta.get("osm_access_restricted", False),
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
            self.add_link(l)

    def add_link(self, l: dict) -> None:
        inv = 1.0 / self.cell_m
        lid = l["link_id"]
        pts = l["pts97"]
        if len(pts) < 2:
            return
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
        require_is_ramp: bool | None = None,
        max_length_m: int | None = None,
        min_length_m: int | None = None,
        skip_removed: bool = True,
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
                    if skip_removed and l.get("_removed_from_graph"):
                        continue
                    if allowed_classes is not None and l["road_class"] not in allowed_classes:
                        continue
                    if forbid_classes is not None and l["road_class"] in forbid_classes:
                        continue
                    if require_scooter is not None and bool(l["allow_scooter"]) != require_scooter:
                        continue
                    if require_is_ramp is not None and bool(l.get("is_ramp", 0)) != require_is_ramp:
                        continue
                    if max_length_m is not None and int(l.get("length_m", 0)) > max_length_m:
                        continue
                    if min_length_m is not None and int(l.get("length_m", 0)) < min_length_m:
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
    campus_hospital_polys: list[tuple[str, tuple[float, float, float, float], list[list[list[tuple[float, float]]]]]] = []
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
            if land_cls in ("school", "hospital"):
                campus_hospital_polys.append((land_cls, bb, polys))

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
        f"detail_basemap_polygons={len(basemap_detail_rows):,} ({dict(bm_counts)}), "
        f"service_areas={len(service_area_polys):,}, campus_hospital={len(campus_hospital_polys):,}",
        flush=True,
    )
    return admin_rows, basemap_detail_rows, service_area_polys, campus_hospital_polys


def tag_osm_campus_and_hospital_links(
    links: list[dict],
    campus_hospital_polys: list[tuple[str, tuple[float, float, float, float], list[list[list[tuple[float, float]]]]]],
) -> dict:
    """Tag internal university/school/hospital campus roads as road_form='restricted_lane' + <=15 km/h.

    Gate 1 Condition #5 strict guardrails (prevents sealing legitimate public municipal roads):
      1. NEVER tag `collector` (frc=6) or higher arterial/major/minor roads!
      2. For `local` (frc=7) inside a campus/hospital polygon, ONLY tag if:
         - osm_highway in ('service', 'track', 'living_street'), OR
         - explicit restricted access tag (`osm_access_restricted == True`), OR
         - unnamed AND no route_ref (`not name_norm and not route_ref`).
         Named public `residential`/`unclassified` streets with no restricted access tag are NEVER modified!
      3. Log first 50 named links tagged as restricted_lane for QA audit, and assert
         `named_public_collector_marked_restricted == 0`.
    """
    stats = {
        "tagged_total": 0,
        "tagged_by_class": {},
        "named_tagged_sample_50": [],
        "named_public_collector_marked_restricted": 0,
    }
    if not campus_hospital_polys:
        return stats

    grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
    for idx, (_lc, bb, _polys) in enumerate(campus_hospital_polys):
        gx0, gx1 = int(math.floor(bb[0] * 200.0)), int(math.floor(bb[1] * 200.0))
        gy0, gy1 = int(math.floor(bb[2] * 200.0)), int(math.floor(bb[3] * 200.0))
        for gx in range(gx0, gx1 + 1):
            for gy in range(gy0, gy1 + 1):
                grid[(gx, gy)].append(idx)

    def _pt_in_campus(lon: float, lat: float) -> bool:
        cands = grid.get((int(math.floor(lon * 200.0)), int(math.floor(lat * 200.0))))
        if not cands:
            return False
        for idx in cands:
            _lc, bb, polys = campus_hospital_polys[idx]
            if bb[0] <= lon <= bb[1] and bb[2] <= lat <= bb[3]:
                if point_in_polys(lon, lat, polys):
                    return True
        return False

    by_cls = collections.Counter()
    for l in links:
        rc = l.get("road_class", "")
        # Strict Condition #5: NEVER touch collector (frc=6) or higher classes!
        if rc not in ("local", "alley", "lane", "track"):
            continue
        if l.get("road_form") != "normal" or l.get("is_elevated") or l.get("is_tunnel") or l.get("is_ramp"):
            continue
        if rc == "local":
            is_minor_hw = l.get("osm_highway", "") in ("service", "track", "living_street")
            is_acc_restr = bool(l.get("osm_access_restricted", False))
            is_unnamed_unref = (not l.get("name_norm") and not l.get("route_ref"))
            if not (is_minor_hw or is_acc_restr or is_unnamed_unref):
                continue

        coords = l.get("coords") or []
        if len(coords) < 2:
            continue
        mid_i = max(1, len(coords) // 2)
        mx = 0.5 * (coords[mid_i - 1][0] + coords[mid_i][0])
        my = 0.5 * (coords[mid_i - 1][1] + coords[mid_i][1])
        inside = _pt_in_campus(mx, my)
        # Also catch short unnamed campus gate aprons (<= 30m, non-signalized crossing) touching campus interior
        if (
            not inside
            and rc == "lane"
            and not l.get("name_norm")
            and l.get("length_m", 0) <= 30
            and not (l.get("signal_fwd") and l.get("signal_bwd"))
        ):
            inside = _pt_in_campus(coords[0][0], coords[0][1]) or _pt_in_campus(coords[-1][0], coords[-1][1])
        if not inside:
            continue

        l["road_form"] = "restricted_lane"
        l["speed_fwd_kmh"] = min(int(l.get("speed_fwd_kmh", 15)), 15)
        l["speed_bwd_kmh"] = min(int(l.get("speed_bwd_kmh", 15)), 15)
        stats["tagged_total"] += 1
        by_cls[rc] += 1
        nm = l.get("name", "")
        if nm and len(stats["named_tagged_sample_50"]) < 50:
            stats["named_tagged_sample_50"].append({
                "link_id": l.get("link_id"),
                "name": nm,
                "road_class": rc,
                "osm_highway": l.get("osm_highway", ""),
                "osm_access_restricted": bool(l.get("osm_access_restricted", False)),
            })

    stats["tagged_by_class"] = dict(by_cls)
    print(
        f"[Campus/Hospital] Tagged {stats['tagged_total']:,} links inside {len(campus_hospital_polys):,} "
        f"school/hospital polygons ({stats['tagged_by_class']}); named_sample={len(stats['named_tagged_sample_50'])}",
        flush=True,
    )
    if stats["named_tagged_sample_50"]:
        preview = ", ".join(f"{x['name']}({x['road_class']})" for x in stats["named_tagged_sample_50"][:15])
        print(f"  [Campus/Hospital QA] First named restricted links: {preview}", flush=True)
    return stats


def run_build_qa_gate(qa_stats: dict, campus_stats: dict | None = None) -> None:
    """Hard Build QA Gate (Gate 1 Condition #1 & #5):
    Aborts build (sys.exit(1)) if ANY conditional/timed restriction was silently downgraded to 24/7,
    if any way `:conditional` caused a 24/7 drivability drop, or if any named public collector was restricted.
    """
    downgraded = int(qa_stats.get("conditional_downgraded_to_24x7", 0))
    way_blocked = int(qa_stats.get("way_conditional_blocked_24x7", 0))
    col_marked = int((campus_stats or {}).get("named_public_collector_marked_restricted", 0))
    if downgraded > 0 or way_blocked > 0 or col_marked > 0:
        print(
            f"[QA GATE FAILED] conditional_downgraded_to_24x7={downgraded}, "
            f"way_conditional_blocked_24x7={way_blocked}, "
            f"named_public_collector_marked_restricted={col_marked}",
            file=sys.stderr,
            flush=True,
        )
        for rid, reason in (qa_stats.get("unparsed_conditional_relations") or [])[:20]:
            print(f"  unparsed rel/{rid}: {reason}", file=sys.stderr, flush=True)
        sys.exit(1)
    print(
        f"[QA GATE PASS] conditional_downgraded_to_24x7=0, way_conditional_blocked_24x7=0, "
        f"named_public_collector_marked_restricted=0 (way_conditionals_audited={qa_stats.get('way_conditional_audited', 0):,})",
        flush=True,
    )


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

    # 13. Lane connections migration — LEGACY-PRIMARY v29 (atomic approach grouping, parallel fast/slow lane shift,
    #     freeway/expressway gore-node corridor tracking, strict car/oneway/TR/ramp-bridge & geometric arrow hygiene!)
    lanes_out, lc_stats = migrate_lane_connections_from_legacy(
        lcur=lcur,
        links=links,
        adj=adj,
        leg_geom_mini=leg_geom_mini,
        leg_lane_flags=leg_lane_flags,
        leg_to_osm=leg_to_osm,
        map_legacy_exit_end=map_legacy_exit_end,
        osm_fallback_lanes=osm_lanes,
        car_no_turns=set(),
    )
    stats["lane_connections_migrated"] = lc_stats["migrated"]
    stats["lane_connections_multihop"] = lc_stats["multihop"]
    stats["lane_connections_osm_fallback"] = lc_stats["osm_fallback"]
    print(
        f"[Migrate] Legacy-primary lane connections v29: migrated={lc_stats['migrated']:,} "
        f"(multi-hop={lc_stats['multihop']:,}, links={lc_stats['unique_links']:,}, "
        f"hwy_gore_aligned={lc_stats['hwy_gore_aligned']:,}, parallel_merged={lc_stats['parallel_merged']:,}), "
        f"osm_fallback=+{lc_stats['osm_fallback']:,}, total={len(lanes_out):,} in {lc_stats['elapsed_s']:.1f}s",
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
    nodes: list[tuple] | None = None,
    time_windows: list[tuple] | None = None,
) -> tuple[list[tuple], list[tuple], int]:
    if not overrides_path or not os.path.exists(overrides_path):
        return hooks_list, turn_restrictions, 0
    with open(overrides_path, "r", encoding="utf-8") as f:
        cfg = json.load(f)

    def _polyline_len_m(pts97: list[tuple[float, float]]) -> int:
        tot = 0.0
        for i in range(len(pts97) - 1):
            tot += math.hypot(pts97[i + 1][0] - pts97[i][0], pts97[i + 1][1] - pts97[i][1])
        return max(1, int(round(tot)))

    def _split_coords_at_xy(coords: list[tuple[float, float]], pts97: list[tuple[float, float]], x: float, y: float):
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
            t = max(0.0, min(1.0, ((x - x0) * dx + (y - y0) * dy) / l2))
            px, py = x0 + t * dx, y0 + t * dy
            d2 = (x - px) ** 2 + (y - py) ** 2
            if d2 < best_d2:
                best_d2 = d2
                best_i = i
                best_t = t
        lon0, lat0 = coords[best_i]
        lon1, lat1 = coords[best_i + 1]
        mlon = lon0 + best_t * (lon1 - lon0)
        mlat = lat0 + best_t * (lat1 - lat0)
        mx, my = wgs84_to_twd97(mlon, mlat)
        c1 = list(coords[: best_i + 1]) + [(mlon, mlat)]
        c2 = [(mlon, mlat)] + list(coords[best_i + 1 :])
        p1 = list(pts97[: best_i + 1]) + [(mx, my)]
        p2 = [(mx, my)] + list(pts97[best_i + 1 :])
        return (mlon, mlat, mx, my), c1, p1, c2, p2

    # Build fast spatial node lookup only if topology edits are present
    node_grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
    if nodes is not None and (cfg.get("split_links") or cfg.get("added_links")):
        for nid, (nx, ny, _nlon, _nlat) in enumerate(nodes):
            node_grid[(int(math.floor(nx / 50.0)), int(math.floor(ny / 50.0)))].append(nid)

    def _find_or_create_node(lon: float, lat: float, snap_m: float = 12.0, allow_split: bool = False) -> int:
        assert nodes is not None
        x97, y97 = wgs84_to_twd97(lon, lat)
        gx, gy = int(math.floor(x97 / 50.0)), int(math.floor(y97 / 50.0))
        best_nid = -1
        best_d = snap_m
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for nid in node_grid.get((gx + dx, gy + dy), ()):
                    nx, ny, _, _ = nodes[nid]
                    d = math.hypot(nx - x97, ny - y97)
                    if d <= best_d:
                        best_d = d
                        best_nid = nid
        if best_nid >= 0:
            return best_nid
        if allow_split:
            m = sidx.match_link(x97, y97, heading=None, max_dist_m=snap_m, max_angle_deg=180.0)
            if m:
                split_nid = _split_link_by_id(m[0], x97, y97)
                if split_nid is not None:
                    return split_nid
        nid = len(nodes)
        nodes.append((int(round(x97)), int(round(y97)), lon, lat))
        node_grid[(gx, gy)].append(nid)
        return nid

    def _split_link_by_id(lid: int, x97: float, y97: float) -> int | None:
        if nodes is None or lid < 0 or lid >= len(links):
            return None
        l = links[lid]
        if len(l["coords"]) < 2:
            return None
        (mlon, mlat, mx, my), c1, p1, c2, p2 = _split_coords_at_xy(l["coords"], l["pts97"], x97, y97)
        if _polyline_len_m(p1) < 2 or _polyline_len_m(p2) < 2:
            return None
        mid_nid = len(nodes)
        nodes.append((int(round(mx)), int(round(my)), mlon, mlat))
        node_grid[(int(math.floor(mx / 50.0)), int(math.floor(my / 50.0)))].append(mid_nid)
        orig_to = l["to_node"]
        new_lid = len(links)
        l2 = dict(l)
        l2["link_id"] = new_lid
        l2["from_node"] = mid_nid
        l2["to_node"] = orig_to
        l2["coords"] = c2
        l2["pts97"] = p2
        l2["length_m"] = _polyline_len_m(p2)
        l["to_node"] = mid_nid
        l["coords"] = c1
        l["pts97"] = p1
        l["length_m"] = _polyline_len_m(p1)
        links.append(l2)
        sidx.add_link(l)
        sidx.add_link(l2)
        return mid_nid

    applied = 0

    # 1. Explicit link splits (topology)
    if nodes is not None:
        for rule in cfg.get("split_links", []):
            if not rule.get("enabled", True):
                continue
            x97, y97 = wgs84_to_twd97(float(rule["lon"]), float(rule["lat"]))
            m = sidx.match_link(
                x97, y97,
                heading=float(rule["heading_deg"]) if rule.get("heading_deg") is not None else None,
                max_dist_m=float(rule.get("radius_m", 25.0)),
                max_angle_deg=45.0,
            )
            if m and _split_link_by_id(m[0], x97, y97) is not None:
                applied += 1

    # 2. Newly drawn roads / ramps / connectors
    if nodes is not None:
        for rule in cfg.get("added_links", []):
            if not rule.get("enabled", True):
                continue
            raw_coords = rule.get("coords") or []
            if len(raw_coords) < 2:
                continue
            coords = [(float(pt[0]), float(pt[1])) for pt in raw_coords]
            snap_m = float(rule.get("snap_radius_m", 12.0))
            auto_split = bool(rule.get("auto_split_on_snap", True))
            u_nid = _find_or_create_node(coords[0][0], coords[0][1], snap_m=snap_m, allow_split=auto_split)
            v_nid = _find_or_create_node(coords[-1][0], coords[-1][1], snap_m=snap_m, allow_split=auto_split)
            if u_nid == v_nid:
                continue
            coords[0] = (nodes[u_nid][2], nodes[u_nid][3])
            coords[-1] = (nodes[v_nid][2], nodes[v_nid][3])
            pts97 = [wgs84_to_twd97(lon, lat) for lon, lat in coords]
            new_lid = len(links)
            rc = str(rule.get("road_class", "local"))
            rf = str(rule.get("road_form", "normal"))
            spd_f = int(rule.get("speed_fwd_kmh", 40))
            spd_b = int(rule.get("speed_bwd_kmh", spd_f))
            new_link = {
                "link_id": new_lid,
                "from_node": u_nid,
                "to_node": v_nid,
                "name": str(rule.get("name", "")),
                "route_ref": str(rule.get("route_ref", "")),
                "road_class": rc,
                "road_form": rf,
                "oneway": str(rule.get("oneway", "both")),
                "length_m": _polyline_len_m(pts97),
                "speed_fwd_kmh": spd_f,
                "speed_bwd_kmh": spd_b,
                "allow_car": int(rule.get("allow_car", 1)),
                "allow_bigbike": int(rule.get("allow_bigbike", 1)),
                "allow_scooter": int(rule.get("allow_scooter", 1)),
                "is_elevated": int(rule.get("is_elevated", 0)),
                "is_tunnel": int(rule.get("is_tunnel", 0)),
                "is_ramp": int(rule.get("is_ramp", 0)),
                "signal_fwd": int(rule.get("signal_fwd", 0)),
                "signal_bwd": int(rule.get("signal_bwd", 0)),
                "freeway_connected": int(rule.get("freeway_connected", 0)),
                "width_level": int(rule.get("width_level", 2)),
                "height_limit_m": float(rule.get("height_limit_m", 0.0)),
                "weight_limit_t": float(rule.get("weight_limit_t", 0.0)),
                "traffic_tracked_fwd": 0,
                "traffic_tracked_bwd": 0,
                "traffic_region_tier": 0,
                "traffic_profile_slot": 0,
                "coords": coords,
                "pts97": pts97,
            }
            links.append(new_link)
            sidx.add_link(new_link)
            applied += 1

    # 3. Geometry overrides for existing links
    for rule in cfg.get("geometry_overrides", []):
        if not rule.get("enabled", True):
            continue
        new_coords = rule.get("new_coords") or []
        if len(new_coords) < 2:
            continue
        x97, y97 = wgs84_to_twd97(float(rule["lon"]), float(rule["lat"]))
        m = sidx.match_link(
            x97, y97,
            heading=float(rule["heading_deg"]) if rule.get("heading_deg") is not None else None,
            max_dist_m=float(rule.get("radius_m", 35.0)),
            max_angle_deg=45.0,
        )
        if not m:
            continue
        l = links[m[0]]
        coords = [(float(pt[0]), float(pt[1])) for pt in new_coords]
        pts97 = [wgs84_to_twd97(lon, lat) for lon, lat in coords]
        l["coords"] = coords
        l["pts97"] = pts97
        l["length_m"] = _polyline_len_m(pts97)
        sidx.add_link(l)
        applied += 1

    # 4. Deleted / closed links (with require_is_ramp / max_length_m / min_length_m / remove_from_graph guards)
    def _match_guarded_link(rule: dict, default_radius_m: float = 30.0) -> int | None:
        req_ramp = rule.get("require_is_ramp")
        if req_ramp is not None:
            req_ramp = bool(req_ramp)
        max_len = int(rule["max_length_m"]) if rule.get("max_length_m") is not None else None
        min_len = int(rule["min_length_m"]) if rule.get("min_length_m") is not None else None
        max_ang = float(rule.get("max_angle_deg", 45.0))
        rad_m = float(rule.get("radius_m", default_radius_m))
        hdg = float(rule["heading_deg"]) if rule.get("heading_deg") is not None else None
        has_xy = rule.get("lon") is not None and rule.get("lat") is not None
        x97, y97 = wgs84_to_twd97(float(rule["lon"]), float(rule["lat"])) if has_xy else (0.0, 0.0)

        hint = rule.get("link_id_hint")
        if hint is not None:
            h_idx = int(hint)
            if 0 <= h_idx < len(links):
                cand = links[h_idx]
                if not cand.get("_removed_from_graph"):
                    ok = True
                    if req_ramp is not None and bool(cand.get("is_ramp", 0)) != req_ramp:
                        ok = False
                    if max_len is not None and int(cand.get("length_m", 0)) > max_len:
                        ok = False
                    if min_len is not None and int(cand.get("length_m", 0)) < min_len:
                        ok = False
                    if ok and has_xy and cand.get("pts97"):
                        dist, _off, brg_fwd = sidx._project_point_to_link(x97, y97, cand["pts97"])
                        if dist > rad_m:
                            ok = False
                        elif hdg is not None:
                            ad_fwd = angle_diff_deg(hdg, brg_fwd)
                            ad_bwd = angle_diff_deg(hdg, (brg_fwd + 180.0) % 360.0) if cand.get("oneway") != "forward" else 999.0
                            if min(ad_fwd, ad_bwd) > max_ang:
                                ok = False
                    if ok:
                        return h_idx

        if not has_xy:
            return None
        m = sidx.match_link(
            x97, y97,
            heading=hdg,
            max_dist_m=rad_m,
            max_angle_deg=max_ang,
            require_is_ramp=req_ramp,
            max_length_m=max_len,
            min_length_m=min_len,
        )
        return m[0] if m else None

    for rule in cfg.get("deleted_links", []):
        if not rule.get("enabled", True):
            continue
        lid = _match_guarded_link(rule, default_radius_m=30.0)
        if lid is None:
            continue
        l = links[lid]
        l["oneway"] = "closed"
        l["allow_car"] = 0
        l["allow_bigbike"] = 0
        l["allow_scooter"] = 0
        if rule.get("remove_from_graph", False):
            l["_removed_from_graph"] = True
        applied += 1

    # 5. Link attribute overrides
    _ALLOWED_LINK_FIELDS = {
        "name", "route_ref",
        "allow_car", "allow_bigbike", "allow_scooter",
        "speed_fwd_kmh", "speed_bwd_kmh",
        "road_class", "road_form", "oneway",
        "is_elevated", "is_tunnel", "is_ramp",
        "signal_fwd", "signal_bwd", "freeway_connected",
        "width_level", "height_limit_m", "weight_limit_t",
    }
    for rule in cfg.get("link_overrides", []):
        if not rule.get("enabled", True):
            continue
        x97, y97 = wgs84_to_twd97(float(rule["lon"]), float(rule["lat"]))
        m = sidx.match_link(
            x97, y97,
            heading=float(rule["heading_deg"]) if rule.get("heading_deg") is not None else None,
            max_dist_m=float(rule.get("radius_m", 35.0)),
            max_angle_deg=45.0,
        )
        if not m:
            continue
        l = links[m[0]]
        for k, v in rule.get("set", {}).items():
            if k in _ALLOWED_LINK_FIELDS:
                l[k] = v
        applied += 1

    # 6. Scooter 2-stage left turns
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
            ml = sidx.match_link(x97, y97, heading=float(rule["heading_deg"]), max_dist_m=float(rule.get("radius_m", 35.0)), max_angle_deg=45.0)
            if ml:
                m = (ml[0], ml[1])
        if not m:
            continue
        action = rule.get("action", "add")
        if action == "remove":
            hook_map.pop(m, None)
        else:
            hook_map[m] = "custom_override"
        applied += 1
    hooks_out = [(lid, d, src) for (lid, d), src in sorted(hook_map.items())]

    # 7. Turn restriction removals
    tr_work = list(turn_restrictions)
    for rule in cfg.get("turn_restriction_removals", []):
        if not rule.get("enabled", True):
            continue
        pts = rule.get("links")
        if pts and len(pts) >= 2:
            matched_tokens = []
            for p in pts:
                px, py = wgs84_to_twd97(float(p["lon"]), float(p["lat"]))
                mp = sidx.match_link(px, py, float(p["heading_deg"]), max_dist_m=40.0, max_angle_deg=45.0)
                if not mp:
                    matched_tokens = []
                    break
                matched_tokens.append(f"{'+' if mp[1] == 'forward' else '-'}{mp[0]}")
            if matched_tokens:
                target_path = ",".join(matched_tokens)
                before = len(tr_work)
                tr_work = [r for r in tr_work if r[1] != target_path]
                if len(tr_work) < before:
                    applied += 1
        elif "from_lon" in rule and "to_lon" in rule:
            fx, fy = wgs84_to_twd97(float(rule["from_lon"]), float(rule["from_lat"]))
            tx, ty = wgs84_to_twd97(float(rule["to_lon"]), float(rule["to_lat"]))
            mf = sidx.match_link(fx, fy, float(rule["from_heading_deg"]), max_dist_m=40.0, max_angle_deg=45.0)
            mt = sidx.match_link(tx, ty, float(rule["to_heading_deg"]), max_dist_m=40.0, max_angle_deg=45.0)
            if mf and mt:
                ftok = f"{'+' if mf[1] == 'forward' else '-'}{mf[0]}"
                ttok = f"{'+' if mt[1] == 'forward' else '-'}{mt[0]}"
                before = len(tr_work)
                tr_work = [r for r in tr_work if not (r[1].startswith(ftok + ",") and r[1].endswith("," + ttok))]
                if len(tr_work) < before:
                    applied += 1

    # 8. Turn restrictions (2-link or multi-hop + optional time windows)
    tw_lookup: dict[tuple[str, str, str, str], int] = {}
    next_tw_id = 0
    if time_windows is not None:
        for wid, df, dt, tf, tt in time_windows:
            tw_lookup[(df, dt, tf, tt)] = int(wid)
            if int(wid) >= next_tw_id:
                next_tw_id = int(wid) + 1

    def _intern_time_window(df: str, dt: str, tf: str, tt: str) -> str:
        nonlocal next_tw_id
        if time_windows is None:
            return ""
        key = (df, dt, tf, tt)
        if key in tw_lookup:
            return str(tw_lookup[key])
        wid = next_tw_id
        next_tw_id += 1
        tw_lookup[key] = wid
        time_windows.append((wid, df, dt, tf, tt))
        return str(wid)

    for rule in cfg.get("turn_restrictions", []):
        if not rule.get("enabled", True):
            continue
        path = ""
        pts = rule.get("links")
        if pts and len(pts) >= 2:
            tokens = []
            for p in pts:
                px, py = wgs84_to_twd97(float(p["lon"]), float(p["lat"]))
                mp = sidx.match_link(px, py, float(p["heading_deg"]), max_dist_m=40.0, max_angle_deg=45.0)
                if not mp:
                    tokens = []
                    break
                tokens.append(f"{'+' if mp[1] == 'forward' else '-'}{mp[0]}")
            if tokens:
                path = ",".join(tokens)
        elif "from_lon" in rule and "to_lon" in rule:
            fx, fy = wgs84_to_twd97(float(rule["from_lon"]), float(rule["from_lat"]))
            tx, ty = wgs84_to_twd97(float(rule["to_lon"]), float(rule["to_lat"]))
            mf = sidx.match_link(fx, fy, float(rule["from_heading_deg"]), max_dist_m=40.0, max_angle_deg=45.0)
            mt = sidx.match_link(tx, ty, float(rule["to_heading_deg"]), max_dist_m=40.0, max_angle_deg=45.0)
            if mf and mt:
                path = f"{'+' if mf[1] == 'forward' else '-'}{mf[0]},{'+' if mt[1] == 'forward' else '-'}{mt[0]}"
        if not path:
            continue
        tw_ids_list = []
        for tw in rule.get("time_windows", []):
            wid_s = _intern_time_window(
                str(tw.get("date_from", "01-01")),
                str(tw.get("date_to", "12-31")),
                str(tw.get("time_from", "00:00")),
                str(tw.get("time_to", "24:00")),
            )
            if wid_s:
                tw_ids_list.append(wid_s)
        tw_ids_str = ",".join(tw_ids_list) if tw_ids_list else str(rule.get("time_window_ids", ""))
        tr_work.append((
            str(rule.get("rule_type", "no_turn")),
            path,
            int(rule.get("applies_car", 1)),
            int(rule.get("applies_bigbike", 1)),
            int(rule.get("applies_scooter", 1)),
            str(rule.get("days", "all")),
            tw_ids_str,
            "custom_override",
        ))
        applied += 1

    print(f"[Overrides] Applied {applied} active rules from {overrides_path}", flush=True)
    return hooks_out, tr_work, applied


def apply_lane_connection_overrides(
    overrides_path: str,
    links: list[dict],
    sidx: OsmSpatialIndex,
    lanes_rows: list[tuple],
) -> tuple[list[tuple], int]:
    """Prune lane_connections belonging to remove_from_graph links and apply lane_connection_overrides."""
    removed_lids = {l["link_id"] for l in links if l.get("_removed_from_graph")}
    out_lanes = [r for r in lanes_rows if int(r[0]) not in removed_lids]
    if not overrides_path or not os.path.exists(overrides_path):
        return out_lanes, 0
    with open(overrides_path, "r", encoding="utf-8") as f:
        cfg = json.load(f)

    rules = [r for r in cfg.get("lane_connection_overrides", []) if r.get("enabled", True)]
    if not rules:
        return out_lanes, 0

    def _resolve_link_ref(spec: dict, default_rad: float = 25.0) -> int | None:
        has_xy = spec.get("lon") is not None and spec.get("lat") is not None
        rad_m = float(spec.get("radius_m", default_rad))
        hdg = float(spec["heading_deg"]) if spec.get("heading_deg") is not None else None
        max_ang = float(spec.get("max_angle_deg", 45.0))
        x97, y97 = wgs84_to_twd97(float(spec["lon"]), float(spec["lat"])) if has_xy else (0.0, 0.0)

        hint = spec.get("link_id_hint")
        if hint is not None:
            h_idx = int(hint)
            if 0 <= h_idx < len(links) and not links[h_idx].get("_removed_from_graph"):
                cand = links[h_idx]
                ok = True
                if has_xy and cand.get("pts97"):
                    dist, _off, brg_fwd = sidx._project_point_to_link(x97, y97, cand["pts97"])
                    if dist > rad_m:
                        ok = False
                    elif hdg is not None:
                        ad_fwd = angle_diff_deg(hdg, brg_fwd)
                        ad_bwd = angle_diff_deg(hdg, (brg_fwd + 180.0) % 360.0) if cand.get("oneway") != "forward" else 999.0
                        if min(ad_fwd, ad_bwd) > max_ang:
                            ok = False
                if ok:
                    return h_idx

        if not has_xy:
            return None
        m = sidx.match_link(x97, y97, heading=hdg, max_dist_m=rad_m, max_angle_deg=max_ang)
        return m[0] if m else None

    applied = 0
    for rule in rules:
        from_lid = _resolve_link_ref(rule, default_rad=25.0)
        if from_lid is None:
            continue
        conns_spec = rule.get("connections") or []
        resolved_rows = []
        for cspec in conns_spec:
            to_ids: list[int] = []
            to_pts = cspec.get("to_links") or []
            hint_csv = str(cspec.get("to_link_ids_hint") or cspec.get("to_link_ids") or "").strip()
            hint_ids = [int(x.strip()) for x in hint_csv.split(",") if x.strip().isdigit()]

            if to_pts:
                for idx, tp in enumerate(to_pts):
                    tp_spec = dict(tp)
                    if idx < len(hint_ids) and "link_id_hint" not in tp_spec:
                        tp_spec["link_id_hint"] = hint_ids[idx]
                    tlid = _resolve_link_ref(tp_spec, default_rad=25.0)
                    if tlid is None:
                        to_ids = []
                        break
                    to_ids.append(tlid)
            elif hint_ids:
                if all(0 <= x < len(links) and not links[x].get("_removed_from_graph") for x in hint_ids):
                    to_ids = hint_ids

            if not to_ids:
                continue
            resolved_rows.append((
                from_lid,
                int(cspec["first_lane"]),
                int(cspec["lane_count"]),
                str(cspec["lane_arrows"]),
                ",".join(str(x) for x in to_ids),
                "custom_override",
            ))

        if not resolved_rows:
            continue
        if rule.get("replace_existing", True):
            out_lanes = [r for r in out_lanes if int(r[0]) != from_lid]
        out_lanes.extend(resolved_rows)
        applied += 1

    if applied:
        print(f"[Overrides] Applied {applied} lane_connection_overrides from {overrides_path}", flush=True)
    return out_lanes, applied


def _camera_matches_override_rule(
    cid: int,
    ctype: str,
    hdg: float | None,
    lon: float,
    lat: float,
    rule: dict,
) -> bool:
    """Match an enforcement_cameras record against a camera_overrides rule (spatial + optional type/heading)."""
    req_type = str(rule.get("camera_type") or "").strip()
    if req_type and ctype != req_type:
        return False
    req_hdg = rule.get("heading_deg")
    if req_hdg is not None and hdg is not None:
        ang_diff = abs((float(hdg) - float(req_hdg) + 180.0) % 360.0 - 180.0)
        if ang_diff > float(rule.get("max_angle_deg", 45.0)):
            return False
    if rule.get("lat") is not None and rule.get("lon") is not None:
        radius_m = float(rule.get("radius_m", 25.0))
        rx, ry = wgs84_to_twd97(float(rule["lon"]), float(rule["lat"]))
        cx, cy = wgs84_to_twd97(float(lon), float(lat))
        return math.hypot(cx - rx, cy - ry) <= radius_m
    hint = rule.get("camera_id_hint")
    return hint is not None and int(cid) == int(hint)


def apply_camera_overrides(
    overrides_path: str,
    cameras_rows: list[tuple],
) -> tuple[list[tuple], int]:
    """Apply `camera_overrides` (schema v2) to in-memory `enforcement_cameras` tuples before DB write."""
    if not overrides_path or not os.path.exists(overrides_path) or not cameras_rows:
        return cameras_rows, 0
    with open(overrides_path, "r", encoding="utf-8") as f:
        cfg = json.load(f)
    rules = [r for r in cfg.get("camera_overrides", []) if r.get("enabled", True)]
    if not rules:
        return cameras_rows, 0

    delete_rules = [r for r in rules if str(r.get("action", "")).lower() == "delete"]
    if not delete_rules:
        return cameras_rows, 0

    kept: list[tuple] = []
    removed = 0
    for row in cameras_rows:
        # Tuple layout: (cid, ctype, lid, dir, off, spd, slen, paired, hdg, rname, tags, label, src, upd, gblob)
        cid, ctype = int(row[0]), str(row[1] or "")
        hdg = row[8]
        pt = decode_point(row[14])
        if pt is None:
            kept.append(row)
            continue
        lon, lat = pt
        should_delete = any(
            _camera_matches_override_rule(cid, ctype, hdg, lon, lat, rule)
            for rule in delete_rules
        )
        if should_delete:
            removed += 1
        else:
            kept.append(row)

    if removed > 0:
        print(f"[Overrides] Applied camera_overrides: removed {removed} camera(s) via {len(delete_rules)} delete rule(s)", flush=True)
    return kept, removed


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


def migrate_lane_connections_from_legacy(
    lcur: sqlite3.Cursor,
    links: list[dict],
    adj: dict[int, list[tuple[int, bool, int, float]]],
    leg_geom_mini: dict[int, tuple[float, float, float, float, float, float, str]],
    leg_lane_flags: dict[int, tuple[int, int, int, int]],
    leg_to_osm: dict[int, tuple[int, bool]],
    map_legacy_exit_end,
    osm_fallback_lanes: list[tuple],
    car_no_turns: set[tuple[int, ...]] | None = None,
    leg_road_class: dict[int, str] | None = None,
) -> tuple[list[tuple], dict]:
    """Systemic Legacy-Primary lane_connections migration (v29):
    1. Cleans '-' placeholder arrows & groups atomically by (old_from, leg_fwd).
    2. Enforces oneway legality on osm_from & all targets (via directed `adj`).
    3. Aligns freeway/expressway forks (+/- 260m along same highway mainline) to OSM gore nodes.
    4. Strictly respects allow_car / allow_scooter, forbids non-ramp 2-hop ramp-bridge hijacking,
       supports up to 2 short straight crossover stubs (<=36m), forbids self-loops & truncated stubs,
       filters all-day Car turn_restrictions, and rejects geometrically inverted pure L/R/U arrows.
    5. Reconciles multi-source approaches: merges genuine side-by-side parallel fast+slow/slip
       carriageways by shifting right-side lane indices (+M), deduplicates competing longitudinal
       links to the single best Reference source, and rejects gapped or laterally inverted layouts.
    """
    t_lc = time.time()
    no_turns = car_no_turns or set()
    n_links = len(links)

    # Precompute reverse directed adjacency for backward mainline gore-node walking on freeways/expressways
    rev_adj: dict[int, list[tuple[int, bool, int, float]]] = collections.defaultdict(list)
    for l in links:
        rc = l["road_class"]
        if rc not in ("freeway", "expressway") or l["is_ramp"] or not l["allow_car"]:
            continue
        lid = l["link_id"]
        u, v = l["from_node"], l["to_node"]
        pts = l["pts97"]
        if len(pts) < 2:
            continue
        ow = l["oneway"]
        if ow in ("both", "forward"):
            rev_adj[v].append((lid, True, u, bearing_deg(pts[-2][0], pts[-2][1], pts[-1][0], pts[-1][1])))
        if ow in ("both", "backward"):
            rev_adj[u].append((lid, False, v, bearing_deg(pts[1][0], pts[1][1], pts[0][0], pts[0][1])))

    def _sdelta(b1: float, b2: float) -> float:
        d = b2 - b1
        while d > 180.0:
            d -= 360.0
        while d < -180.0:
            d += 360.0
        return d

    def _chord_brg(pts: list[tuple[float, float]], from_start: bool, chord_m: float = 22.0) -> float:
        if len(pts) < 2:
            return -1.0
        if from_start:
            p0 = pts[0]
            acc = 0.0
            for i in range(len(pts) - 1):
                dx = pts[i + 1][0] - pts[i][0]
                dy = pts[i + 1][1] - pts[i][1]
                seg = math.hypot(dx, dy)
                if acc + seg >= chord_m and seg > 1e-6:
                    t = (chord_m - acc) / seg
                    px = pts[i][0] + t * dx
                    py = pts[i][1] + t * dy
                    return bearing_deg(p0[0], p0[1], px, py)
                acc += seg
            return bearing_deg(p0[0], p0[1], pts[-1][0], pts[-1][1])
        else:
            p1 = pts[-1]
            acc = 0.0
            for i in range(len(pts) - 1, 0, -1):
                dx = pts[i][0] - pts[i - 1][0]
                dy = pts[i][1] - pts[i - 1][1]
                seg = math.hypot(dx, dy)
                if acc + seg >= chord_m and seg > 1e-6:
                    t = (chord_m - acc) / seg
                    px = pts[i][0] - t * dx
                    py = pts[i][1] - t * dy
                    return bearing_deg(px, py, p1[0], p1[1])
                acc += seg
            return bearing_deg(pts[0][0], pts[0][1], p1[0], p1[1])

    def _clean_arrow_span(fl: int, cnt: int, arr_s: str) -> tuple[int, int, str] | None:
        if not arr_s or fl < 1 or cnt < 1:
            return None
        toks = [t.strip() for t in arr_s.split("|")]
        if len(toks) != cnt:
            return None
        # Trim leading/trailing '-' placeholder tokens cleanly
        while toks and toks[0] == "-":
            toks.pop(0)
            fl += 1
            cnt -= 1
        while toks and toks[-1] == "-":
            toks.pop()
            cnt -= 1
        if not toks or fl < 1 or (fl + cnt - 1) > 8:
            return None
        for t in toks:
            if not t or any(c not in "LSRU" for c in t):
                return None
        return (fl, cnt, "|".join(toks))

    def _arrow_union_bits(arr_s: str) -> int:
        u = 0
        for ch in arr_s:
            if ch == "L": u |= 1
            elif ch == "S": u |= 2
            elif ch == "R": u |= 4
            elif ch == "U": u |= 8
        return u

    def _tok_bits(tok: str) -> int:
        b = 0
        for ch in tok:
            if ch == "L": b |= 1
            elif ch == "S": b |= 2
            elif ch == "R": b |= 4
            elif ch == "U": b |= 8
        return b

    def _bits_to_tok(b: int) -> str:
        s = ""
        if b & 1: s += "L"
        if b & 2: s += "S"
        if b & 4: s += "R"
        if b & 8: s += "U"
        return s

    def _is_oneway_allowed(lrec: dict, fwd: bool) -> bool:
        ow = lrec["oneway"]
        if fwd:
            return ow in ("both", "forward")
        return ow in ("both", "backward")

    def _align_highway_gore(osm_from: int, osm_fwd: bool, want_ramp: bool) -> tuple[int, bool, bool]:
        """Walk +/- 260m along same freeway/expressway mainline to align with OSM's actual fork node."""
        ol = links[osm_from]
        if ol["road_class"] not in ("freeway", "expressway") or ol["is_ramp"] or not ol["allow_car"]:
            return (osm_from, osm_fwd, False)
        ex_nd = ol["to_node"] if osm_fwd else ol["from_node"]
        outs = [o for o in adj.get(ex_nd, ()) if o[0] != osm_from and links[o[0]]["allow_car"]]
        if len(outs) >= 2:
            return (osm_from, osm_fwd, False)

        best: tuple[float, int, bool] | None = None
        # Walk forward along mainline up to 260m
        cur_lid, cur_fwd, cur_nd = osm_from, osm_fwd, ex_nd
        cur_brg = _chord_brg(ol["pts97"], not cur_fwd, 22.0) if cur_fwd else (_chord_brg(ol["pts97"], True, 22.0) + 180.0) % 360.0
        dist_acc = 0.0
        seen = {cur_lid}
        while dist_acc < 260.0:
            cands = [o for o in adj.get(cur_nd, ()) if o[0] not in seen and links[o[0]]["allow_car"]]
            if len(cands) >= 2:
                has_rmp = any(links[o[0]]["is_ramp"] for o in cands)
                score = dist_acc - (40.0 if (want_ramp and has_rmp) else 0.0)
                if best is None or score < best[0]:
                    best = (score, cur_lid, cur_fwd)
                break
            if len(cands) != 1:
                break
            nlid, nfwd, nnxt, nbrg = cands[0]
            nl = links[nlid]
            if nl["road_class"] not in ("freeway", "expressway") or nl["is_ramp"]:
                break
            if angle_diff_deg(cur_brg, nbrg) > 38.0:
                break
            dist_acc += nl["length_m"]
            seen.add(nlid)
            cur_lid, cur_fwd, cur_nd, cur_brg = nlid, nfwd, nnxt, nbrg

        # Walk backward along mainline up to 260m
        cur_lid, cur_fwd = osm_from, osm_fwd
        cur_nd = ol["from_node"] if cur_fwd else ol["to_node"]
        cur_brg = _chord_brg(ol["pts97"], True, 22.0) if cur_fwd else (_chord_brg(ol["pts97"], False, 22.0) + 180.0) % 360.0
        dist_acc = ol["length_m"]
        seen = {cur_lid}
        while dist_acc < 260.0:
            # Check if cur_nd (exit of previous mainline link) is already a fork!
            prevs = [p for p in rev_adj.get(cur_nd, ()) if p[0] not in seen and angle_diff_deg(cur_brg, p[3]) <= 38.0]
            if not prevs:
                break
            plid, pfwd, pprev, pbrg = min(prevs, key=lambda x: angle_diff_deg(cur_brg, x[3]))
            p_outs = [o for o in adj.get(cur_nd, ()) if o[0] != plid and links[o[0]]["allow_car"]]
            if len(p_outs) >= 2:
                has_rmp = any(links[o[0]]["is_ramp"] for o in p_outs)
                score = dist_acc - (40.0 if (want_ramp and has_rmp) else 0.0)
                if best is None or score < best[0]:
                    best = (score, plid, pfwd)
                break
            dist_acc += links[plid]["length_m"]
            seen.add(plid)
            cur_lid, cur_fwd, cur_nd, cur_brg = plid, pfwd, pprev, pbrg

        if best is not None:
            return (best[1], best[2], True)
        return (osm_from, osm_fwd, False)

    # Step 1: Load & group ALL legacy lane_connections atomically by (old_from, leg_fwd)
    leg_groups: dict[tuple[int, bool], list[tuple[int, int, str, list[int]]]] = collections.defaultdict(list)
    raw_dash_cleaned = 0
    raw_skipped_invalid = 0
    for (old_from, first_lane, lane_cnt, arrows, to_csv) in lcur.execute(
        "SELECT from_link_id, first_lane, lane_count, lane_arrows, to_link_ids FROM lane_connections"
    ):
        gm_from = leg_geom_mini.get(old_from)
        if not gm_from:
            continue
        to_lids = [int(t.strip()) for t in str(to_csv or "").split(",") if t.strip().isdigit()]
        if not to_lids:
            continue
        cleaned = _clean_arrow_span(int(first_lane), int(lane_cnt), str(arrows or ""))
        if cleaned is None:
            raw_skipped_invalid += 1
            continue
        if cleaned[2] != str(arrows or ""):
            raw_dash_cleaned += 1
        f_ux, f_uy, f_vx, f_vy = gm_from[0], gm_from[1], gm_from[2], gm_from[3]
        gm_t0 = leg_geom_mini.get(to_lids[0])
        if gm_t0:
            tux, tuy, tvx, tvy = gm_t0[0], gm_t0[1], gm_t0[2], gm_t0[3]
            d_v = min((f_vx - tux) ** 2 + (f_vy - tuy) ** 2, (f_vx - tvx) ** 2 + (f_vy - tvy) ** 2)
            d_u = min((f_ux - tux) ** 2 + (f_uy - tuy) ** 2, (f_ux - tvx) ** 2 + (f_uy - tvy) ** 2)
            leg_fwd = (d_v <= d_u)
        else:
            leg_fwd = True
        leg_groups[(old_from, leg_fwd)].append((cleaned[0], cleaned[1], cleaned[2], to_lids))

    # Step 2: Map each atomic Reference group to an OSM approach (osm_from, osm_fwd) and walk its target paths
    # osm_approach_groups[(osm_from, osm_fwd)] -> list of group dicts
    osm_approach_groups: dict[tuple[int, bool], list[dict]] = collections.defaultdict(list)
    hwy_gore_aligned_cnt = 0
    rejected_tr = 0
    rejected_angle = 0
    rejected_trunc = 0
    rejected_gapped = 0

    for (old_from, leg_fwd), grp_rows in leg_groups.items():
        gm_from = leg_geom_mini[old_from]
        f_ux, f_uy, f_vx, f_vy, f_brg_u, f_brg_v, f_name = gm_from
        lf_from = leg_lane_flags.get(old_from)
        from_car_leg = bool(lf_from[3]) if lf_from else True
        from_rmp_leg = bool(lf_from[2]) if lf_from else False
        leg_rc = leg_road_class.get(old_from, "") if leg_road_class else ""
        ep_x, ep_y = (f_vx, f_vy) if leg_fwd else (f_ux, f_uy)
        arr_brg = f_brg_v if leg_fwd else (f_brg_u + 180.0) % 360.0

        fm = map_legacy_exit_end(old_from, leg_fwd, wide_named=bool(f_name))
        if not fm:
            fm_mid = leg_to_osm.get(old_from)
            if not fm_mid:
                continue
            osm_from, osm_fwd = fm_mid[0], (fm_mid[1] if leg_fwd else (not fm_mid[1]))
        else:
            osm_from, osm_fwd = fm

        if osm_from < 0 or osm_from >= n_links:
            continue
        ol = links[osm_from]
        if not _is_oneway_allowed(ol, osm_fwd):
            continue

        # Freeway/expressway gore-node corridor alignment (+/- 260m)
        want_ramp = any(bool(leg_lane_flags.get(r[3][0], (0, 0, 0, 1))[2]) for r in grp_rows)
        is_fork_leg = (len({r[3][0] for r in grp_rows}) >= 2) or want_ramp
        gore_aligned = False
        if is_fork_leg and (ol["road_class"] in ("freeway", "expressway") or leg_rc in ("freeway", "expressway", "highway")):
            osm_from, osm_fwd, gore_aligned = _align_highway_gore(osm_from, osm_fwd, want_ramp)
            ol = links[osm_from]
            if not _is_oneway_allowed(ol, osm_fwd):
                continue
            if gore_aligned:
                hwy_gore_aligned_cnt += 1

        osm_from_car = bool(ol["allow_car"])
        osm_from_sct = bool(ol["allow_scooter"])
        osm_from_rmp = bool(ol["is_ramp"])
        osm_exit_node = ol["to_node"] if osm_fwd else ol["from_node"]
        osm_exit_pt = ol["pts97"][-1] if osm_fwd else ol["pts97"][0]
        osm_in_brg = _chord_brg(ol["pts97"], False, 22.0) if osm_fwd else (_chord_brg(ol["pts97"], True, 22.0) + 180.0) % 360.0
        exit_dist = math.hypot(ep_x - osm_exit_pt[0], ep_y - osm_exit_pt[1])

        orig_max_lane = max(r[0] + r[1] - 1 for r in grp_rows)
        mapped_rows: list[tuple[int, int, str, tuple[int, ...]]] = []

        for (fl, cnt, arr_s, to_lids) in grp_rows:
            cur_lid = osm_from
            cur_node = osm_exit_node
            cur_pt = osm_exit_pt
            visited = {osm_from}
            mapped_tgts: list[int] = []
            matched_all_hops = True

            for step_idx, old_to in enumerate(to_lids):
                gm = leg_geom_mini.get(old_to)
                tlf = leg_lane_flags.get(old_to)
                tlf_car = bool(tlf[3]) if tlf else True
                tlf_rmp = bool(tlf[2]) if tlf else False

                raw_outs = [o for o in adj.get(cur_node, ()) if o[0] not in visited]
                if not raw_outs:
                    matched_all_hops = False
                    break

                # Strict vehicle access filtering: NEVER route a Car target onto an allow_car=0 link!
                def _cand_allowed(olid: int) -> bool:
                    cl = links[olid]
                    if osm_from_car and tlf_car and not cl["allow_car"]:
                        return False
                    if (not osm_from_car) and osm_from_sct and not cl["allow_scooter"]:
                        return False
                    return True

                cur_outs = [o for o in raw_outs if _cand_allowed(o[0])]
                if not cur_outs:
                    matched_all_hops = False
                    break

                cx, cy = cur_pt[0], cur_pt[1]
                matched_step: list[tuple[int, bool, int]] = []

                if gm:
                    ux, uy, vx, vy, brg_u_dep, brg_v_arr, tname = gm
                    du = (ux - cx) ** 2 + (uy - cy) ** 2
                    dv = (vx - cx) ** 2 + (vy - cy) ** 2
                    max_d2 = 90000.0 if (gore_aligned and step_idx == 0) else (3600.0 if step_idx == 0 else 4900.0)
                    if min(du, dv) <= max_d2:
                        dep_brg = brg_u_dep if du <= dv else (brg_v_arr + 180.0) % 360.0
                        # Gentle ramp tie-breaker (+4 deg): Reference often marks ramp-throat stubs is_ramp=0 while OSM marks is_ramp=1
                        ramp_pen = 4.0

                        def _score_cand(olid: int, obrg: float) -> float:
                            cl = links[olid]
                            ad = angle_diff_deg(dep_brg, obrg)
                            if tname and cl["name_norm"] and (tname in cl["name_norm"] or cl["name_norm"] in tname):
                                ad -= 6.0
                            if tlf:
                                if bool(cl["is_elevated"]) != bool(tlf[0]):
                                    ad += 14.0
                                if bool(cl["is_tunnel"]) != bool(tlf[1]):
                                    ad += 14.0
                                if bool(cl["is_ramp"]) != tlf_rmp:
                                    ad += ramp_pen
                            return ad

                        best_ad = 36.0
                        best_1hop = None
                        for olid, ofwd, onxt, obrg in cur_outs:
                            ad = _score_cand(olid, obrg)
                            if ad < best_ad:
                                best_ad = ad
                                best_1hop = (olid, ofwd, onxt)
                        if best_1hop is not None:
                            matched_step = [best_1hop]
                        else:
                            # 2-hop through short non-ramp intersection/median crossover (<= 65m)
                            allow_ramp_bridge = (osm_from_rmp or tlf_rmp)
                            best_ad2 = 32.0
                            best_2hop = None
                            for o1_lid, o1_fwd, o1_nxt, _ in cur_outs:
                                l1 = links[o1_lid]
                                if l1["length_m"] > 65:
                                    continue
                                if (not allow_ramp_bridge) and l1["is_ramp"]:
                                    continue
                                for o2_lid, o2_fwd, o2_nxt, o2_brg in adj.get(o1_nxt, ()):
                                    if o2_lid == o1_lid or o2_lid in visited or not _cand_allowed(o2_lid):
                                        continue
                                    ad = _score_cand(o2_lid, o2_brg)
                                    if ad < best_ad2:
                                        best_ad2 = ad
                                        best_2hop = [(o1_lid, o1_fwd, o1_nxt), (o2_lid, o2_fwd, o2_nxt)]
                            if best_2hop is not None:
                                matched_step = best_2hop
                            else:
                                # 3-hop through two tiny non-ramp crossover stubs (sum <= 36m, e.g. double-6m divided intersection!)
                                best_ad3 = 28.0
                                best_3hop = None
                                for o1_lid, o1_fwd, o1_nxt, _ in cur_outs:
                                    l1 = links[o1_lid]
                                    if l1["length_m"] > 24 or ((not allow_ramp_bridge) and l1["is_ramp"]):
                                        continue
                                    for o2_lid, o2_fwd, o2_nxt, _ in adj.get(o1_nxt, ()):
                                        if o2_lid == o1_lid or o2_lid in visited or not _cand_allowed(o2_lid):
                                            continue
                                        l2 = links[o2_lid]
                                        if l1["length_m"] + l2["length_m"] > 36 or ((not allow_ramp_bridge) and l2["is_ramp"]):
                                            continue
                                        for o3_lid, o3_fwd, o3_nxt, o3_brg in adj.get(o2_nxt, ()):
                                            if o3_lid in visited or o3_lid == o1_lid or o3_lid == o2_lid or not _cand_allowed(o3_lid):
                                                continue
                                            ad = _score_cand(o3_lid, o3_brg)
                                            if ad < best_ad3:
                                                best_ad3 = ad
                                                best_3hop = [
                                                    (o1_lid, o1_fwd, o1_nxt),
                                                    (o2_lid, o2_fwd, o2_nxt),
                                                    (o3_lid, o3_fwd, o3_nxt),
                                                ]
                                if best_3hop is not None:
                                    matched_step = best_3hop

                if not matched_step:
                    tm = leg_to_osm.get(old_to)
                    if tm:
                        cand_olid = tm[0]
                        for olid, ofwd, onxt, _ in cur_outs:
                            if olid == cand_olid:
                                matched_step = [(olid, ofwd, onxt)]
                                break

                if not matched_step:
                    matched_all_hops = False
                    break
                for olid, ofwd, onxt in matched_step:
                    mapped_tgts.append(olid)
                    visited.add(olid)
                    cur_lid = olid
                    cur_node = onxt
                    cur_pt = links[olid]["pts97"][-1] if ofwd else links[olid]["pts97"][0]

            if not mapped_tgts:
                continue

            # If multi-hop stopped early, keep it if:
            # (a) last mapped link (>12m) already matches final target's bearing (e.g. Reference ramp-throat stubs merged into one OSM ramp!), OR
            # (b) long >=3-hop legacy chain matched >=2 OSM hops and already committed cleanly to the arrow's turn direction!
            last_lid = mapped_tgts[-1]
            last_l = links[last_lid]
            last_fwd = (last_l["to_node"] == cur_node)
            last_out_brg = _chord_brg(last_l["pts97"], True, 22.0) if last_fwd else (_chord_brg(last_l["pts97"], False, 22.0) + 180.0) % 360.0
            if not matched_all_hops and len(to_lids) >= 2:
                gm_final = leg_geom_mini.get(to_lids[-1])
                keep_partial = False
                if gm_final and last_l["length_m"] > 12:
                    fux, fuy, fvx, fvy, fbu, fbv, _ = gm_final
                    l_start_pt = last_l["pts97"][0] if last_fwd else last_l["pts97"][-1]
                    du = (fux - l_start_pt[0]) ** 2 + (fuy - l_start_pt[1]) ** 2
                    dv = (fvx - l_start_pt[0]) ** 2 + (fvy - l_start_pt[1]) ** 2
                    final_brg = fbu if du <= dv else (fbv + 180.0) % 360.0
                    if angle_diff_deg(final_brg, last_out_brg) <= 38.0:
                        keep_partial = True
                if (not keep_partial) and len(to_lids) >= 3 and len(mapped_tgts) >= 2 and last_l["length_m"] > 12 and osm_in_brg >= 0.0 and last_out_brg >= 0.0:
                    nd_part = _sdelta(osm_in_brg, last_out_brg)
                    ub_part = _arrow_union_bits(arr_s)
                    if (ub_part == 1 and nd_part <= -30.0) or (ub_part == 4 and nd_part >= 30.0) or ((ub_part & 2) and abs(nd_part) <= 30.0):
                        keep_partial = True
                if not keep_partial:
                    rejected_trunc += 1
                    continue

            # Check all-day Car turn restrictions
            if osm_from_car and no_turns:
                if (osm_from, mapped_tgts[0]) in no_turns or \
                   (len(mapped_tgts) >= 2 and (osm_from, mapped_tgts[0], mapped_tgts[1]) in no_turns) or \
                   ((osm_from,) + tuple(mapped_tgts) in no_turns):
                    rejected_tr += 1
                    continue

            # Geometric arrow-vs-turn-angle consistency gate
            if osm_in_brg >= 0.0 and last_out_brg >= 0.0:
                net_d = _sdelta(osm_in_brg, last_out_brg)
                u_bits = _arrow_union_bits(arr_s)
                if u_bits == 1 and 40.0 <= net_d <= 155.0:
                    rejected_angle += 1
                    continue
                if u_bits == 4 and -155.0 <= net_d <= -40.0:
                    rejected_angle += 1
                    continue
                if u_bits == 8 and abs(net_d) < 110.0:
                    rejected_angle += 1
                    continue
                if u_bits in (1, 4) and abs(net_d) <= 15.0 and ol["name_norm"] and ol["name_norm"] == last_l["name_norm"] and not ol["is_ramp"] and not last_l["is_ramp"]:
                    rejected_angle += 1
                    continue

            mapped_rows.append((fl, cnt, arr_s, tuple(mapped_tgts)))

        if not mapped_rows:
            continue

        # Reject internally gapped groups (e.g. lane 1 dropped during migration leaving only lanes 2..3!)
        grp_max_lane = max(r[0] + r[1] - 1 for r in mapped_rows)
        if grp_max_lane >= 2:
            cov = [False] * (grp_max_lane + 1)
            for fl, cnt, _, _ in mapped_rows:
                for k in range(fl, fl + cnt):
                    cov[k] = True
            if not all(cov[1 : grp_max_lane + 1]):
                rejected_gapped += 1
                continue

        same_name = bool(f_name and ol["name_norm"] and (f_name in ol["name_norm"] or ol["name_norm"] in f_name))
        osm_approach_groups[(osm_from, osm_fwd)].append({
            "old_from": old_from,
            "ep_x": ep_x,
            "ep_y": ep_y,
            "osm_in_brg": osm_in_brg,
            "exit_dist": exit_dist,
            "same_name": same_name,
            "car_match": (from_car_leg == osm_from_car),
            "ramp_match": (from_rmp_leg == osm_from_rmp),
            "max_lane": grp_max_lane,
            "orig_max_lane": orig_max_lane,
            "n_targets": len({r[3] for r in mapped_rows}),
            "rows": mapped_rows,
        })

    # Step 3: Reconcile per OSM approach (parallel fast+slow lane shift vs single-best deduplication + lateral gate)
    lanes_out: list[tuple] = []
    legacy_lane_links: set[int] = set()
    seen_lane_keys: set[tuple[int, int, int, str, str]] = set()
    migrated_lanes = 0
    migrated_multihop = 0
    parallel_merged_cnt = 0
    lateral_cleaned_cnt = 0

    for (osm_from, osm_fwd), g_list in osm_approach_groups.items():
        # Rank groups: prefer car_match, ramp_match, same_name, multi-branch completeness, wider lanes, closer exit
        g_list.sort(
            key=lambda g: (
                int(g["car_match"]),
                int(g["ramp_match"]),
                int(g["same_name"]),
                g["n_targets"],
                g["max_lane"],
                -g["exit_dist"],
            ),
            reverse=True,
        )
        g_main = g_list[0]
        final_rows = list(g_main["rows"])

        # Detect genuine side-by-side parallel slow / right-turn slip carriageway (e.g. 高雄中華四路 / 鳳頂路)
        if len(g_list) >= 2 and g_main["osm_in_brg"] >= 0.0:
            brg_rad = math.radians(g_main["osm_in_brg"])
            # Travel unit vector (east, north): (sin, cos); Right-hand perpendicular vector: (cos, -sin)
            tx, ty = math.sin(brg_rad), math.cos(brg_rad)
            rx, ry = math.cos(brg_rad), -math.sin(brg_rad)
            main_tgts = {r[3] for r in g_main["rows"]}
            best_side = None
            for g_cand in g_list[1:]:
                if not g_cand["car_match"] or not g_cand["ramp_match"]:
                    continue
                if g_cand["max_lane"] > 2 or (g_main["max_lane"] + g_cand["max_lane"]) > 8:
                    continue
                dx = g_cand["ep_x"] - g_main["ep_x"]
                dy = g_cand["ep_y"] - g_main["ep_y"]
                long_m = dx * tx + dy * ty
                lat_right_m = dx * rx + dy * ry
                if abs(long_m) <= 24.0 and 2.0 <= lat_right_m <= 18.0:
                    # Must contribute at least one right-turn or distinct target (true slow/slip carriageway!)
                    cand_tgts = {r[3] for r in g_cand["rows"]}
                    has_r = any((_arrow_union_bits(r[2]) & 4) != 0 for r in g_cand["rows"])
                    if has_r and (cand_tgts - main_tgts):
                        best_side = g_cand
                        break
            if best_side is not None:
                shift = g_main["max_lane"]
                for fl, cnt, arr_s, tgts in best_side["rows"]:
                    if fl + shift + cnt - 1 <= 8:
                        final_rows.append((fl + shift, cnt, arr_s, tgts))
                parallel_merged_cnt += 1

        # Deduplicate rows targeting the exact same `tgts` (merging overlapping lane spans cleanly)
        by_tgt: dict[tuple[int, ...], list[tuple[int, int, str]]] = collections.defaultdict(list)
        for fl, cnt, arr_s, tgts in final_rows:
            by_tgt[tgts].append((fl, cnt, arr_s))
        dedup_rows: list[tuple[int, int, str, tuple[int, ...]]] = []
        for tgts, rlist in by_tgt.items():
            if len(rlist) == 1:
                fl, cnt, arr_s = rlist[0]
                dedup_rows.append((fl, cnt, arr_s, tgts))
            else:
                lane_bits: dict[int, int] = {}
                for fl, cnt, arr_s in rlist:
                    toks = arr_s.split("|")
                    for i in range(cnt):
                        lane_bits[fl + i] = lane_bits.get(fl + i, 0) | _tok_bits(toks[i])
                # Emit contiguous spans
                sorted_ls = sorted(lane_bits.keys())
                span_start = sorted_ls[0]
                span_toks = [_bits_to_tok(lane_bits[span_start])]
                prev_l = span_start
                for lidx in sorted_ls[1:]:
                    if lidx == prev_l + 1:
                        span_toks.append(_bits_to_tok(lane_bits[lidx]))
                    else:
                        dedup_rows.append((span_start, len(span_toks), "|".join(span_toks), tgts))
                        span_start = lidx
                        span_toks = [_bits_to_tok(lane_bits[lidx])]
                    prev_l = lidx
                dedup_rows.append((span_start, len(span_toks), "|".join(span_toks), tgts))

        # Final lateral-order & gap sanity gate on the reconciled approach
        max_l = max(r[0] + r[1] - 1 for r in dedup_rows)
        if max_l >= 2:
            l_arr = [0] * (max_l + 1)
            for fl, cnt, arr_s, _ in dedup_rows:
                toks = arr_s.split("|")
                for i in range(cnt):
                    l_arr[fl + i] |= _tok_bits(toks[i])
            # Strip corrupted R on lane 1 strictly left of an S-only lane when rightmost lane lacks R
            if (l_arr[1] & 4) and not (l_arr[max_l] & 4) and any(l_arr[k] == 2 for k in range(2, max_l + 1)):
                filtered = [r for r in dedup_rows if not (r[0] == 1 and r[1] == 1 and _arrow_union_bits(r[2]) == 4)]
                if filtered:
                    dedup_rows = filtered
                    lateral_cleaned_cnt += 1
            # Strip corrupted L on rightmost lane strictly right of an S/R lane when lane 1 lacks L
            if (l_arr[max_l] & 1) and not (l_arr[1] & 1) and any((l_arr[k] & 6) and not (l_arr[k] & 1) for k in range(1, max_l)):
                filtered = [r for r in dedup_rows if not (r[0] == max_l and r[1] == 1 and _arrow_union_bits(r[2]) == 1)]
                if filtered:
                    dedup_rows = filtered
                    lateral_cleaned_cnt += 1
            # Re-verify zero lane gaps
            if not dedup_rows:
                continue
            max_l = max(r[0] + r[1] - 1 for r in dedup_rows)
            if max_l >= 2:
                cov = [False] * (max_l + 1)
                for fl, cnt, _, _ in dedup_rows:
                    for k in range(fl, fl + cnt):
                        cov[k] = True
                if not all(cov[1 : max_l + 1]):
                    rejected_gapped += 1
                    continue

        for fl, cnt, arr_s, tgts in dedup_rows:
            tgt_str = ",".join(str(x) for x in tgts)
            lkey = (osm_from, fl, cnt, arr_s, tgt_str)
            if lkey not in seen_lane_keys:
                seen_lane_keys.add(lkey)
                lanes_out.append((osm_from, fl, cnt, arr_s, tgt_str, "migrated"))
                legacy_lane_links.add(osm_from)
                migrated_lanes += 1
                if len(tgts) >= 2:
                    migrated_multihop += 1

    # Step 3.5: Phase B Reverse Freeway & Expressway Gore-Node Matcher (recovers exits where OSM gore node sits 50-280m from Reference gore!)
    # Build lightweight spatial bucket of multi-branch Reference highway/expressway/freeway forks
    hwy_fork_grid: dict[tuple[int, int], list[tuple]] = collections.defaultdict(list)
    for (old_from, leg_fwd), grp_rows in leg_groups.items():
        lrc = leg_road_class.get(old_from, "") if leg_road_class else ""
        if lrc not in ("freeway", "expressway", "highway"):
            continue
        lf_f = leg_lane_flags.get(old_from)
        if lf_f and (lf_f[2] == 1 or lf_f[3] == 0):
            continue  # mainline Car forks only
        # Distinct first targets with departure bearings
        t0_set = {r[3][0] for r in grp_rows}
        if len(t0_set) < 2:
            continue
        gm_f = leg_geom_mini[old_from]
        ex, ey = (gm_f[2], gm_f[3]) if leg_fwd else (gm_f[0], gm_f[1])
        abrg = gm_f[5] if leg_fwd else (gm_f[4] + 180.0) % 360.0
        # Compute departure bearing & signed delta for each first target
        t0_info: dict[int, tuple[float, int, str]] = {}
        for tid in t0_set:
            gm_t = leg_geom_mini.get(tid)
            tlf_t = leg_lane_flags.get(tid)
            if not gm_t:
                continue
            du = (gm_t[0] - ex) ** 2 + (gm_t[1] - ey) ** 2
            dv = (gm_t[2] - ex) ** 2 + (gm_t[3] - ey) ** 2
            tbrg = gm_t[4] if du <= dv else (gm_t[5] + 180.0) % 360.0
            t0_info[tid] = (_sdelta(abrg, tbrg), int(tlf_t[2]) if tlf_t else 0, gm_t[6])
        if len(t0_info) < 2:
            continue
        cell = (int(ex // 300.0), int(ey // 300.0))
        hwy_fork_grid[cell].append((old_from, ex, ey, abrg, int(lf_f[0]) if lf_f else 0, gm_f[6], grp_rows, t0_info))

    # Index already-emitted lane targets per (osm_from, exit_node) so we only fill ZERO or PARTIAL OSM highway forks
    emitted_by_approach: dict[tuple[int, int], set[int]] = collections.defaultdict(set)
    for row in lanes_out:
        flid = row[0]
        t0_s = row[4].split(",")[0]
        if t0_s.isdigit():
            t0_id = int(t0_s)
            fl = links[flid]
            tl = links[t0_id]
            exn = fl["to_node"] if (fl["to_node"] == tl["from_node"] or fl["to_node"] == tl["to_node"]) else fl["from_node"]
            emitted_by_approach[(flid, exn)].add(t0_id)

    hwy_phase_b_recovered = 0
    hwy_replace_approaches: set[tuple[int, int]] = set()
    hwy_new_rows: list[tuple] = []
    for ol in links:
        if ol["road_class"] not in ("freeway", "expressway") or ol["is_ramp"] or not ol["allow_car"]:
            continue
        lid = ol["link_id"]
        for fwd in (True, False):
            if not _is_oneway_allowed(ol, fwd):
                continue
            exn = ol["to_node"] if fwd else ol["from_node"]
            outs = [o for o in adj.get(exn, ()) if o[0] != lid and links[o[0]]["allow_car"]]
            if len(outs) < 2:
                continue
            already = emitted_by_approach.get((lid, exn), set())
            if all(o[0] in already for o in outs):
                continue  # Already 100% covered!
            ex_pt = ol["pts97"][-1] if fwd else ol["pts97"][0]
            in_brg = _chord_brg(ol["pts97"], False, 22.0) if fwd else (_chord_brg(ol["pts97"], True, 22.0) + 180.0) % 360.0
            if in_brg < 0.0:
                continue
            cx, cy = int(ex_pt[0] // 300.0), int(ex_pt[1] // 300.0)
            best_fork = None
            best_score = 1e9
            for dcx in (-1, 0, 1):
                for dcy in (-1, 0, 1):
                    for cand in hwy_fork_grid.get((cx + dcx, cy + dcy), ()):
                        _, fx, fy, fbrg, felev, fnm, frows, ft0_info = cand
                        dist = math.hypot(fx - ex_pt[0], fy - ex_pt[1])
                        if dist > 280.0:
                            continue
                        ang = angle_diff_deg(in_brg, fbrg)
                        if ang > 35.0:
                            continue
                        score = dist + ang * 2.5
                        if bool(felev) != bool(ol["is_elevated"]):
                            score += 45.0
                        if fnm and ol["name_norm"] and (fnm in ol["name_norm"] or ol["name_norm"] in fnm):
                            score -= 35.0
                        if score < best_score:
                            best_score = score
                            best_fork = cand
            if best_fork is None:
                continue
            _, _, _, _, _, _, frows, ft0_info = best_fork
            # Sort OSM outs & REF targets left-to-right by signed turn delta!
            osm_outs_sorted = sorted(
                [(o[0], _sdelta(in_brg, o[3]), int(links[o[0]]["is_ramp"]), links[o[0]]["name_norm"]) for o in outs],
                key=lambda x: x[1],
            )
            ref_tgts_sorted = sorted(
                [(tid, info[0], info[1], info[2]) for tid, info in ft0_info.items()],
                key=lambda x: x[1],
            )
            # Match each Reference target to an OSM out (preferring matching ramp flag + lateral order + closest angle)
            ref_to_osm_out: dict[int, int] = {}
            used_osm_outs: set[int] = set()
            if len(osm_outs_sorted) == len(ref_tgts_sorted):
                # 1-to-1 lateral order match (leftmost -> leftmost, rightmost -> rightmost) when angles align reasonably
                order_ok = all(abs(osm_outs_sorted[k][1] - ref_tgts_sorted[k][1]) <= 45.0 for k in range(len(osm_outs_sorted)))
                if order_ok:
                    for k in range(len(osm_outs_sorted)):
                        ref_to_osm_out[ref_tgts_sorted[k][0]] = osm_outs_sorted[k][0]
            if not ref_to_osm_out:
                for r_tid, r_d, r_rmp, r_nm in ref_tgts_sorted:
                    b_o = None
                    b_sc = 50.0
                    for o_lid, o_d, o_rmp, o_nm in osm_outs_sorted:
                        if o_lid in used_osm_outs:
                            continue
                        sc = abs(o_d - r_d) + (10.0 if o_rmp != r_rmp else 0.0)
                        if r_nm and o_nm and (r_nm in o_nm or o_nm in r_nm):
                            sc -= 8.0
                        if sc < b_sc:
                            b_sc = sc
                            b_o = o_lid
                    if b_o is not None:
                        ref_to_osm_out[r_tid] = b_o
                        used_osm_outs.add(b_o)
            # Build clean rows for this fork if all OSM outs (or strictly more than `already`) are covered with zero gaps!
            cand_rows = []
            for fl_i, cnt_i, arr_i, to_lids_i in frows:
                mapped_o = ref_to_osm_out.get(to_lids_i[0])
                if mapped_o is None:
                    continue
                if (lid, mapped_o) in no_turns:
                    continue
                cand_rows.append((fl_i, cnt_i, arr_i, mapped_o))
            if not cand_rows:
                continue
            cov_outs = {r[3] for r in cand_rows}
            if len(cov_outs) <= len(already):
                continue
            ml_h = max(r[0] + r[1] - 1 for r in cand_rows)
            if ml_h >= 2:
                cov_l = [False] * (ml_h + 1)
                for fl_i, cnt_i, _, _ in cand_rows:
                    for k in range(fl_i, fl_i + cnt_i):
                        cov_l[k] = True
                if not all(cov_l[1 : ml_h + 1]):
                    continue
            hwy_replace_approaches.add((lid, exn))
            # Merge duplicate rows targeting same mapped_o
            by_o: dict[int, list[tuple[int, int, str]]] = collections.defaultdict(list)
            for fl_i, cnt_i, arr_i, mo in cand_rows:
                by_o[mo].append((fl_i, cnt_i, arr_i))
            for mo, rlist in by_o.items():
                lane_bits: dict[int, int] = {}
                for fl_i, cnt_i, arr_i in rlist:
                    toks = arr_i.split("|")
                    for idx_i in range(cnt_i):
                        lane_bits[fl_i + idx_i] = lane_bits.get(fl_i + idx_i, 0) | _tok_bits(toks[idx_i])
                sorted_ls = sorted(lane_bits.keys())
                sp_s = sorted_ls[0]
                sp_t = [_bits_to_tok(lane_bits[sp_s])]
                prev_l = sp_s
                for lidx in sorted_ls[1:]:
                    if lidx == prev_l + 1:
                        sp_t.append(_bits_to_tok(lane_bits[lidx]))
                    else:
                        hwy_new_rows.append((lid, sp_s, len(sp_t), "|".join(sp_t), str(mo), "migrated"))
                        sp_s = lidx
                        sp_t = [_bits_to_tok(lane_bits[lidx])]
                    prev_l = lidx
                hwy_new_rows.append((lid, sp_s, len(sp_t), "|".join(sp_t), str(mo), "migrated"))
            legacy_lane_links.add(lid)
            hwy_phase_b_recovered += 1

    if hwy_replace_approaches:
        kept_lanes = []
        for row in lanes_out:
            flid = row[0]
            t0_s = row[4].split(",")[0]
            if t0_s.isdigit():
                t0_id = int(t0_s)
                fl = links[flid]
                tl = links[t0_id]
                exn = fl["to_node"] if (fl["to_node"] == tl["from_node"] or fl["to_node"] == tl["to_node"]) else fl["from_node"]
                if (flid, exn) in hwy_replace_approaches:
                    continue
            kept_lanes.append(row)
        for row in hwy_new_rows:
            lkey = (row[0], row[1], row[2], row[3], row[4])
            if lkey not in seen_lane_keys:
                seen_lane_keys.add(lkey)
                kept_lanes.append(row)
        lanes_out = kept_lanes
        migrated_lanes = len(lanes_out)
        hwy_gore_aligned_cnt += hwy_phase_b_recovered

    # Append OSM turn:lanes strictly as fallback ONLY for links with zero legacy lane connections (with full topology/oneway/TR/gap hygiene!)
    osm_fb_by_app: dict[tuple[int, int], list[tuple[int, int, str, int]]] = collections.defaultdict(list)
    for row in osm_fallback_lanes:
        flid, fl_i, cnt_i, arr_s, tgt_str = int(row[0]), int(row[1]), int(row[2]), str(row[3] or ""), str(row[4] or "")
        if flid in legacy_lane_links or flid < 0 or flid >= n_links or not tgt_str.isdigit():
            continue
        tid = int(tgt_str)
        if tid < 0 or tid >= n_links or tid == flid:
            continue
        cleaned = _clean_arrow_span(fl_i, cnt_i, arr_s)
        if cleaned is None:
            continue
        fl_r = links[flid]
        tl_r = links[tid]
        # Verify topological adjacency & oneway on BOTH from_link and target link!
        if fl_r["to_node"] == tl_r["from_node"] or fl_r["to_node"] == tl_r["to_node"]:
            ffwd = True
            exn = fl_r["to_node"]
        elif fl_r["from_node"] == tl_r["from_node"] or fl_r["from_node"] == tl_r["to_node"]:
            ffwd = False
            exn = fl_r["from_node"]
        else:
            continue
        if not _is_oneway_allowed(fl_r, ffwd):
            continue
        tfwd = (exn == tl_r["from_node"])
        if not _is_oneway_allowed(tl_r, tfwd):
            continue
        if fl_r["allow_car"] and (not tl_r["allow_car"]):
            continue
        if fl_r["allow_car"] and (flid, tid) in no_turns:
            continue
        osm_fb_by_app[(flid, exn)].append((cleaned[0], cleaned[1], cleaned[2], tid))

    osm_fallback_added = 0
    for (flid, exn), rows_fb in osm_fb_by_app.items():
        ml_fb = max(r[0] + r[1] - 1 for r in rows_fb)
        if ml_fb >= 2:
            cov_fb = [False] * (ml_fb + 1)
            for fl_i, cnt_i, _, _ in rows_fb:
                for k in range(fl_i, fl_i + cnt_i):
                    cov_fb[k] = True
            if not all(cov_fb[1 : ml_fb + 1]):
                continue
        for fl_i, cnt_i, arr_i, tid in rows_fb:
            lkey = (flid, fl_i, cnt_i, arr_i, str(tid))
            if lkey not in seen_lane_keys:
                seen_lane_keys.add(lkey)
                lanes_out.append((flid, fl_i, cnt_i, arr_i, str(tid), "osm"))
                osm_fallback_added += 1

    return lanes_out, {
        "migrated": migrated_lanes,
        "multihop": migrated_multihop,
        "unique_links": len(legacy_lane_links),
        "osm_fallback": osm_fallback_added,
        "hwy_gore_aligned": hwy_gore_aligned_cnt,
        "parallel_merged": parallel_merged_cnt,
        "dash_cleaned": raw_dash_cleaned,
        "rejected_invalid_arrow": raw_skipped_invalid,
        "rejected_tr": rejected_tr,
        "rejected_angle": rejected_angle,
        "rejected_trunc": rejected_trunc,
        "rejected_gapped": rejected_gapped,
        "lateral_cleaned": lateral_cleaned_cnt,
        "elapsed_s": time.time() - t_lc,
    }


def rebuild_existing_osm_gpkg_lanes_and_speeds(osm_gpkg: str, legacy_gpkg: str, lanes_only: bool = False) -> dict:
    """Fast in-place Legacy-Primary rebuild of `lane_connections` (and optionally `speed_fwd_kmh/speed_bwd_kmh`)."""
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
    leg_road_class: dict[int, str] = {}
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
        leg_road_class[lid] = rclass or ""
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

    # Load all-day Car turn_restrictions from OSM GPKG so lane_connections never contradict illegal turns
    all_day_tws = {
        str(r[0]) for r in ocur.execute("SELECT * FROM time_windows")
        if r[1] == "01-01" and r[2] == "12-31" and r[3] == "00:00" and r[4] in ("24:00", "23:59")
    }
    car_no_turns: set[tuple[int, ...]] = set()
    for rtype, lpath, days, tw in ocur.execute(
        "SELECT rule_type, link_path, days, time_window_ids FROM turn_restrictions WHERE applies_car = 1"
    ):
        if days in ("all", "", None) and (tw in ("", None) or str(tw) in all_day_tws):
            parts = tuple(int(p.lstrip("+-")) for p in str(lpath or "").split(",") if p.lstrip("+-").isdigit())
            if len(parts) >= 2:
                car_no_turns.add(parts)
    print(f"[Lanes+Speeds] Loaded {len(car_no_turns):,} all-day Car turn_restrictions for lane hygiene", flush=True)

    lanes_out, lc_stats = migrate_lane_connections_from_legacy(
        lcur=lcur,
        links=links,
        adj=adj,
        leg_geom_mini=leg_geom_mini,
        leg_lane_flags=leg_lane_flags,
        leg_to_osm=leg_to_osm,
        map_legacy_exit_end=map_legacy_exit_end,
        osm_fallback_lanes=existing_osm_lanes,
        car_no_turns=car_no_turns,
        leg_road_class=leg_road_class,
    )
    lcon.close()
    print(
        f"[Lanes+Speeds] Legacy-primary v29 lanes rebuilt in {lc_stats['elapsed_s']:.1f}s: "
        f"migrated={lc_stats['migrated']:,} (multi-hop={lc_stats['multihop']:,}, links={lc_stats['unique_links']:,}, "
        f"hwy_gore_aligned={lc_stats['hwy_gore_aligned']:,}, parallel_merged={lc_stats['parallel_merged']:,}, "
        f"dash_cleaned={lc_stats['dash_cleaned']:,}, rej_tr={lc_stats['rejected_tr']:,}, "
        f"rej_angle={lc_stats['rejected_angle']:,}, rej_trunc={lc_stats['rejected_trunc']:,}, "
        f"rej_gapped={lc_stats['rejected_gapped']:,}, lateral_cleaned={lc_stats['lateral_cleaned']:,}), "
        f"osm_fallback={lc_stats['osm_fallback']:,}, total={len(lanes_out):,}",
        flush=True,
    )

    # Free heavy spatial index before optional speed matching
    del sidx, adj, leg_geom_mini, leg_lane_flags, leg_road_class, leg_to_osm, exit_end_cache, car_no_turns

    speed_updates = []
    speed_res: dict = {}
    if not lanes_only:
        orig_speeds = [(l["speed_fwd_kmh"], l["speed_bwd_kmh"]) for l in links]
        speed_res = migrate_speeds_from_legacy_primary(legacy_gpkg, links)
        speed_updates = [
            (l["speed_fwd_kmh"], l["speed_bwd_kmh"], l["link_id"])
            for l, (osf, osb) in zip(links, orig_speeds)
            if l["speed_fwd_kmh"] != osf or l["speed_bwd_kmh"] != osb
        ]

    # 4. Write lane_connections (and optional updated speeds) atomically
    tw = time.time()
    ocon.execute("PRAGMA synchronous = OFF")
    ocon.execute("PRAGMA journal_mode = WAL")
    ocon.execute("DELETE FROM lane_connections")
    ocon.executemany(
        "INSERT INTO lane_connections (from_link_id, first_lane, lane_count, lane_arrows, to_link_ids, source) VALUES (?,?,?,?,?,?)",
        lanes_out,
    )
    if speed_updates:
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
    speed_res.update({f"lane_connections_{k}": v for k, v in lc_stats.items()})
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
            fws = [m.ref for m in obj.members if m.role == "from" and m.type == "w"]
            tws_m = [m.ref for m in obj.members if m.role == "to" and m.type == "w"]
            vns = [m.ref for m in obj.members if m.role == "via" and m.type == "n"]
            vws = [m.ref for m in obj.members if m.role == "via" and m.type == "w"]
            if not fws or not tws_m or (not vns and not vws):
                continue

            # Unified single-source-of-truth restriction parser (Gate 1 Condition #1)
            parsed = extract_restriction_from_relation(obj.tags)
            if parsed["status"] == "skip_non_target_vehicle":
                need_ways.update(fws)
                need_ways.update(tws_m)
                need_ways.update(vws)
                need_nodes.update(vns)
                truck_only_rels.append((fws[0], tws_m[0], vns, vws))
                continue
            if parsed["status"] != "ok" or not parsed["intervals"]:
                continue
            need_ways.update(fws)
            need_ways.update(tws_m)
            need_ways.update(vws)
            need_nodes.update(vns)
            timed_rels.append((parsed["restriction"], parsed["days"], parsed["intervals"], fws[0], tws_m[0], vns, vws))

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
    from collections import defaultdict, deque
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


def harden_dynamic_audit_v27_in_gpkg(gpkg_path: str, legacy_path: str) -> dict:
    """Island-wide Stage 0 systemic hardening driven by 540-route multi-time dynamic audit:
    1. Stop `freeway_ramp` `allow_bigbike=0` contagion onto non-freeway tunnel/surface approaches
       (e.g. Kaohsiung Cross-Harbor Tunnel #49659-#49667) verified legal in Reference.
    2. Restore `allow_scooter=1` (and surface bridge class) on combined-carriageway bridges where
       Reference allows scooters at the same elevation and OSM has no parallel scooter lane
       (e.g. Xiulang, Fuzhou, Fuhe, Zhongxing, Zhongxiao Bridges), AND stitch all orphan
       dedicated motorcycle corridors (`allow_car=0 & allow_scooter=1` with 0-in or 0-out scooter deg).
    3. Promote dedicated motorcycle corridors out of narrow alley `lane` (frc=9) -> `collector` (frc=6)
       with sensible >=40 km/h speed on bridge/tunnel spans so they never trigger alley penalties.
    4. Seal pedestrian hiking trails/ancient trails/bikeways (`步道/古道/自行車道/單車道`), sync
       Reference `allow=0` / `restricted_lane` onto OSM riverbank/park/factory `lane/track` links,
       and mark long unverified unnamed `track` / high-speed unnamed `lane` links as `restricted_lane`.
    """
    t0 = time.time()
    from collections import defaultdict, deque
    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(legacy_path)
    ocon.execute("PRAGMA journal_mode=WAL")
    ocon.execute("PRAGMA synchronous=NORMAL")

    def _dec_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob or len(blob) < 16:
            return []
        off = skip_gpkg_hdr(blob)
        if off + 9 > len(blob):
            return []
        bo = "<" if blob[off] == 1 else ">"
        gtype = struct.unpack_from(bo + "I", blob, off + 1)[0] & 0xFF
        if gtype != 2:
            return []
        npts = struct.unpack_from(bo + "I", blob, off + 5)[0]
        if npts < 2 or off + 9 + npts * 16 > len(blob):
            return []
        pts = []
        for i in range(npts):
            x, y = struct.unpack_from(bo + "2d", blob, off + 9 + i * 16)
            pts.append((x, y))
        return pts

    def _pts_mid_brg(pts: list[tuple[float, float]]) -> tuple[tuple[float, float], float]:
        if len(pts) < 2:
            return ((0.0, 0.0), -1.0)
        mid = pts[len(pts) // 2]
        x0, y0 = pts[0]
        x1, y1 = pts[-1]
        if math.hypot(x1 - x0, y1 - y0) < 1e-6:
            return (mid, -1.0)
        # Convert lon/lat delta to approximate meters for bearing
        dx = (x1 - x0) * 101700.0
        dy = (y1 - y0) * 110750.0
        brg = (math.degrees(math.atan2(dx, dy)) + 360.0) % 360.0
        return (mid, brg)

    def _hav_m(p0: tuple[float, float], p1: tuple[float, float]) -> float:
        dx = (p1[0] - p0[0]) * 101700.0
        dy = (p1[1] - p0[1]) * 110750.0
        return math.hypot(dx, dy)

    def _ang_diff(a: float, b: float) -> float:
        d = abs(a - b) % 360.0
        return 360.0 - d if d > 180.0 else d

    def _sample_pts(pts: list[tuple[float, float]]) -> list[tuple[float, float]]:
        if len(pts) <= 2:
            return [((pts[0][0] + pts[-1][0]) * 0.5, (pts[0][1] + pts[-1][1]) * 0.5)] if len(pts) == 2 else []
        return [pts[len(pts) // 4], pts[len(pts) // 2], pts[(3 * len(pts)) // 4]]

    print("[HardenV27] Loading Reference & OSM road_links...", flush=True)
    # Load Reference links into ~110m spatial grid (0.001 deg)
    ref_grid: dict[tuple[int, int], list] = defaultdict(list)
    # ref tuple: (link_id, name, route_ref, road_class, road_form, oneway, allow_car, allow_bb, allow_sc, is_elev, is_tun, mid, brg, pts_samples)
    for row in lcon.execute(
        "SELECT link_id, name, route_ref, road_class, road_form, oneway, "
        "allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[11])
        if len(pts) < 2:
            continue
        mid, brg = _pts_mid_brg(pts)
        samps = _sample_pts(pts)
        rec = (row[0], row[1] or "", row[2] or "", row[3] or "", row[4] or "", row[5] or "both",
               int(row[6] or 0), int(row[7] or 0), int(row[8] or 0), int(row[9] or 0), int(row[10] or 0),
               mid, brg, samps)
        seen_cells = set()
        for p in (pts[0], mid, pts[-1]):
            c = (int(p[0] * 1000), int(p[1] * 1000))
            if c not in seen_cells:
                seen_cells.add(c)
                ref_grid[c].append(rec)

    # Load OSM links
    # osm rec list: [0:lid, 1:fn, 2:tn, 3:name, 4:ref, 5:cls, 6:form, 7:ow, 8:len, 9:spd_f, 10:spd_b,
    #                11:car, 12:bb, 13:sc, 14:elev, 15:tun, 16:ramp, 17:mid, 18:brg, 19:samps]
    osm_links: dict[int, list] = {}
    osm_sc_grid: dict[tuple[int, int], list] = defaultdict(list)
    for row in ocon.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
        "length_m, speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter, "
        "is_elevated, is_tunnel, is_ramp, geom FROM road_links"
    ):
        pts = _dec_ls(row[17])
        mid, brg = _pts_mid_brg(pts) if len(pts) >= 2 else ((0.0, 0.0), -1.0)
        samps = _sample_pts(pts) if len(pts) >= 2 else []
        rec = [row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", row[6] or "",
               row[7] or "both", float(row[8] or 0.0), int(row[9] or 0), int(row[10] or 0),
               int(row[11] or 0), int(row[12] or 0), int(row[13] or 0),
               int(row[14] or 0), int(row[15] or 0), int(row[16] or 0), mid, brg, samps]
        osm_links[row[0]] = rec
        if rec[13] == 1 and len(pts) >= 2:
            seen_cells = set()
            for p in (pts[0], mid, pts[-1]):
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_cells:
                    seen_cells.add(c)
                    osm_sc_grid[c].append(rec)

    def _ref_candidates(mid: tuple[float, float]) -> list:
        gx, gy = int(mid[0] * 1000), int(mid[1] * 1000)
        out = []
        seen = set()
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for r in ref_grid.get((gx + dx, gy + dy), ()):
                    if r[0] not in seen:
                        seen.add(r[0])
                        out.append(r)
        return out

    def _min_pt_dist(p: tuple[float, float], r_samps: list[tuple[float, float]]) -> float:
        return min(_hav_m(p, q) for q in r_samps) if r_samps else 1e9

    def _same_dir_compatible(o_ow: str, o_brg: float, r_ow: str, r_brg: float, tol: float = 30.0) -> bool:
        if o_brg < 0 or r_brg < 0:
            return True
        ad = _ang_diff(o_brg, r_brg)
        if o_ow == "both" or r_ow == "both":
            return ad <= tol or ad >= (180.0 - tol)
        if o_ow == r_ow:
            return ad <= tol
        return ad >= (180.0 - tol)

    # ------------------------------------------------------------------
    # [1/5] Fix `freeway_ramp` BigBike contagion onto non-freeway links
    # ------------------------------------------------------------------
    # Build node -> adjacent links map
    node_adj: dict[int, list[int]] = defaultdict(list)
    for lid, o in osm_links.items():
        node_adj[o[1]].append(lid)
        node_adj[o[2]].append(lid)

    bb_restored: list[tuple[int, str, int]] = []
    for lid, o in osm_links.items():
        if not (o[11] == 1 and o[12] == 0 and o[5] != "freeway"):
            continue
        mid, ob = o[17], o[18]
        if mid == (0.0, 0.0):
            continue
        # Only consider non-freeway links that are NOT exclusively connecting directly into a freeway main span
        # Check if Reference explicitly allows BigBike on this exact link (within 22m, same direction/layer)
        matched_ref_bb1 = None
        matched_ref_bb0_fwy = False
        for r in _ref_candidates(mid):
            if r[10] != o[15]:  # tunnel parity
                continue
            d = _min_pt_dist(mid, r[13])
            if d > 24.0:
                continue
            if not _same_dir_compatible(o[7], ob, r[5], r[12], 32.0):
                continue
            if r[7] == 0 and (r[3] == "freeway" or r[4] in ("freeway_ramp", "system_interchange_ramp")) and d <= 14.0:
                matched_ref_bb0_fwy = True
            elif r[7] == 1 and r[3] != "freeway":
                if matched_ref_bb1 is None or d < matched_ref_bb1[0]:
                    matched_ref_bb1 = (d, r)
        if matched_ref_bb1 is not None and not matched_ref_bb0_fwy:
            # Verify link does NOT directly end on an exclusive freeway-only node (where ALL outgoing car edges are freeway)
            def _touches_only_fwy(nid: int, is_out: bool) -> bool:
                outs = []
                for alid in node_adj.get(nid, ()):
                    if alid == lid:
                        continue
                    ao = osm_links[alid]
                    if ao[11] != 1:
                        continue
                    if is_out:
                        if (ao[1] == nid and ao[7] in ("forward", "both")) or (ao[2] == nid and ao[7] in ("backward", "both")):
                            outs.append(ao)
                    else:
                        if (ao[2] == nid and ao[7] in ("forward", "both")) or (ao[1] == nid and ao[7] in ("backward", "both")):
                            outs.append(ao)
                return bool(outs) and all(ao[5] == "freeway" for ao in outs)

            if _touches_only_fwy(o[2], True) or _touches_only_fwy(o[1], False):
                continue
            ref_r = matched_ref_bb1[1]
            new_form = o[6]
            if o[6] == "freeway_ramp":
                new_form = ref_r[4] if ref_r[4] not in ("freeway_ramp", "system_interchange_ramp", "") else "interchange_ramp"
            o[12] = 1
            o[6] = new_form
            bb_restored.append((1, new_form, lid))

    if bb_restored:
        ocon.executemany("UPDATE road_links SET allow_bigbike=?, road_form=? WHERE link_id=?", bb_restored)

    # ------------------------------------------------------------------
    # [2/5] Fix combined-carriageway surface bridges (`allow_scooter=0`) + stitch orphan motorcycle corridors
    # ------------------------------------------------------------------
    TRUE_EXP_TOKENS = ("台61", "台62", "台64", "台65", "台66", "台68", "台72", "台74", "台76",
                       "台78", "台82", "台84", "台86", "台88", "快速", "高架", "環快", "市民大道",
                       "建國", "新生高", "水源", "洲美", "環東", "堤頂", "淡江大橋", "國道")

    def _has_osm_parallel_sc(o: list, max_d: float = 35.0) -> bool:
        mid, ob = o[17], o[18]
        gx, gy = int(mid[0] * 1000), int(mid[1] * 1000)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for p in osm_sc_grid.get((gx + dx, gy + dy), ()):
                    if p[0] == o[0]:
                        continue
                    if p[14] != o[14] or p[15] != o[15]:
                        continue
                    if _min_pt_dist(mid, p[19]) <= max_d and _same_dir_compatible(o[7], ob, p[7], p[18], 35.0):
                        return True
        return False

    bridge_sc_updates: list[tuple[str, str, int, int]] = []
    for lid, o in osm_links.items():
        if not (o[11] == 1 and o[13] == 0 and o[5] != "freeway"):
            continue
        nm, rf = o[3], o[4]
        # Never touch genuine expressway viaducts/routes
        if o[5] == "expressway" and any(k in nm or k in rf for k in TRUE_EXP_TOKENS):
            continue
        # Only examine bridges / arterial_viaducts / overpasses / misclassified bridge ramps (e.g. Xiulang Bridge)
        is_bridge_like = (o[6] in ("bridge", "arterial_viaduct", "overpass", "fast_lane") or "橋" in nm)
        if not is_bridge_like:
            continue
        mid, ob = o[17], o[18]
        if mid == (0.0, 0.0):
            continue
        if _has_osm_parallel_sc(o, 35.0):
            continue
        # Check Reference at EXACT SAME vertical elevation/tunnel within 35m and aligned heading
        ref_sc1_match = None
        for r in _ref_candidates(mid):
            if r[8] != 1:
                continue
            if r[3] in ("freeway", "expressway"):
                continue
            if r[9] != o[14] or r[10] != o[15]:
                continue
            d = _min_pt_dist(mid, r[13])
            if d > 35.0:
                continue
            if not _same_dir_compatible(o[7], ob, r[5], r[12], 32.0):
                continue
            if ref_sc1_match is None or d < ref_sc1_match[0]:
                ref_sc1_match = (d, r)
        if ref_sc1_match is not None:
            rr = ref_sc1_match[1]
            new_cls = o[5]
            new_form = o[6]
            if o[5] == "expressway":
                new_cls = rr[3] if rr[3] in ("arterial", "major_road", "minor_road", "collector") else "major_road"
                if o[6] in ("expressway_viaduct", "interchange_ramp"):
                    new_form = "bridge" if "橋" in nm else (rr[4] or "bridge")
            o[5] = new_cls
            o[6] = new_form
            o[13] = 1
            bridge_sc_updates.append((new_cls, new_form, 1, lid))
            # Update spatial scooter grid so sibling spans know
            osm_sc_grid[(int(mid[0] * 1000), int(mid[1] * 1000))].append(o)

    if bridge_sc_updates:
        ocon.executemany("UPDATE road_links SET road_class=?, road_form=?, allow_scooter=? WHERE link_id=?", bridge_sc_updates)

    # [2b] Stitch ALL orphan dedicated motorcycle corridors (`allow_car=0 & allow_scooter=1` with 0-in or 0-out scooter deg)
    def _build_sc_deg():
        in_d: dict[int, int] = defaultdict(int)
        out_d: dict[int, int] = defaultdict(int)
        for o in osm_links.values():
            if o[13] != 1:
                continue
            if o[7] in ("forward", "both"):
                out_d[o[1]] += 1
                in_d[o[2]] += 1
            if o[7] in ("backward", "both"):
                out_d[o[2]] += 1
                in_d[o[1]] += 1
        return in_d, out_d

    sc_in, sc_out = _build_sc_deg()
    stitch_lids: set[int] = set()

    def _stitch_bfs(start_node: int, backward: bool, max_hops: int = 3, max_m: float = 260.0) -> list[int]:
        # BFS over non-freeway / non-expressway_viaduct car=1, sc=0 stubs to reach a node with sc_in>0 (if backward) or sc_out>0 (if forward)
        # Queue: (node, hops, dist_m, path_lids)
        q = deque([(start_node, 0, 0.0, [])])
        visited = {start_node}
        while q:
            u, hops, dist_m, path = q.popleft()
            if hops >= max_hops:
                continue
            for alid in node_adj.get(u, ()):
                ao = osm_links[alid]
                if ao[11] != 1 or ao[13] != 0:
                    continue
                if ao[5] == "freeway" or ao[6] in ("freeway_ramp", "freeway_viaduct", "expressway_viaduct"):
                    continue
                if ao[5] == "expressway" and any(k in ao[3] or k in ao[4] for k in TRUE_EXP_TOKENS):
                    continue
                ndist = dist_m + ao[8]
                if ndist > max_m:
                    continue
                v = -1
                if backward:
                    if ao[2] == u and ao[7] in ("forward", "both"):
                        v = ao[1]
                    elif ao[1] == u and ao[7] in ("backward", "both"):
                        v = ao[2]
                else:
                    if ao[1] == u and ao[7] in ("forward", "both"):
                        v = ao[2]
                    elif ao[2] == u and ao[7] in ("backward", "both"):
                        v = ao[1]
                if v < 0 or v in visited:
                    continue
                npath = path + [alid]
                if (backward and sc_in.get(v, 0) > 0) or ((not backward) and sc_out.get(v, 0) > 0):
                    return npath
                visited.add(v)
                q.append((v, hops + 1, ndist, npath))
        return []

    orphan_stitched_corridors = 0
    for lid, o in osm_links.items():
        if not (o[11] == 0 and o[13] == 1):
            continue
        if o[7] == "forward":
            ent, ext = o[1], o[2]
        elif o[7] == "backward":
            ent, ext = o[2], o[1]
        else:
            continue
        if sc_in.get(ent, 0) == 0:
            p = _stitch_bfs(ent, backward=True)
            if p:
                orphan_stitched_corridors += 1
                for sl in p:
                    stitch_lids.add(sl)
        if sc_out.get(ext, 0) == 0:
            p = _stitch_bfs(ext, backward=False)
            if p:
                orphan_stitched_corridors += 1
                for sl in p:
                    stitch_lids.add(sl)

    if stitch_lids:
        for sl in stitch_lids:
            osm_links[sl][13] = 1
        ocon.executemany("UPDATE road_links SET allow_scooter=1 WHERE link_id=?", [(sl,) for sl in stitch_lids])

    # ------------------------------------------------------------------
    # [3/5] Promote dedicated motorcycle corridors out of narrow alley `lane` (frc=9) -> `collector` (frc=6)
    # ------------------------------------------------------------------
    moto_promote: list[tuple[str, int, int, int]] = []
    for lid, o in osm_links.items():
        if o[5] not in ("lane", "alley") or o[13] != 1:
            continue
        nm = o[3]
        if any(k in nm for k in ("停車場", "地下室", "車庫")):
            continue
        is_named_moto = any(k in nm for k in ("機車道", "機慢車", "機車專用", "機車引道", "機車地下道", "機車迴轉"))
        is_ded_infra = (o[11] == 0 and o[6] in ("bridge", "tunnel", "slow_lane", "arterial_viaduct", "under_viaduct", "underpass_surface", "interchange_ramp"))
        if is_named_moto or is_ded_infra:
            new_cls = "collector"
            sf = max(o[9], 40) if o[6] in ("bridge", "tunnel", "arterial_viaduct") else max(o[9], 35)
            sb = max(o[10], 40) if o[6] in ("bridge", "tunnel", "arterial_viaduct") else max(o[10], 35)
            o[5] = new_cls
            o[9], o[10] = sf, sb
            moto_promote.append((new_cls, sf, sb, lid))

    if moto_promote:
        ocon.executemany("UPDATE road_links SET road_class=?, speed_fwd_kmh=?, speed_bwd_kmh=? WHERE link_id=?", moto_promote)

    # ------------------------------------------------------------------
    # [4/5] Seal pedestrian hiking trails/bikeways + align unnamed riverbank/factory/track rat-run traps
    # ------------------------------------------------------------------
    trail_sealed: list[tuple[int]] = []
    TRAIL_TOKENS = ("步道", "古道", "自行車道", "單車道", "登山道", "人行道")
    for lid, o in osm_links.items():
        if o[11] == 0 and o[12] == 0 and o[13] == 0:
            continue
        nm = o[3]
        if not nm or not any(k in nm for k in TRAIL_TOKENS):
            continue
        # Protect any link where Reference explicitly maps a normal car-drivable arterial/major/minor road
        mid, ob = o[17], o[18]
        ref_allows_main = False
        if mid != (0.0, 0.0):
            for r in _ref_candidates(mid):
                if r[6] == 1 and r[3] in ("arterial", "major_road", "minor_road", "collector") and r[4] != "restricted_lane":
                    if _min_pt_dist(mid, r[13]) <= 12.0 and _same_dir_compatible(o[7], ob, r[5], r[12], 25.0):
                        ref_allows_main = True
                        break
        if not ref_allows_main:
            o[11] = o[12] = o[13] = 0
            trail_sealed.append((lid,))

    if trail_sealed:
        ocon.executemany("UPDATE road_links SET allow_car=0, allow_bigbike=0, allow_scooter=0 WHERE link_id=?", trail_sealed)

    # Align OSM `lane`/`alley`/`track` links against Reference `allow=0` (riverbank bikeways/promenades),
    # Reference `restricted_lane` (refinery/park/campus/airport service roads), and unverified long unnamed tracks!
    ref_zero_sealed: list[tuple[int]] = []
    restr_synced: list[tuple[str, int, int, int, int]] = []
    unverified_track_demoted: list[tuple[str, int, int, int]] = []

    for lid, o in osm_links.items():
        if o[5] not in ("lane", "alley", "track"):
            continue
        if o[11] == 0 and o[13] == 0:
            continue
        if o[14] == 1 or o[15] == 1 or o[16] == 1:
            continue
        mid, ob = o[17], o[18]
        if mid == (0.0, 0.0):
            continue
        cands = _ref_candidates(mid)
        has_ref_zero = False
        has_ref_open = False
        has_ref_restr = False
        ref_restr_sc0 = False
        has_ref_any_35m = False
        for r in cands:
            if r[9] != o[14] or r[10] != o[15]:
                continue
            d = _min_pt_dist(mid, r[13])
            if d <= 35.0 and (r[6] == 1 or r[8] == 1):
                has_ref_any_35m = True
            if d > 16.0:
                continue
            if not _same_dir_compatible(o[7], ob, r[5], r[12], 26.0):
                continue
            if r[6] == 0 and r[8] == 0:
                has_ref_zero = True
            elif r[4] == "restricted_lane":
                has_ref_restr = True
                if r[8] == 0:
                    ref_restr_sc0 = True
            elif r[6] == 1 or r[8] == 1:
                has_ref_open = True

        if has_ref_zero and not has_ref_open:
            o[11] = o[12] = o[13] = 0
            ref_zero_sealed.append((lid,))
        elif has_ref_restr and not has_ref_open and o[6] != "restricted_lane":
            new_sc = 0 if ref_restr_sc0 else o[13]
            o[6] = "restricted_lane"
            o[13] = new_sc
            sf = min(o[9], 25) if o[9] > 0 else 20
            sb = min(o[10], 25) if o[10] > 0 else 20
            restr_synced.append(("restricted_lane", new_sc, sf, sb, lid))
        elif not has_ref_any_35m and not o[3] and o[6] != "restricted_lane":
            # Unverified unnamed dirt track (>=150m) OR unverified unnamed lane with bogus >=45 km/h speed (e.g. levee/airport service road)
            if (o[5] == "track" and o[8] >= 150.0) or (o[5] == "lane" and (o[9] >= 45 or o[8] >= 500.0)):
                o[6] = "restricted_lane"
                sf = min(o[9], 20 if o[5] == "track" else 25)
                sb = min(o[10], 20 if o[5] == "track" else 25)
                unverified_track_demoted.append(("restricted_lane", sf, sb, lid))

    if ref_zero_sealed:
        ocon.executemany("UPDATE road_links SET allow_car=0, allow_bigbike=0, allow_scooter=0 WHERE link_id=?", ref_zero_sealed)
    if restr_synced:
        ocon.executemany("UPDATE road_links SET road_form=?, allow_scooter=?, speed_fwd_kmh=?, speed_bwd_kmh=? WHERE link_id=?", restr_synced)
    if unverified_track_demoted:
        ocon.executemany("UPDATE road_links SET road_form=?, speed_fwd_kmh=?, speed_bwd_kmh=? WHERE link_id=?", unverified_track_demoted)

    ocon.commit()
    ocon.close()
    lcon.close()
    res = {
        "bigbike_nonfwy_restored": len(bb_restored),
        "bridge_scooter_restored": len(bridge_sc_updates),
        "orphan_moto_corridors_stitched": orphan_stitched_corridors,
        "orphan_moto_stub_links_opened": len(stitch_lids),
        "moto_lanes_promoted_from_frc9": len(moto_promote),
        "trails_bikeways_sealed": len(trail_sealed),
        "ref_zero_riverbank_sealed": len(ref_zero_sealed),
        "ref_restricted_lanes_synced": len(restr_synced),
        "unverified_long_tracks_demoted": len(unverified_track_demoted),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[HardenV27] Done in {res['elapsed_sec']}s: {res}", flush=True)
    return res


def harden_cycle1_v28_in_gpkg(gpkg_path: str, legacy_path: str) -> dict:
    """Cycle 1 systemic hardening driven by 500-route Short/Med/Long dynamic audit + 540 regression:
    1. Enforce strict `expressway` vs `allow_scooter=1` invariant (demote surface arterials like 台1線
       中山路三段 from expressway -> arterial; revert true expressway ramps to allow_scooter=0).
    2. Multi-sample (3-point) combined-carriageway scooter parity across ALL non-freeway bridges,
       `under_viaduct` surface roads (e.g. 過埤路, 西濱橋下, 環中路四段), and normal arterials/major
       roads (fixes 浮洲橋, 秀朗大橋, 忠孝橋, 民族二路, 過埤路 without touching true fast lanes that
       already have a connected parallel OSM scooter carriageway!).
    3. Restore `road_form='normal'` on public provincial/county highways (`arterial/major/minor`)
       falsely tagged `restricted_lane` (e.g. 台20臨105線 南橫公路, 台24線) when Reference marks normal,
       preserving genuine resident-only corridors (`台8臨37` / `中橫便道`).
    4. Aligned-bearing 3-point check for long unverified unnamed `lane`/`track` links (>=350m or >=45km/h)
       so perpendicular crossings don't mask levee/refinery/park service tracks (#789593, #574076, #725984).
    5. Extended strictly-non-expressway orphan motorcycle corridor stitching (up to 4 hops / 450m,
       e.g. 台北大橋機慢車專用道 #862735).
    """
    t0 = time.time()
    from collections import defaultdict, deque
    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(legacy_path)
    ocon.execute("PRAGMA journal_mode=WAL")
    ocon.execute("PRAGMA synchronous=NORMAL")

    def _dec_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob or len(blob) < 16:
            return []
        off = skip_gpkg_hdr(blob)
        if off + 9 > len(blob):
            return []
        bo = "<" if blob[off] == 1 else ">"
        gtype = struct.unpack_from(bo + "I", blob, off + 1)[0] & 0xFF
        if gtype != 2:
            return []
        npts = struct.unpack_from(bo + "I", blob, off + 5)[0]
        if npts < 2 or off + 9 + npts * 16 > len(blob):
            return []
        pts = []
        for i in range(npts):
            x, y = struct.unpack_from(bo + "2d", blob, off + 9 + i * 16)
            pts.append((x, y))
        return pts

    def _hav_m(p0: tuple[float, float], p1: tuple[float, float]) -> float:
        return math.hypot((p1[0] - p0[0]) * 101700.0, (p1[1] - p0[1]) * 110750.0)

    def _seg_dist_m(p: tuple[float, float], a: tuple[float, float], b: tuple[float, float]) -> float:
        px, py = p[0] * 101700.0, p[1] * 110750.0
        ax, ay = a[0] * 101700.0, a[1] * 110750.0
        bx, by = b[0] * 101700.0, b[1] * 110750.0
        vx, vy = bx - ax, by - ay
        l2 = vx * vx + vy * vy
        t = 0.0 if l2 < 1e-6 else max(0.0, min(1.0, ((px - ax) * vx + (py - ay) * vy) / l2))
        return math.hypot(px - (ax + t * vx), py - (ay + t * vy))

    def _poly_dist_m(p: tuple[float, float], pts: list[tuple[float, float]]) -> float:
        best = 1e9
        for i in range(len(pts) - 1):
            d = _seg_dist_m(p, pts[i], pts[i + 1])
            if d < best:
                best = d
        return best

    def _sample3(pts: list[tuple[float, float]]) -> list[tuple[float, float]]:
        if len(pts) < 2:
            return []
        # Arc-length samples at 25%, 50%, 75%
        lens = [0.0]
        for i in range(len(pts) - 1):
            lens.append(lens[-1] + _hav_m(pts[i], pts[i + 1]))
        tot = lens[-1]
        if tot < 1e-3:
            return [pts[0], pts[0], pts[0]]
        out = []
        for frac in (0.25, 0.50, 0.75):
            tgt = tot * frac
            for i in range(len(pts) - 1):
                if lens[i + 1] >= tgt or i + 2 == len(pts):
                    seg = lens[i + 1] - lens[i]
                    t = 0.0 if seg < 1e-6 else max(0.0, min(1.0, (tgt - lens[i]) / seg))
                    out.append((pts[i][0] + t * (pts[i + 1][0] - pts[i][0]),
                                pts[i][1] + t * (pts[i + 1][1] - pts[i][1])))
                    break
        return out

    def _brg(pts: list[tuple[float, float]]) -> float:
        if len(pts) < 2:
            return -1.0
        dx = (pts[-1][0] - pts[0][0]) * 101700.0
        dy = (pts[-1][1] - pts[0][1]) * 110750.0
        if math.hypot(dx, dy) < 0.5:
            return -1.0
        return (math.degrees(math.atan2(dx, dy)) + 360.0) % 360.0

    def _ang_diff(a: float, b: float) -> float:
        d = abs(a - b) % 360.0
        return 360.0 - d if d > 180.0 else d

    def _dir_ok(o_ow: str, o_b: float, r_ow: str, r_b: float, tol: float = 32.0) -> bool:
        if o_b < 0 or r_b < 0:
            return True
        ad = _ang_diff(o_b, r_b)
        if o_ow == "both" or r_ow == "both":
            return ad <= tol or ad >= (180.0 - tol)
        if o_ow == r_ow:
            return ad <= tol
        return ad >= (180.0 - tol)

    print("[HardenC1] Loading Reference & OSM road_links...", flush=True)
    # Grid cell ~220m (0.002 deg) so long bridge spans hit reliably
    ref_grid: dict[tuple[int, int], list] = defaultdict(list)
    for row in lcon.execute(
        "SELECT link_id, name, route_ref, road_class, road_form, oneway, "
        "allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[11])
        if len(pts) < 2:
            continue
        brg = _brg(pts)
        # Compact polyline: keep endpoints + midpoint + every ~3rd vertex for fast exact segment distance
        cpts = pts if len(pts) <= 6 else [pts[0], pts[len(pts)//4], pts[len(pts)//2], pts[(3*len(pts))//4], pts[-1]]
        rec = (row[0], row[1] or "", row[2] or "", row[3] or "", row[4] or "", row[5] or "both",
               int(row[6] or 0), int(row[7] or 0), int(row[8] or 0), int(row[9] or 0), int(row[10] or 0),
               brg, cpts)
        seen = set()
        for p in cpts:
            c = (int(p[0] * 500), int(p[1] * 500))
            if c not in seen:
                seen.add(c)
                ref_grid[c].append(rec)

    osm_links: dict[int, list] = {}
    osm_sc_grid: dict[tuple[int, int], list] = defaultdict(list)
    node_adj: dict[int, list[int]] = defaultdict(list)
    sc_in: dict[int, int] = defaultdict(int)
    sc_out: dict[int, int] = defaultdict(int)

    for row in ocon.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
        "length_m, speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter, "
        "is_elevated, is_tunnel, is_ramp, geom FROM road_links"
    ):
        pts = _dec_ls(row[17])
        brg = _brg(pts) if len(pts) >= 2 else -1.0
        samps = _sample3(pts) if len(pts) >= 2 else []
        cpts = pts if len(pts) <= 6 else [pts[0], pts[len(pts)//4], pts[len(pts)//2], pts[(3*len(pts))//4], pts[-1]]
        rec = [row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", row[6] or "",
               row[7] or "both", float(row[8] or 0.0), int(row[9] or 0), int(row[10] or 0),
               int(row[11] or 0), int(row[12] or 0), int(row[13] or 0),
               int(row[14] or 0), int(row[15] or 0), int(row[16] or 0), brg, samps, cpts]
        osm_links[row[0]] = rec
        node_adj[row[1]].append(row[0])
        node_adj[row[2]].append(row[0])
        if rec[13] == 1:
            if rec[7] in ("forward", "both"):
                sc_out[rec[1]] += 1; sc_in[rec[2]] += 1
            if rec[7] in ("backward", "both"):
                sc_out[rec[2]] += 1; sc_in[rec[1]] += 1

    # Snapshot ONLY pre-existing connected OSM scooter links (>= 45m or dedicated allow_car=0)
    for rec in osm_links.values():
        if rec[13] != 1 or not rec[19]:
            continue
        if rec[8] < 45.0 and rec[11] == 1:
            continue
        # Must be connected at least on one end
        if sc_in.get(rec[1], 0) + sc_out.get(rec[2], 0) == 0:
            continue
        seen = set()
        for p in rec[19]:
            c = (int(p[0] * 500), int(p[1] * 500))
            if c not in seen:
                seen.add(c)
                osm_sc_grid[c].append(rec)

    def _ref_near(pt: tuple[float, float]) -> list:
        gx, gy = int(pt[0] * 500), int(pt[1] * 500)
        out = []; seen = set()
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for r in ref_grid.get((gx + dx, gy + dy), ()):
                    if r[0] not in seen:
                        seen.add(r[0]); out.append(r)
        return out

    def _osm_sc_near(pt: tuple[float, float]) -> list:
        gx, gy = int(pt[0] * 500), int(pt[1] * 500)
        out = []; seen = set()
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for r in osm_sc_grid.get((gx + dx, gy + dy), ()):
                    if r[0] not in seen:
                        seen.add(r[0]); out.append(r)
        return out

    TRUE_EXP_TOKENS = ("台61", "台62", "台64", "台65", "台66", "台68", "台72", "台74", "台76",
                       "台78", "台82", "台84", "台86", "台88", "快速", "高架", "環快", "市民大道",
                       "建國", "新生高", "水源", "洲美", "環東", "堤頂", "淡江大橋", "國道")

    # ------------------------------------------------------------------
    # [C1-1] Fix `expressway` + `allow_scooter=1` invariant
    # ------------------------------------------------------------------
    exp_sc_fixed = []
    for lid, o in osm_links.items():
        if o[5] == "expressway" and o[13] == 1:
            # Check if Reference treats this exact link as a surface arterial/major/minor road
            surf_cls = None
            if o[18]:
                for r in _ref_near(o[18][1]):
                    if r[8] == 1 and r[3] in ("arterial", "major_road", "minor_road", "collector"):
                        if _poly_dist_m(o[18][1], r[12]) <= 25.0 and _dir_ok(o[7], o[17], r[5], r[11], 32.0):
                            surf_cls = r[3]
                            break
            if surf_cls and not any(k in o[3] or k in o[4] for k in TRUE_EXP_TOKENS):
                o[5] = surf_cls
                exp_sc_fixed.append((surf_cls, 1, lid))
            else:
                o[13] = 0
                exp_sc_fixed.append(("expressway", 0, lid))
    if exp_sc_fixed:
        ocon.executemany("UPDATE road_links SET road_class=?, allow_scooter=? WHERE link_id=?", exp_sc_fixed)

    # ------------------------------------------------------------------
    # [C1-2] Multi-sample combined-carriageway scooter parity (bridges, under_viaduct, normal surface)
    # ------------------------------------------------------------------
    def _has_preexisting_osm_parallel_sc(o: list, max_d: float = 32.0) -> bool:
        if not o[18]:
            return False
        hits = 0
        for sp in o[18]:
            found_pt = False
            for p in _osm_sc_near(sp):
                if p[0] == o[0]:
                    continue
                if p[15] != o[15]:
                    continue
                # Must be same elevation OR a dedicated motorcycle corridor (car=0)
                if p[14] != o[14] and p[11] != 0:
                    continue
                if _poly_dist_m(sp, p[19]) <= max_d and _dir_ok(o[7], o[17], p[7], p[17], 35.0):
                    found_pt = True
                    break
            if found_pt:
                hits += 1
        return hits >= 2

    sc_parity_updates = []
    for lid, o in osm_links.items():
        if not (o[11] == 1 and o[13] == 0 and o[5] != "freeway"):
            continue
        if not o[18]:
            continue
        nm, rf = o[3], o[4]
        is_under_v = (o[6] == "under_viaduct")
        is_true_exp_name = any(k in nm or k in rf for k in TRUE_EXP_TOKENS)
        if o[5] == "expressway" and is_true_exp_name and not is_under_v:
            continue
        # Scope: under_viaduct, bridges/arterial_viaduct/overpass, normal/divided_road surface arterials/major/minor,
        # OR named-bridge fast_lane (e.g. 浮洲橋/秀朗大橋)
        eligible = (
            is_under_v
            or o[6] in ("bridge", "arterial_viaduct", "overpass", "underpass_surface")
            or (o[5] in ("arterial", "major_road", "minor_road", "collector") and o[6] in ("normal", "divided_road"))
            or (o[6] == "fast_lane" and "橋" in nm)
            or (o[5] == "expressway" and "橋" in nm and not is_true_exp_name)
        )
        if not eligible:
            continue
        # Never touch genuine freeway/expressway ramps unless named bridge (like 秀朗橋入口匝道 -> wait: check if REF has sc=1!)
        if o[6] in ("freeway_ramp", "freeway_viaduct"):
            continue
        if _has_preexisting_osm_parallel_sc(o, 32.0):
            continue

        # Multi-sample check against Reference: at least 2 of 3 sample points must match Reference allow_scooter=1
        ref_hits = 0
        best_ref_cls = None
        for sp in o[18]:
            found_pt = False
            for r in _ref_near(sp):
                if r[8] != 1 or r[3] in ("freeway", "expressway"):
                    continue
                if r[10] != o[15]:  # tunnel parity
                    continue
                if is_under_v:
                    if r[9] != 0:  # under_viaduct MUST match ground-level Reference road!
                        continue
                else:
                    same_nm = (nm and r[1] and (nm[:2] == r[1][:2]))
                    if r[9] != o[14] and not (same_nm and "橋" in nm):
                        continue
                if _poly_dist_m(sp, r[12]) <= 35.0 and _dir_ok(o[7], o[17], r[5], r[11], 32.0):
                    found_pt = True
                    if best_ref_cls is None and r[3] in ("arterial", "major_road", "minor_road", "collector"):
                        best_ref_cls = r[3]
                    break
            if found_pt:
                ref_hits += 1
        if ref_hits >= 2:
            new_cls = o[5]
            new_form = o[6]
            if o[5] == "expressway":
                new_cls = best_ref_cls or "major_road"
                if o[6] in ("expressway_viaduct", "interchange_ramp") and "橋" in nm:
                    new_form = "bridge"
            o[5] = new_cls
            o[6] = new_form
            o[13] = 1
            sc_parity_updates.append((new_cls, new_form, 1, lid))

    if sc_parity_updates:
        ocon.executemany("UPDATE road_links SET road_class=?, road_form=?, allow_scooter=? WHERE link_id=?", sc_parity_updates)

    # ------------------------------------------------------------------
    # [C1-3] Restore `road_form='normal'` on public highways falsely tagged `restricted_lane`
    # (e.g. 台20臨105線 南橫公路, 台24線 霧台公路), keeping genuine resident-only 中橫便道 (`台8臨37`)!
    # ------------------------------------------------------------------
    hwy_unrestr = []
    for lid, o in osm_links.items():
        if o[5] not in ("arterial", "major_road", "minor_road") or o[6] != "restricted_lane":
            continue
        if "便道" in o[3] or "台8臨37" in o[3] or "台8臨37" in o[4]:
            continue
        # Verify Reference has a normal (non-restricted) road along this corridor
        if o[18]:
            hits = 0
            for sp in o[18]:
                for r in _ref_near(sp):
                    if r[6] == 1 and r[4] != "restricted_lane" and _poly_dist_m(sp, r[12]) <= 35.0:
                        hits += 1
                        break
            if hits >= 2:
                o[6] = "normal"
                hwy_unrestr.append(("normal", lid))
    if hwy_unrestr:
        ocon.executemany("UPDATE road_links SET road_form=? WHERE link_id=?", hwy_unrestr)

    # ------------------------------------------------------------------
    # [C1-4] Aligned-bearing 3-point check for long unverified unnamed `lane`/`track` links
    # ------------------------------------------------------------------
    unver_demoted = []
    for lid, o in osm_links.items():
        if o[5] not in ("lane", "track") or o[6] == "restricted_lane":
            continue
        if o[3] or o[11] == 0 or o[14] == 1 or o[15] == 1 or o[16] == 1:
            continue
        if not (o[8] >= 350.0 or o[9] >= 45):
            continue
        if not o[18]:
            continue
        aligned_hits = 0
        for sp in o[18]:
            for r in _ref_near(sp):
                if (r[6] == 1 or r[8] == 1) and r[4] != "restricted_lane" and r[9] == 0 and r[10] == 0:
                    if _poly_dist_m(sp, r[12]) <= 30.0 and _dir_ok(o[7], o[17], r[5], r[11], 30.0):
                        aligned_hits += 1
                        break
        if aligned_hits < 2:
            o[6] = "restricted_lane"
            sf = min(o[9], 20 if o[5] == "track" else 25)
            sb = min(o[10], 20 if o[5] == "track" else 25)
            unver_demoted.append(("restricted_lane", sf, sb, lid))
    if unver_demoted:
        ocon.executemany("UPDATE road_links SET road_form=?, speed_fwd_kmh=?, speed_bwd_kmh=? WHERE link_id=?", unver_demoted)

    # ------------------------------------------------------------------
    # [C1-5] Extended strictly non-expressway orphan motorcycle corridor stitching (<=4 hops, <=450m)
    # ------------------------------------------------------------------
    sc_in2: dict[int, int] = defaultdict(int)
    sc_out2: dict[int, int] = defaultdict(int)
    for o in osm_links.values():
        if o[13] != 1:
            continue
        if o[7] in ("forward", "both"):
            sc_out2[o[1]] += 1; sc_in2[o[2]] += 1
        if o[7] in ("backward", "both"):
            sc_out2[o[2]] += 1; sc_in2[o[1]] += 1

    stitch2: set[int] = set()
    stitched_corr2 = 0

    def _stitch_bfs2(start_node: int, backward: bool) -> list[int]:
        q = deque([(start_node, 0, 0.0, [])])
        visited = {start_node}
        while q:
            u, hops, dist_m, path = q.popleft()
            if hops >= 4:
                continue
            for alid in node_adj.get(u, ()):
                ao = osm_links[alid]
                if ao[11] != 1 or ao[13] != 0:
                    continue
                # STRICTLY never open freeway OR expressway links!
                if ao[5] in ("freeway", "expressway") or ao[6] in ("freeway_ramp", "freeway_viaduct", "expressway_viaduct"):
                    continue
                ndist = dist_m + ao[8]
                if ndist > 450.0:
                    continue
                v = -1
                if backward:
                    if ao[2] == u and ao[7] in ("forward", "both"): v = ao[1]
                    elif ao[1] == u and ao[7] in ("backward", "both"): v = ao[2]
                else:
                    if ao[1] == u and ao[7] in ("forward", "both"): v = ao[2]
                    elif ao[2] == u and ao[7] in ("backward", "both"): v = ao[1]
                if v < 0 or v in visited:
                    continue
                npath = path + [alid]
                if (backward and sc_in2.get(v, 0) > 0) or ((not backward) and sc_out2.get(v, 0) > 0):
                    return npath
                visited.add(v)
                q.append((v, hops + 1, ndist, npath))
        return []

    for lid, o in osm_links.items():
        if not (o[11] == 0 and o[13] == 1):
            continue
        if o[7] == "forward": ent, ext = o[1], o[2]
        elif o[7] == "backward": ent, ext = o[2], o[1]
        else: continue
        if sc_in2.get(ent, 0) == 0:
            p = _stitch_bfs2(ent, True)
            if p:
                stitched_corr2 += 1
                stitch2.update(p)
        if sc_out2.get(ext, 0) == 0:
            p = _stitch_bfs2(ext, False)
            if p:
                stitched_corr2 += 1
                stitch2.update(p)
    if stitch2:
        ocon.executemany("UPDATE road_links SET allow_scooter=1 WHERE link_id=?", [(sl,) for sl in stitch2])

    ocon.commit()
    ocon.close()
    lcon.close()
    res = {
        "exp_scooter_invariant_fixed": len(exp_sc_fixed),
        "surface_bridge_underviaduct_sc_restored": len(sc_parity_updates),
        "public_hwy_unrestricted": len(hwy_unrestr),
        "aligned_unverified_lanes_demoted": len(unver_demoted),
        "orphan_moto_stitched_c1": stitched_corr2,
        "orphan_moto_stubs_c1": len(stitch2),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[HardenC1] Done in {res['elapsed_sec']}s: {res}", flush=True)
    return res


def harden_cycle2_v29_in_gpkg(gpkg_path: str, legacy_path: str) -> dict:
    """Cycle 2 pure graph-topology systemic hardening driven by 500-route Cycle 2 + 540 regression:
    1. All non-freeway/non-expressway `road_form='slow_lane'` links MUST allow scooters (`allow_scooter=1`).
    2. Same-name `allow_scooter=0` sandwich repair (1-hop & multi-hop <=5 hops): repairs isolated
       `allow_scooter=0` slivers sandwiched between two `allow_scooter=1` links of the exact same road
       name (e.g. 台9乙線 賓朗路 #284129 36m, 忠孝橋 #1085979 23m, 環中路四段, 市道187丙線, 水管路三段,
       新港社大道), strictly excluding true fast_lanes that have a parallel slow/scooter lane within 35m
       and excluding freeways & genuine elevated expressway routes.
    3. Half-open bridge/viaduct approach stitching: any `bridge` / `arterial_viaduct` / `overpass`
       link with `allow_scooter=1` whose entry has 0 incoming scooter edges or exit has 0 outgoing
       scooter edges (e.g. 秀朗大橋 #426844 -> #1047567, 浮洲橋 #298562/#470969 -> 市道116線) is
       stitched across <=4 non-freeway/non-true-expressway hops (<=1,100m) to restore full bridge flow.
    4. Restore active `oneway` on public `closed` roads where Reference confirms active open road
       (e.g. 台9線 新興橋, 市道113線) and fix non-freeway same-name BigBike=0 surface sandwiches.
    """
    t0 = time.time()
    from collections import defaultdict, deque
    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(legacy_path)
    ocon.execute("PRAGMA journal_mode=WAL")
    ocon.execute("PRAGMA synchronous=NORMAL")

    def _dec_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob or len(blob) < 16: return []
        off = skip_gpkg_hdr(blob)
        if off + 9 > len(blob): return []
        bo = "<" if blob[off] == 1 else ">"
        if (struct.unpack_from(bo + "I", blob, off + 1)[0] & 0xFF) != 2: return []
        npts = struct.unpack_from(bo + "I", blob, off + 5)[0]
        if npts < 2 or off + 9 + npts * 16 > len(blob): return []
        return [struct.unpack_from(bo + "2d", blob, off + 9 + i * 16) for i in range(npts)]

    def _hav_m(p0, p1) -> float:
        return math.hypot((p1[0] - p0[0]) * 101700.0, (p1[1] - p0[1]) * 110750.0)

    def _mid(pts):
        return pts[len(pts) // 2] if pts else (0.0, 0.0)

    print("[HardenC2] Loading OSM road_links...", flush=True)
    # rec: [0:lid, 1:fn, 2:tn, 3:name, 4:ref, 5:cls, 6:form, 7:ow, 8:len, 9:car, 10:bb, 11:sc, 12:elev, 13:tun, 14:mid]
    osm_links: dict[int, list] = {}
    node_adj: dict[int, list[int]] = defaultdict(list)
    slow_or_ded_grid: dict[tuple[int, int], list] = defaultdict(list)

    for row in ocon.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[14])
        m = _mid(pts)
        rec = [row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", row[6] or "",
               row[7] or "both", float(row[8] or 0.0), int(row[9] or 0), int(row[10] or 0),
               int(row[11] or 0), int(row[12] or 0), int(row[13] or 0), m]
        osm_links[row[0]] = rec
        node_adj[row[1]].append(row[0])
        node_adj[row[2]].append(row[0])
        if rec[11] == 1 and (rec[6] == "slow_lane" or rec[9] == 0) and m != (0.0, 0.0):
            slow_or_ded_grid[(int(m[0] * 500), int(m[1] * 500))].append(rec)

    TRUE_EXP_TOKENS = ("台61", "台62", "台64", "台65", "台66", "台68", "台72", "台74", "台76",
                       "台78", "台82", "台84", "台86", "台88", "快速", "高架", "環快", "市民大道",
                       "建國", "新生高", "水源", "洲美", "環東", "堤頂", "淡江大橋", "國道")

    def _is_true_exp(o: list) -> bool:
        return o[5] == "freeway" or (o[5] == "expressway" and any(k in o[3] or k in o[4] for k in TRUE_EXP_TOKENS))

    def _has_parallel_slow_or_ded(o: list, max_d: float = 38.0) -> bool:
        m = o[14]
        if m == (0.0, 0.0): return False
        gx, gy = int(m[0] * 500), int(m[1] * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for p in slow_or_ded_grid.get((gx + dx, gy + dy), ()):
                    if p[0] == o[0]: continue
                    if p[13] != o[13]: continue
                    if _hav_m(m, p[14]) <= max_d:
                        if p[9] == 0 or (o[3] and p[3] and (o[3][:2] == p[3][:2])):
                            return True
        return False

    # ------------------------------------------------------------------
    # [C2-1] All non-freeway/non-expressway `slow_lane` MUST allow scooters!
    # ------------------------------------------------------------------
    slow_fixed = []
    for lid, o in osm_links.items():
        if o[6] == "slow_lane" and o[9] == 1 and o[11] == 0 and o[5] not in ("freeway", "expressway"):
            o[11] = 1
            slow_fixed.append((lid,))
            if o[14] != (0.0, 0.0):
                slow_or_ded_grid[(int(o[14][0] * 500), int(o[14][1] * 500))].append(o)
    if slow_fixed:
        ocon.executemany("UPDATE road_links SET allow_scooter=1 WHERE link_id=?", slow_fixed)

    # ------------------------------------------------------------------
    # [C2-2] Same-name `allow_scooter=0` sandwich breaks (1-hop & <=5-hop chains)
    # ------------------------------------------------------------------
    in_names: dict[int, set[str]] = defaultdict(set)
    out_names: dict[int, set[str]] = defaultdict(set)
    for o in osm_links.values():
        if not o[3] or o[11] != 1: continue
        if o[7] in ("forward", "both"):
            out_names[o[1]].add(o[3]); in_names[o[2]].add(o[3])
        if o[7] in ("backward", "both"):
            out_names[o[2]].add(o[3]); in_names[o[1]].add(o[3])

    sc0_by_name: dict[str, list[list]] = defaultdict(list)
    for o in osm_links.values():
        if not o[3] or o[9] != 1 or o[11] != 0: continue
        if _is_true_exp(o): continue
        if o[6] in ("freeway_ramp", "freeway_viaduct"): continue
        if o[6] == "fast_lane" and "橋" not in o[3]: continue
        if _has_parallel_slow_or_ded(o, 38.0): continue
        sc0_by_name[o[3]].append(o)

    sandwich_updates: dict[int, tuple[str, str, int]] = {}
    for nm, lst in sc0_by_name.items():
        adj_n: dict[int, list[tuple[int, list]]] = defaultdict(list)
        for o in lst:
            if o[7] in ("forward", "both"): adj_n[o[1]].append((o[2], o))
            if o[7] in ("backward", "both"): adj_n[o[2]].append((o[1], o))
        starts = [u for u in adj_n if nm in in_names[u]]
        for st in starts:
            q = deque([(st, [], 0.0)])
            vis = {st}
            while q:
                u, path, dm = q.popleft()
                if len(path) >= 5: continue
                for v, o in adj_n[u]:
                    ndm = dm + o[8]
                    if ndm > 2200.0: continue
                    np = path + [o]
                    if nm in out_names[v]:
                        for item in np:
                            ncls = "arterial" if item[5] == "expressway" else item[5]
                            nform = "bridge" if (item[5] == "expressway" and "橋" in item[3]) else item[6]
                            sandwich_updates[item[0]] = (ncls, nform, 1)
                    elif v not in vis:
                        vis.add(v)
                        q.append((v, np, ndm))

    if sandwich_updates:
        for lid, (ncls, nform, nsc) in sandwich_updates.items():
            o = osm_links[lid]
            o[5], o[6], o[11] = ncls, nform, nsc
        ocon.executemany(
            "UPDATE road_links SET road_class=?, road_form=?, allow_scooter=? WHERE link_id=?",
            [(v[0], v[1], v[2], k) for k, v in sandwich_updates.items()]
        )

    # ------------------------------------------------------------------
    # [C2-3] Half-open bridge/viaduct scooter approach stitching (e.g. 秀朗大橋 #1047567, 浮洲橋 市道116線)
    # ------------------------------------------------------------------
    sc_in: dict[int, int] = defaultdict(int)
    sc_out: dict[int, int] = defaultdict(int)
    for o in osm_links.values():
        if o[11] != 1: continue
        if o[7] in ("forward", "both"): sc_out[o[1]] += 1; sc_in[o[2]] += 1
        if o[7] in ("backward", "both"): sc_out[o[2]] += 1; sc_in[o[1]] += 1

    bridge_stitch: dict[int, tuple[str, str, int]] = {}
    half_open_bridges_fixed = 0

    def _bridge_bfs(start_node: int, backward: bool, bridge_name: str) -> list[int]:
        q = deque([(start_node, 0, 0.0, [])])
        vis = {start_node}
        while q:
            u, hops, dm, path = q.popleft()
            if hops >= 4: continue
            for alid in node_adj.get(u, ()):
                ao = osm_links[alid]
                if ao[9] != 1 or ao[11] != 0: continue
                if _is_true_exp(ao) or ao[6] in ("freeway_ramp", "freeway_viaduct"): continue
                # Keep stitching constrained to bridge/viaduct/same-bridge/route approaches (never random fast lanes)
                if ao[6] == "fast_lane" and not (
                    (bridge_name and ao[3] and ao[3][:2] == bridge_name[:2])
                    or "橋" in ao[3] or ao[4].startswith("市道") or ao[4].startswith("縣道")
                ):
                    continue
                ndm = dm + ao[8]
                if ndm > 1200.0: continue
                v = -1
                if backward:
                    if ao[2] == u and ao[7] in ("forward", "both"): v = ao[1]
                    elif ao[1] == u and ao[7] in ("backward", "both"): v = ao[2]
                else:
                    if ao[1] == u and ao[7] in ("forward", "both"): v = ao[2]
                    elif ao[2] == u and ao[7] in ("backward", "both"): v = ao[1]
                if v < 0 or v in vis: continue
                np = path + [alid]
                if (backward and sc_in.get(v, 0) > 0) or ((not backward) and sc_out.get(v, 0) > 0):
                    return np
                vis.add(v)
                q.append((v, hops + 1, ndm, np))
        return []

    for lid, o in osm_links.items():
        if o[11] != 1 or o[5] in ("freeway", "expressway"): continue
        if o[6] not in ("bridge", "arterial_viaduct", "overpass") and "橋" not in o[3]: continue
        if o[7] == "forward": ent, ext = o[1], o[2]
        elif o[7] == "backward": ent, ext = o[2], o[1]
        else: continue
        if sc_in.get(ent, 0) == 0:
            p = _bridge_bfs(ent, True, o[3])
            if p:
                half_open_bridges_fixed += 1
                for sl in p:
                    ao = osm_links[sl]
                    ncls = "major_road" if ao[5] == "expressway" else ao[5]
                    bridge_stitch[sl] = (ncls, ao[6], 1)
        if sc_out.get(ext, 0) == 0:
            p = _bridge_bfs(ext, False, o[3])
            if p:
                half_open_bridges_fixed += 1
                for sl in p:
                    ao = osm_links[sl]
                    ncls = "major_road" if ao[5] == "expressway" else ao[5]
                    bridge_stitch[sl] = (ncls, ao[6], 1)

    if bridge_stitch:
        for lid, (ncls, nform, nsc) in bridge_stitch.items():
            o = osm_links[lid]
            o[5], o[6], o[11] = ncls, nform, nsc
        ocon.executemany(
            "UPDATE road_links SET road_class=?, road_form=?, allow_scooter=? WHERE link_id=?",
            [(v[0], v[1], v[2], k) for k, v in bridge_stitch.items()]
        )

    # ------------------------------------------------------------------
    # [C2-4] Fix closed provincial/county highways & non-freeway BigBike=0 surface sandwiches
    # ------------------------------------------------------------------
    closed_fixed = []
    for lid, o in osm_links.items():
        if o[7] != "closed" or o[5] not in ("arterial", "major_road", "minor_road", "collector"):
            continue
        if o[14] == (0.0, 0.0): continue
        # Check Reference around midpoint
        lon, lat = o[14]
        ref_ow = None
        for rrow in lcon.execute(
            "SELECT l.oneway, l.geom FROM road_links l JOIN road_nodes n ON n.node_id=l.from_node "
            "WHERE l.name=? AND l.oneway!='closed' AND l.allow_car=1", (o[3],)
        ):
            rpts = _dec_ls(rrow[1])
            if rpts and _hav_m(o[14], _mid(rpts)) <= 60.0:
                ref_ow = rrow[0]
                break
        if ref_ow:
            o[7] = ref_ow
            closed_fixed.append((ref_ow, lid))
    if closed_fixed:
        ocon.executemany("UPDATE road_links SET oneway=? WHERE link_id=?", closed_fixed)

    # Same-name BigBike=0 surface sandwiches (strictly excluding freeway & freeway ramp names like 國道/交流道)
    in_bb: dict[int, set[str]] = defaultdict(set)
    out_bb: dict[int, set[str]] = defaultdict(set)
    for o in osm_links.values():
        if not o[3] or o[10] != 1: continue
        if o[7] in ("forward", "both"): out_bb[o[1]].add(o[3]); in_bb[o[2]].add(o[3])
        if o[7] in ("backward", "both"): out_bb[o[2]].add(o[3]); in_bb[o[1]].add(o[3])

    bb_sw_fixed = []
    for lid, o in osm_links.items():
        if not o[3] or o[9] != 1 or o[10] != 0 or o[5] in ("freeway", "expressway"): continue
        if any(k in o[3] or k in o[4] for k in ("國道", "交流道", "系統", "匝道")): continue
        if (o[7] in ("forward", "both") and o[3] in in_bb[o[1]] and o[3] in out_bb[o[2]]) or \
           (o[7] == "backward" and o[3] in in_bb[o[2]] and o[3] in out_bb[o[1]]):
            o[10] = 1
            nform = "normal" if o[6] == "freeway_ramp" else o[6]
            bb_sw_fixed.append((1, nform, lid))
    if bb_sw_fixed:
        ocon.executemany("UPDATE road_links SET allow_bigbike=?, road_form=? WHERE link_id=?", bb_sw_fixed)

    ocon.commit()
    ocon.close()
    lcon.close()
    res = {
        "slow_lane_scooter_restored": len(slow_fixed),
        "same_name_scooter_sandwiches_fixed": len(sandwich_updates),
        "half_open_bridges_stitched": half_open_bridges_fixed,
        "half_open_bridge_links_opened": len(bridge_stitch),
        "closed_public_roads_reopened": len(closed_fixed),
        "bigbike_surface_sandwiches_fixed": len(bb_sw_fixed),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[HardenC2] Done in {res['elapsed_sec']}s: {res}", flush=True)
    return res


def harden_cycle3_v30_in_gpkg(gpkg_path: str, legacy_path: str) -> dict:
    """Cycle 3 systemic hardening driven by 500-route Cycle 3 forensics (zero overfitting):
    1. Purge proven phantom migrated turn restrictions (`source LIKE 'migrated%'`, non-U-turn):
       (a) Zero-match phantoms: no Reference non-self-U-turn TR within 65m matching (entry_brg ±40°, exit_brg ±40°)
           (e.g. 深坑二號橋->中山路 5.4°, 楠西北橋->澐密戰備道路 6.6°, 和平路二段->學儒橋, 賞月橋->復興路).
       (b) Slip-lane-to-major leaks: migrated TR on OSM major/collector->major/collector where every matching
           Reference TR within 60m involves a `lane`/`alley`/`track` AND Reference has a directly connected,
           unrestricted major/collector turn within 50m matching (entry_brg ±35°, exit_brg ±35°)
           (e.g. 花39->月眉六段 #31794 where Reference's 45m triangle slip-lane leaked onto the main junction).
    2. Restore `road_form='normal'` on real public highways & Reference-confirmed rural roads mis-demoted
       to `restricted_lane` (remaining 台20臨105線 links + track/collector links matching Reference open
       arterial/major/minor/collector within 18m with no separate parallel open OSM major/collector within 30m).
    3. Reopen falsely `oneway='closed'` public bridges & corridor links sandwiched between two open links
       of the same `route_ref` or `name` (fixes #870899 台9線 新興橋 severing 花東縱谷公路!).
    4. Repair island-wide degree-2 one-way collision nodes (`in=2, out=0` or `in=0, out=2`) where flipping
       the shorter conflicting one-way link resolves the collision cleanly at both endpoints (fixes
       中壢服務區 #709386, 臨港大道 #931906, 南榮路 #282335, 橋燕路 #1280583, etc.).
    """
    t0 = time.time()
    from collections import defaultdict
    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(legacy_path)
    ocon.execute("PRAGMA journal_mode=WAL")
    ocon.execute("PRAGMA synchronous=NORMAL")

    def _dec_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob or len(blob) < 16: return []
        off = skip_gpkg_hdr(blob)
        if off + 9 > len(blob): return []
        bo = "<" if blob[off] == 1 else ">"
        if (struct.unpack_from(bo + "I", blob, off + 1)[0] & 0xFF) != 2: return []
        npts = struct.unpack_from(bo + "I", blob, off + 5)[0]
        if npts < 2 or off + 9 + npts * 16 > len(blob): return []
        return [struct.unpack_from(bo + "2d", blob, off + 9 + i * 16) for i in range(npts)]

    def _hav_m(p0, p1) -> float:
        return math.hypot((p1[0] - p0[0]) * 101700.0, (p1[1] - p0[1]) * 110750.0)

    def _brg(p, q) -> float:
        return (math.degrees(math.atan2((q[0] - p[0]) * 101700.0, (q[1] - p[1]) * 110750.0)) + 360.0) % 360.0

    def _ang_diff(a: float, b: float) -> float:
        d = abs(a - b) % 360.0
        return 360.0 - d if d > 180.0 else d

    def _ep_brg(pts: list[tuple[float, float]]):
        if len(pts) < 2: return None
        acc = 0.0; bs = _brg(pts[0], pts[-1])
        for i in range(len(pts) - 1):
            d = _hav_m(pts[i], pts[i + 1])
            if acc + d >= 22.0 and d > 1e-4:
                t = (22.0 - acc) / d
                bs = _brg(pts[0], (pts[i][0] + t * (pts[i + 1][0] - pts[i][0]), pts[i][1] + t * (pts[i + 1][1] - pts[i][1])))
                break
            acc += d
        acc = 0.0; be = _brg(pts[0], pts[-1])
        for i in range(len(pts) - 1, 0, -1):
            d = _hav_m(pts[i], pts[i - 1])
            if acc + d >= 22.0 and d > 1e-4:
                t = (22.0 - acc) / d
                be = _brg((pts[i][0] + t * (pts[i - 1][0] - pts[i][0]), pts[i][1] + t * (pts[i - 1][1] - pts[i][1])), pts[-1])
                break
            acc += d
        return (pts[0][0], pts[0][1], pts[-1][0], pts[-1][1], bs, be)

    def _poly_dist_m(pt, poly) -> float:
        px, py = pt
        best = 1e9
        for i in range(len(poly) - 1):
            ax, ay = poly[i]; bx, by = poly[i + 1]
            dx, dy = (bx - ax) * 101700.0, (by - ay) * 110750.0
            l2 = dx * dx + dy * dy
            if l2 < 1e-6:
                d = math.hypot((px - ax) * 101700.0, (py - ay) * 110750.0)
            else:
                t = max(0.0, min(1.0, ((px - ax) * 101700.0 * dx + (py - ay) * 110750.0 * dy) / l2))
                d = math.hypot((px - ax) * 101700.0 - t * dx, (py - ay) * 110750.0 - t * dy)
            if d < best: best = d
        return best

    def _sample3(pts):
        if len(pts) < 2: return []
        cum = [0.0]
        for i in range(len(pts) - 1): cum.append(cum[-1] + _hav_m(pts[i], pts[i + 1]))
        tot = cum[-1]
        if tot < 1e-3: return [pts[0]] * 3
        out = []
        for f in (0.25, 0.50, 0.75):
            tgt = tot * f
            for i in range(len(pts) - 1):
                if cum[i + 1] >= tgt or i == len(pts) - 2:
                    seg = cum[i + 1] - cum[i]
                    t = max(0.0, min(1.0, (tgt - cum[i]) / seg)) if seg > 1e-6 else 0.0
                    out.append((pts[i][0] + t * (pts[i + 1][0] - pts[i][0]), pts[i][1] + t * (pts[i + 1][1] - pts[i][1])))
                    break
        return out

    MAJ = {"freeway", "expressway", "highway", "arterial", "major_road", "minor_road", "collector"}
    OPEN_MAJ = {"arterial", "major_road", "minor_road", "collector"}
    MINOR = {"lane", "alley", "track"}

    # ------------------------------------------------------------------
    # [C3-1] Purge proven phantom & slip-lane-leaked migrated turn restrictions
    # ------------------------------------------------------------------
    print("[HardenC3] Indexing Reference turn restrictions & major junctions...", flush=True)
    ref_trs = []
    ref_tr_lids: set[int] = set()
    ref_prohib_pairs: set[tuple[int, int]] = set()
    for lp in lcon.execute("SELECT link_path FROM turn_restrictions"):
        toks = [int(x) for x in str(lp[0]).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2: continue
        if len(toks) == 2:
            if abs(toks[0]) == abs(toks[1]): continue
            ref_prohib_pairs.add((toks[0], toks[1]))
        ref_trs.append(toks)
        ref_tr_lids.add(abs(toks[0])); ref_tr_lids.add(abs(toks[-1]))

    ref_geom_ep: dict[int, tuple] = {}
    ref_open_maj_grid: dict[tuple[int, int], list] = defaultdict(list)
    ref_maj_in: dict[int, list] = defaultdict(list)
    ref_maj_out: dict[int, list] = defaultdict(list)
    ref_node_xy: dict[int, tuple[float, float]] = {}

    for lid, fn, tn, nm, rcls, rform, ow, spd, acar, g in lcon.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, speed_fwd_kmh, allow_car, geom FROM road_links"
    ):
        need_tr = (lid in ref_tr_lids)
        is_open_maj = (acar == 1 and ow != "closed" and rform != "restricted_lane" and rcls in OPEN_MAJ)
        if not need_tr and not is_open_maj:
            continue
        pts = _dec_ls(g)
        if len(pts) < 2:
            continue
        ep = _ep_brg(pts)
        if need_tr and ep:
            ref_geom_ep[lid] = (rcls or "", ep)
        if is_open_maj and ep:
            xs = [p[0] for p in pts]; ys = [p[1] for p in pts]
            rec_m = (lid, rcls, int(spd or 40), pts)
            for gx in range(int(min(xs) * 300), int(max(xs) * 300) + 1):
                for gy in range(int(min(ys) * 300), int(max(ys) * 300) + 1):
                    ref_open_maj_grid[(gx, gy)].append(rec_m)
            ref_node_xy[fn] = (ep[0], ep[1])
            ref_node_xy[tn] = (ep[2], ep[3])
            if ow in ("forward", "both"):
                ref_maj_in[tn].append((+lid, ep[5]))
                ref_maj_out[fn].append((+lid, ep[4]))
            if ow in ("backward", "both"):
                ref_maj_in[fn].append((-lid, (ep[4] + 180.0) % 360.0))
                ref_maj_out[tn].append((-lid, (ep[5] + 180.0) % 360.0))

    ref_tr_grid: dict[tuple[int, int], list] = defaultdict(list)
    for toks in ref_trs:
        g0 = ref_geom_ep.get(abs(toks[0])); g1 = ref_geom_ep.get(abs(toks[-1]))
        if not g0 or not g1: continue
        f0 = (toks[0] > 0); f1 = (toks[-1] > 0)
        e0, e1 = g0[1], g1[1]
        jx, jy = (e0[2], e0[3]) if f0 else (e0[0], e0[1])
        ab = e0[5] if f0 else (e0[4] + 180.0) % 360.0
        db = e1[4] if f1 else (e1[5] + 180.0) % 360.0
        ref_tr_grid[(int(jx * 500), int(jy * 500))].append((jx, jy, ab, db, g0[0], g1[0]))

    # Index Reference major nodes for legal-turn verification
    ref_junc_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    for nd, (nx, ny) in ref_node_xy.items():
        if ref_maj_in.get(nd) and ref_maj_out.get(nd):
            ref_junc_grid[(int(nx * 500), int(ny * 500))].append(nd)

    def _ref_has_legal_maj_turn(jx: float, jy: float, ab: float, db: float) -> bool:
        gx, gy = int(jx * 500), int(jy * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for nd in ref_junc_grid.get((gx + dx, gy + dy), ()):
                    nx, ny = ref_node_xy[nd]
                    if _hav_m((jx, jy), (nx, ny)) > 50.0:
                        continue
                    for sl_in, b_in in ref_maj_in[nd]:
                        if _ang_diff(ab, b_in) > 35.0:
                            continue
                        for sl_out, b_out in ref_maj_out[nd]:
                            if abs(sl_in) == abs(sl_out):
                                continue
                            if _ang_diff(db, b_out) <= 35.0 and (sl_in, sl_out) not in ref_prohib_pairs:
                                return True
        return False

    # Load OSM turn_restrictions & needed geometries
    otrs = ocon.execute(
        "SELECT rowid, link_path, source FROM turn_restrictions WHERE source LIKE 'migrated%'"
    ).fetchall()
    tr_lids: set[int] = set()
    for _, lp, _ in otrs:
        for x in str(lp).split(","):
            if x.lstrip("+-").isdigit():
                tr_lids.add(abs(int(x)))

    osm_tr_ep: dict[int, tuple] = {}
    osm_open_maj_grid: dict[tuple[int, int], list] = defaultdict(list)
    osm_restr_cands: list[tuple] = []
    osm_closed_cands: list[tuple] = []
    osm_all_meta: dict[int, list] = {}
    node_adj_all: dict[int, list[int]] = defaultdict(list)

    for lid, fn, tn, nm, rref, rcls, rform, ow, lm, sf, sb, acar, g in ocon.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
        "length_m, speed_fwd_kmh, speed_bwd_kmh, allow_car, geom FROM road_links"
    ):
        nm_s = nm or ""; rf_s = rref or ""; rc_s = rcls or ""; rfm_s = rform or ""; ow_s = ow or "both"
        osm_all_meta[lid] = [lid, fn, tn, nm_s, rf_s, rc_s, rfm_s, ow_s, float(lm or 0.0), int(sf or 30), int(sb or 30), int(acar or 0)]
        node_adj_all[fn].append(lid); node_adj_all[tn].append(lid)

        need_ep = (lid in tr_lids)
        is_open_maj = (acar == 1 and ow_s != "closed" and rfm_s != "restricted_lane" and rc_s in OPEN_MAJ)
        is_restr_cand = (acar == 1 and rfm_s == "restricted_lane" and rc_s in ("arterial", "major_road", "minor_road", "collector", "track"))
        is_closed_cand = (ow_s == "closed")
        if not (need_ep or is_open_maj or is_restr_cand or is_closed_cand):
            continue
        pts = _dec_ls(g)
        if len(pts) < 2:
            continue
        if need_ep:
            ep = _ep_brg(pts)
            if ep: osm_tr_ep[lid] = (rc_s, ep)
        if is_open_maj:
            xs = [p[0] for p in pts]; ys = [p[1] for p in pts]
            for gx in range(int(min(xs) * 300), int(max(xs) * 300) + 1):
                for gy in range(int(min(ys) * 300), int(max(ys) * 300) + 1):
                    osm_open_maj_grid[(gx, gy)].append((lid, pts))
        if is_restr_cand:
            osm_restr_cands.append((lid, nm_s, rf_s, rc_s, int(sf or 30), int(sb or 30), pts))
        if is_closed_cand:
            osm_closed_cands.append((lid, fn, tn, nm_s, rf_s, rc_s, rfm_s, pts))

    del_phantom_zero: list[tuple[int]] = []
    del_phantom_slip: list[tuple[int]] = []
    for rid, lp, src in otrs:
        toks = [int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2: continue
        g0 = osm_tr_ep.get(abs(toks[0])); g1 = osm_tr_ep.get(abs(toks[-1]))
        if not g0 or not g1: continue
        f0 = (toks[0] > 0); f1 = (toks[-1] > 0)
        e0, e1 = g0[1], g1[1]
        jx, jy = (e0[2], e0[3]) if f0 else (e0[0], e0[1])
        ab = e0[5] if f0 else (e0[4] + 180.0) % 360.0
        db = e1[4] if f1 else (e1[5] + 180.0) % 360.0
        tdeg = (db - ab + 540.0) % 360.0 - 180.0
        if abs(tdeg) >= 145.0:
            continue  # Keep U-turn prohibitions intact

        gx, gy = int(jx * 500), int(jy * 500)
        has_any = False
        has_maj = False
        has_minor = False
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rec in ref_tr_grid.get((gx + dx, gy + dy), ()):
                    if _hav_m((jx, jy), (rec[0], rec[1])) <= 65.0 and _ang_diff(ab, rec[2]) <= 40.0 and _ang_diff(db, rec[3]) <= 40.0:
                        has_any = True
                        if rec[4] in MINOR or rec[5] in MINOR:
                            has_minor = True
                        else:
                            has_maj = True
        if not has_any:
            del_phantom_zero.append((rid,))
        elif (g0[0] in MAJ and g1[0] in MAJ) and has_minor and not has_maj:
            if _ref_has_legal_maj_turn(jx, jy, ab, db):
                del_phantom_slip.append((rid,))

    if del_phantom_zero or del_phantom_slip:
        ocon.executemany("DELETE FROM turn_restrictions WHERE rowid=?", del_phantom_zero + del_phantom_slip)

    # ------------------------------------------------------------------
    # [C3-2] Restore `road_form='normal'` on Reference-confirmed open roads mis-demoted to `restricted_lane`
    # ------------------------------------------------------------------
    restr_restored: list[tuple[str, str, int, int, int]] = []
    SKIP_RESTR_KW = ("便道", "台8臨37", "林道", "步道", "自行車", "單車")
    for lid, nm, rref, rcls, sf, sb, pts in osm_restr_cands:
        if any(k in nm or k in rref for k in SKIP_RESTR_KW):
            continue
        s3 = _sample3(pts)
        if not s3: continue
        is_hwy = rcls in ("arterial", "major_road", "minor_road")
        max_d = 35.0 if is_hwy else 18.0
        hits = 0
        ref_spd = 0
        for sp in s3:
            gx, gy = int(sp[0] * 300), int(sp[1] * 300)
            found = False
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for r in ref_open_maj_grid.get((gx + dx, gy + dy), ()):
                        if _poly_dist_m(sp, r[3]) <= max_d:
                            found = True
                            if ref_spd == 0: ref_spd = r[2]
                            break
                    if found: break
                if found: break
            if found: hits += 1
        if hits < 2:
            continue
        if not is_hwy:
            # Guard against un-restricting parallel private/campus tracks next to an existing open OSM road
            par_hits = 0
            for sp in s3:
                gx, gy = int(sp[0] * 300), int(sp[1] * 300)
                p_found = False
                for dx in (-1, 0, 1):
                    for dy in (-1, 0, 1):
                        for olid, opts in osm_open_maj_grid.get((gx + dx, gy + dy), ()):
                            if olid != lid and _poly_dist_m(sp, opts) <= 30.0:
                                p_found = True; break
                        if p_found: break
                    if p_found: break
                if p_found: par_hits += 1
            if par_hits >= 2:
                continue
        new_cls = "collector" if rcls == "track" else rcls
        new_sf = max(sf, min(ref_spd or 30, 40)) if rcls == "track" else sf
        new_sb = max(sb, min(ref_spd or 30, 40)) if rcls == "track" else sb
        restr_restored.append((new_cls, "normal", new_sf, new_sb, lid))

    if restr_restored:
        ocon.executemany(
            "UPDATE road_links SET road_class=?, road_form=?, speed_fwd_kmh=?, speed_bwd_kmh=? WHERE link_id=?",
            restr_restored,
        )

    # ------------------------------------------------------------------
    # [C3-3] Reopen falsely `oneway='closed'` corridor bridges/links sandwiched between open links
    # ------------------------------------------------------------------
    closed_reopened: list[tuple[str, int]] = []
    for lid, fn, tn, nm, rref, rcls, rform, pts in osm_closed_cands:
        fn_nbs = [osm_all_meta[a] for a in node_adj_all[fn] if a != lid and osm_all_meta[a][7] != "closed" and osm_all_meta[a][11] == 1]
        tn_nbs = [osm_all_meta[a] for a in node_adj_all[tn] if a != lid and osm_all_meta[a][7] != "closed" and osm_all_meta[a][11] == 1]
        if not fn_nbs or not tn_nbs:
            continue
        same_ref = bool(rref and any(x[4] == rref for x in fn_nbs) and any(x[4] == rref for x in tn_nbs))
        same_nm = bool(nm and any(x[3] == nm for x in fn_nbs) and any(x[3] == nm for x in tn_nbs))
        ref_open = False
        if not (same_ref or same_nm):
            s3 = _sample3(pts)
            if s3:
                sp = s3[1]
                gx, gy = int(sp[0] * 300), int(sp[1] * 300)
                for dx in (-1, 0, 1):
                    for dy in (-1, 0, 1):
                        for r in ref_open_maj_grid.get((gx + dx, gy + dy), ()):
                            if _poly_dist_m(sp, r[3]) <= 22.0:
                                ref_open = True; break
                        if ref_open: break
                    if ref_open: break
        if same_ref or same_nm or ref_open:
            # Inherit 'both' if either neighbor is 'both', otherwise match neighbor direction
            new_ow = "both" if any(x[7] == "both" for x in fn_nbs + tn_nbs) else "forward"
            osm_all_meta[lid][7] = new_ow
            closed_reopened.append((new_ow, lid))
    if closed_reopened:
        ocon.executemany("UPDATE road_links SET oneway=? WHERE link_id=?", closed_reopened)

    # ------------------------------------------------------------------
    # [C3-4] Repair island-wide degree-2 one-way collision nodes (`in=2, out=0` or `in=0, out=2`)
    # ------------------------------------------------------------------
    in_c: dict[int, list[int]] = defaultdict(list)
    out_c: dict[int, list[int]] = defaultdict(list)
    inc_c: dict[int, list[int]] = defaultdict(list)
    for lid, m in osm_all_meta.items():
        if m[11] != 1 or m[7] == "closed": continue
        inc_c[m[1]].append(lid); inc_c[m[2]].append(lid)
        if m[7] in ("forward", "both"): out_c[m[1]].append(lid); in_c[m[2]].append(lid)
        if m[7] in ("backward", "both"): out_c[m[2]].append(lid); in_c[m[1]].append(lid)

    ow_flipped: dict[int, str] = {}
    for nd, inc in inc_c.items():
        if len(inc) != 2: continue
        if not (len(in_c[nd]) == 0 or len(out_c[nd]) == 0): continue
        m0, m1 = osm_all_meta[inc[0]], osm_all_meta[inc[1]]
        if m0[7] not in ("forward", "backward") or m1[7] not in ("forward", "backward"):
            continue
        # Evaluate flipping candidate link c (prefer shorter link if both valid, must keep other endpoint flowing)
        cands = sorted([m0, m1], key=lambda x: x[8])
        for cand in cands:
            clid = cand[0]
            if clid in ow_flipped: continue
            other = cand[2] if cand[1] == nd else cand[1]
            # Check that flipping `cand` still leaves `other` with >=1 in and >=1 out (or deg>=3 intersection)
            was_out_of_other = (other == cand[1] and cand[7] == "forward") or (other == cand[2] and cand[7] == "backward")
            in_after = len(in_c[other]) + (1 if was_out_of_other else -1)
            out_after = len(out_c[other]) + (-1 if was_out_of_other else 1)
            if in_after >= 1 and out_after >= 1:
                new_ow = "backward" if cand[7] == "forward" else "forward"
                ow_flipped[clid] = new_ow
                break
    if ow_flipped:
        ocon.executemany("UPDATE road_links SET oneway=? WHERE link_id=?", [(v, k) for k, v in ow_flipped.items()])

    ocon.commit()
    ocon.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    ocon.execute("PRAGMA journal_mode=DELETE")
    ocon.close()
    lcon.close()
    res = {
        "phantom_zero_match_trs_removed": len(del_phantom_zero),
        "phantom_sliplane_trs_removed": len(del_phantom_slip),
        "restricted_public_roads_restored": len(restr_restored),
        "closed_corridors_reopened": len(closed_reopened),
        "deg2_oneway_collisions_fixed": len(ow_flipped),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[HardenC3] Done in {res['elapsed_sec']}s: {res}", flush=True)
    return res


def harden_taipei_turns_v31_in_gpkg(gpkg_path: str, legacy_path: str, dry_run: bool = False) -> dict:
    """Exhaustive Taipei-audit-driven island-wide turn, one-way & access hardening (v31, zero overfitting):
    1. [TPE-1] Clean `source='osm'` turn restriction conflicts & overrides:
       (a) Delete disconnected `BAD_CHAIN` `source='osm'` TRs.
       (b) Delete exact `link_path` duplicates of `source LIKE 'migrated%'` in `source='osm'` (fixes 484
           white-plate scooter two-stage left-turn overrides & 5 BigBike/Car overrides island-wide!).
       (c) On non-duplicate `source='osm'` TRs: align `applies_scooter=0` when all matching Reference TRs
           have `applies_scooter=0`; upgrade stale OSM timed TRs to 24/7 when Reference has ONLY 24/7 TRs;
           purge proven phantom 24/7 `source='osm'` TRs with ZERO Reference TR within (60m, ±40°) where
           Reference has a verified unrestricted drivable turn.
    2. [TPE-2] Enforce strict 3-point single-carriageway missing one-ways from Reference on `minor_road`/
       `collector`/`local`/`alley`/`lane` (`oneway='both'` -> Reference `forward`/`backward`), guarded by
       45m no-opposite-carriageway checks in BOTH OSM and Reference + iterative 0-new-dead-end graph
       topology safety check (fixes 400+ Taipei missing one-way streets such as 延平南路, 永康街, 虎林街,
       浦城街, 內江街, etc. that caused >50% of all Taipei illegal turns!).
    3. [TPE-3] Path-verified recovery of real, drivable, non-U-turn, non-straight (`25°..138°`) Reference
       24/7 & timed turn restrictions missing in OSM (1..4-link intersection-box BFS `<=55m` intermediate,
       preserving fast+slow lane coverage, Taiwan BigBike==Car parity, Reference `applies_scooter` parity,
       weekday-unshifted `days`, slip-lane leak guard, and >=1 legal exit invariant).
    4. [TPE-4] Restore `allow_bigbike=1` on strictly non-freeway `expressway` ramps confirmed by Reference
       (e.g. 濱江街入口匝道) and repair remaining deg-2 cul-de-sac one-way collision nodes.
    """
    t0 = time.time()
    from collections import defaultdict, deque, Counter

    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(f"file:{legacy_path}?mode=ro", uri=True)
    if not dry_run:
        ocon.execute("PRAGMA journal_mode=WAL")
        ocon.execute("PRAGMA synchronous=NORMAL")

    def _dec_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob or len(blob) < 16:
            return []
        off = skip_gpkg_hdr(blob)
        if off + 9 > len(blob):
            return []
        bo = "<" if blob[off] == 1 else ">"
        if (struct.unpack_from(bo + "I", blob, off + 1)[0] & 0xFF) != 2:
            return []
        npts = struct.unpack_from(bo + "I", blob, off + 5)[0]
        if npts < 2 or off + 9 + npts * 16 > len(blob):
            return []
        return [struct.unpack_from(bo + "2d", blob, off + 9 + i * 16) for i in range(npts)]

    def _hav_m(p0, p1) -> float:
        return math.hypot((p1[0] - p0[0]) * 101700.0, (p1[1] - p0[1]) * 110750.0)

    def _brg(p, q) -> float:
        return (math.degrees(math.atan2((q[0] - p[0]) * 101700.0, (q[1] - p[1]) * 110750.0)) + 360.0) % 360.0

    def _ang_diff(a: float, b: float) -> float:
        d = abs(a - b) % 360.0
        return 360.0 - d if d > 180.0 else d

    def _signed_turn(bi: float, bo: float) -> float:
        return (bo - bi + 540.0) % 360.0 - 180.0

    def _pt_along(pts: list[tuple[float, float]], dm: float, from_end: bool = False) -> tuple[float, float]:
        arr = pts[::-1] if from_end else pts
        acc = 0.0
        for i in range(len(arr) - 1):
            d = _hav_m(arr[i], arr[i + 1])
            if acc + d >= dm and d > 1e-4:
                t = (dm - acc) / d
                return (arr[i][0] + t * (arr[i + 1][0] - arr[i][0]), arr[i][1] + t * (arr[i + 1][1] - arr[i][1]))
            acc += d
        return arr[-1]

    def _end_brgs(pts: list[tuple[float, float]]) -> tuple[float, float]:
        chord = _hav_m(pts[0], pts[-1])
        d = min(20.0, max(5.0, chord * 0.45))
        return _brg(pts[0], _pt_along(pts, d, False)), _brg(_pt_along(pts, d, True), pts[-1])

    def _poly_dist_m(pt, poly) -> float:
        px, py = pt
        best = 1e9
        for i in range(len(poly) - 1):
            ax, ay = poly[i]
            bx, by = poly[i + 1]
            dx, dy = (bx - ax) * 101700.0, (by - ay) * 110750.0
            l2 = dx * dx + dy * dy
            if l2 < 1e-6:
                d = math.hypot((px - ax) * 101700.0, (py - ay) * 110750.0)
            else:
                t = max(0.0, min(1.0, ((px - ax) * 101700.0 * dx + (py - ay) * 110750.0 * dy) / l2))
                d = math.hypot((px - ax) * 101700.0 - t * dx, (py - ay) * 110750.0 - t * dy)
            if d < best:
                best = d
        return best

    def _sample3(pts: list[tuple[float, float]]) -> list[tuple[float, float]]:
        cum = [0.0]
        for i in range(len(pts) - 1):
            cum.append(cum[-1] + _hav_m(pts[i], pts[i + 1]))
        tot = cum[-1]
        if tot < 1e-3:
            return [pts[0]] * 3
        out = []
        for f in (0.25, 0.50, 0.75):
            tgt = tot * f
            for i in range(len(pts) - 1):
                if cum[i + 1] >= tgt or i == len(pts) - 2:
                    seg = cum[i + 1] - cum[i]
                    t = max(0.0, min(1.0, (tgt - cum[i]) / seg)) if seg > 1e-6 else 0.0
                    out.append((pts[i][0] + t * (pts[i + 1][0] - pts[i][0]), pts[i][1] + t * (pts[i + 1][1] - pts[i][1])))
                    break
        return out

    def _is_perm(days: str | None, tws: str | None, ad_set: set[str]) -> bool:
        if days and days not in ("all", ""):
            return False
        wids = [w.strip() for w in str(tws or "").split(",") if w.strip()]
        return (not wids) or all(w in ad_set for w in wids)

    def _names_compat(a: str, b: str) -> bool:
        if not a or not b:
            return True
        na = norm_road_name(a)
        nb = norm_road_name(b)
        if not na or not nb:
            return True
        return na[:2] == nb[:2] or na in nb or nb in na

    print(f"[HardenTPE] Loading time windows, OSM & Reference networks (dry_run={dry_run})...", flush=True)
    osm_ad_wids = {
        str(r[0])
        for r in ocon.execute(
            "SELECT window_id FROM time_windows WHERE time_from='00:00' AND time_to IN ('23:59','24:00')"
        )
    }
    osm_all_day_wid = "26" if "26" in osm_ad_wids else (next(iter(osm_ad_wids), "26"))
    osm_tw_map = {
        (d0, d1, t0s, t1s): wid
        for wid, d0, d1, t0s, t1s in ocon.execute(
            "SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"
        )
    }
    max_osm_wid = max(osm_tw_map.values(), default=0)
    new_osm_tws: list[tuple[int, str, str, str, str]] = []

    ref_ad_wids = {
        str(r[0])
        for r in lcon.execute(
            "SELECT window_id FROM time_windows WHERE time_from='00:00' AND time_to IN ('23:59','24:00')"
        )
    }
    ref_tw_spec = {
        str(wid): (d0, d1, t0s, t1s)
        for wid, d0, d1, t0s, t1s in lcon.execute(
            "SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"
        )
    }

    def _map_ref_tws(ref_tws_str: str | None) -> str:
        nonlocal max_osm_wid
        mapped = []
        for tok in str(ref_tws_str or "").split(","):
            tok = tok.strip()
            if not tok or tok in ref_ad_wids:
                continue
            spec = ref_tw_spec.get(tok)
            if not spec:
                continue
            owid = osm_tw_map.get(spec)
            if owid is None:
                max_osm_wid += 1
                owid = max_osm_wid
                osm_tw_map[spec] = owid
                new_osm_tws.append((owid, spec[0], spec[1], spec[2], spec[3]))
            if str(owid) not in mapped:
                mapped.append(str(owid))
        return ",".join(mapped) if mapped else osm_all_day_wid

    # Load OSM road_links
    # [0:lid, 1:fn, 2:tn, 3:name, 4:rref, 5:cls, 6:form, 7:ow, 8:len, 9:car, 10:bb, 11:sc, 12:elev, 13:tun, 14:bd, 15:ba, 16:b_chord, 17:pts]
    osm_links: dict[int, list] = {}
    osm_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    osm_ow_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    osm_node_adj: dict[int, list[int]] = defaultdict(list)

    for row in ocon.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[14])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        rec = [
            row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", row[6] or "",
            row[7] or "both", int(row[8] or 0), int(row[9] or 0), int(row[10] or 0), int(row[11] or 0),
            int(row[12] or 0), int(row[13] or 0), bd, ba, bc, pts,
        ]
        osm_links[row[0]] = rec
        osm_node_adj[row[1]].append(row[0])
        osm_node_adj[row[2]].append(row[0])
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    osm_grid[(gx, gy)].append(row[0])
                    if rec[7] in ("forward", "backward") and rec[9] == 1:
                        osm_ow_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    osm_grid[c].append(row[0])
                    if rec[7] in ("forward", "backward") and rec[9] == 1:
                        osm_ow_grid[c].append(row[0])

    # Load Reference road_links
    # (lid, fn, tn, name, cls, form, ow, len, car, bb, sc, elev, tun, bd, ba, bc, pts)
    ref_links: dict[int, tuple] = {}
    ref_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    ref_ow_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    ref_in_by_nd: dict[int, list[tuple[int, float, int, int]]] = defaultdict(list)
    ref_out_by_nd: dict[int, list[tuple[int, float, int, int]]] = defaultdict(list)
    ref_nd_xy: dict[int, tuple[float, float]] = {}

    for row in lcon.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[13])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[6] or "both"
        car, bb, sc = int(row[8] or 0), int(row[9] or 0), int(row[10] or 0)
        elev, tun = int(row[11] or 0), int(row[12] or 0)
        rec = (
            row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", ow,
            int(row[7] or 0), car, bb, sc, elev, tun, bd, ba, bc, pts,
        )
        ref_links[row[0]] = rec
        ref_nd_xy[row[1]] = pts[0]
        ref_nd_xy[row[2]] = pts[-1]
        if car == 1 and ow != "closed":
            if ow in ("forward", "both"):
                ref_in_by_nd[row[2]].append((+row[0], ba, elev, tun))
                ref_out_by_nd[row[1]].append((+row[0], bd, elev, tun))
            if ow in ("backward", "both"):
                ref_in_by_nd[row[1]].append((-row[0], (bd + 180.0) % 360.0, elev, tun))
                ref_out_by_nd[row[2]].append((-row[0], (ba + 180.0) % 360.0, elev, tun))
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    ref_grid[(gx, gy)].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        ref_ow_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    ref_grid[c].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        ref_ow_grid[c].append(row[0])

    ref_junc_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    for nd, (nx, ny) in ref_nd_xy.items():
        if ref_in_by_nd.get(nd) and ref_out_by_nd.get(nd):
            ref_junc_grid[(int(nx * 500), int(ny * 500))].append(nd)

    # Index ALL Reference turn_restrictions
    ref_tr_grid: dict[tuple[int, int], list] = defaultdict(list)
    ref_prohib_pairs: set[tuple[int, int]] = set()
    ref_prohib_prefixes: set[tuple[int, int]] = set()
    ref_real_trs: list[tuple] = []
    for r in lcon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions"
    ):
        toks = [int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2 or (len(toks) == 2 and abs(toks[0]) == abs(toks[1])):
            continue
        if len(toks) == 2:
            ref_prohib_pairs.add((toks[0], toks[1]))
        ref_prohib_prefixes.add((toks[0], toks[1]))
        l0 = ref_links.get(abs(toks[0]))
        l1 = ref_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[16][-1] if f0 else l0[16][0]
        ab = l0[14] if f0 else (l0[13] + 180.0) % 360.0
        db = l1[13] if f1 else (l1[14] + 180.0) % 360.0
        rp = _is_perm(r[6], r[7], ref_ad_wids)
        ac, abb, asc = int(r[3] or 0), int(r[4] or 0), int(r[5] or 0)
        ref_tr_grid[(int(jx * 500), int(jy * 500))].append(
            (jx, jy, ab, db, ac, abb, asc, rp, r[6] or "all", r[7] or "", l0[11], l0[12], l1[11], l1[12])
        )
        # Check whether EVERY link in toks is genuinely drivable in Reference (filters out redundant one-way TRs!)
        driv_car = True
        driv_sc = True
        for tk in toks:
            lt = ref_links.get(abs(tk))
            if not lt or lt[6] == "closed" or (tk > 0 and lt[6] == "backward") or (tk < 0 and lt[6] == "forward"):
                driv_car = False
                driv_sc = False
                break
            if lt[8] == 0:
                driv_car = False
            if lt[10] == 0:
                driv_sc = False
        if (ac == 1 and driv_car) or (ac == 0 and asc == 1 and driv_sc):
            tdeg = _signed_turn(ab, db)
            if (rp and 35.0 <= abs(tdeg) <= 118.0) or ((not rp) and 25.0 <= abs(tdeg) <= 135.0):
                ref_real_trs.append((r[0], toks, ac, abb, asc, rp, r[6] or "all", r[7] or "", l0, l1, jx, jy, ab, db, tdeg))

    print(f"[HardenTPE] Loaded OSM={len(osm_links):,}, REF={len(ref_links):,}, REF_REAL_TURN_TRs={len(ref_real_trs):,} ({time.time()-t0:.1f}s)", flush=True)

    def _ref_has_legal_turn(jx: float, jy: float, ab: float, db: float, elev0: int, tun0: int, elev1: int, tun1: int, exclude_in_lid: int = 0, max_r: float = 45.0) -> bool:
        gx, gy = int(jx * 500), int(jy * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for nd in ref_junc_grid.get((gx + dx, gy + dy), ()):
                    nx, ny = ref_nd_xy[nd]
                    if _hav_m((jx, jy), (nx, ny)) > max_r:
                        continue
                    for sl_in, b_in, e_in, t_in in ref_in_by_nd[nd]:
                        if exclude_in_lid and abs(sl_in) == exclude_in_lid:
                            continue
                        if e_in != elev0 or t_in != tun0 or _ang_diff(ab, b_in) > 32.0:
                            continue
                        for sl_out, b_out, e_out, t_out in ref_out_by_nd[nd]:
                            if abs(sl_in) == abs(sl_out) or e_out != elev1 or t_out != tun1:
                                continue
                            if _ang_diff(db, b_out) <= 32.0 and (sl_in, sl_out) not in ref_prohib_prefixes:
                                return True
        return False

    # ------------------------------------------------------------------
    # [TPE-1] Clean source='osm' TR conflicts, duplicates, overrides & phantoms
    # ------------------------------------------------------------------
    # Make pass idempotent: ignore/replace any prior migrated_v31 rows
    all_osm_trs = ocon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source "
        "FROM turn_restrictions WHERE source != 'migrated_v31'"
    ).fetchall()
    mig_lp_set = {r[2] for r in all_osm_trs if str(r[8] or "").startswith("migrated")}

    del_osm_bad_chain: list[int] = []
    del_osm_exact_dup: list[int] = []
    del_osm_phantom: list[int] = []
    upd_osm_sc0: list[int] = []
    upd_osm_to_perm: list[tuple[int, int, int, str, str, int]] = []
    del_rids_set: set[int] = set()

    for r in all_osm_trs:
        rid, rtype, lp, ac, abb, asc, days, tws, src = r
        if src != "osm":
            continue
        toks = [int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2:
            del_osm_bad_chain.append(rid)
            del_rids_set.add(rid)
            continue
        # (a) Chain connectivity check
        chain_ok = True
        prev_end = None
        for tk in toks:
            lo = osm_links.get(abs(tk))
            if not lo:
                chain_ok = False
                break
            cs = lo[1] if tk > 0 else lo[2]
            ce = lo[2] if tk > 0 else lo[1]
            if prev_end is not None and cs != prev_end:
                chain_ok = False
                break
            prev_end = ce
        if not chain_ok:
            del_osm_bad_chain.append(rid)
            del_rids_set.add(rid)
            continue
        # (b) Exact link_path duplicate of migrated
        if lp in mig_lp_set:
            del_osm_exact_dup.append(rid)
            del_rids_set.add(rid)
            continue
        # (c) Non-duplicate source='osm' check against Reference
        l0 = osm_links.get(abs(toks[0]))
        l1 = osm_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[17][-1] if f0 else l0[17][0]
        ab = l0[15] if f0 else (l0[14] + 180.0) % 360.0
        db = l1[14] if f1 else (l1[15] + 180.0) % 360.0
        tdeg = _signed_turn(ab, db)
        if abs(tdeg) >= 145.0:
            continue  # preserve U-turns
        op = _is_perm(days, tws, osm_ad_wids)
        gx, gy = int(jx * 500), int(jy * 500)
        matches = []
        any_ref_60 = False
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rec in ref_tr_grid.get((gx + dx, gy + dy), ()):
                    dm = _hav_m((jx, jy), (rec[0], rec[1]))
                    if dm <= 60.0 and _ang_diff(ab, rec[2]) <= 40.0 and _ang_diff(db, rec[3]) <= 40.0:
                        any_ref_60 = True
                        if dm <= 48.0 and _ang_diff(ab, rec[2]) <= 35.0 and _ang_diff(db, rec[3]) <= 35.0 and rec[10] == l0[12] and rec[11] == l0[13] and rec[12] == l1[12] and rec[13] == l1[13]:
                            matches.append(rec)
        if not any_ref_60:
            if op and _ref_has_legal_turn(jx, jy, ab, db, l0[12], l0[13], l1[12], l1[13]):
                del_osm_phantom.append(rid)
                del_rids_set.add(rid)
        elif matches:
            any_ref_sc1 = any(m[6] == 1 for m in matches)
            any_ref_perm = any(m[7] for m in matches)
            any_ref_timed = any(not m[7] for m in matches)
            if (not op) and any_ref_perm and not any_ref_timed:
                rc0 = 1 if any(m[4] == 1 for m in matches if m[7]) else 0
                rb0 = 1 if rc0 else (1 if any(m[5] == 1 for m in matches if m[7]) else 0)
                rs0 = 1 if any(m[6] == 1 for m in matches if m[7]) else 0
                upd_osm_to_perm.append((rc0, rb0, rs0, "all", osm_all_day_wid, rid))
            elif int(ac or 0) == 1 and int(asc or 0) == 1 and not any_ref_sc1:
                upd_osm_sc0.append(rid)

    # ------------------------------------------------------------------
    # [TPE-2] Strict 3-point single-carriageway missing one-ways (0 new dead-ends!)
    # ------------------------------------------------------------------
    print(f"[HardenTPE] [TPE-1] done ({time.time()-t0:.1f}s): bad_chain={len(del_osm_bad_chain)}, exact_dup={len(del_osm_exact_dup)}, phantom={len(del_osm_phantom)}, sc0={len(upd_osm_sc0)}, to_perm={len(upd_osm_to_perm)}", flush=True)

    def _has_opp_ow(grid, ldict, pt, brg, elev, tun, ow_idx, car_idx, elev_idx, tun_idx, bc_idx, pts_idx, max_d=45.0) -> bool:
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        opp = (brg + 180.0) % 360.0
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in grid.get((gx + dx, gy + dy), ()):
                    l = ldict[olid]
                    if l[elev_idx] != elev or l[tun_idx] != tun or l[ow_idx] == "both" or l[car_idx] == 0:
                        continue
                    lb = l[bc_idx] if l[ow_idx] == "forward" else (l[bc_idx] + 180.0) % 360.0
                    if _ang_diff(lb, opp) <= 32.0 and _poly_dist_m(pt, l[pts_idx]) <= max_d:
                        return True
        return False

    OW_CLASSES = {"minor_road", "collector", "local", "alley", "lane"}
    OW_FORMS = {"normal", "under_viaduct", "bridge", "frontage_road"}
    ow_cands: dict[int, str] = {}
    ow_cand_samples: list[tuple] = []

    # Fast O(1) prefilter: only inspect OSM 'both' links whose midpoint cell (or 8-neighbors) contains a REF one-way link!
    ref_ow_near_cells: set[tuple[int, int]] = set()
    for gx, gy in ref_ow_grid.keys():
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                ref_ow_near_cells.add((gx + dx, gy + dy))

    for lid, o in osm_links.items():
        if o[7] != "both" or o[9] == 0 or o[12] == 1 or o[13] == 1:
            continue
        if o[5] not in OW_CLASSES or o[6] not in OW_FORMS:
            continue
        if o[8] < 10 or o[1] == o[2]:
            continue
        pts = o[17]
        mid_approx = pts[len(pts) // 2]
        if (int(mid_approx[0] * 1000), int(mid_approx[1] * 1000)) not in ref_ow_near_cells:
            continue
        s3 = _sample3(pts)
        bo = o[16]
        # Step A: Check midpoint against ref_ow_grid FIRST (fast rejection of ~95% non-matching links)
        mx, my = int(s3[1][0] * 1000), int(s3[1][1] * 1000)
        mid_best_d = 13.0
        mid_dir = None
        matched_rname = ""
        seen_m = set()
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rlid in ref_ow_grid.get((mx + dx, my + dy), ()):
                    if rlid in seen_m:
                        continue
                    seen_m.add(rlid)
                    rl = ref_links[rlid]
                    if rl[11] != o[12] or rl[12] != o[13]:
                        continue
                    af = _ang_diff(bo, rl[15])
                    ar = _ang_diff(bo, (rl[15] + 180.0) % 360.0)
                    if min(af, ar) > 22.0 or not _names_compat(o[3], rl[3]):
                        continue
                    d = _poly_dist_m(s3[1], rl[16])
                    if d < mid_best_d:
                        mid_best_d = d
                        mid_dir = rl[6] if (af <= ar) else ("backward" if rl[6] == "forward" else "forward")
                        matched_rname = rl[3]
        if not mid_dir:
            continue
        # Step B: Verify midpoint does NOT also match a Reference 'both' link along the same bearing
        mid_hit_both = False
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rlid in ref_grid.get((mx + dx, my + dy), ()):
                    rl = ref_links[rlid]
                    if rl[6] != "both" or rl[8] == 0 or rl[11] != o[12] or rl[12] != o[13]:
                        continue
                    if min(_ang_diff(bo, rl[15]), _ang_diff(bo, (rl[15] + 180.0) % 360.0)) > 22.0:
                        continue
                    if not _names_compat(o[3], rl[3]):
                        continue
                    if _poly_dist_m(s3[1], rl[16]) <= 12.0:
                        mid_hit_both = True
                        break
                if mid_hit_both:
                    break
            if mid_hit_both:
                break
        if mid_hit_both:
            continue
        # Step C: Check 25% and 75% endpoints against ref_ow_grid (need >=2/3 agreeing, 0 opposing)
        votes = Counter({mid_dir: 1})
        for sp in (s3[0], s3[2]):
            gx, gy = int(sp[0] * 1000), int(sp[1] * 1000)
            best_d = 13.0
            best_dir = None
            seen_r = set()
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rlid in ref_ow_grid.get((gx + dx, gy + dy), ()):
                        if rlid in seen_r:
                            continue
                        seen_r.add(rlid)
                        rl = ref_links[rlid]
                        if rl[11] != o[12] or rl[12] != o[13]:
                            continue
                        af = _ang_diff(bo, rl[15])
                        ar = _ang_diff(bo, (rl[15] + 180.0) % 360.0)
                        if min(af, ar) > 22.0 or not _names_compat(o[3], rl[3]):
                            continue
                        d = _poly_dist_m(sp, rl[16])
                        if d < best_d:
                            best_d = d
                            best_dir = rl[6] if (af <= ar) else ("backward" if rl[6] == "forward" else "forward")
            if best_dir:
                votes[best_dir] += 1
        if len(votes) != 1 or votes[mid_dir] < 2:
            continue
        eff_brg = bo if mid_dir == "forward" else (bo + 180.0) % 360.0
        if _has_opp_ow(osm_ow_grid, osm_links, s3[1], eff_brg, o[12], o[13], 7, 9, 12, 13, 16, 17, 45.0):
            continue
        if _has_opp_ow(ref_ow_grid, ref_links, s3[1], eff_brg, o[12], o[13], 6, 8, 11, 12, 15, 16, 45.0):
            continue
        ow_cands[lid] = mid_dir
        if len(ow_cand_samples) < 15:
            ow_cand_samples.append((lid, o[3], o[5], o[8], mid_dir, matched_rname))

    print(f"[HardenTPE] [TPE-2] scan done ({time.time()-t0:.1f}s): raw_cands={len(ow_cands)}", flush=True)

    # Iterative topology safety check: ZERO previously healthy deg>=2 car nodes may drop to in==0 or out==0!
    def _count_car_io(nd: int, ow_ov: dict[int, str]) -> tuple[int, int]:
        ic = 0
        ocnt = 0
        for alid in osm_node_adj[nd]:
            ol = osm_links[alid]
            if ol[9] == 0:
                continue
            ow = ow_ov.get(alid, ol[7])
            if ow == "closed":
                continue
            if ow == "both":
                ic += 1
                ocnt += 1
            elif ow == "forward":
                if ol[1] == nd:
                    ocnt += 1
                if ol[2] == nd:
                    ic += 1
            elif ow == "backward":
                if ol[2] == nd:
                    ocnt += 1
                if ol[1] == nd:
                    ic += 1
        return ic, ocnt

    # Check only nodes touched by ow_cands (fast!)
    touched_nds = set()
    for lid in ow_cands:
        touched_nds.add(osm_links[lid][1])
        touched_nds.add(osm_links[lid][2])
    orig_healthy_nds = set()
    for nd in touched_nds:
        car_deg = sum(1 for alid in osm_node_adj[nd] if osm_links[alid][9] == 1 and osm_links[alid][7] != "closed")
        if car_deg >= 2:
            ic, ocnt = _count_car_io(nd, {})
            if ic >= 1 and ocnt >= 1:
                orig_healthy_nds.add(nd)

    safe_ow_fixes = dict(ow_cands)
    for _ in range(15):
        bad = set()
        for lid in list(safe_ow_fixes.keys()):
            o = osm_links[lid]
            for nd in (o[1], o[2]):
                if nd in orig_healthy_nds:
                    ic, ocnt = _count_car_io(nd, safe_ow_fixes)
                    if ic == 0 or ocnt == 0:
                        bad.add(lid)
        if not bad:
            break
        for lid in bad:
            safe_ow_fixes.pop(lid, None)

    # Apply safe_ow_fixes in memory immediately so [TPE-3] sees updated one-ways!
    for lid, new_ow in safe_ow_fixes.items():
        osm_links[lid][7] = new_ow

    # ------------------------------------------------------------------
    # [TPE-3] Path-verified recovery of real missing Reference 24/7 & timed TRs
    # ------------------------------------------------------------------
    # Build live directed adjacency & existing active TR lookup (post [TPE-1] & [TPE-2])
    osm_out_car: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    osm_out_sc: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    for lid, o in osm_links.items():
        if o[7] == "closed":
            continue
        if o[9] == 1:
            if o[7] in ("forward", "both"):
                osm_out_car[o[1]].append((+lid, o[2], o[8]))
            if o[7] in ("backward", "both"):
                osm_out_car[o[2]].append((-lid, o[1], o[8]))
        if o[11] == 1:
            if o[7] in ("forward", "both"):
                osm_out_sc[o[1]].append((+lid, o[2], o[8]))
            if o[7] in ("backward", "both"):
                osm_out_sc[o[2]].append((-lid, o[1], o[8]))

    # Track active OSM TR paths: tuple(toks) -> list of (rid, ac, abb, asc, is_perm, src)
    osm_tr_by_path: dict[tuple[int, ...], list[tuple[int, int, int, int, bool, str]]] = defaultdict(list)
    upd_sc0_set = set(upd_osm_sc0)
    upd_perm_map = {x[5]: x for x in upd_osm_to_perm}
    for r in all_osm_trs:
        rid, rtype, lp, ac, abb, asc, days, tws, src = r
        if rid in del_rids_set:
            continue
        toks = tuple(int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit())
        if len(toks) < 2:
            continue
        if rid in upd_perm_map:
            rc0, rb0, rs0, _, _, _ = upd_perm_map[rid]
            osm_tr_by_path[toks].append((rid, rc0, rb0, rs0, True, src or ""))
        else:
            eff_sc = 0 if rid in upd_sc0_set else int(asc or 0)
            osm_tr_by_path[toks].append((rid, int(ac or 0), int(abb or 0), eff_sc, _is_perm(days, tws, osm_ad_wids), src or ""))

    def _path_has_active_tr(path: list[int], need_car: int, need_sc: int) -> tuple[bool, list[int]]:
        """Returns (covered_by_perm_or_matching_timed, list_of_timed_rids_covering_subpath)."""
        n = len(path)
        has_perm = False
        timed_rids: list[int] = []
        for i in range(n):
            for j in range(i + 2, n + 1):
                sub = tuple(path[i:j])
                for rid, ac, abb, asc, is_p, src in osm_tr_by_path.get(sub, ()):
                    veh_ok = (need_car == 1 and ac == 1) or (need_car == 0 and need_sc == 1 and asc == 1)
                    if veh_ok:
                        if is_p:
                            has_perm = True
                        else:
                            timed_rids.append(rid)
        return has_perm, timed_rids

    MAJ_SET = {"freeway", "expressway", "highway", "arterial", "major_road", "minor_road", "collector"}
    MINOR_SET = {"lane", "alley", "track"}

    def _match_osm_dir_links(pt, brg, elev, tun, rname, is_ramp_ref, need_car, need_sc, max_d=14.0):
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        seen = set()
        res = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((gx + dx, gy + dy), ()):
                    if olid in seen:
                        continue
                    seen.add(olid)
                    ol = osm_links[olid]
                    if ol[12] != elev or ol[13] != tun or ol[7] == "closed":
                        continue
                    if need_car == 1 and ol[9] == 0:
                        continue
                    if need_car == 0 and need_sc == 1 and ol[11] == 0:
                        continue
                    d = _poly_dist_m(pt, ol[17])
                    if d > max_d:
                        continue
                    if not is_ramp_ref and not _names_compat(ol[3], rname):
                        continue
                    if ol[7] in ("forward", "both") and _ang_diff(brg, ol[15]) <= 26.0:
                        res.append((d, +olid, ol))
                    if ol[7] in ("backward", "both") and _ang_diff(brg, (ol[14] + 180.0) % 360.0) <= 26.0:
                        res.append((d, -olid, ol))
        res.sort(key=lambda x: x[0])
        return res[:4]

    def _osm_has_parallel_slow_lane(pt, brg, elev, tun, skip_lid: int) -> bool:
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((gx + dx, gy + dy), ()):
                    if olid == skip_lid:
                        continue
                    ol = osm_links[olid]
                    if ol[12] != elev or ol[13] != tun or ol[7] == "closed" or ol[9] == 0 or ol[11] == 0:
                        continue
                    if ol[6] not in ("slow_lane", "frontage_road", "normal"):
                        continue
                    if _poly_dist_m(pt, ol[17]) <= 28.0:
                        if (ol[7] in ("forward", "both") and _ang_diff(brg, ol[15]) <= 26.0) or (
                            ol[7] in ("backward", "both") and _ang_diff(brg, (ol[14] + 180.0) % 360.0) <= 26.0
                        ):
                            return True
        return False

    ins_new_trs: list[tuple[str, str, int, int, int, str, str, str]] = []
    ins_seen_paths: set[tuple[int, ...]] = set()
    upgrade_mig_timed_to_perm: dict[int, tuple[int, int, int, str, str, int]] = {}
    tpe3_samples: list[tuple] = []
    tpe3_by_hops = Counter()
    tpe3_skipped_lane_specific = 0

    # Pre-check which junctions have ANY Reference timed TR so we never upgrade a genuine timed TR to 24/7!
    ref_timed_junc_grid: dict[tuple[int, int], list] = defaultdict(list)
    for rec in ref_real_trs:
        if not rec[5]:  # timed
            ref_timed_junc_grid[(int(rec[10] * 500), int(rec[11] * 500))].append((rec[10], rec[11], rec[12], rec[13]))

    for rrid, toks, ac, abb, asc, rp, rdays, rtws, l0, l1, jx, jy, ab, db, tdeg in ref_real_trs:
        p_in = _pt_along(l0[16], min(20.0, l0[7] * 0.45), from_end=(toks[0] > 0))
        p_out = _pt_along(l1[16], min(20.0, l1[7] * 0.45), from_end=(toks[-1] < 0))
        is_rmp0 = ("ramp" in l0[5])
        is_rmp1 = ("ramp" in l1[5])
        # CRITICAL LANE-PARITY GUARD: Check whether Reference ITSELF allows a parallel lane (e.g. slow_lane)
        # to legally make the exact same turn `(ab -> db)` at this junction!
        # If YES, this TR is strictly lane-specific (fast_lane-only) and MUST NEVER splash onto slow_lane or combined roads!
        is_lane_specific = (ac == 1) and (
            l0[5] == "fast_lane"
            or l0[10] == 0
            or _ref_has_legal_turn(jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], exclude_in_lid=abs(toks[0]), max_r=38.0)
        )
        c_in = _match_osm_dir_links(p_in, ab, l0[11], l0[12], l0[3], is_rmp0, ac, asc, max_d=(10.0 if is_lane_specific else 14.0))
        c_out = _match_osm_dir_links(p_out, db, l1[11], l1[12], l1[3], is_rmp1, ac, asc, max_d=14.0)
        if not c_in or not c_out:
            continue
        if is_lane_specific:
            # Keep ONLY true OSM fast_lane (`road_form=='fast_lane'` & `allow_scooter==0`) that has a separate parallel slow lane!
            c_in = [x for x in c_in if x[2][6] == "fast_lane" and x[2][11] == 0 and _osm_has_parallel_slow_lane(p_in, ab, l0[11], l0[12], x[2][0])]
            if not c_in:
                tpe3_skipped_lane_specific += 1
                continue
        else:
            # For full-junction prohibitions, keep c_in within closest + 6m (never jumping across to a distant frontage road)
            min_in_d = c_in[0][0]
            c_in = [x for x in c_in if x[0] <= min_in_d + 6.0]
        # Keep c_out focused on the closest matched exit carriageway (within closest + 5m)
        min_out_d = c_out[0][0]
        c_out = [x for x in c_out if x[0] <= min_out_d + 5.0]
        out_map = {x[1]: x[2] for x in c_out}
        adj = osm_out_car if ac == 1 else osm_out_sc

        # Check if this junction has a Reference timed TR at same bearing (to guard timed->perm upgrades)
        has_ref_timed_here = False
        if rp:
            gx, gy = int(jx * 500), int(jy * 500)
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for tx, ty, tab, tdb in ref_timed_junc_grid.get((gx + dx, gy + dy), ()):
                        if _hav_m((jx, jy), (tx, ty)) <= 45.0 and _ang_diff(ab, tab) <= 32.0 and _ang_diff(db, tdb) <= 32.0:
                            has_ref_timed_here = True
                            break
                    if has_ref_timed_here:
                        break
                if has_ref_timed_here:
                    break

        for _, sin, lin in c_in:
            # Slip-lane leak guard: never project a Reference minor/alley TR onto OSM major->major
            start_nd = lin[2] if sin > 0 else lin[1]
            # Find shortest 1..3-hop (2..4 links) path strictly inside 50m of Reference junction (jx, jy)
            found_path = None
            q = deque([(start_nd, [sin], 0.0)])
            vis = {start_nd}
            while q:
                u, path, dm = q.popleft()
                if len(path) >= 4:
                    continue
                for sout, nxt, seg_m in adj.get(u, ()):
                    if abs(sout) == abs(path[-1]):
                        continue
                    if sout in out_map:
                        lout = out_map[sout]
                        if (l0[4] in MINOR_SET or l1[4] in MINOR_SET) and (lin[5] in MAJ_SET and lout[5] in MAJ_SET):
                            continue
                        found_path = path + [sout]
                        break
                    if len(path) < 3 and dm + seg_m <= 55.0 and nxt not in vis:
                        lseg = osm_links[abs(sout)]
                        ep_pt = lseg[17][-1] if sout > 0 else lseg[17][0]
                        if _hav_m((jx, jy), ep_pt) <= 52.0:
                            vis.add(nxt)
                            q.append((nxt, path + [sout], dm + seg_m))
                if found_path:
                    break
            if not found_path:
                continue
            ptup = tuple(found_path)
            if ptup in ins_seen_paths:
                continue

            has_perm_tr, timed_rids = _path_has_active_tr(found_path, ac, asc)
            if has_perm_tr:
                continue
            if timed_rids:
                if rp and not has_ref_timed_here:
                    eff_bb = 1 if ac else abb
                    for trid in timed_rids:
                        if trid not in upgrade_mig_timed_to_perm:
                            upgrade_mig_timed_to_perm[trid] = (ac, eff_bb, asc, "all", osm_all_day_wid, trid)
                continue

            # Guard: never trap `sin` by blocking its ONLY legal exit at `start_nd`!
            if len(found_path) == 2:
                exits = [x[0] for x in adj.get(start_nd, ()) if abs(x[0]) != abs(sin)]
                other_open = False
                for ex in exits:
                    if ex == found_path[1]:
                        continue
                    p_blk, _ = _path_has_active_tr([sin, ex], ac, asc)
                    if not p_blk and (sin, ex) not in ins_seen_paths:
                        other_open = True
                        break
                if not other_open:
                    continue

            eff_bb = 1 if ac else abb
            if rp:
                o_days, o_tws = "all", osm_all_day_wid
            else:
                o_days = fix_migrated_weekday_shift(rdays)
                o_tws = _map_ref_tws(rtws)
            lp_str = ",".join(f"+{x}" if x > 0 else str(x) for x in found_path)
            ins_seen_paths.add(ptup)
            osm_tr_by_path[ptup].append((-1, ac, eff_bb, asc, rp, "migrated_v31"))
            ins_new_trs.append(("no_path", lp_str, ac, eff_bb, asc, o_days, o_tws, "migrated_v31"))
            tpe3_by_hops[len(found_path)] += 1
            if len(tpe3_samples) < 18:
                tpe3_samples.append((l0[3], l0[4], l1[3], l1[4], round(tdeg, 1), f"cbs={ac}{eff_bb}{asc}", o_days, o_tws, lp_str))

    # ------------------------------------------------------------------
    # [TPE-4] Non-freeway expressway ramp BigBike restoration & cul-de-sac collision repair
    # ------------------------------------------------------------------
    FWY_WORDS = ("國道", "高速公路", "系統交流道")
    bb_ramp_restored: list[int] = []
    for lid, o in osm_links.items():
        if o[5] != "expressway" or o[9] != 1 or o[10] != 0:
            continue
        if any(w in o[3] or w in o[4] for w in FWY_WORDS):
            continue
        # Ensure neither endpoint connects directly to a freeway link
        touches_fwy = any(
            osm_links[nb][5] == "freeway"
            for nd in (o[1], o[2])
            for nb in osm_node_adj[nd]
            if nb != lid
        )
        if touches_fwy:
            continue
        mid = o[17][len(o[17]) // 2]
        gx, gy = int(mid[0] * 1000), int(mid[1] * 1000)
        ref_bb_ok = False
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rlid in ref_grid.get((gx + dx, gy + dy), ()):
                    rl = ref_links[rlid]
                    if rl[11] == o[12] and rl[12] == o[13] and rl[9] == 1 and _poly_dist_m(mid, rl[16]) <= 15.0:
                        ref_bb_ok = True
                        break
                if ref_bb_ok:
                    break
            if ref_bb_ok:
                break
        if ref_bb_ok:
            bb_ramp_restored.append(lid)

    # Cul-de-sac deg-2 collision nodes (in==2,out==0 or in==0,out==2 where a local/lane/alley ends in deg==1)
    culdesac_fixed: list[int] = []
    for nd, adj_lids in osm_node_adj.items():
        car_lids = [al for al in adj_lids if osm_links[al][9] == 1 and osm_links[al][7] != "closed"]
        if len(car_lids) != 2:
            continue
        ic, ocnt = _count_car_io(nd, {})
        if not (ic == 0 or ocnt == 0):
            continue
        for clid in car_lids:
            cl = osm_links[clid]
            if cl[5] not in ("local", "lane", "alley") or cl[7] not in ("forward", "backward"):
                continue
            other = cl[2] if cl[1] == nd else cl[1]
            other_deg = sum(1 for al in osm_node_adj[other] if osm_links[al][9] == 1 and osm_links[al][7] != "closed")
            if other_deg == 1 and clid not in culdesac_fixed:
                culdesac_fixed.append(clid)
                break

    if not dry_run:
        ocon.execute("DELETE FROM turn_restrictions WHERE source='migrated_v31'")
        if new_osm_tws:
            ocon.executemany(
                "INSERT INTO time_windows (window_id, date_from, date_to, time_from, time_to) VALUES (?,?,?,?,?)",
                new_osm_tws,
            )
        all_del = [(r,) for r in (del_osm_bad_chain + del_osm_exact_dup + del_osm_phantom)]
        if all_del:
            ocon.executemany("DELETE FROM turn_restrictions WHERE restriction_id=?", all_del)
        if upd_osm_sc0:
            ocon.executemany("UPDATE turn_restrictions SET applies_scooter=0 WHERE restriction_id=?", [(r,) for r in upd_osm_sc0])
        all_to_perm = upd_osm_to_perm + list(upgrade_mig_timed_to_perm.values())
        if all_to_perm:
            ocon.executemany(
                "UPDATE turn_restrictions SET applies_car=?, applies_bigbike=?, applies_scooter=?, days=?, time_window_ids=? WHERE restriction_id=?",
                all_to_perm,
            )
        if safe_ow_fixes:
            ocon.executemany("UPDATE road_links SET oneway=? WHERE link_id=?", [(v, k) for k, v in safe_ow_fixes.items()])
            # Clean any opposite-direction scooter_two_stage_turns on newly one-way links
            ocon.executemany(
                "DELETE FROM scooter_two_stage_turns WHERE link_id=? AND direction!=?",
                [(k, v) for k, v in safe_ow_fixes.items()],
            )
        if ins_new_trs:
            ocon.executemany(
                "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) VALUES (?,?,?,?,?,?,?,?)",
                ins_new_trs,
            )
        if bb_ramp_restored:
            ocon.executemany("UPDATE road_links SET allow_bigbike=1 WHERE link_id=?", [(k,) for k in bb_ramp_restored])
        if culdesac_fixed:
            ocon.executemany("UPDATE road_links SET oneway='both' WHERE link_id=?", [(k,) for k in culdesac_fixed])
        ocon.commit()
        ocon.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        ocon.execute("PRAGMA journal_mode=DELETE")

    ocon.close()
    lcon.close()
    res = {
        "dry_run": dry_run,
        "tpe1_osm_bad_chain_deleted": len(del_osm_bad_chain),
        "tpe1_osm_exact_dup_of_migrated_deleted": len(del_osm_exact_dup),
        "tpe1_osm_phantom_24x7_deleted": len(del_osm_phantom),
        "tpe1_osm_scooter_override_fixed": len(upd_osm_sc0),
        "tpe1_osm_stale_timed_upgraded_24x7": len(upd_osm_to_perm),
        "tpe2_strict_missing_oneways_fixed": len(safe_ow_fixes),
        "tpe2_candidates_rejected_by_topo": len(ow_cands) - len(safe_ow_fixes),
        "tpe3_missing_ref_trs_recovered": len(ins_new_trs),
        "tpe3_skipped_lane_specific": tpe3_skipped_lane_specific,
        "tpe3_by_hops": dict(tpe3_by_hops),
        "tpe3_mig_stale_timed_upgraded_24x7": len(upgrade_mig_timed_to_perm),
        "tpe4_nonfwy_exp_ramp_bigbike_restored": len(bb_ramp_restored),
        "tpe4_culdesac_oneway_collisions_fixed": len(culdesac_fixed),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[HardenTPE] Done in {res['elapsed_sec']}s: {json.dumps(res, ensure_ascii=False)}", flush=True)
    if dry_run:
        print("  [DryRun] Sample TPE-2 missing one-ways:", ow_cand_samples[:10], flush=True)
        print("  [DryRun] Sample TPE-3 recovered TRs:", tpe3_samples[:12], flush=True)
        print("  [DryRun] Sample TPE-4 BB ramps:", bb_ramp_restored[:10], "culdesacs:", culdesac_fixed[:10], flush=True)
    return res


def harden_newtaipei_v32_in_gpkg(gpkg_path: str, legacy_path: str, dry_run: bool = False) -> dict:
    """New-Taipei-audit-driven island-wide v32 systemic hardening (zero overfitting):
    1. [NTPC-1] Heal Car/BigBike dead-end-bridge/underpass sandwiches (`allow_car=0, allow_scooter=1`
       on non-motorcycle-named roads sandwiched between a Car sink `in>=1,out==0` and Car source `out>=1,in==0`,
       e.g. 萬板大橋, 樹林北87八德地下道, 嘉義世賢路一段地下道, 彰化彰12-1地下道).
    2. [NTPC-2] Heal non-freeway BigBike corridor/expressway-ramp sandwiches (`road_class!='freeway'`,
       `allow_car=1, allow_bigbike=0` with `in_bb>=1 & out_bb>=1` + Reference non-freeway `allow_bigbike=1`,
       2-pass iterative; fixes 台64 五股二交流道, 新店安一路一段, 中和中正路, 台84/台76/台74/台66 ramps).
    3. [NTPC-3] Purge legacy pre-v31 fast-lane-splashed & non-drivable-TR phantom `source LIKE 'migrated%'`
       24/7 TRs on non-`fast_lane` OSM links (`slow_lane` / `normal` / `under_viaduct` / `underpass_surface`)
       where Reference ITSELF has a direct unrestricted legal `allow_scooter=1` turn and ZERO matching
       drivable non-fast-lane Reference TRs (fixes 思源路 slow_lane->幸福路/中原路, 新北大道四段->中華路三段/中信街,
       保安街一段->樹新路, 淡水商工路, 三芝農北芝6->北新路, 烏來環山路->溫泉街86巷), plus align remaining
       `source='osm'` `applies_scooter=1` TRs against Reference `applies_scooter=0` (e.g. 新北大道四段->中平路).
    4. [NTPC-4] Recover missing drivable Reference TIMED peak-hour turn & straight-corridor restrictions
       (`0°..138°`, e.g. 新莊壽山路/丹鳳橋, 利濟街, 新店安康路二段85巷, 汐止新台五路一段->南興路, 大同路一段->286巷)
       with weekday-shift correction and strict lane-parity protection (`source='migrated_v32'`).
    """
    t0 = time.time()
    from collections import defaultdict, deque, Counter

    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(f"file:{legacy_path}?mode=ro", uri=True)
    if not dry_run:
        ocon.execute("PRAGMA journal_mode=WAL")
        ocon.execute("PRAGMA synchronous=NORMAL")

    def _dec_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob or len(blob) < 16:
            return []
        off = skip_gpkg_hdr(blob)
        if off + 9 > len(blob):
            return []
        bo = "<" if blob[off] == 1 else ">"
        if (struct.unpack_from(bo + "I", blob, off + 1)[0] & 0xFF) != 2:
            return []
        npts = struct.unpack_from(bo + "I", blob, off + 5)[0]
        if npts < 2 or off + 9 + npts * 16 > len(blob):
            return []
        return [struct.unpack_from(bo + "2d", blob, off + 9 + i * 16) for i in range(npts)]

    def _hav_m(p0, p1) -> float:
        return math.hypot((p1[0] - p0[0]) * 101700.0, (p1[1] - p0[1]) * 110750.0)

    def _brg(p, q) -> float:
        return (math.degrees(math.atan2((q[0] - p[0]) * 101700.0, (q[1] - p[1]) * 110750.0)) + 360.0) % 360.0

    def _ang_diff(a: float, b: float) -> float:
        d = abs(a - b) % 360.0
        return 360.0 - d if d > 180.0 else d

    def _signed_turn(bi: float, bo: float) -> float:
        return (bo - bi + 540.0) % 360.0 - 180.0

    def _pt_along(pts: list[tuple[float, float]], dm: float, from_end: bool = False) -> tuple[float, float]:
        arr = pts[::-1] if from_end else pts
        acc = 0.0
        for i in range(len(arr) - 1):
            d = _hav_m(arr[i], arr[i + 1])
            if acc + d >= dm and d > 1e-4:
                t = (dm - acc) / d
                return (arr[i][0] + t * (arr[i + 1][0] - arr[i][0]), arr[i][1] + t * (arr[i + 1][1] - arr[i][1]))
            acc += d
        return arr[-1]

    def _end_brgs(pts: list[tuple[float, float]]) -> tuple[float, float]:
        chord = _hav_m(pts[0], pts[-1])
        d = min(20.0, max(5.0, chord * 0.45))
        return _brg(pts[0], _pt_along(pts, d, False)), _brg(_pt_along(pts, d, True), pts[-1])

    def _poly_dist_m(pt, poly) -> float:
        px, py = pt
        best = 1e9
        for i in range(len(poly) - 1):
            ax, ay = poly[i]
            bx, by = poly[i + 1]
            dx, dy = (bx - ax) * 101700.0, (by - ay) * 110750.0
            l2 = dx * dx + dy * dy
            if l2 < 1e-6:
                d = math.hypot((px - ax) * 101700.0, (py - ay) * 110750.0)
            else:
                t = max(0.0, min(1.0, ((px - ax) * 101700.0 * dx + (py - ay) * 110750.0 * dy) / l2))
                d = math.hypot((px - ax) * 101700.0 - t * dx, (py - ay) * 110750.0 - t * dy)
            if d < best:
                best = d
        return best

    def _is_perm(days: str | None, tws: str | None, ad_set: set[str]) -> bool:
        if days and days not in ("all", ""):
            return False
        wids = [w.strip() for w in str(tws or "").split(",") if w.strip()]
        return (not wids) or all(w in ad_set for w in wids)

    def _names_compat(a: str, b: str) -> bool:
        if not a or not b:
            return True
        na = norm_road_name(a)
        nb = norm_road_name(b)
        if not na or not nb:
            return True
        return na[:2] == nb[:2] or na in nb or nb in na

    print(f"[HardenNTPC] Loading OSM & Reference networks (dry_run={dry_run})...", flush=True)
    osm_ad_wids = {
        str(r[0])
        for r in ocon.execute(
            "SELECT window_id FROM time_windows WHERE time_from='00:00' AND time_to IN ('23:59','24:00')"
        )
    }
    osm_all_day_wid = "26" if "26" in osm_ad_wids else (next(iter(osm_ad_wids), "26"))
    osm_tw_map = {
        (d0, d1, t0s, t1s): wid
        for wid, d0, d1, t0s, t1s in ocon.execute(
            "SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"
        )
    }
    max_osm_wid = max(osm_tw_map.values(), default=0)
    new_osm_tws: list[tuple[int, str, str, str, str]] = []

    ref_ad_wids = {
        str(r[0])
        for r in lcon.execute(
            "SELECT window_id FROM time_windows WHERE time_from='00:00' AND time_to IN ('23:59','24:00')"
        )
    }
    ref_tw_spec = {
        str(wid): (d0, d1, t0s, t1s)
        for wid, d0, d1, t0s, t1s in lcon.execute(
            "SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"
        )
    }

    def _map_ref_tws(ref_tws_str: str | None) -> str:
        nonlocal max_osm_wid
        mapped = []
        for tok in str(ref_tws_str or "").split(","):
            tok = tok.strip()
            if not tok or tok in ref_ad_wids:
                continue
            spec = ref_tw_spec.get(tok)
            if not spec:
                continue
            owid = osm_tw_map.get(spec)
            if owid is None:
                max_osm_wid += 1
                owid = max_osm_wid
                osm_tw_map[spec] = owid
                new_osm_tws.append((owid, spec[0], spec[1], spec[2], spec[3]))
            if str(owid) not in mapped:
                mapped.append(str(owid))
        return ",".join(mapped) if mapped else osm_all_day_wid

    # Load OSM road_links
    # [0:lid, 1:fn, 2:tn, 3:name, 4:rref, 5:cls, 6:form, 7:ow, 8:len, 9:car, 10:bb, 11:sc, 12:elev, 13:tun, 14:bd, 15:ba, 16:bc, 17:pts]
    osm_links: dict[int, list] = {}
    osm_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    in_car: dict[int, list[int]] = defaultdict(list)
    out_car: dict[int, list[int]] = defaultdict(list)
    in_bb: dict[int, list[int]] = defaultdict(list)
    out_bb: dict[int, list[int]] = defaultdict(list)

    for row in ocon.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[14])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[7] or "both"
        car, bb, sc = int(row[9] or 0), int(row[10] or 0), int(row[11] or 0)
        rec = [
            row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", row[6] or "",
            ow, int(row[8] or 0), car, bb, sc, int(row[12] or 0), int(row[13] or 0), bd, ba, bc, pts,
        ]
        osm_links[row[0]] = rec
        if ow != "closed":
            if car == 1:
                if ow in ("forward", "both"):
                    out_car[row[1]].append(row[0])
                    in_car[row[2]].append(row[0])
                if ow in ("backward", "both"):
                    out_car[row[2]].append(row[0])
                    in_car[row[1]].append(row[0])
            if bb == 1:
                if ow in ("forward", "both"):
                    out_bb[row[1]].append(row[0])
                    in_bb[row[2]].append(row[0])
                if ow in ("backward", "both"):
                    out_bb[row[2]].append(row[0])
                    in_bb[row[1]].append(row[0])
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    osm_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    osm_grid[c].append(row[0])

    # Load Reference road_links
    # (0:lid, 1:fn, 2:tn, 3:name, 4:cls, 5:form, 6:ow, 7:len, 8:car, 9:bb, 10:sc, 11:elev, 12:tun, 13:bd, 14:ba, 15:bc, 16:pts)
    ref_links: dict[int, tuple] = {}
    ref_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    ref_in_by_nd: dict[int, list[tuple[int, float, int, int, int, str, str]]] = defaultdict(list)
    ref_out_by_nd: dict[int, list[tuple[int, float, int, int, str]]] = defaultdict(list)
    ref_nd_xy: dict[int, tuple[float, float]] = {}

    for row in lcon.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[13])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[6] or "both"
        nm = row[3] or ""
        rcls, rform = row[4] or "", row[5] or ""
        car, bb, sc = int(row[8] or 0), int(row[9] or 0), int(row[10] or 0)
        elev, tun = int(row[11] or 0), int(row[12] or 0)
        rec = (row[0], row[1], row[2], nm, rcls, rform, ow, int(row[7] or 0), car, bb, sc, elev, tun, bd, ba, bc, pts)
        ref_links[row[0]] = rec
        ref_nd_xy[row[1]] = pts[0]
        ref_nd_xy[row[2]] = pts[-1]
        if car == 1 and ow != "closed":
            if ow in ("forward", "both"):
                ref_in_by_nd[row[2]].append((+row[0], ba, elev, tun, sc, rform, nm))
                ref_out_by_nd[row[1]].append((+row[0], bd, elev, tun, nm))
            if ow in ("backward", "both"):
                ref_in_by_nd[row[1]].append((-row[0], (bd + 180.0) % 360.0, elev, tun, sc, rform, nm))
                ref_out_by_nd[row[2]].append((-row[0], (ba + 180.0) % 360.0, elev, tun, nm))
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    ref_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    ref_grid[c].append(row[0])

    ref_junc_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    for nd, (nx, ny) in ref_nd_xy.items():
        if ref_in_by_nd.get(nd) and ref_out_by_nd.get(nd):
            ref_junc_grid[(int(nx * 500), int(ny * 500))].append(nd)

    # Index ALL Reference turn_restrictions (distinguishing drivable vs non-drivable, fast_lane vs non-fast_lane!)
    ref_tr_grid: dict[tuple[int, int], list] = defaultdict(list)
    ref_prohib_prefixes: set[tuple[int, int]] = set()
    ref_timed_trs: list[tuple] = []

    for r in lcon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions"
    ):
        toks = [int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2 or (len(toks) == 2 and abs(toks[0]) == abs(toks[1])):
            continue
        ref_prohib_prefixes.add((toks[0], toks[1]))
        l0 = ref_links.get(abs(toks[0]))
        l1 = ref_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[16][-1] if f0 else l0[16][0]
        ab = l0[14] if f0 else (l0[13] + 180.0) % 360.0
        db = l1[13] if f1 else (l1[14] + 180.0) % 360.0
        rp = _is_perm(r[6], r[7], ref_ad_wids)
        ac, abb, asc = int(r[3] or 0), int(r[4] or 0), int(r[5] or 0)
        driv_car = True
        driv_sc = True
        for tk in toks:
            lt = ref_links.get(abs(tk))
            if not lt or lt[6] == "closed" or (tk > 0 and lt[6] == "backward") or (tk < 0 and lt[6] == "forward"):
                driv_car = False
                driv_sc = False
                break
            if lt[8] == 0:
                driv_car = False
            if lt[10] == 0:
                driv_sc = False
        is_ref_fast = (l0[5] == "fast_lane" or l0[10] == 0)
        ref_tr_grid[(int(jx * 500), int(jy * 500))].append(
            (jx, jy, ab, db, ac, abb, asc, rp, l0[11], l0[12], l1[11], l1[12], driv_car, is_ref_fast)
        )
        if (not rp) and ((ac == 1 and driv_car) or (ac == 0 and asc == 1 and driv_sc)):
            tdeg = _signed_turn(ab, db)
            if abs(tdeg) <= 138.0:
                ref_timed_trs.append((r[0], toks, ac, abb, asc, r[6] or "all", r[7] or "", l0, l1, jx, jy, ab, db, tdeg))

    print(f"[HardenNTPC] Loaded OSM={len(osm_links):,}, REF={len(ref_links):,}, REF_TIMED_DRIVABLE={len(ref_timed_trs):,} ({time.time()-t0:.1f}s)", flush=True)

    # ------------------------------------------------------------------
    # [NTPC-1] Heal Car/BigBike dead-end-bridge/underpass sandwiches
    # ------------------------------------------------------------------
    MOTO_KW = ("機車", "機慢車", "自行車", "單車", "步道", "人行", "古道")
    car_sand_fixed: list[tuple[int, str]] = []
    for lid, o in osm_links.items():
        if o[9] != 0 or o[11] != 1 or o[7] == "closed":
            continue
        if o[5] not in ("arterial", "major_road", "minor_road", "collector") and o[6] not in ("bridge", "underpass", "tunnel"):
            continue
        if any(k in o[3] for k in MOTO_KW):
            continue
        fn, tn, ow = o[1], o[2], o[7]
        fwd_b = (ow in ("forward", "both")) and len(in_car[fn]) >= 1 and len(out_car[fn]) == 0 and len(out_car[tn]) >= 1 and len(in_car[tn]) == 0
        bwd_b = (ow in ("backward", "both")) and len(in_car[tn]) >= 1 and len(out_car[tn]) == 0 and len(out_car[fn]) >= 1 and len(in_car[fn]) == 0
        if fwd_b or bwd_b:
            o[9] = 1
            o[10] = 1
            car_sand_fixed.append((lid, f"{o[3]}({o[5]}/{o[6]})"))
            if ow in ("forward", "both"):
                out_car[fn].append(lid); in_car[tn].append(lid)
                out_bb[fn].append(lid); in_bb[tn].append(lid)
            if ow in ("backward", "both"):
                out_car[tn].append(lid); in_car[fn].append(lid)
                out_bb[tn].append(lid); in_bb[fn].append(lid)

    # ------------------------------------------------------------------
    # [NTPC-2] Heal non-freeway BigBike corridor/expressway-ramp sandwiches (2 passes)
    # ------------------------------------------------------------------
    bb_sand_fixed: list[tuple[int, str]] = []
    bb_fixed_set: set[int] = set()
    for _pass in range(2):
        added_this_pass = []
        for lid, o in osm_links.items():
            if lid in bb_fixed_set or o[5] == "freeway" or o[9] != 1 or o[10] != 0 or o[7] == "closed":
                continue
            if any(k in o[3] or k in o[4] for k in ("國道", "高速公路")) and o[8] > 35:
                continue
            fn, tn, ow = o[1], o[2], o[7]
            fwd_ok = (ow in ("forward", "both")) and len(in_bb[fn]) >= 1 and len(out_bb[tn]) >= 1
            bwd_ok = (ow in ("backward", "both")) and len(in_bb[tn]) >= 1 and len(out_bb[fn]) >= 1
            if not (fwd_ok or bwd_ok):
                continue
            mid = o[17][len(o[17]) // 2]
            bo = o[16]
            gx, gy = int(mid[0] * 1000), int(mid[1] * 1000)
            ref_bb_ok = False
            ref_fwy_hit = False
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rlid in ref_grid.get((gx + dx, gy + dy), ()):
                        rl = ref_links[rlid]
                        if rl[11] != o[12] or rl[12] != o[13] or rl[6] == "closed":
                            continue
                        if min(_ang_diff(bo, rl[15]), _ang_diff(bo, (rl[15] + 180.0) % 360.0)) > 28.0:
                            continue
                        if _poly_dist_m(mid, rl[16]) <= 16.0:
                            if rl[4] == "freeway" and rl[9] == 0:
                                ref_fwy_hit = True
                            elif rl[4] != "freeway" and rl[9] == 1:
                                ref_bb_ok = True
            if ref_bb_ok and not ref_fwy_hit:
                added_this_pass.append(lid)
        for lid in added_this_pass:
            o = osm_links[lid]
            o[10] = 1
            bb_fixed_set.add(lid)
            bb_sand_fixed.append((lid, f"{o[3]}({o[4]} {o[5]}/{o[6]} {o[8]}m)"))
            if o[7] in ("forward", "both"):
                out_bb[o[1]].append(lid); in_bb[o[2]].append(lid)
            if o[7] in ("backward", "both"):
                out_bb[o[2]].append(lid); in_bb[o[1]].append(lid)

    # ------------------------------------------------------------------
    # [NTPC-3] Purge legacy fast-lane-splashed & non-drivable-TR phantom migrated TRs
    #          + align remaining source='osm' scooter overrides
    # ------------------------------------------------------------------
    def _ref_has_legal_sc_turn(jx, jy, ab, db, e0, t0, e1, t1, nm0="", nm1="", check_names=False, max_r=35.0):
        gx, gy = int(jx * 500), int(jy * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for nd in ref_junc_grid.get((gx + dx, gy + dy), ()):
                    nx, ny = ref_nd_xy[nd]
                    if _hav_m((jx, jy), (nx, ny)) > max_r:
                        continue
                    for sl_in, b_in, e_in, t_in, sc_in, rf_in, rnm0 in ref_in_by_nd[nd]:
                        if sc_in != 1 or rf_in == "fast_lane" or e_in != e0 or t_in != t0:
                            continue
                        if _ang_diff(ab, b_in) > 28.0:
                            continue
                        if check_names and not _names_compat(nm0, rnm0):
                            continue
                        for sl_out, b_out, e_out, t_out, rnm1 in ref_out_by_nd[nd]:
                            if abs(sl_in) == abs(sl_out) or e_out != e1 or t_out != t1:
                                continue
                            if _ang_diff(db, b_out) <= 28.0 and (sl_in, sl_out) not in ref_prohib_prefixes:
                                if (not check_names) or _names_compat(nm1, rnm1):
                                    return True
        return False

    all_osm_trs = ocon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source "
        "FROM turn_restrictions WHERE source != 'migrated_v32'"
    ).fetchall()

    del_mig_splash: list[int] = []
    del_mig_phantom: list[int] = []
    del_mig_samples: list[tuple] = []
    upd_osm_sc0_v32: list[int] = []
    del_rids_set: set[int] = set()

    for r in all_osm_trs:
        rid, rtype, lp, ac, abb, asc, days, tws, src = r
        toks = [int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2:
            continue
        l0 = osm_links.get(abs(toks[0]))
        l1 = osm_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[17][-1] if f0 else l0[17][0]
        ab = l0[15] if f0 else (l0[14] + 180.0) % 360.0
        db = l1[14] if f1 else (l1[15] + 180.0) % 360.0
        tdeg = _signed_turn(ab, db)
        if abs(tdeg) >= 145.0:
            continue

        if src == "osm" and int(ac or 0) == 1 and int(asc or 0) == 1:
            gx, gy = int(jx * 500), int(jy * 500)
            m_trs = []
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rec in ref_tr_grid.get((gx + dx, gy + dy), ()):
                        if rec[8] == l0[12] and rec[9] == l0[13] and rec[10] == l1[12] and rec[11] == l1[13]:
                            if _hav_m((jx, jy), (rec[0], rec[1])) <= 55.0 and _ang_diff(ab, rec[2]) <= 38.0 and _ang_diff(db, rec[3]) <= 38.0 and rec[12]:
                                m_trs.append(rec)
            if m_trs and all(m[6] == 0 for m in m_trs):
                upd_osm_sc0_v32.append(rid)
            continue

        if not str(src or "").startswith("migrated"):
            continue
        if int(ac or 0) != 1 or not _is_perm(days, tws, osm_ad_wids):
            continue
        if l0[6] == "fast_lane" and l0[11] == 0:
            continue

        # Check matching Reference TRs within 45m, ±35° (same elev/tun)
        gx, gy = int(jx * 500), int(jy * 500)
        has_real_nonfast_ref_tr = False
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rec in ref_tr_grid.get((gx + dx, gy + dy), ()):
                    if rec[8] == l0[12] and rec[9] == l0[13] and rec[10] == l1[12] and rec[11] == l1[13]:
                        if _hav_m((jx, jy), (rec[0], rec[1])) <= 45.0 and _ang_diff(ab, rec[2]) <= 35.0 and _ang_diff(db, rec[3]) <= 35.0:
                            if rec[4] == 1 and rec[12] and (not rec[13]):  # car=1, drivable, NOT fast_lane
                                has_real_nonfast_ref_tr = True
                                break
                if has_real_nonfast_ref_tr:
                    break
            if has_real_nonfast_ref_tr:
                break

        if l0[6] == "slow_lane" and (not has_real_nonfast_ref_tr):
            if _ref_has_legal_sc_turn(jx, jy, ab, db, l0[12], l0[13], l1[12], l1[13], check_names=False, max_r=35.0):
                del_mig_splash.append(rid)
                del_rids_set.add(rid)
                if len(del_mig_samples) < 15:
                    del_mig_samples.append(("SLOW_SPLASH", rid, src, l0[3], l0[6], l1[3], round(tdeg, 1)))
        elif l0[6] in ("normal", "under_viaduct", "underpass_surface") and l0[11] == 1 and (not has_real_nonfast_ref_tr):
            if _ref_has_legal_sc_turn(jx, jy, ab, db, l0[12], l0[13], l1[12], l1[13], l0[3], l1[3], check_names=True, max_r=35.0):
                del_mig_phantom.append(rid)
                del_rids_set.add(rid)
                if len(del_mig_samples) < 15:
                    del_mig_samples.append(("PHANTOM_OR_FAST_SPLASH", rid, src, l0[3], l0[6], l1[3], round(tdeg, 1)))

    # ------------------------------------------------------------------
    # [NTPC-4] Recover missing drivable Reference TIMED peak-hour TRs (incl. straight timed corridors!)
    # ------------------------------------------------------------------
    osm_out_car: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    osm_out_sc: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    for lid, o in osm_links.items():
        if o[7] == "closed":
            continue
        if o[9] == 1:
            if o[7] in ("forward", "both"):
                osm_out_car[o[1]].append((+lid, o[2], o[8]))
            if o[7] in ("backward", "both"):
                osm_out_car[o[2]].append((-lid, o[1], o[8]))
        if o[11] == 1:
            if o[7] in ("forward", "both"):
                osm_out_sc[o[1]].append((+lid, o[2], o[8]))
            if o[7] in ("backward", "both"):
                osm_out_sc[o[2]].append((-lid, o[1], o[8]))

    osm_tr_by_path: dict[tuple[int, ...], list[tuple[int, int, int, bool]]] = defaultdict(list)
    for r in all_osm_trs:
        rid, rtype, lp, ac, abb, asc, days, tws, src = r
        if rid in del_rids_set:
            continue
        toks = tuple(int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit())
        if len(toks) >= 2:
            osm_tr_by_path[toks].append((int(ac or 0), int(abb or 0), int(asc or 0), _is_perm(days, tws, osm_ad_wids)))

    def _path_covered(path: list[int], need_car: int, need_sc: int) -> bool:
        n = len(path)
        for i in range(n):
            for j in range(i + 2, n + 1):
                for ac, abb, asc, _ in osm_tr_by_path.get(tuple(path[i:j]), ()):
                    if (need_car == 1 and ac == 1) or (need_car == 0 and need_sc == 1 and asc == 1):
                        return True
        return False

    def _match_osm_dir(pt, brg, elev, tun, rname, is_rmp, need_car, need_sc, max_d=14.0):
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        seen = set()
        res = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((gx + dx, gy + dy), ()):
                    if olid in seen:
                        continue
                    seen.add(olid)
                    ol = osm_links[olid]
                    if ol[12] != elev or ol[13] != tun or ol[7] == "closed":
                        continue
                    if need_car == 1 and ol[9] == 0:
                        continue
                    if need_car == 0 and need_sc == 1 and ol[11] == 0:
                        continue
                    d = _poly_dist_m(pt, ol[17])
                    if d > max_d:
                        continue
                    if not is_rmp and not _names_compat(ol[3], rname):
                        continue
                    if ol[7] in ("forward", "both") and _ang_diff(brg, ol[15]) <= 26.0:
                        res.append((d, +olid, ol))
                    if ol[7] in ("backward", "both") and _ang_diff(brg, (ol[14] + 180.0) % 360.0) <= 26.0:
                        res.append((d, -olid, ol))
        res.sort(key=lambda x: x[0])
        return res[:3]

    ins_timed_trs: list[tuple[str, str, int, int, int, str, str, str]] = []
    ins_seen: set[tuple[int, ...]] = set()
    timed_samples: list[tuple] = []

    for rrid, toks, ac, abb, asc, rdays, rtws, l0, l1, jx, jy, ab, db, tdeg in ref_timed_trs:
        is_straight = abs(tdeg) < 25.0
        # For timed straight corridors, require same-carriageway non-fast-lane & direct 2-link match within 12m
        if is_straight and (l0[5] in ("fast_lane", "divided_road") or l1[5] in ("fast_lane", "divided_road")):
            continue
        p_in = _pt_along(l0[16], min(20.0, l0[7] * 0.45), from_end=(toks[0] > 0))
        p_out = _pt_along(l1[16], min(20.0, l1[7] * 0.45), from_end=(toks[-1] < 0))
        is_rmp0 = ("ramp" in l0[5])
        is_rmp1 = ("ramp" in l1[5])
        # Lane-parity check (skip fast-lane-only timed TRs splashing onto non-fast-lanes)
        if ac == 1 and (l0[5] == "fast_lane" or l0[10] == 0):
            continue
        if ac == 1 and _ref_has_legal_sc_turn(jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], check_names=False, max_r=35.0):
            continue
        c_in = _match_osm_dir(p_in, ab, l0[11], l0[12], l0[3], is_rmp0, ac, asc, max_d=(12.0 if is_straight else 14.0))
        c_out = _match_osm_dir(p_out, db, l1[11], l1[12], l1[3], is_rmp1, ac, asc, max_d=(12.0 if is_straight else 14.0))
        if not c_in or not c_out:
            continue
        c_in = [x for x in c_in if x[0] <= c_in[0][0] + 5.0]
        c_out = [x for x in c_out if x[0] <= c_out[0][0] + 5.0]
        out_set = {x[1] for x in c_out}
        adj = osm_out_car if ac == 1 else osm_out_sc
        max_len = 2 if is_straight else 4

        for _, sin, lin in c_in:
            start_nd = lin[2] if sin > 0 else lin[1]
            found_path = None
            q = deque([(start_nd, [sin], 0.0)])
            vis = {start_nd}
            while q:
                u, path, dm = q.popleft()
                if len(path) >= max_len:
                    continue
                for sout, nxt, seg_m in adj.get(u, ()):
                    if abs(sout) == abs(path[-1]):
                        continue
                    if sout in out_set:
                        found_path = path + [sout]
                        break
                    if len(path) < max_len - 1 and dm + seg_m <= 55.0 and nxt not in vis:
                        lseg = osm_links[abs(sout)]
                        ep_pt = lseg[17][-1] if sout > 0 else lseg[17][0]
                        if _hav_m((jx, jy), ep_pt) <= 52.0:
                            vis.add(nxt)
                            q.append((nxt, path + [sout], dm + seg_m))
                if found_path:
                    break
            if not found_path:
                continue
            ptup = tuple(found_path)
            if ptup in ins_seen or _path_covered(found_path, ac, asc):
                continue
            eff_bb = 1 if ac else abb
            o_days = fix_migrated_weekday_shift(rdays)
            o_tws = _map_ref_tws(rtws)
            lp_str = ",".join(f"+{x}" if x > 0 else str(x) for x in found_path)
            ins_seen.add(ptup)
            osm_tr_by_path[ptup].append((ac, eff_bb, asc, False))
            ins_timed_trs.append(("no_path", lp_str, ac, eff_bb, asc, o_days, o_tws, "migrated_v32"))
            if len(timed_samples) < 15:
                timed_samples.append((l0[3], l1[3], round(tdeg, 1), f"cbs={ac}{eff_bb}{asc}", o_days, o_tws, lp_str))

    if not dry_run:
        ocon.execute("DELETE FROM turn_restrictions WHERE source='migrated_v32'")
        if new_osm_tws:
            ocon.executemany(
                "INSERT INTO time_windows (window_id, date_from, date_to, time_from, time_to) VALUES (?,?,?,?,?)",
                new_osm_tws,
            )
        if car_sand_fixed:
            ocon.executemany("UPDATE road_links SET allow_car=1, allow_bigbike=1 WHERE link_id=?", [(x[0],) for x in car_sand_fixed])
        if bb_sand_fixed:
            ocon.executemany("UPDATE road_links SET allow_bigbike=1 WHERE link_id=?", [(x[0],) for x in bb_sand_fixed])
        all_del = [(r,) for r in (del_mig_splash + del_mig_phantom)]
        if all_del:
            ocon.executemany("DELETE FROM turn_restrictions WHERE restriction_id=?", all_del)
        if upd_osm_sc0_v32:
            ocon.executemany("UPDATE turn_restrictions SET applies_scooter=0 WHERE restriction_id=?", [(r,) for r in upd_osm_sc0_v32])
        if ins_timed_trs:
            ocon.executemany(
                "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) VALUES (?,?,?,?,?,?,?,?)",
                ins_timed_trs,
            )
        ocon.commit()
        ocon.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        ocon.execute("PRAGMA journal_mode=DELETE")

    ocon.close()
    lcon.close()
    res = {
        "dry_run": dry_run,
        "ntpc1_car_bridge_underpass_sandwiches_healed": len(car_sand_fixed),
        "ntpc2_nonfwy_bigbike_sandwiches_healed": len(bb_sand_fixed),
        "ntpc3_legacy_slowlane_splash_trs_purged": len(del_mig_splash),
        "ntpc3_legacy_phantom_or_fastlane_trs_purged": len(del_mig_phantom),
        "ntpc3_osm_scooter_override_fixed": len(upd_osm_sc0_v32),
        "ntpc4_missing_timed_trs_recovered": len(ins_timed_trs),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[HardenNTPC] Done in {res['elapsed_sec']}s: {json.dumps(res, ensure_ascii=False)}", flush=True)
    if dry_run:
        print("  [DryRun] NTPC-1 Car sandwiches:", car_sand_fixed, flush=True)
        print("  [DryRun] NTPC-2 BigBike sandwiches:", bb_sand_fixed[:20], flush=True)
        print("  [DryRun] NTPC-3 Purged TR samples:", del_mig_samples[:12], flush=True)
        print("  [DryRun] NTPC-4 Recovered Timed TR samples:", timed_samples[:12], flush=True)
    return res


def harden_residual_turns_v33_in_gpkg(gpkg_path: str, legacy_path: str, dry_run: bool = False) -> dict:
    """Taipei & New-Taipei forensic-driven island-wide v33 hardening (zero overfitting, idempotent):
    1. [V33-1] Boulevard-adjacent narrow one-way alleys: strict 3-point + 0-new-dead-end missing one-way recovery
       fixing `_has_opp_ow` so an opposite divided boulevard >18m away with a different road name never vetoes a
       genuine narrow `local`/`alley`/`lane` one-way street (e.g. 敦化南路一段236巷, 雙城街, 延吉街, 南山路236巷36弄).
    2. [V33-2] Full-coverage recovery of remaining genuine drivable 24/7 Reference TRs (`source='migrated_v33'`):
       - True lane-specificity check: only treat a TR as `fast_lane`-only when Reference itself is on a fast_lane
         (with NO matching slow_lane/normal TR at the same junction) OR a SAME-NAME Reference slow_lane/frontage_road
         legally makes the turn (fixing false fast-lane kills on normal/slow_lane TRs like 至善路二段->故宮路,
         中和中正路->景平路, 市民大道三段->新生北路一段).
       - Roundabout & short connector/ramp name waiver (max_d<=10.5m, ang<=24deg; fixes 愛國西路->南門圓環,
         仁愛敦南圓環, 基隆路四段->73巷).
       - Full angle coverage `0..142 deg` including:
         (a) 24/7 Car-Only-OneWay / No-Straight corridors (`|tdeg| < 25 deg`, e.g. 中和保健路, 臨沂街75巷,
             忠孝東路六段269巷, 中山路二段3巷) on surface non-highway streets;
         (b) Slight turns (`25..35 deg`) & acute turns (`118..142 deg`, e.g. 台64線匝道->中山路二段, 堤頂大道二段);
         (c) Multi-exit path coverage (covers all shortest paths to matched `c_out` targets, preserving open-exit guard).
       - True OSM `fast_lane` TRs matched up to `14.0m` when a parallel slow lane exists (zero slow-lane splash!).
    3. [V33-3] Phantom cross-median stubs on divided arterials: detects short OSM surface connectors (`<=28m`)
       bridging opposite one-way carriageways of the same arterial/major road where Reference ALSO has both divided
       carriageways (`<=30m`) yet ZERO 1..2-hop (`<=45m`) cross-median car paths (solid concrete median, e.g.
       中和連城路319巷->連城路) and enforces cross-median `no_path` TRs (`source='migrated_v33'`).
    """
    t0 = time.time()
    from collections import defaultdict, deque, Counter

    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(f"file:{legacy_path}?mode=ro", uri=True)
    if not dry_run:
        ocon.execute("PRAGMA journal_mode=WAL")
        ocon.execute("PRAGMA synchronous=NORMAL")

    def _dec_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob or len(blob) < 16:
            return []
        off = skip_gpkg_hdr(blob)
        if off + 9 > len(blob):
            return []
        bo = "<" if blob[off] == 1 else ">"
        if (struct.unpack_from(bo + "I", blob, off + 1)[0] & 0xFF) != 2:
            return []
        npts = struct.unpack_from(bo + "I", blob, off + 5)[0]
        if npts < 2 or off + 9 + npts * 16 > len(blob):
            return []
        return [struct.unpack_from(bo + "2d", blob, off + 9 + i * 16) for i in range(npts)]

    def _hav_m(p0, p1) -> float:
        return math.hypot((p1[0] - p0[0]) * 101700.0, (p1[1] - p0[1]) * 110750.0)

    def _brg(p, q) -> float:
        return (math.degrees(math.atan2((q[0] - p[0]) * 101700.0, (q[1] - p[1]) * 110750.0)) + 360.0) % 360.0

    def _ang_diff(a: float, b: float) -> float:
        d = abs(a - b) % 360.0
        return 360.0 - d if d > 180.0 else d

    def _signed_turn(bi: float, bo: float) -> float:
        return (bo - bi + 540.0) % 360.0 - 180.0

    def _pt_along(pts: list[tuple[float, float]], dm: float, from_end: bool = False) -> tuple[float, float]:
        arr = pts[::-1] if from_end else pts
        acc = 0.0
        for i in range(len(arr) - 1):
            d = _hav_m(arr[i], arr[i + 1])
            if acc + d >= dm and d > 1e-4:
                t = (dm - acc) / d
                return (arr[i][0] + t * (arr[i + 1][0] - arr[i][0]), arr[i][1] + t * (arr[i + 1][1] - arr[i][1]))
            acc += d
        return arr[-1]

    def _sample3(pts: list[tuple[float, float]]) -> list[tuple[float, float]]:
        tot = sum(_hav_m(pts[i], pts[i + 1]) for i in range(len(pts) - 1))
        if tot < 1e-3:
            return [pts[0], pts[0], pts[-1]]
        return [_pt_along(pts, tot * f, False) for f in (0.25, 0.50, 0.75)]

    def _end_brgs(pts: list[tuple[float, float]]) -> tuple[float, float]:
        chord = _hav_m(pts[0], pts[-1])
        d = min(20.0, max(5.0, chord * 0.45))
        return _brg(pts[0], _pt_along(pts, d, False)), _brg(_pt_along(pts, d, True), pts[-1])

    def _poly_dist_m(pt, poly) -> float:
        px, py = pt
        best = 1e9
        for i in range(len(poly) - 1):
            ax, ay = poly[i]
            bx, by = poly[i + 1]
            dx, dy = (bx - ax) * 101700.0, (by - ay) * 110750.0
            l2 = dx * dx + dy * dy
            if l2 < 1e-6:
                d = math.hypot((px - ax) * 101700.0, (py - ay) * 110750.0)
            else:
                t = max(0.0, min(1.0, ((px - ax) * 101700.0 * dx + (py - ay) * 110750.0 * dy) / l2))
                d = math.hypot((px - ax) * 101700.0 - t * dx, (py - ay) * 110750.0 - t * dy)
            if d < best:
                best = d
        return best

    def _is_perm(days: str | None, tws: str | None, ad_set: set[str]) -> bool:
        if days and days not in ("all", ""):
            return False
        wids = [w.strip() for w in str(tws or "").split(",") if w.strip()]
        return (not wids) or all(w in ad_set for w in wids)

    def _names_compat(a: str, b: str) -> bool:
        if not a or not b:
            return True
        na = norm_road_name(a)
        nb = norm_road_name(b)
        if not na or not nb:
            return True
        return na[:2] == nb[:2] or na in nb or nb in na

    print(f"[HardenV33] Loading OSM & Reference networks (dry_run={dry_run})...", flush=True)
    osm_ad_wids = {
        str(r[0])
        for r in ocon.execute(
            "SELECT window_id FROM time_windows WHERE time_from='00:00' AND time_to IN ('23:59','24:00')"
        )
    }
    osm_all_day_wid = "26" if "26" in osm_ad_wids else (next(iter(osm_ad_wids), "26"))
    ref_ad_wids = {
        str(r[0])
        for r in lcon.execute(
            "SELECT window_id FROM time_windows WHERE time_from='00:00' AND time_to IN ('23:59','24:00')"
        )
    }

    # Load OSM road_links
    # [0:lid, 1:fn, 2:tn, 3:name, 4:rref, 5:cls, 6:form, 7:ow, 8:len, 9:car, 10:bb, 11:sc, 12:elev, 13:tun, 14:bd, 15:ba, 16:bc, 17:pts]
    osm_links: dict[int, list] = {}
    osm_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    osm_ow_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    osm_node_adj: dict[int, list[int]] = defaultdict(list)
    osm_nd_xy: dict[int, tuple[float, float]] = {}
    osm_signal_nds: set[int] = set()
    for fn_s, tn_s, sf_s, sb_s in ocon.execute(
        "SELECT from_node, to_node, signal_fwd, signal_bwd FROM road_links WHERE signal_fwd = 1 OR signal_bwd = 1"
    ):
        if sf_s:
            osm_signal_nds.add(tn_s)
        if sb_s:
            osm_signal_nds.add(fn_s)

    for row in ocon.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[14])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[7] or "both"
        car, bb, sc = int(row[9] or 0), int(row[10] or 0), int(row[11] or 0)
        rec = [
            row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", row[6] or "",
            ow, int(row[8] or 0), car, bb, sc, int(row[12] or 0), int(row[13] or 0), bd, ba, bc, pts,
        ]
        osm_links[row[0]] = rec
        osm_node_adj[row[1]].append(row[0])
        osm_node_adj[row[2]].append(row[0])
        osm_nd_xy[row[1]] = pts[0]
        osm_nd_xy[row[2]] = pts[-1]
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    osm_grid[(gx, gy)].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        osm_ow_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    osm_grid[c].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        osm_ow_grid[c].append(row[0])

    # Load Reference road_links
    # (0:lid, 1:fn, 2:tn, 3:name, 4:cls, 5:form, 6:ow, 7:len, 8:car, 9:bb, 10:sc, 11:elev, 12:tun, 13:bd, 14:ba, 15:bc, 16:pts)
    ref_links: dict[int, tuple] = {}
    ref_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    ref_ow_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    ref_in_by_nd: dict[int, list[tuple[int, float, int, int, int, str, str]]] = defaultdict(list)
    ref_out_by_nd: dict[int, list[tuple[int, float, int, int, str]]] = defaultdict(list)
    ref_car_adj: dict[int, list[tuple[int, int, int]]] = defaultdict(list)  # undirected surface car adj for median check
    ref_nd_xy: dict[int, tuple[float, float]] = {}

    for row in lcon.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[13])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[6] or "both"
        nm = row[3] or ""
        rcls, rform = row[4] or "", row[5] or ""
        car, bb, sc = int(row[8] or 0), int(row[9] or 0), int(row[10] or 0)
        elev, tun = int(row[11] or 0), int(row[12] or 0)
        lm = int(row[7] or 0)
        rec = (row[0], row[1], row[2], nm, rcls, rform, ow, lm, car, bb, sc, elev, tun, bd, ba, bc, pts)
        ref_links[row[0]] = rec
        ref_nd_xy[row[1]] = pts[0]
        ref_nd_xy[row[2]] = pts[-1]
        if car == 1 and ow != "closed":
            if ow in ("forward", "both"):
                ref_in_by_nd[row[2]].append((+row[0], ba, elev, tun, sc, rform, nm))
                ref_out_by_nd[row[1]].append((+row[0], bd, elev, tun, nm))
                if elev == 0 and tun == 0:
                    ref_car_adj[row[1]].append((row[2], row[0], lm))
                    ref_car_adj[row[2]].append((row[1], row[0], lm))
            if ow in ("backward", "both"):
                ref_in_by_nd[row[1]].append((-row[0], (bd + 180.0) % 360.0, elev, tun, sc, rform, nm))
                ref_out_by_nd[row[2]].append((-row[0], (ba + 180.0) % 360.0, elev, tun, nm))
                if elev == 0 and tun == 0 and ow == "backward":
                    ref_car_adj[row[1]].append((row[2], row[0], lm))
                    ref_car_adj[row[2]].append((row[1], row[0], lm))
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    ref_grid[(gx, gy)].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        ref_ow_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    ref_grid[c].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        ref_ow_grid[c].append(row[0])

    ref_junc_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    for nd, (nx, ny) in ref_nd_xy.items():
        if ref_in_by_nd.get(nd) and ref_out_by_nd.get(nd):
            ref_junc_grid[(int(nx * 500), int(ny * 500))].append(nd)

    # Index ALL drivable 24/7 Reference turn_restrictions (tracking ALL drivable 24/7 TRs spatially for lane-symmetry!)
    ref_prohib_prefixes: set[tuple[int, int]] = set()
    ref_all_perm_tr_grid: dict[tuple[int, int], list[tuple[float, float, float, float, int, int, int, int, str, int]]] = defaultdict(list)
    ref_timed_tr_grid: dict[tuple[int, int], list[tuple[float, float, float, float]]] = defaultdict(list)
    ref_perm_trs: list[tuple] = []

    for r in lcon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions"
    ):
        toks = [int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2 or (len(toks) == 2 and abs(toks[0]) == abs(toks[1])):
            continue
        ref_prohib_prefixes.add((toks[0], toks[1]))
        l0 = ref_links.get(abs(toks[0]))
        l1 = ref_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[16][-1] if f0 else l0[16][0]
        ab = l0[14] if f0 else (l0[13] + 180.0) % 360.0
        db = l1[13] if f1 else (l1[14] + 180.0) % 360.0
        rp = _is_perm(r[6], r[7], ref_ad_wids)
        ac, abb, asc = int(r[3] or 0), int(r[4] or 0), int(r[5] or 0)
        driv_car = True
        driv_sc = True
        for tk in toks:
            lt = ref_links.get(abs(tk))
            if not lt or lt[6] == "closed" or (tk > 0 and lt[6] == "backward") or (tk < 0 and lt[6] == "forward"):
                driv_car = False
                driv_sc = False
                break
            if lt[8] == 0:
                driv_car = False
            if lt[10] == 0:
                driv_sc = False
        if not ((ac == 1 and driv_car) or (ac == 0 and asc == 1 and driv_sc)):
            continue
        if not rp:
            ref_timed_tr_grid[(int(jx * 500), int(jy * 500))].append((jx, jy, ab, db))
            continue
        if ac == 1:
            ref_all_perm_tr_grid[(int(jx * 500), int(jy * 500))].append(
                (jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], l0[5], l0[10])
            )
        tdeg = _signed_turn(ab, db)
        if abs(tdeg) <= 135.0:
            ref_perm_trs.append((r[0], toks, ac, abb, asc, l0, l1, jx, jy, ab, db, tdeg))

    print(f"[HardenV33] Loaded OSM={len(osm_links):,}, REF={len(ref_links):,}, REF_PERM_DRIV_TRs={len(ref_perm_trs):,} ({time.time()-t0:.1f}s)", flush=True)

    # ------------------------------------------------------------------
    # [V33-1] Boulevard-adjacent narrow one-way alleys (strict 3-point + 0-new-dead-end!)
    # ------------------------------------------------------------------
    def _has_opp_ow_scoped(grid, ldict, pt, brg, elev, tun, rname, is_narrow, ow_idx, car_idx, elev_idx, tun_idx, bc_idx, pts_idx, nm_idx) -> bool:
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        opp = (brg + 180.0) % 360.0
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in grid.get((gx + dx, gy + dy), ()):
                    l = ldict[olid]
                    if l[elev_idx] != elev or l[tun_idx] != tun or l[ow_idx] == "both" or l[car_idx] == 0:
                        continue
                    lb = l[bc_idx] if l[ow_idx] == "forward" else (l[bc_idx] + 180.0) % 360.0
                    if _ang_diff(lb, opp) > 32.0:
                        continue
                    d = _poly_dist_m(pt, l[pts_idx])
                    if is_narrow:
                        # For narrow alleys/lanes/local streets, only treat an opposite one-way as a divided twin
                        # if it is <=18m OR shares a compatible road name (<=42m)! Never let a distant boulevard veto an alley!
                        if d <= 18.0 or (d <= 42.0 and rname and l[nm_idx] and _names_compat(rname, l[nm_idx])):
                            return True
                    else:
                        if d <= 45.0:
                            return True
        return False

    ref_ow_near_cells: set[tuple[int, int]] = set()
    for gx, gy in ref_ow_grid.keys():
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                ref_ow_near_cells.add((gx + dx, gy + dy))

    ow_cands: dict[int, str] = {}
    ow_samples: list[tuple] = []
    for lid, o in osm_links.items():
        if o[7] != "both" or o[9] == 0 or o[12] == 1 or o[13] == 1:
            continue
        if o[5] not in ("local", "alley", "lane") or o[6] not in ("normal", "under_viaduct", "frontage_road"):
            continue
        if o[8] < 10 or o[1] == o[2]:
            continue
        pts = o[17]
        mid_approx = pts[len(pts) // 2]
        if (int(mid_approx[0] * 1000), int(mid_approx[1] * 1000)) not in ref_ow_near_cells:
            continue
        s3 = _sample3(pts)
        bo = o[16]
        mx, my = int(s3[1][0] * 1000), int(s3[1][1] * 1000)
        mid_best_d = 12.0
        mid_dir = None
        matched_rname = ""
        seen_m = set()
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rlid in ref_ow_grid.get((mx + dx, my + dy), ()):
                    if rlid in seen_m:
                        continue
                    seen_m.add(rlid)
                    rl = ref_links[rlid]
                    if rl[11] != o[12] or rl[12] != o[13]:
                        continue
                    af = _ang_diff(bo, rl[15])
                    ar = _ang_diff(bo, (rl[15] + 180.0) % 360.0)
                    if min(af, ar) > 22.0 or not _names_compat(o[3], rl[3]):
                        continue
                    d = _poly_dist_m(s3[1], rl[16])
                    if d < mid_best_d:
                        mid_best_d = d
                        mid_dir = rl[6] if (af <= ar) else ("backward" if rl[6] == "forward" else "forward")
                        matched_rname = rl[3]
        if not mid_dir:
            continue
        # Reject if ANY Reference 'both' link matches at midpoint/25%/75% along the same bearing (guards L-shaped mixed alleys!)
        hit_both = False
        for sp in s3:
            sx, sy = int(sp[0] * 1000), int(sp[1] * 1000)
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rlid in ref_grid.get((sx + dx, sy + dy), ()):
                        rl = ref_links[rlid]
                        if rl[6] != "both" or rl[8] == 0 or rl[11] != o[12] or rl[12] != o[13]:
                            continue
                        if min(_ang_diff(bo, rl[15]), _ang_diff(bo, (rl[15] + 180.0) % 360.0)) > 25.0:
                            continue
                        if not _names_compat(o[3], rl[3]):
                            continue
                        if _poly_dist_m(sp, rl[16]) <= 12.0:
                            hit_both = True
                            break
                    if hit_both:
                        break
                if hit_both:
                    break
            if hit_both:
                break
        if hit_both:
            continue
        # Require 3/3 (or >=2/3 with 0 opposing) sample points agreeing on direction
        votes = Counter({mid_dir: 1})
        for sp in (s3[0], s3[2]):
            gx, gy = int(sp[0] * 1000), int(sp[1] * 1000)
            best_d = 12.0
            best_dir = None
            seen_r = set()
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rlid in ref_ow_grid.get((gx + dx, gy + dy), ()):
                        if rlid in seen_r:
                            continue
                        seen_r.add(rlid)
                        rl = ref_links[rlid]
                        if rl[11] != o[12] or rl[12] != o[13]:
                            continue
                        af = _ang_diff(bo, rl[15])
                        ar = _ang_diff(bo, (rl[15] + 180.0) % 360.0)
                        if min(af, ar) > 22.0 or not _names_compat(o[3], rl[3]):
                            continue
                        d = _poly_dist_m(sp, rl[16])
                        if d < best_d:
                            best_d = d
                            best_dir = rl[6] if (af <= ar) else ("backward" if rl[6] == "forward" else "forward")
            if best_dir:
                votes[best_dir] += 1
        if len(votes) != 1 or votes[mid_dir] < 2:
            continue
        eff_brg = bo if mid_dir == "forward" else (bo + 180.0) % 360.0
        if _has_opp_ow_scoped(osm_ow_grid, osm_links, s3[1], eff_brg, o[12], o[13], o[3], True, 7, 9, 12, 13, 16, 17, 3):
            continue
        if _has_opp_ow_scoped(ref_ow_grid, ref_links, s3[1], eff_brg, o[12], o[13], o[3], True, 6, 8, 11, 12, 15, 16, 3):
            continue
        ow_cands[lid] = mid_dir
        if len(ow_samples) < 18:
            ow_samples.append((lid, o[3], o[5], o[8], mid_dir, matched_rname))

    def _count_car_io(nd: int, ow_ov: dict[int, str]) -> tuple[int, int]:
        ic = 0
        ocnt = 0
        for alid in osm_node_adj[nd]:
            ol = osm_links[alid]
            if ol[9] == 0:
                continue
            ow = ow_ov.get(alid, ol[7])
            if ow == "closed":
                continue
            if ow == "both":
                ic += 1
                ocnt += 1
            elif ow == "forward":
                if ol[1] == nd:
                    ocnt += 1
                if ol[2] == nd:
                    ic += 1
            elif ow == "backward":
                if ol[2] == nd:
                    ocnt += 1
                if ol[1] == nd:
                    ic += 1
        return ic, ocnt

    touched_nds = set()
    for lid in ow_cands:
        touched_nds.add(osm_links[lid][1])
        touched_nds.add(osm_links[lid][2])
    orig_healthy_nds = set()
    for nd in touched_nds:
        car_deg = sum(1 for alid in osm_node_adj[nd] if osm_links[alid][9] == 1 and osm_links[alid][7] != "closed")
        if car_deg >= 2:
            ic, ocnt = _count_car_io(nd, {})
            if ic >= 1 and ocnt >= 1:
                orig_healthy_nds.add(nd)

    safe_ow_fixes = dict(ow_cands)
    for _ in range(15):
        bad = set()
        for lid in list(safe_ow_fixes.keys()):
            o = osm_links[lid]
            for nd in (o[1], o[2]):
                if nd in orig_healthy_nds:
                    ic, ocnt = _count_car_io(nd, safe_ow_fixes)
                    if ic == 0 or ocnt == 0:
                        bad.add(lid)
        if not bad:
            break
        for lid in bad:
            safe_ow_fixes.pop(lid, None)

    for lid, new_ow in safe_ow_fixes.items():
        osm_links[lid][7] = new_ow

    print(f"[HardenV33] [V33-1] narrow one-ways: raw={len(ow_cands)}, topo_safe={len(safe_ow_fixes)} ({time.time()-t0:.1f}s)", flush=True)

    # ------------------------------------------------------------------
    # [V33-2] Recover remaining genuine drivable 24/7 Reference TRs
    #         (accurate lane-specificity, roundabout/short-connector name waiver,
    #          0..142 deg incl. Car-Only-OneWay straight corridors & acute turns, multi-exit!)
    # ------------------------------------------------------------------
    osm_out_car: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    osm_out_sc: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    for lid, o in osm_links.items():
        if o[7] == "closed":
            continue
        if o[9] == 1:
            if o[7] in ("forward", "both"):
                osm_out_car[o[1]].append((+lid, o[2], o[8]))
            if o[7] in ("backward", "both"):
                osm_out_car[o[2]].append((-lid, o[1], o[8]))
        if o[11] == 1:
            if o[7] in ("forward", "both"):
                osm_out_sc[o[1]].append((+lid, o[2], o[8]))
            if o[7] in ("backward", "both"):
                osm_out_sc[o[2]].append((-lid, o[1], o[8]))

    # Load active OSM TRs (excluding prior migrated_v33 for idempotency)
    osm_tr_by_path: dict[tuple[int, ...], list[tuple[int, int, int, bool]]] = defaultdict(list)
    for r in ocon.execute(
        "SELECT link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids "
        "FROM turn_restrictions WHERE source != 'migrated_v33'"
    ):
        toks = tuple(int(x) for x in str(r[0]).split(",") if x.lstrip("+-").isdigit())
        if len(toks) >= 2:
            osm_tr_by_path[toks].append((int(r[1] or 0), int(r[2] or 0), int(r[3] or 0), _is_perm(r[4], r[5], osm_ad_wids)))

    def _path_has_tr(path: list[int], need_car: int, need_sc: int) -> bool:
        n = len(path)
        for i in range(n):
            for j in range(i + 2, n + 1):
                for ac, abb, asc, is_p in osm_tr_by_path.get(tuple(path[i:j]), ()):
                    if is_p and ((need_car == 1 and ac == 1) or (need_car == 0 and need_sc == 1 and asc == 1)):
                        return True
        return False

    def _ref_has_tr_matching_lane(jx, jy, ab, db, e0, t0, e1, t1, want_fast: bool | None) -> bool:
        gx, gy = int(jx * 500), int(jy * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rx, ry, rab, rdb, re0, rt0, re1, rt1, rform, rsc in ref_all_perm_tr_grid.get((gx + dx, gy + dy), ()):
                    if re0 == e0 and rt0 == t0 and re1 == e1 and rt1 == t1:
                        is_f = (rform == "fast_lane" or rsc == 0)
                        if want_fast is not None and is_f != want_fast:
                            continue
                        if _hav_m((jx, jy), (rx, ry)) <= 38.0 and _ang_diff(ab, rab) <= 30.0 and _ang_diff(db, rdb) <= 30.0:
                            return True
        return False

    def _ref_has_timed_tr_at(jx, jy, ab, db) -> bool:
        gx, gy = int(jx * 500), int(jy * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rx, ry, rab, rdb in ref_timed_tr_grid.get((gx + dx, gy + dy), ()):
                    if _hav_m((jx, jy), (rx, ry)) <= 40.0 and _ang_diff(ab, rab) <= 30.0 and _ang_diff(db, rdb) <= 30.0:
                        return True
        return False

    def _ref_has_legal_same_name_lane_turn(jx, jy, ab, db, e0, t0, e1, t1, nm0: str, nm1: str, exclude_in_lid: int, check_fast: bool) -> bool:
        """Symmetric check: check_fast=False tests whether a parallel SAME-NAME non-fast lane legally makes (ab->db);
        check_fast=True tests whether a parallel SAME-NAME fast_lane legally makes (ab->db) (e.g. Taichung Taiwan Blvd)."""
        gx, gy = int(jx * 500), int(jy * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for nd in ref_junc_grid.get((gx + dx, gy + dy), ()):
                    nx, ny = ref_nd_xy[nd]
                    if _hav_m((jx, jy), (nx, ny)) > 36.0:
                        continue
                    for sl_in, b_in, e_in, t_in, sc_in, rf_in, rnm0 in ref_in_by_nd[nd]:
                        if abs(sl_in) == exclude_in_lid or e_in != e0 or t_in != t0:
                            continue
                        lane_is_fast = (rf_in == "fast_lane" or sc_in == 0)
                        if lane_is_fast != check_fast:
                            continue
                        if _ang_diff(ab, b_in) > 28.0:
                            continue
                        if not _names_compat(nm0, rnm0):
                            continue
                        for sl_out, b_out, e_out, t_out, rnm1 in ref_out_by_nd[nd]:
                            if abs(sl_in) == abs(sl_out) or e_out != e1 or t_out != t1:
                                continue
                            if _ang_diff(db, b_out) <= 28.0 and (sl_in, sl_out) not in ref_prohib_prefixes:
                                if _names_compat(nm1, rnm1) and not _ref_has_tr_matching_lane(nx, ny, b_in, b_out, e0, t0, e1, t1, want_fast=check_fast):
                                    return True
        return False

    def _osm_has_parallel_lane(pt, brg, elev, tun, skip_lid: int, want_forms: tuple[str, ...], need_sc: int | None = None) -> bool:
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((gx + dx, gy + dy), ()):
                    if olid == skip_lid:
                        continue
                    ol = osm_links[olid]
                    if ol[12] != elev or ol[13] != tun or ol[7] == "closed" or ol[9] == 0:
                        continue
                    if need_sc is not None and ol[11] != need_sc:
                        continue
                    if ol[6] not in want_forms:
                        continue
                    if _poly_dist_m(pt, ol[17]) <= 32.0:
                        if (ol[7] in ("forward", "both") and _ang_diff(brg, ol[15]) <= 26.0) or (
                            ol[7] in ("backward", "both") and _ang_diff(brg, (ol[14] + 180.0) % 360.0) <= 26.0
                        ):
                            return True
        return False

    def _match_osm_v33(pt, brg, elev, tun, rname, ref_form, ref_len, need_car, need_sc, max_d=14.0, max_ang=26.0, allow_name_waiver=True, is_out=False):
        waive_name_ref = allow_name_waiver and ((ref_form == "roundabout") or (ref_form == "junction_connector" and ref_len <= 20))
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        seen = set()
        res = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((gx + dx, gy + dy), ()):
                    if olid in seen:
                        continue
                    seen.add(olid)
                    ol = osm_links[olid]
                    if ol[12] != elev or ol[13] != tun or ol[7] == "closed":
                        continue
                    if need_car == 1 and ol[9] == 0:
                        continue
                    if need_car == 0 and need_sc == 1 and ol[11] == 0:
                        continue
                    d = _poly_dist_m(pt, ol[17])
                    if d > max_d:
                        continue
                    waive_osm = allow_name_waiver and ((ol[6] == "roundabout") or (ol[6] == "junction_connector" and ol[8] <= 20))
                    nm_ok = _names_compat(ol[3], rname)
                    if not nm_ok:
                        if (waive_name_ref or waive_osm) and d <= 10.0:
                            eff_ang = min(max_ang, 22.0)
                        else:
                            continue
                    else:
                        eff_ang = max_ang
                    # CRITICAL: incoming links enter the junction at arrival bearing `ba=ol[15]` (fwd) / `bd+180` (bwd);
                    # outgoing links depart the junction at departure bearing `bd=ol[14]` (fwd) / `ba+180` (bwd)!
                    fwd_brg = ol[14] if is_out else ol[15]
                    bwd_brg = ((ol[15] + 180.0) % 360.0) if is_out else ((ol[14] + 180.0) % 360.0)
                    if ol[7] in ("forward", "both") and _ang_diff(brg, fwd_brg) <= eff_ang:
                        res.append((d, +olid, ol))
                    if ol[7] in ("backward", "both") and _ang_diff(brg, bwd_brg) <= eff_ang:
                        res.append((d, -olid, ol))
        res.sort(key=lambda x: x[0])
        return res[:4]

    MAJ_SET = {"freeway", "expressway", "highway", "arterial", "major_road", "minor_road", "collector"}
    MINOR_SET = {"lane", "alley", "track"}
    STRAIGHT_ALLOW_CLS = {"collector", "local", "alley", "lane"}
    STRAIGHT_BAN_FORM = {"fast_lane", "slow_lane", "divided_road", "expressway_viaduct", "freeway_viaduct", "arterial_viaduct"}

    ins_trs: list[tuple[str, str, int, int, int, str, str, str]] = []
    ins_seen: set[tuple[int, ...]] = set()
    tr_by_cat = Counter()
    tr_samples: dict[str, list] = defaultdict(list)

    for rrid, toks, ac, abb, asc, l0, l1, jx, jy, ab, db, tdeg in ref_perm_trs:
        is_straight = abs(tdeg) < 25.0
        if is_straight:
            if l0[4] not in STRAIGHT_ALLOW_CLS or l1[4] not in STRAIGHT_ALLOW_CLS:
                continue
            if l0[5] in STRAIGHT_BAN_FORM or l1[5] in STRAIGHT_BAN_FORM:
                continue
            if l0[6] != "both":
                continue
        # Never shadow a Reference timed TR at the same junction & bearings!
        if _ref_has_timed_tr_at(jx, jy, ab, db):
            continue

        # Symmetric lane-specificity classification (protects BOTH slow_lane AND fast_lane from cross-splash!)
        ref_is_fast = (l0[5] == "fast_lane" or l0[10] == 0)
        ref_is_slow = (l0[5] == "slow_lane")
        both_lanes_prohib_fast = ref_is_fast and _ref_has_tr_matching_lane(jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], want_fast=False)
        both_lanes_prohib_slow = ref_is_slow and _ref_has_tr_matching_lane(jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], want_fast=True)

        same_name_slow_legal = (ac == 1) and _ref_has_legal_same_name_lane_turn(
            jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], l0[3], l1[3], abs(toks[0]), check_fast=False
        )
        same_name_fast_legal = (ac == 1) and _ref_has_legal_same_name_lane_turn(
            jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], l0[3], l1[3], abs(toks[0]), check_fast=True
        )

        is_fast_only = (ac == 1) and ((ref_is_fast and not both_lanes_prohib_fast) or (not ref_is_slow and same_name_slow_legal))
        is_slow_only = (ac == 1) and (ref_is_slow and not both_lanes_prohib_slow and same_name_fast_legal)

        if is_straight and (is_fast_only or is_slow_only):
            continue

        p_in = _pt_along(l0[16], min(20.0, l0[7] * 0.45), from_end=(toks[0] > 0))
        p_out = _pt_along(l1[16], min(20.0, l1[7] * 0.45), from_end=(toks[-1] < 0))
        md_in = 12.0 if is_straight else 14.0
        md_out = 12.0 if is_straight else 14.0
        ma = 22.0 if is_straight else 26.0
        allow_waiver = (not is_straight) and (abs(tdeg) <= 115.0)

        c_in = _match_osm_v33(p_in, ab, l0[11], l0[12], l0[3], l0[5], l0[7], ac, asc, max_d=md_in, max_ang=ma, allow_name_waiver=allow_waiver, is_out=False)
        c_out = _match_osm_v33(p_out, db, l1[11], l1[12], l1[3], l1[5], l1[7], ac, asc, max_d=md_out, max_ang=ma, allow_name_waiver=allow_waiver, is_out=True)
        if not c_in or not c_out:
            continue

        if is_fast_only:
            # Attach ONLY to true OSM fast_lane links that have a separate parallel slow_lane/normal carriageway!
            c_in = [x for x in c_in if x[2][6] == "fast_lane" and _osm_has_parallel_lane(p_in, ab, l0[11], l0[12], x[2][0], ("slow_lane", "frontage_road", "normal"), need_sc=1)]
            if not c_in:
                continue
        elif is_slow_only:
            # Symmetrically: attach ONLY to true OSM slow_lane links that have a separate parallel fast_lane (e.g. Taiwan Blvd)!
            c_in = [x for x in c_in if x[2][6] == "slow_lane" and _osm_has_parallel_lane(p_in, ab, l0[11], l0[12], x[2][0], ("fast_lane", "divided_road", "normal"), need_sc=None)]
            if not c_in:
                continue
        else:
            min_in_d = c_in[0][0]
            c_in = [x for x in c_in if x[0] <= min_in_d + 5.5]
            if ac == 1 and not ref_is_slow:
                c_in = [x for x in c_in if x[2][6] != "slow_lane" or not any(y[2][6] == "fast_lane" for y in c_in)]
                if not c_in:
                    continue
        min_out_d = c_out[0][0]
        c_out = [x for x in c_out if x[0] <= min_out_d + 5.0]
        out_map = {x[1]: x[2] for x in c_out}
        adj = osm_out_car if ac == 1 else osm_out_sc
        max_links = 3 if is_straight else 4
        max_rad = 36.0 if is_straight else 52.0

        for _, sin, lin in c_in:
            if l0[4] != "freeway" and (lin[5] == "freeway" or "freeway" in lin[6]):
                continue
            if is_straight:
                if lin[7] != "both" or lin[5] not in STRAIGHT_ALLOW_CLS or lin[6] in STRAIGHT_BAN_FORM:
                    continue
            osm_ab = lin[15] if sin > 0 else (lin[14] + 180.0) % 360.0
            start_nd = lin[2] if sin > 0 else lin[1]
            # Pick the SINGLE shortest verified path matching the exact Reference turn geometry (never spraying onto slip lanes!)
            found_paths: list[list[int]] = []
            q = deque([(start_nd, [sin], 0.0)])
            vis = {start_nd}
            while q:
                u, path, dm = q.popleft()
                if len(path) >= max_links:
                    continue
                for sout, nxt, seg_m in adj.get(u, ()):
                    if abs(sout) == abs(path[-1]):
                        continue
                    if sout in out_map:
                        lout = out_map[sout]
                        if l1[4] != "freeway" and (lout[5] == "freeway" or "freeway" in lout[6]):
                            continue
                        if (l0[4] in MINOR_SET or l1[4] in MINOR_SET) and (lin[5] in MAJ_SET and lout[5] in MAJ_SET):
                            continue
                        if is_straight and (lout[7] != "both" or lout[5] not in STRAIGHT_ALLOW_CLS or lout[6] in STRAIGHT_BAN_FORM):
                            continue
                        # Mandatory exact OSM turn-angle verification against Reference turn angle!
                        osm_db = lout[14] if sout > 0 else (lout[15] + 180.0) % 360.0
                        osm_tdeg = _signed_turn(osm_ab, osm_db)
                        if abs(osm_tdeg - tdeg) > 28.0:
                            continue
                        if abs(tdeg) >= 30.0 and (osm_tdeg * tdeg <= 0):
                            continue
                        if abs(tdeg) > 115.0 and ((not lin[3] and "ramp" in lin[6]) or (not lout[3] and "ramp" in lout[6])):
                            continue
                        found_paths.append(path + [sout])
                        break
                    if len(path) < max_links - 1 and dm + seg_m <= (28.0 if is_straight else 55.0) and nxt not in vis:
                        lseg = osm_links[abs(sout)]
                        ep_pt = lseg[17][-1] if sout > 0 else lseg[17][0]
                        if _hav_m((jx, jy), ep_pt) <= max_rad:
                            vis.add(nxt)
                            q.append((nxt, path + [sout], dm + seg_m))
                if found_paths:
                    break

            for fp in found_paths:
                ptup = tuple(fp)
                if ptup in ins_seen or _path_has_tr(fp, ac, asc):
                    continue
                # Open-exit safety guard: never trap `sin` unless it's a Taiwan Car-Only-OneWay corridor (ac=1, asc=0, ow='both')!
                if len(fp) == 2:
                    is_car_only_oneway_corridor = (is_straight and ac == 1 and asc == 0 and lin[7] == "both")
                    if not is_car_only_oneway_corridor:
                        exits = [x[0] for x in adj.get(start_nd, ()) if abs(x[0]) != abs(sin)]
                        other_open = False
                        for ex in exits:
                            if ex == fp[1]:
                                continue
                            if (not _path_has_tr([sin, ex], ac, asc)) and (sin, ex) not in ins_seen:
                                other_open = True
                                break
                        if not other_open:
                            continue

                # On Taiwan narrow-alley 4-wheel-car-only bans (is_straight & cbs=100 in Reference), keep eff_bb=0!
                if is_straight and ac == 1 and abb == 0 and asc == 0:
                    eff_bb = 0
                else:
                    eff_bb = 1 if ac else abb
                lp_str = ",".join(f"+{x}" if x > 0 else str(x) for x in fp)
                ins_seen.add(ptup)
                osm_tr_by_path[ptup].append((ac, eff_bb, asc, True))
                ins_trs.append(("no_path", lp_str, ac, eff_bb, asc, "all", osm_all_day_wid, "migrated_v33"))
                if is_straight:
                    cat = "straight_car_only_ow" if (ac == 1 and asc == 0) else "straight_all"
                elif is_fast_only:
                    cat = "fast_lane_exact"
                elif is_slow_only:
                    cat = "slow_lane_exact"
                elif l0[5] == "roundabout" or l1[5] == "roundabout" or lin[6] == "roundabout" or out_map[fp[-1]][6] == "roundabout":
                    cat = "roundabout"
                elif abs(tdeg) > 118.0 or abs(tdeg) < 35.0:
                    cat = "acute_or_slight"
                else:
                    cat = "turn_recovered"
                tr_by_cat[cat] += 1
                if len(tr_samples[cat]) < 8:
                    tr_samples[cat].append((lin[3], lin[6], out_map[fp[-1]][3], round(tdeg, 1), f"cbs={ac}{eff_bb}{asc}", lp_str))

    print(f"[HardenV33] [V33-2] recovered TRs={len(ins_trs):,} by_cat={dict(tr_by_cat)} ({time.time()-t0:.1f}s)", flush=True)

    # ------------------------------------------------------------------
    # [V33-3] Phantom cross-median stubs on divided arterials (strict unsignalized T-alley stubs ONLY!)
    # ------------------------------------------------------------------
    DIV_MAJ = {"arterial", "major_road", "minor_road"}
    STUB_CLS = {"local", "alley", "lane"}
    STUB_BAD_FORM = {"roundabout", "bridge", "tunnel", "underpass", "interchange_ramp", "freeway_ramp", "system_interchange_ramp"}

    def _node_ow_maj(nd: int, skip_lid: int) -> list[tuple[str, float]]:
        out = []
        for alid in osm_node_adj[nd]:
            if alid == skip_lid:
                continue
            al = osm_links[alid]
            if al[5] not in DIV_MAJ or al[7] not in ("forward", "backward") or al[9] == 0 or al[12] == 1 or al[13] == 1:
                continue
            if not al[3]:
                continue
            b = al[16] if al[7] == "forward" else (al[16] + 180.0) % 360.0
            out.append((al[3], b))
        return out

    def _node_has_side_road(nd: int, skip_lid: int, div_name: str) -> bool:
        for alid in osm_node_adj[nd]:
            if alid == skip_lid:
                continue
            al = osm_links[alid]
            if al[9] == 0 or al[7] == "closed":
                continue
            if not _names_compat(al[3], div_name) or al[5] not in DIV_MAJ:
                return True
        return False

    def _ref_has_cross_median_conn(pt_u, pt_v, main_brg: float, rname: str) -> tuple[bool, bool]:
        """Returns (ref_has_both_divided_carriageways, ref_has_cross_median_car_path via 1..4 hops <=85m)."""
        opp_brg = (main_brg + 180.0) % 360.0
        nds_a: set[int] = set()
        nds_b: set[int] = set()
        for pt, tgt_brg, tgt_set in ((pt_u, main_brg, nds_a), (pt_v, opp_brg, nds_b)):
            gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rlid in ref_ow_grid.get((gx + dx, gy + dy), ()):
                        rl = ref_links[rlid]
                        if rl[11] != 0 or rl[12] != 0 or rl[8] == 0:
                            continue
                        if not _names_compat(rname, rl[3]):
                            continue
                        lb = rl[15] if rl[6] == "forward" else (rl[15] + 180.0) % 360.0
                        if _ang_diff(lb, tgt_brg) <= 25.0 and _poly_dist_m(pt, rl[16]) <= 26.0:
                            for end_nd in (rl[1], rl[2]):
                                if _hav_m(pt, ref_nd_xy[end_nd]) <= 50.0:
                                    tgt_set.add(end_nd)
        if not nds_a or not nds_b:
            return False, True
        if nds_a & nds_b:
            return True, True
        # Undirected BFS up to 4 hops (<=85m) in Reference between nds_a and nds_b
        q = deque([(s, 0, 0) for s in nds_a])
        vis = {s: 0 for s in nds_a}
        while q:
            cur_n, hops, dist_m = q.popleft()
            if hops >= 4:
                continue
            for nxt, _, lm in ref_car_adj.get(cur_n, ()):
                nd_m = dist_m + lm
                if nd_m > 85:
                    continue
                if nxt in nds_b:
                    return True, True
                if nxt not in vis or nd_m < vis[nxt]:
                    vis[nxt] = nd_m
                    q.append((nxt, hops + 1, nd_m))
        return True, False

    median_stubs: list[tuple[int, str, str, int]] = []
    median_trs: list[tuple[str, str, int, int, int, str, str, str]] = []
    for lid, o in osm_links.items():
        if o[7] == "closed" or o[9] == 0 or o[12] == 1 or o[13] == 1:
            continue
        if o[8] > 24 or o[5] not in STUB_CLS or o[6] in STUB_BAD_FORM:
            continue
        u, v = o[1], o[2]
        if u == v or u in osm_signal_nds or v in osm_signal_nds:
            continue
        mu = _node_ow_maj(u, lid)
        mv = _node_ow_maj(v, lid)
        if not mu or not mv:
            continue
        # Find matching same-name opposite one-way divided arterial pair bridging u and v
        matched_div = None
        for nu, bu in mu:
            for nv, bv in mv:
                if _names_compat(nu, nv) and _ang_diff((bu + 180.0) % 360.0, bv) <= 25.0:
                    a_cross = min(_ang_diff(o[16], bu), _ang_diff(o[16], bv))
                    if 40.0 <= a_cross <= 140.0:
                        matched_div = (nu, bu)
                        break
            if matched_div:
                break
        if not matched_div:
            continue
        div_name, main_brg = matched_div
        # Strictly require one-sided T-alley stub (at least one side has NO continuing side road across the arterial!)
        u_side = _node_has_side_road(u, lid, div_name)
        v_side = _node_has_side_road(v, lid, div_name)
        if u_side and v_side:
            continue
        has_both_ref, has_cross_ref = _ref_has_cross_median_conn(osm_nd_xy[u], osm_nd_xy[v], main_brg, div_name)
        if has_both_ref and (not has_cross_ref):
            # Solid physical median confirmed in Reference! Block all cross-median entry into `lid` from BOTH u and v!
            added_any = False
            for entry_nd, s_stub in ((u, +lid), (v, -lid)):
                if (s_stub > 0 and o[7] == "backward") or (s_stub < 0 and o[7] == "forward"):
                    continue
                # Find every incoming car link arriving at entry_nd (other than lid)
                for alid in osm_node_adj[entry_nd]:
                    if alid == lid:
                        continue
                    al = osm_links[alid]
                    if al[9] == 0 or al[7] == "closed":
                        continue
                    in_toks = []
                    if al[2] == entry_nd and al[7] in ("forward", "both"):
                        in_toks.append(+alid)
                    if al[1] == entry_nd and al[7] in ("backward", "both"):
                        in_toks.append(-alid)
                    for sin in in_toks:
                        # Ensure `sin` still has another open exit at `entry_nd` (never dead-end a side alley!)
                        exits = [x[0] for x in osm_out_car.get(entry_nd, ()) if abs(x[0]) != abs(sin) and abs(x[0]) != lid]
                        if not exits:
                            continue
                        ptup = (sin, s_stub)
                        if ptup not in ins_seen and not _path_has_tr([sin, s_stub], 1, 1):
                            ins_seen.add(ptup)
                            osm_tr_by_path[ptup].append((1, 1, 1, True))
                            lp_str = f"{'+' if sin > 0 else ''}{sin},{'+' if s_stub > 0 else ''}{s_stub}"
                            median_trs.append(("no_path", lp_str, 1, 1, 1, "all", osm_all_day_wid, "migrated_v33"))
                            added_any = True
            if added_any:
                median_stubs.append((lid, o[3], div_name, o[8]))

    print(f"[HardenV33] [V33-3] phantom median stubs={len(median_stubs):,}, cross-median TRs={len(median_trs):,} ({time.time()-t0:.1f}s)", flush=True)

    all_ins_trs = ins_trs + median_trs
    if not dry_run:
        ocon.execute("DELETE FROM turn_restrictions WHERE source='migrated_v33'")
        if safe_ow_fixes:
            ocon.executemany("UPDATE road_links SET oneway=? WHERE link_id=?", [(v, k) for k, v in safe_ow_fixes.items()])
            ocon.executemany(
                "DELETE FROM scooter_two_stage_turns WHERE link_id=? AND direction!=?",
                [(k, v) for k, v in safe_ow_fixes.items()],
            )
        if all_ins_trs:
            ocon.executemany(
                "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) VALUES (?,?,?,?,?,?,?,?)",
                all_ins_trs,
            )
        ocon.commit()
        ocon.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        ocon.execute("PRAGMA journal_mode=DELETE")

    ocon.close()
    lcon.close()
    res = {
        "dry_run": dry_run,
        "v33_1_boulevard_adjacent_oneways_fixed": len(safe_ow_fixes),
        "v33_1_candidates_rejected_by_topo": len(ow_cands) - len(safe_ow_fixes),
        "v33_2_missing_24x7_trs_recovered": len(ins_trs),
        "v33_2_by_category": dict(tr_by_cat),
        "v33_3_phantom_median_stubs_blocked": len(median_stubs),
        "v33_3_cross_median_trs_added": len(median_trs),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[HardenV33] Done in {res['elapsed_sec']}s: {json.dumps(res, ensure_ascii=False)}", flush=True)
    if dry_run:
        print("  [DryRun] V33-1 Narrow one-ways:", ow_samples[:12], flush=True)
        for cat, smps in tr_samples.items():
            print(f"  [DryRun] V33-2 ({cat}):", smps[:6], flush=True)
        print("  [DryRun] V33-3 Median stubs:", median_stubs[:15], flush=True)
    return res


def harden_v34_in_gpkg(gpkg_path: str, legacy_path: str, dry_run: bool = False) -> dict:
    """South-Central & Island-wide forensic-driven v34 hardening (zero overfitting, idempotent):
    1. [V34-1] Heal slow-lane / motorcycle-lane `allow_car=0` dead-end disconnects at car-drivable junctions:
       - Phase 1A (iterative): At any car dead-end node (`in_car>=1, out_car==0` or `in_car==0, out_car>=1`),
         if an adjacent non-moto-named `allow_car=0, allow_scooter=1` continuation link matches a Reference
         open `allow_car=1, allow_scooter=1` link (`<=14m`, `<=25deg`, `_names_compat`, allowing `el=0/1`
         for bridges), restore `allow_car=1, allow_bigbike=1` (e.g. 翠華路 slow_lane, 中華二路 slow_lane,
         高楠公路 bridge, 林森路一段).
       - Phase 1B (iterative): After Phase 1A, at any remaining car dead-end node where ALL missing-direction
         continuations are confirmed motorcycle-only (`car=0, sc=1`, moto-named or Reference has NO car=1
         match), demote one-way `allow_car=1, allow_scooter=1` dead-ending spurs (moto-named OR short non-arterial
         spurs) to `allow_car=0, allow_bigbike=0` ONLY if the opposite endpoint remains car-healthy (0 new dead-ends;
         e.g. 大中地下道 ramps, 中山四路機慢車道 stubs, 新營交流道機車道 stub, 烏日中山路三段機慢車).
    2. [V34-2] Purge legacy `source IN ('migrated', 'migrated_v31')` phantom 24/7 TRs on `fast_lane`,
       `lane_connector`, and timed-TR shadows (never touching `osm`, `migrated_v32`, `migrated_v33`, or U-turns):
       - (2A) On OSM `fast_lane`: delete if Reference has ZERO matching drivable 24/7 `fast_lane`/`sc=0` car TR
         (and if OSM has no parallel slow lane, ZERO 24/7 car TR of any lane), AND Reference either has a matching
         TIMED TR or a legal unrestricted same-name `fast_lane` (`rf=='fast_lane' or sc==0`) 1..2-hop turn
         (fixes 梧棲台灣大道八段x中央路 #45119, 楠梓外環西路x加昌路 #44567).
       - (2B) On OSM `lane_connector`/`normal`/`slow_lane`/`under_viaduct`/`underpass_surface`: delete if
         Reference has ZERO matching drivable 24/7 non-fast car TR (and if no parallel fast lane, ZERO 24/7
         car TR of any lane) AND Reference either has a matching TIMED TR (auto-backfilling the timed TR as
         `migrated_v34` if absent) or (`lane_connector`) a legal unrestricted same-name `sc=1` turn
         (fixes 高雄鼎金 大中二路->民族一路 #9619/#9648/#9715).
    3. [V34-3] Recover true Reference `freeway_ramp` 24/7 car TRs (`source='migrated_v34'`):
       - Reference encodes all `freeway_ramp` links with `road_class='highway'` (not `'freeway'`), which `v33c`
         skipped. Matches drivable 24/7 Reference TRs where `l0` or `l1` has `road_form=='freeway_ramp'`
         (`20<=|tdeg|<=135 deg`, no Reference timed TR) with strict ramp parity (`'ramp' in osm_form` on the
         ramp side, non-freeway surface on the surface side), exact `is_out` arrival/departure bearings,
         `|osm_tdeg - ref_tdeg|<=22 deg`, same turn sign, and open-exit guard (fixes 台南仁德交流道 & island-wide).
    """
    t0 = time.time()
    from collections import defaultdict, deque, Counter

    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(f"file:{legacy_path}?mode=ro", uri=True)
    if not dry_run:
        ocon.execute("PRAGMA journal_mode=WAL")
        ocon.execute("PRAGMA synchronous=NORMAL")

    def _dec_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob or len(blob) < 16:
            return []
        off = skip_gpkg_hdr(blob)
        if off + 9 > len(blob):
            return []
        bo = "<" if blob[off] == 1 else ">"
        if (struct.unpack_from(bo + "I", blob, off + 1)[0] & 0xFF) != 2:
            return []
        npts = struct.unpack_from(bo + "I", blob, off + 5)[0]
        if npts < 2 or off + 9 + npts * 16 > len(blob):
            return []
        return [struct.unpack_from(bo + "2d", blob, off + 9 + i * 16) for i in range(npts)]

    def _hav_m(p0, p1) -> float:
        return math.hypot((p1[0] - p0[0]) * 101700.0, (p1[1] - p0[1]) * 110750.0)

    def _brg(p, q) -> float:
        return (math.degrees(math.atan2((q[0] - p[0]) * 101700.0, (q[1] - p[1]) * 110750.0)) + 360.0) % 360.0

    def _ang_diff(a: float, b: float) -> float:
        d = abs(a - b) % 360.0
        return 360.0 - d if d > 180.0 else d

    def _signed_turn(bi: float, bo: float) -> float:
        return (bo - bi + 540.0) % 360.0 - 180.0

    def _pt_along(pts: list[tuple[float, float]], dm: float, from_end: bool = False) -> tuple[float, float]:
        arr = pts[::-1] if from_end else pts
        acc = 0.0
        for i in range(len(arr) - 1):
            d = _hav_m(arr[i], arr[i + 1])
            if acc + d >= dm and d > 1e-4:
                t = (dm - acc) / d
                return (arr[i][0] + t * (arr[i + 1][0] - arr[i][0]), arr[i][1] + t * (arr[i + 1][1] - arr[i][1]))
            acc += d
        return arr[-1]

    def _sample3(pts: list[tuple[float, float]]) -> list[tuple[float, float]]:
        tot = sum(_hav_m(pts[i], pts[i + 1]) for i in range(len(pts) - 1))
        if tot < 1e-3:
            return [pts[0], pts[0], pts[-1]]
        return [_pt_along(pts, tot * f, False) for f in (0.25, 0.50, 0.75)]

    def _end_brgs(pts: list[tuple[float, float]]) -> tuple[float, float]:
        chord = _hav_m(pts[0], pts[-1])
        d = min(20.0, max(5.0, chord * 0.45))
        return _brg(pts[0], _pt_along(pts, d, False)), _brg(_pt_along(pts, d, True), pts[-1])

    def _poly_dist_m(pt, poly) -> float:
        px, py = pt
        best = 1e9
        for i in range(len(poly) - 1):
            ax, ay = poly[i]
            bx, by = poly[i + 1]
            dx, dy = (bx - ax) * 101700.0, (by - ay) * 110750.0
            l2 = dx * dx + dy * dy
            if l2 < 1e-6:
                d = math.hypot((px - ax) * 101700.0, (py - ay) * 110750.0)
            else:
                t = max(0.0, min(1.0, ((px - ax) * 101700.0 * dx + (py - ay) * 110750.0 * dy) / l2))
                d = math.hypot((px - ax) * 101700.0 - t * dx, (py - ay) * 110750.0 - t * dy)
            if d < best:
                best = d
        return best

    def _is_perm(days: str | None, tws: str | None, ad_set: set[str]) -> bool:
        if days and days not in ("all", ""):
            return False
        wids = [w.strip() for w in str(tws or "").split(",") if w.strip()]
        return (not wids) or all(w in ad_set for w in wids)

    def _names_compat(a: str, b: str) -> bool:
        if not a or not b:
            return True
        na = norm_road_name(a)
        nb = norm_road_name(b)
        if not na or not nb:
            return True
        return na[:2] == nb[:2] or na in nb or nb in na

    print(f"[HardenV34] Loading OSM & Reference networks (dry_run={dry_run})...", flush=True)
    osm_tw_map: dict[tuple[str, str, str, str], int] = {}
    max_osm_wid = 0
    osm_ad_wids: set[str] = set()
    for wid, df, dt, tf, tt in ocon.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"):
        osm_tw_map[(df or "", dt or "", tf or "", tt or "")] = int(wid)
        if int(wid) > max_osm_wid:
            max_osm_wid = int(wid)
        if tf == "00:00" and tt in ("23:59", "24:00"):
            osm_ad_wids.add(str(wid))
    osm_all_day_wid = "26" if "26" in osm_ad_wids else (next(iter(osm_ad_wids), "26"))

    ref_tw_by_id: dict[str, tuple[str, str, str, str]] = {}
    ref_ad_wids: set[str] = set()
    for wid, df, dt, tf, tt in lcon.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"):
        ref_tw_by_id[str(wid)] = (df or "", dt or "", tf or "", tt or "")
        if tf == "00:00" and tt in ("23:59", "24:00"):
            ref_ad_wids.add(str(wid))

    new_osm_tws: list[tuple[int, str, str, str, str]] = []

    def _map_ref_tws(rtws: str | None) -> str:
        nonlocal max_osm_wid
        out = []
        for w in [x.strip() for x in str(rtws or "").split(",") if x.strip()]:
            spec = ref_tw_by_id.get(w)
            if not spec:
                continue
            owid = osm_tw_map.get(spec)
            if owid is None:
                max_osm_wid += 1
                owid = max_osm_wid
                osm_tw_map[spec] = owid
                new_osm_tws.append((owid, spec[0], spec[1], spec[2], spec[3]))
            out.append(str(owid))
        return ",".join(out)

    # Load OSM road_links
    # [0:lid, 1:fn, 2:tn, 3:name, 4:rref, 5:cls, 6:form, 7:ow, 8:len, 9:car, 10:bb, 11:sc, 12:elev, 13:tun, 14:bd, 15:ba, 16:bc, 17:pts]
    osm_links: dict[int, list] = {}
    osm_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    osm_node_adj: dict[int, list[int]] = defaultdict(list)

    for row in ocon.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[14])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[7] or "both"
        car, bb, sc = int(row[9] or 0), int(row[10] or 0), int(row[11] or 0)
        rec = [
            row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", row[6] or "",
            ow, int(row[8] or 0), car, bb, sc, int(row[12] or 0), int(row[13] or 0), bd, ba, bc, pts,
        ]
        osm_links[row[0]] = rec
        osm_node_adj[row[1]].append(row[0])
        osm_node_adj[row[2]].append(row[0])
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    osm_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    osm_grid[c].append(row[0])

    # Load Reference road_links
    # (0:lid, 1:fn, 2:tn, 3:name, 4:cls, 5:form, 6:ow, 7:len, 8:car, 9:bb, 10:sc, 11:elev, 12:tun, 13:bd, 14:ba, 15:bc, 16:pts)
    ref_links: dict[int, tuple] = {}
    ref_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    ref_in_by_nd: dict[int, list[tuple[int, float, int, int, int, str, str]]] = defaultdict(list)
    ref_out_by_nd: dict[int, list[tuple[int, float, int, int, int, str, str, int, int]]] = defaultdict(list)
    ref_nd_xy: dict[int, tuple[float, float]] = {}

    for row in lcon.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[13])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[6] or "both"
        nm = row[3] or ""
        rcls, rform = row[4] or "", row[5] or ""
        car, bb, sc = int(row[8] or 0), int(row[9] or 0), int(row[10] or 0)
        elev, tun = int(row[11] or 0), int(row[12] or 0)
        lm = int(row[7] or 0)
        rec = (row[0], row[1], row[2], nm, rcls, rform, ow, lm, car, bb, sc, elev, tun, bd, ba, bc, pts)
        ref_links[row[0]] = rec
        ref_nd_xy[row[1]] = pts[0]
        ref_nd_xy[row[2]] = pts[-1]
        if car == 1 and ow != "closed":
            if ow in ("forward", "both"):
                ref_in_by_nd[row[2]].append((+row[0], ba, elev, tun, sc, rform, nm))
                ref_out_by_nd[row[1]].append((+row[0], bd, elev, tun, sc, rform, nm, row[2], lm))
            if ow in ("backward", "both"):
                ref_in_by_nd[row[1]].append((-row[0], (bd + 180.0) % 360.0, elev, tun, sc, rform, nm))
                ref_out_by_nd[row[2]].append((-row[0], (ba + 180.0) % 360.0, elev, tun, sc, rform, nm, row[1], lm))
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    ref_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    ref_grid[c].append(row[0])

    ref_junc_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    for nd, (nx, ny) in ref_nd_xy.items():
        if ref_in_by_nd.get(nd) and ref_out_by_nd.get(nd):
            ref_junc_grid[(int(nx * 500), int(ny * 500))].append(nd)

    # Index drivable Reference TRs (separating 24/7 vs TIMED cleanly!)
    ref_perm_prohib_paths: set[tuple[int, ...]] = set()
    ref_perm_tr_grid: dict[tuple[int, int], list[tuple[float, float, float, float, int, int, int, int, str, int]]] = defaultdict(list)
    ref_timed_tr_grid: dict[tuple[int, int], list[tuple[float, float, float, float, int, int, int, int, int, int, int, str, str]]] = defaultdict(list)
    ref_ramp_perm_trs: list[tuple] = []

    for r in lcon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions"
    ):
        toks = [int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2 or (len(toks) == 2 and abs(toks[0]) == abs(toks[1])):
            continue
        l0 = ref_links.get(abs(toks[0]))
        l1 = ref_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[16][-1] if f0 else l0[16][0]
        ab = l0[14] if f0 else (l0[13] + 180.0) % 360.0
        db = l1[13] if f1 else (l1[14] + 180.0) % 360.0
        rp = _is_perm(r[6], r[7], ref_ad_wids)
        ac, abb, asc = int(r[3] or 0), int(r[4] or 0), int(r[5] or 0)
        driv_car = True
        driv_sc = True
        for tk in toks:
            lt = ref_links.get(abs(tk))
            if not lt or lt[6] == "closed" or (tk > 0 and lt[6] == "backward") or (tk < 0 and lt[6] == "forward"):
                driv_car = False
                driv_sc = False
                break
            if lt[8] == 0:
                driv_car = False
            if lt[10] == 0:
                driv_sc = False
        if not ((ac == 1 and driv_car) or (ac == 0 and asc == 1 and driv_sc)):
            continue
        if not rp:
            if ac == 1:
                ref_timed_tr_grid[(int(jx * 500), int(jy * 500))].append(
                    (jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], ac, abb, asc, r[6] or "all", r[7] or "")
                )
            continue
        if ac == 1:
            ref_perm_prohib_paths.add(tuple(toks))
            ref_perm_tr_grid[(int(jx * 500), int(jy * 500))].append(
                (jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], l0[5], l0[10])
            )
            tdeg = _signed_turn(ab, db)
            if (l0[5] == "freeway_ramp" or l1[5] == "freeway_ramp") and 20.0 <= abs(tdeg) <= 135.0:
                if l0[4] not in ("freeway", "expressway") and l1[4] not in ("freeway", "expressway"):
                    ref_ramp_perm_trs.append((r[0], toks, ac, abb, asc, l0, l1, jx, jy, ab, db, tdeg))

    print(f"[HardenV34] Loaded OSM={len(osm_links):,}, REF={len(ref_links):,}, REF_RAMP_PERM_TRs={len(ref_ramp_perm_trs):,} ({time.time()-t0:.1f}s)", flush=True)

    # ------------------------------------------------------------------
    # [V34-1] Heal car dead-end disconnects at slow_lane / motorcycle-lane transitions
    # ------------------------------------------------------------------
    MOTO_NAME_KW = ("機車", "機慢車", "自行車", "單車", "步道", "人行")
    SLOW_MOTO_KW = ("機車", "機慢車", "慢車道")
    PHASE1B_ALLOW_CLS = {"local", "lane", "alley", "collector", "minor_road"}

    def _is_moto_named(nm: str) -> bool:
        return any(k in nm for k in MOTO_NAME_KW)

    def _node_io_lists(nd: int):
        in_c, out_c, in_s0, out_s0 = [], [], [], []
        for alid in osm_node_adj[nd]:
            o = osm_links[alid]
            ow = o[7]
            if ow == "closed":
                continue
            can_in = (o[2] == nd and ow in ("forward", "both")) or (o[1] == nd and ow in ("backward", "both"))
            can_out = (o[1] == nd and ow in ("forward", "both")) or (o[2] == nd and ow in ("backward", "both"))
            if o[9] == 1:
                if can_in:
                    in_c.append(alid)
                if can_out:
                    out_c.append(alid)
            elif o[11] == 1:
                if can_in:
                    in_s0.append(alid)
                if can_out:
                    out_s0.append(alid)
        return in_c, out_c, in_s0, out_s0

    def _names_compat_1a(a: str, b: str) -> bool:
        if not a or not b:
            return False
        if ("地下道" in a) != ("地下道" in b):
            return False
        return _names_compat(a, b)

    def _ref_car_evidence(o: list) -> tuple[bool, bool]:
        """Returns (has_ref_car1_open, has_ref_car0_sc1) matching OSM link `o` along its 3 sample points."""
        pts = o[17]
        s3 = _sample3(pts)
        bo = o[16]
        is_brg = (o[6] == "bridge")
        c1_votes = 0
        c0_votes = 0
        for sp in s3:
            gx, gy = int(sp[0] * 1000), int(sp[1] * 1000)
            best_c1 = 17.0
            best_c0 = 15.0
            seen = set()
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rlid in ref_grid.get((gx + dx, gy + dy), ()):
                        if rlid in seen:
                            continue
                        seen.add(rlid)
                        rl = ref_links[rlid]
                        if rl[6] == "closed" or rl[12] != o[13]:
                            continue
                        if not is_brg:
                            if rl[11] != o[12]:
                                continue
                        else:
                            if rl[11] != o[12] and rl[5] not in ("bridge", "slow_lane", "normal"):
                                continue
                        # Direction match
                        if o[7] == "forward":
                            ok_dir = (rl[6] in ("forward", "both") and _ang_diff(bo, rl[15]) <= 25.0) or (
                                rl[6] in ("backward", "both") and _ang_diff(bo, (rl[15] + 180.0) % 360.0) <= 25.0
                            )
                        elif o[7] == "backward":
                            opp_bo = (bo + 180.0) % 360.0
                            ok_dir = (rl[6] in ("forward", "both") and _ang_diff(opp_bo, rl[15]) <= 25.0) or (
                                rl[6] in ("backward", "both") and _ang_diff(opp_bo, (rl[15] + 180.0) % 360.0) <= 25.0
                            )
                        else:
                            ok_dir = min(_ang_diff(bo, rl[15]), _ang_diff(bo, (rl[15] + 180.0) % 360.0)) <= 25.0
                        if not ok_dir:
                            continue
                        d = _poly_dist_m(sp, rl[16])
                        if rl[8] == 1 and rl[10] == 1 and _names_compat_1a(o[3], rl[3]):
                            if d < best_c1:
                                best_c1 = d
                        elif rl[8] == 0 and rl[10] == 1:
                            if d < best_c0:
                                best_c0 = d
            if best_c1 <= 16.0:
                c1_votes += 1
            if best_c0 <= 12.0:
                c0_votes += 1
        return (c1_votes >= 2), (c0_votes >= 2)

    v34_1a_restored: dict[int, tuple] = {}
    for _pass in range(6):
        added = []
        for nd in list(osm_node_adj.keys()):
            in_c, out_c, in_s0, out_s0 = _node_io_lists(nd)
            cands = []
            if len(in_c) >= 1 and len(out_c) == 0 and len(out_s0) >= 1:
                cands = out_s0
            elif len(out_c) >= 1 and len(in_c) == 0 and len(in_s0) >= 1:
                cands = in_s0
            else:
                continue
            for clid in cands:
                if clid in v34_1a_restored:
                    continue
                co = osm_links[clid]
                if co[5] in ("freeway", "expressway") or co[13] == 1:
                    continue
                if _is_moto_named(co[3]):
                    continue
                # Must be slow_lane / bridge / normal road with non-empty road name matching Reference car=1,sc=1
                if not co[3] or co[6] not in ("slow_lane", "normal", "bridge", "under_viaduct", "frontage_road"):
                    continue
                has_c1, has_c0 = _ref_car_evidence(co)
                if has_c1 and not has_c0:
                    added.append(clid)
        # Also heal same-name `slow_lane` car-sandwiches bridged between two car=1 links of the same road
        for lid, co in osm_links.items():
            if lid in v34_1a_restored or co[9] != 0 or co[11] != 1 or co[7] == "closed" or co[13] == 1:
                continue
            if co[6] != "slow_lane" or not co[3] or _is_moto_named(co[3]):
                continue
            u, v = (co[1], co[2]) if co[7] != "backward" else (co[2], co[1])
            u_in_c, _, _, _ = _node_io_lists(u)
            _, v_out_c, _, _ = _node_io_lists(v)
            if any(_names_compat_1a(co[3], osm_links[x][3]) for x in u_in_c) and any(_names_compat_1a(co[3], osm_links[x][3]) for x in v_out_c):
                has_c1, has_c0 = _ref_car_evidence(co)
                if has_c1 and not has_c0:
                    added.append(lid)
        if not added:
            break
        for clid in set(added):
            co = osm_links[clid]
            co[9] = 1
            co[10] = 1
            v34_1a_restored[clid] = (clid, co[3], f"{co[5]}/{co[6]}", co[8])

    # Phase 1B: Demote one-way car=1 spurs dead-ending exclusively into confirmed motorcycle-only lanes
    v34_1b_demoted: dict[int, tuple] = {}
    for _pass in range(6):
        demoted = []
        for nd in list(osm_node_adj.keys()):
            in_c, out_c, in_s0, out_s0 = _node_io_lists(nd)
            if len(in_c) >= 1 and len(out_c) == 0 and len(out_s0) >= 1:
                spurs = in_c
                moto_side = out_s0
                is_into = True
            elif len(out_c) >= 1 and len(in_c) == 0 and len(in_s0) >= 1:
                spurs = out_c
                moto_side = in_s0
                is_into = False
            else:
                continue
            # Require at least one moto-side continuation is confirmed motorcycle-only
            moto_confirmed = False
            for mlid in moto_side:
                mo = osm_links[mlid]
                if _is_moto_named(mo[3]) or "地下道" in mo[3] or mo[6] in ("slow_lane", "tunnel", "under_viaduct"):
                    has_c1, has_c0 = _ref_car_evidence(mo)
                    if _is_moto_named(mo[3]) or has_c0 or (not has_c1):
                        moto_confirmed = True
                        break
            if not moto_confirmed:
                continue
            for slid in spurs:
                if slid in v34_1b_demoted or slid in v34_1a_restored:
                    continue
                so = osm_links[slid]
                # Only demote ONE-WAY scooter-open non-arterial spurs!
                if so[7] not in ("forward", "backward") or so[11] != 1:
                    continue
                if so[5] not in PHASE1B_ALLOW_CLS:
                    continue
                is_slow_moto = any(k in so[3] for k in SLOW_MOTO_KW)
                if not is_slow_moto:
                    if so[5] in ("collector", "minor_road") and so[8] > 40:
                        continue
                    if so[5] in ("local", "lane", "alley") and so[8] > 250:
                        continue
                # Check opposite endpoint `other_nd` remains car-healthy (0 new car dead-ends!)
                other_nd = so[1] if (so[2] == nd) else so[2]
                o_in_c, o_out_c, _, _ = _node_io_lists(other_nd)
                # Removing `slid` removes 1 outgoing car link at other_nd (if is_into) or 1 incoming car link (if not is_into)
                rem_in = len(o_in_c) - (0 if is_into else 1)
                rem_out = len(o_out_c) - (1 if is_into else 0)
                # Safe if other_nd STILL has >=1 in and >=1 out, OR other_nd becomes completely car-free (0,0) (end of moto ramp),
                # OR other_nd is already a pure moto transition (so iterative pass cleans the 2-link ramp cleanly if short!)
                if (rem_in >= 1 and rem_out >= 1) or (rem_in == 0 and rem_out == 0):
                    demoted.append(slid)
        if not demoted:
            break
        for slid in set(demoted):
            so = osm_links[slid]
            so[9] = 0
            so[10] = 0
            v34_1b_demoted[slid] = (slid, so[3], f"{so[5]}/{so[6]}", so[8])

    print(
        f"[HardenV34] [V34-1] dead-end car disconnects: restored_1A={len(v34_1a_restored)}, demoted_1B={len(v34_1b_demoted)} ({time.time()-t0:.1f}s)",
        flush=True,
    )

    # ------------------------------------------------------------------
    # [V34-2] Purge legacy `migrated` / `migrated_v31` phantom 24/7 TRs on fast_lane, lane_connector & timed shadows
    # ------------------------------------------------------------------
    def _osm_has_parallel_lane(pt, brg, elev, tun, skip_lid: int, want_forms: tuple[str, ...], need_sc: int | None = None) -> bool:
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((gx + dx, gy + dy), ()):
                    if olid == skip_lid:
                        continue
                    ol = osm_links[olid]
                    if ol[12] != elev or ol[13] != tun or ol[7] == "closed" or ol[9] == 0:
                        continue
                    if need_sc is not None and ol[11] != need_sc:
                        continue
                    if ol[6] not in want_forms:
                        continue
                    if _poly_dist_m(pt, ol[17]) <= 32.0:
                        if (ol[7] in ("forward", "both") and _ang_diff(brg, ol[15]) <= 26.0) or (
                            ol[7] in ("backward", "both") and _ang_diff(brg, (ol[14] + 180.0) % 360.0) <= 26.0
                        ):
                            return True
        return False

    def _ref_has_perm_tr(jx, jy, ab, db, e0, t0, e1, t1, want_fast: bool | None) -> bool:
        gx, gy = int(jx * 500), int(jy * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rx, ry, rab, rdb, re0, rt0, re1, rt1, rform, rsc in ref_perm_tr_grid.get((gx + dx, gy + dy), ()):
                    if re0 == e0 and rt0 == t0 and re1 == e1 and rt1 == t1:
                        is_f = (rform == "fast_lane" or rsc == 0)
                        if want_fast is not None and is_f != want_fast:
                            continue
                        if _hav_m((jx, jy), (rx, ry)) <= 45.0 and _ang_diff(ab, rab) <= 32.0 and _ang_diff(db, rdb) <= 32.0:
                            return True
        return False

    def _find_ref_timed_tr(jx, jy, ab, db, e0, t0, e1, t1):
        gx, gy = int(jx * 500), int(jy * 500)
        best = None
        best_d = 46.0
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rec in ref_timed_tr_grid.get((gx + dx, gy + dy), ()):
                    rx, ry, rab, rdb, re0, rt0, re1, rt1, ac, abb, asc, rdays, rtws = rec
                    if re0 == e0 and rt0 == t0 and re1 == e1 and rt1 == t1:
                        d = _hav_m((jx, jy), (rx, ry))
                        if d < best_d and _ang_diff(ab, rab) <= 32.0 and _ang_diff(db, rdb) <= 32.0:
                            best_d = d
                            best = rec
        return best

    def _ref_has_legal_turn(jx, jy, ab, db, e0, t0, e1, t1, nm0: str, nm1: str, want_fast: bool) -> bool:
        """Checks if Reference has a legal 1..2-hop (<=42m) unrestricted car turn `(ab->db)` on matching lane type & road names."""
        gx, gy = int(jx * 500), int(jy * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for nd in ref_junc_grid.get((gx + dx, gy + dy), ()):
                    nx, ny = ref_nd_xy[nd]
                    if _hav_m((jx, jy), (nx, ny)) > 38.0:
                        continue
                    for sl_in, b_in, e_in, t_in, sc_in, rf_in, rnm0 in ref_in_by_nd[nd]:
                        if e_in != e0 or t_in != t0:
                            continue
                        is_f = (rf_in == "fast_lane" or sc_in == 0)
                        if is_f != want_fast:
                            continue
                        if _ang_diff(ab, b_in) > 28.0 or not _names_compat(nm0, rnm0):
                            continue
                        # 1-hop direct
                        for sl_out, b_out, e_out, t_out, _, rf_out, rnm1, nxt_nd, lm1 in ref_out_by_nd[nd]:
                            if abs(sl_in) == abs(sl_out):
                                continue
                            if e_out == e1 and t_out == t1 and _ang_diff(db, b_out) <= 28.0 and _names_compat(nm1, rnm1):
                                if (sl_in, sl_out) not in ref_perm_prohib_paths:
                                    return True
                            # 2-hop via short junction_connector (<=42m)
                            if lm1 <= 42 and rf_out == "junction_connector" and (sl_in, sl_out) not in ref_perm_prohib_paths:
                                for sl_out2, b_out2, e_out2, t_out2, _, _, rnm2, _, _ in ref_out_by_nd.get(nxt_nd, ()):
                                    if abs(sl_out2) == abs(sl_out) or abs(sl_out2) == abs(sl_in):
                                        continue
                                    if e_out2 == e1 and t_out2 == t1 and _ang_diff(db, b_out2) <= 28.0 and _names_compat(nm1, rnm2):
                                        if (sl_in, sl_out, sl_out2) not in ref_perm_prohib_paths and (sl_out, sl_out2) not in ref_perm_prohib_paths:
                                            return True
        return False

    all_osm_trs = ocon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source "
        "FROM turn_restrictions WHERE source != 'migrated_v34'"
    ).fetchall()

    existing_timed_paths: set[tuple[int, ...]] = set()
    for r in all_osm_trs:
        if not _is_perm(r[6], r[7], osm_ad_wids):
            toks = tuple(int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit())
            if len(toks) >= 2:
                existing_timed_paths.add(toks)

    del_v34_fast: list[int] = []
    del_v34_timed_shadow: list[int] = []
    del_v34_lane_conn: list[int] = []
    del_v34_rids: set[int] = set()
    del_v34_samples: list[tuple] = []
    ins_v34_timed_backfill: list[tuple[str, str, int, int, int, str, str, str]] = []
    backfill_seen: set[tuple[int, ...]] = set()

    for r in all_osm_trs:
        rid, rtype, lp, ac, abb, asc, days, tws, src = r
        if src not in ("migrated", "migrated_v31"):
            continue
        if int(ac or 0) != 1 or not _is_perm(days, tws, osm_ad_wids):
            continue
        toks = [int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2:
            continue
        l0 = osm_links.get(abs(toks[0]))
        l1 = osm_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[17][-1] if f0 else l0[17][0]
        ab = l0[15] if f0 else (l0[14] + 180.0) % 360.0
        db = l1[14] if f1 else (l1[15] + 180.0) % 360.0
        tdeg = _signed_turn(ab, db)
        if abs(tdeg) >= 145.0:
            continue

        if l0[6] == "fast_lane":
            p_in = _pt_along(l0[17], min(20.0, l0[8] * 0.45), from_end=f0)
            has_par_slow = _osm_has_parallel_lane(p_in, ab, l0[12], l0[13], l0[0], ("slow_lane", "frontage_road", "normal"), need_sc=1)
            # If parallel slow lane exists, require ZERO Reference 24/7 fast_lane TR; else require ZERO Reference 24/7 TR of any lane
            want_f = True if has_par_slow else None
            if _ref_has_perm_tr(jx, jy, ab, db, l0[12], l0[13], l1[12], l1[13], want_fast=want_f):
                continue
            ref_t = _find_ref_timed_tr(jx, jy, ab, db, l0[12], l0[13], l1[12], l1[13])
            if ref_t or _ref_has_legal_turn(jx, jy, ab, db, l0[12], l0[13], l1[12], l1[13], l0[3], l1[3], want_fast=True):
                del_v34_fast.append(rid)
                del_v34_rids.add(rid)
                if len(del_v34_samples) < 20:
                    del_v34_samples.append(("FAST_LANE_PURGE", rid, src, l0[3], l0[6], l1[3], round(tdeg, 1), bool(ref_t)))
                if ref_t and tuple(toks) not in existing_timed_paths and tuple(toks) not in backfill_seen:
                    backfill_seen.add(tuple(toks))
                    o_days = fix_migrated_weekday_shift(ref_t[11])
                    o_tws = _map_ref_tws(ref_t[12])
                    if o_tws:
                        ins_v34_timed_backfill.append(("no_path", lp, ref_t[8], 1 if ref_t[8] else ref_t[9], ref_t[10], o_days, o_tws, "migrated_v34"))
        elif l0[6] in ("lane_connector", "normal", "slow_lane", "under_viaduct", "underpass_surface"):
            want_f = False if l0[6] == "slow_lane" else None
            if _ref_has_perm_tr(jx, jy, ab, db, l0[12], l0[13], l1[12], l1[13], want_fast=want_f):
                continue
            ref_t = _find_ref_timed_tr(jx, jy, ab, db, l0[12], l0[13], l1[12], l1[13])
            if ref_t:
                del_v34_timed_shadow.append(rid)
                del_v34_rids.add(rid)
                if len(del_v34_samples) < 20:
                    del_v34_samples.append(("TIMED_SHADOW_PURGE", rid, src, l0[3], l0[6], l1[3], round(tdeg, 1), ref_t[12]))
                if tuple(toks) not in existing_timed_paths and tuple(toks) not in backfill_seen:
                    backfill_seen.add(tuple(toks))
                    o_days = fix_migrated_weekday_shift(ref_t[11])
                    o_tws = _map_ref_tws(ref_t[12])
                    if o_tws:
                        ins_v34_timed_backfill.append(("no_path", lp, ref_t[8], 1 if ref_t[8] else ref_t[9], ref_t[10], o_days, o_tws, "migrated_v34"))
            elif l0[3] and l1[3] and _ref_has_legal_turn(jx, jy, ab, db, l0[12], l0[13], l1[12], l1[13], l0[3], l1[3], want_fast=False):
                del_v34_lane_conn.append(rid)
                del_v34_rids.add(rid)
                if len(del_v34_samples) < 20:
                    del_v34_samples.append(("NONFAST_PHANTOM_PURGE", rid, src, l0[3], l0[6], l1[3], round(tdeg, 1)))

    print(
        f"[HardenV34] [V34-2] purged legacy 24/7 TRs: fast_lane={len(del_v34_fast)}, timed_shadow={len(del_v34_timed_shadow)}, lane_conn={len(del_v34_lane_conn)}, timed_backfill={len(ins_v34_timed_backfill)} ({time.time()-t0:.1f}s)",
        flush=True,
    )

    # ------------------------------------------------------------------
    # [V34-3] Recover true Reference `freeway_ramp` 24/7 car TRs (`source='migrated_v34'`)
    # ------------------------------------------------------------------
    osm_out_car: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    for lid, o in osm_links.items():
        if o[7] == "closed" or o[9] == 0:
            continue
        if o[7] in ("forward", "both"):
            osm_out_car[o[1]].append((+lid, o[2], o[8]))
        if o[7] in ("backward", "both"):
            osm_out_car[o[2]].append((-lid, o[1], o[8]))

    osm_tr_by_path: dict[tuple[int, ...], list[tuple[int, int, int, bool]]] = defaultdict(list)
    for r in all_osm_trs:
        if r[0] in del_v34_rids:
            continue
        toks = tuple(int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit())
        if len(toks) >= 2:
            osm_tr_by_path[toks].append((int(r[3] or 0), int(r[4] or 0), int(r[5] or 0), _is_perm(r[6], r[7], osm_ad_wids)))

    def _path_has_perm_car_tr(path: list[int]) -> bool:
        n = len(path)
        for i in range(n):
            for j in range(i + 2, n + 1):
                for ac, _, _, is_p in osm_tr_by_path.get(tuple(path[i:j]), ()):
                    if is_p and ac == 1:
                        return True
        return False

    def _match_osm_ramp_side(pt, brg, elev, tun, rname: str, want_ramp: bool, is_out: bool):
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        seen = set()
        res = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((gx + dx, gy + dy), ()):
                    if olid in seen:
                        continue
                    seen.add(olid)
                    ol = osm_links[olid]
                    if ol[13] != tun or ol[7] == "closed" or ol[9] == 0:
                        continue
                    if (not want_ramp) and ol[12] != elev:
                        continue
                    if want_ramp:
                        if "ramp" not in ol[6]:
                            continue
                    else:
                        if ol[5] in ("freeway", "expressway") or "freeway" in ol[6] or "ramp" in ol[6]:
                            continue
                    d = _poly_dist_m(pt, ol[17])
                    if d > (12.0 if want_ramp else 14.0):
                        continue
                    if (not want_ramp) and (not _names_compat(ol[3], rname)):
                        continue
                    max_ang = 22.0 if want_ramp else 24.0
                    fwd_brg = ol[14] if is_out else ol[15]
                    bwd_brg = ((ol[15] + 180.0) % 360.0) if is_out else ((ol[14] + 180.0) % 360.0)
                    if ol[7] in ("forward", "both") and _ang_diff(brg, fwd_brg) <= max_ang:
                        res.append((d, +olid, ol))
                    if ol[7] in ("backward", "both") and _ang_diff(brg, bwd_brg) <= max_ang:
                        res.append((d, -olid, ol))
        res.sort(key=lambda x: x[0])
        return res[:3]

    ins_v34_ramp_trs: list[tuple[str, str, int, int, int, str, str, str]] = []
    ramp_seen: set[tuple[int, ...]] = set()
    ramp_samples: list[tuple] = []

    for rrid, toks, ac, abb, asc, l0, l1, jx, jy, ab, db, tdeg in ref_ramp_perm_trs:
        if _find_ref_timed_tr(jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12]):
            continue
        p_in = _pt_along(l0[16], min(20.0, l0[7] * 0.45), from_end=(toks[0] > 0))
        p_out = _pt_along(l1[16], min(20.0, l1[7] * 0.45), from_end=(toks[-1] < 0))
        c_in = _match_osm_ramp_side(p_in, ab, l0[11], l0[12], l0[3], want_ramp=(l0[5] == "freeway_ramp"), is_out=False)
        c_out = _match_osm_ramp_side(p_out, db, l1[11], l1[12], l1[3], want_ramp=(l1[5] == "freeway_ramp"), is_out=True)
        if not c_in or not c_out:
            continue
        c_in = [x for x in c_in if x[0] <= c_in[0][0] + 5.0]
        c_out = [x for x in c_out if x[0] <= c_out[0][0] + 5.0]
        out_map = {x[1]: x[2] for x in c_out}

        for _, sin, lin in c_in:
            osm_ab = lin[15] if sin > 0 else (lin[14] + 180.0) % 360.0
            start_nd = lin[2] if sin > 0 else lin[1]
            found_path = None
            q = deque([(start_nd, [sin], 0.0)])
            vis = {start_nd}
            while q:
                u, path, dm = q.popleft()
                if len(path) >= 4:
                    continue
                for sout, nxt, seg_m in osm_out_car.get(u, ()):
                    if abs(sout) == abs(path[-1]):
                        continue
                    if sout in out_map:
                        lout = out_map[sout]
                        osm_db = lout[14] if sout > 0 else (lout[15] + 180.0) % 360.0
                        osm_tdeg = _signed_turn(osm_ab, osm_db)
                        if abs(osm_tdeg - tdeg) <= 22.0 and (osm_tdeg * tdeg > 0):
                            found_path = path + [sout]
                            break
                    if len(path) < 3 and dm + seg_m <= 55.0 and nxt not in vis:
                        lseg = osm_links[abs(sout)]
                        ep_pt = lseg[17][-1] if sout > 0 else lseg[17][0]
                        if _hav_m((jx, jy), ep_pt) <= 52.0:
                            vis.add(nxt)
                            q.append((nxt, path + [sout], dm + seg_m))
                if found_path:
                    break
            if not found_path:
                continue
            ptup = tuple(found_path)
            if ptup in ramp_seen or _path_has_perm_car_tr(found_path):
                continue
            # Mandatory open-exit safety guard for 2-link TRs!
            if len(found_path) == 2:
                exits = [x[0] for x in osm_out_car.get(start_nd, ()) if abs(x[0]) != abs(sin) and x[0] != found_path[1]]
                if not any((not _path_has_perm_car_tr([sin, ex])) and (sin, ex) not in ramp_seen for ex in exits):
                    continue
            eff_bb = 1 if ac else abb
            lp_str = ",".join(f"+{x}" if x > 0 else str(x) for x in found_path)
            ramp_seen.add(ptup)
            osm_tr_by_path[ptup].append((ac, eff_bb, asc, True))
            ins_v34_ramp_trs.append(("no_path", lp_str, ac, eff_bb, asc, "all", osm_all_day_wid, "migrated_v34"))
            if len(ramp_samples) < 20:
                lout_f = out_map[found_path[-1]]
                ramp_samples.append((f"{lin[3]}({lin[6]})", f"{lout_f[3]}({lout_f[6]})", round(tdeg, 1), f"cbs={ac}{eff_bb}{asc}", lp_str))

    print(f"[HardenV34] [V34-3] freeway_ramp 24/7 TRs recovered={len(ins_v34_ramp_trs):,} ({time.time()-t0:.1f}s)", flush=True)

    all_ins_v34 = ins_v34_timed_backfill + ins_v34_ramp_trs
    if not dry_run:
        ocon.execute("DELETE FROM turn_restrictions WHERE source='migrated_v34'")
        if new_osm_tws:
            ocon.executemany(
                "INSERT INTO time_windows (window_id, date_from, date_to, time_from, time_to) VALUES (?,?,?,?,?)",
                new_osm_tws,
            )
        if v34_1a_restored:
            ocon.executemany("UPDATE road_links SET allow_car=1, allow_bigbike=1 WHERE link_id=?", [(k,) for k in v34_1a_restored])
        if v34_1b_demoted:
            ocon.executemany("UPDATE road_links SET allow_car=0, allow_bigbike=0 WHERE link_id=?", [(k,) for k in v34_1b_demoted])
        if del_v34_rids:
            ocon.executemany("DELETE FROM turn_restrictions WHERE restriction_id=?", [(r,) for r in del_v34_rids])
        if all_ins_v34:
            ocon.executemany(
                "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) VALUES (?,?,?,?,?,?,?,?)",
                all_ins_v34,
            )
        ocon.commit()
        ocon.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        ocon.execute("PRAGMA journal_mode=DELETE")

    ocon.close()
    lcon.close()
    res = {
        "dry_run": dry_run,
        "v34_1a_car_deadend_links_restored": len(v34_1a_restored),
        "v34_1b_moto_spur_links_demoted": len(v34_1b_demoted),
        "v34_2_fast_lane_trs_purged": len(del_v34_fast),
        "v34_2_timed_shadow_trs_purged": len(del_v34_timed_shadow),
        "v34_2_lane_conn_trs_purged": len(del_v34_lane_conn),
        "v34_2_timed_trs_backfilled": len(ins_v34_timed_backfill),
        "v34_3_freeway_ramp_trs_recovered": len(ins_v34_ramp_trs),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[HardenV34] Done in {res['elapsed_sec']}s: {json.dumps(res, ensure_ascii=False)}", flush=True)
    if dry_run:
        print("  [DryRun] V34-1A Restored:", list(v34_1a_restored.values())[:20], flush=True)
        print("  [DryRun] V34-1B Demoted:", list(v34_1b_demoted.values())[:20], flush=True)
        print("  [DryRun] V34-2 Purged TRs:", del_v34_samples[:20], flush=True)
        print("  [DryRun] V34-3 Ramp TRs:", ramp_samples[:20], flush=True)
    return res


def harden_v35_in_gpkg(gpkg_path: str, legacy_path: str, dry_run: bool = False) -> dict:
    """All-17-Counties & Island-wide forensic-driven v35 hardening (zero overfitting, idempotent):
    1. [V35-1] Timed TR BigBike 4-wheel-car-only parity & exact timed TR recovery:
       - (1A) In Reference, 443 timed TRs explicitly use cbs=(1,0,0) (morning-market / narrow-alley 4-wheel-car-only
         bans where motorcycles incl. BigBike may pass, e.g. 羅東中正街, 彰化永安街, 桃園大仁路40巷, 台中五權路).
         Restores `applies_bigbike=0` on OSM timed TRs (`ac=1, abb=1, asc=0`) whenever ALL matching Reference
         drivable timed TRs at `(jx, jy, ab, db)` have `cbs=(1,0,0)`.
       - (1B) Recovers remaining missing Reference drivable timed TRs (including Scooter-only `cbs=001` and
         preserving `abb=0` on `cbs=100`!) using exact `is_out` arrival/departure bearings & turn-angle checks.
    2. [V35-2] Recover true Reference `interchange_ramp`, `system_interchange_ramp`, and `ramp->ramp` 24/7 car TRs:
       - Extends v34's `freeway_ramp` pass to ALL Reference ramp forms (`freeway_ramp`, `interchange_ramp`,
         `system_interchange_ramp`; e.g. 基隆台62孝東交流道, 新竹台68/茄苳交流道, 台61/台74/台76/台88/台66)
         with strict ramp parity, exact `is_out` bearings (`<=22 deg`), `|osm_tdeg - ref_tdeg|<=22 deg`,
         same turn sign, `|tdeg|>=35 deg` guard on `ramp->ramp`, and mandatory open-exit safety guard.
    3. [V35-3] Missing one-ways on `collector` / `under_viaduct` / `frontage_road` corridors (e.g. 基隆光一路, 獅球路):
       - Strict 3-point Reference one-way consensus (zero matching Reference `both` hits, non-empty compatible road
         name for `collector`), refined opposite-one-way veto (`<=10m` unnamed or same-name twin only when OSM
         does not already model split carriageways), plus strict 0-new-dead-end iterative topology rollback.
    4. [V35-4] Remaining car dead-end cleanup:
       - (4A) Unnamed/short moto-only ramp stubs (extending `collector` unnamed stub cap from 40m to 65m &
         accepting unnamed `car=0, sc=1` confirmed moto lanes -> heals 彰化407704, 嘉義垂楊大橋905791).
       - (4B) Impossible one-way cul-de-sacs whose origin or destination has ZERO car & ZERO scooter connecting
         links (e.g. 屏東麟洛民族路埔圳巷 starting at a bikeway `cbs=000`) -> reopen to `oneway='both'` when
         Reference has no confirming one-way there.
    """
    t0 = time.time()
    from collections import defaultdict, deque, Counter

    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(f"file:{legacy_path}?mode=ro", uri=True)
    if not dry_run:
        ocon.execute("PRAGMA journal_mode=WAL")
        ocon.execute("PRAGMA synchronous=NORMAL")

    def _dec_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob or len(blob) < 16:
            return []
        off = skip_gpkg_hdr(blob)
        if off + 9 > len(blob):
            return []
        bo = "<" if blob[off] == 1 else ">"
        if (struct.unpack_from(bo + "I", blob, off + 1)[0] & 0xFF) != 2:
            return []
        npts = struct.unpack_from(bo + "I", blob, off + 5)[0]
        if npts < 2 or off + 9 + npts * 16 > len(blob):
            return []
        return [struct.unpack_from(bo + "2d", blob, off + 9 + i * 16) for i in range(npts)]

    def _hav_m(p0, p1) -> float:
        return math.hypot((p1[0] - p0[0]) * 101700.0, (p1[1] - p0[1]) * 110750.0)

    def _brg(p, q) -> float:
        return (math.degrees(math.atan2((q[0] - p[0]) * 101700.0, (q[1] - p[1]) * 110750.0)) + 360.0) % 360.0

    def _ang_diff(a: float, b: float) -> float:
        d = abs(a - b) % 360.0
        return 360.0 - d if d > 180.0 else d

    def _signed_turn(bi: float, bo: float) -> float:
        return (bo - bi + 540.0) % 360.0 - 180.0

    def _pt_along(pts: list[tuple[float, float]], dm: float, from_end: bool = False) -> tuple[float, float]:
        arr = pts[::-1] if from_end else pts
        acc = 0.0
        for i in range(len(arr) - 1):
            d = _hav_m(arr[i], arr[i + 1])
            if acc + d >= dm and d > 1e-4:
                t = (dm - acc) / d
                return (arr[i][0] + t * (arr[i + 1][0] - arr[i][0]), arr[i][1] + t * (arr[i + 1][1] - arr[i][1]))
            acc += d
        return arr[-1]

    def _sample3(pts: list[tuple[float, float]]) -> list[tuple[float, float]]:
        tot = sum(_hav_m(pts[i], pts[i + 1]) for i in range(len(pts) - 1))
        if tot < 1e-3:
            return [pts[0], pts[0], pts[-1]]
        return [_pt_along(pts, tot * f, False) for f in (0.25, 0.50, 0.75)]

    def _end_brgs(pts: list[tuple[float, float]]) -> tuple[float, float]:
        chord = _hav_m(pts[0], pts[-1])
        d = min(20.0, max(5.0, chord * 0.45))
        return _brg(pts[0], _pt_along(pts, d, False)), _brg(_pt_along(pts, d, True), pts[-1])

    def _poly_dist_m(pt, poly) -> float:
        px, py = pt
        best = 1e9
        for i in range(len(poly) - 1):
            ax, ay = poly[i]
            bx, by = poly[i + 1]
            dx, dy = (bx - ax) * 101700.0, (by - ay) * 110750.0
            l2 = dx * dx + dy * dy
            if l2 < 1e-6:
                d = math.hypot((px - ax) * 101700.0, (py - ay) * 110750.0)
            else:
                t = max(0.0, min(1.0, ((px - ax) * 101700.0 * dx + (py - ay) * 110750.0 * dy) / l2))
                d = math.hypot((px - ax) * 101700.0 - t * dx, (py - ay) * 110750.0 - t * dy)
            if d < best:
                best = d
        return best

    def _is_perm(days: str | None, tws: str | None, ad_set: set[str]) -> bool:
        if days and days not in ("all", ""):
            return False
        wids = [w.strip() for w in str(tws or "").split(",") if w.strip()]
        return (not wids) or all(w in ad_set for w in wids)

    def _names_compat(a: str, b: str) -> bool:
        if not a or not b:
            return True
        na = norm_road_name(a)
        nb = norm_road_name(b)
        if not na or not nb:
            return True
        return na[:2] == nb[:2] or na in nb or nb in na

    print(f"[HardenV35] Loading OSM & Reference networks (dry_run={dry_run})...", flush=True)
    osm_tw_map: dict[tuple[str, str, str, str], int] = {}
    max_osm_wid = 0
    osm_ad_wids: set[str] = set()
    for wid, df, dt, tf, tt in ocon.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"):
        osm_tw_map[(df or "", dt or "", tf or "", tt or "")] = int(wid)
        if int(wid) > max_osm_wid:
            max_osm_wid = int(wid)
        if tf == "00:00" and tt in ("23:59", "24:00"):
            osm_ad_wids.add(str(wid))
    osm_all_day_wid = "26" if "26" in osm_ad_wids else (next(iter(osm_ad_wids), "26"))

    ref_tw_by_id: dict[str, tuple[str, str, str, str]] = {}
    ref_ad_wids: set[str] = set()
    for wid, df, dt, tf, tt in lcon.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"):
        ref_tw_by_id[str(wid)] = (df or "", dt or "", tf or "", tt or "")
        if tf == "00:00" and tt in ("23:59", "24:00"):
            ref_ad_wids.add(str(wid))

    new_osm_tws: list[tuple[int, str, str, str, str]] = []

    def _map_ref_tws(rtws: str | None) -> str:
        nonlocal max_osm_wid
        out = []
        for w in [x.strip() for x in str(rtws or "").split(",") if x.strip()]:
            spec = ref_tw_by_id.get(w)
            if not spec:
                continue
            owid = osm_tw_map.get(spec)
            if owid is None:
                max_osm_wid += 1
                owid = max_osm_wid
                osm_tw_map[spec] = owid
                new_osm_tws.append((owid, spec[0], spec[1], spec[2], spec[3]))
            out.append(str(owid))
        return ",".join(out)

    # Load OSM road_links
    # [0:lid, 1:fn, 2:tn, 3:name, 4:rref, 5:cls, 6:form, 7:ow, 8:len, 9:car, 10:bb, 11:sc, 12:elev, 13:tun, 14:bd, 15:ba, 16:bc, 17:pts]
    osm_links: dict[int, list] = {}
    osm_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    osm_ow_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    osm_node_adj: dict[int, list[int]] = defaultdict(list)

    for row in ocon.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[14])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[7] or "both"
        car, bb, sc = int(row[9] or 0), int(row[10] or 0), int(row[11] or 0)
        rec = [
            row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", row[6] or "",
            ow, int(row[8] or 0), car, bb, sc, int(row[12] or 0), int(row[13] or 0), bd, ba, bc, pts,
        ]
        osm_links[row[0]] = rec
        osm_node_adj[row[1]].append(row[0])
        osm_node_adj[row[2]].append(row[0])
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    osm_grid[(gx, gy)].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        osm_ow_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    osm_grid[c].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        osm_ow_grid[c].append(row[0])

    # Load Reference road_links
    # (0:lid, 1:fn, 2:tn, 3:name, 4:cls, 5:form, 6:ow, 7:len, 8:car, 9:bb, 10:sc, 11:elev, 12:tun, 13:bd, 14:ba, 15:bc, 16:pts)
    ref_links: dict[int, tuple] = {}
    ref_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    ref_ow_grid: dict[tuple[int, int], list[int]] = defaultdict(list)

    for row in lcon.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[13])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[6] or "both"
        nm = row[3] or ""
        rcls, rform = row[4] or "", row[5] or ""
        car, bb, sc = int(row[8] or 0), int(row[9] or 0), int(row[10] or 0)
        elev, tun = int(row[11] or 0), int(row[12] or 0)
        lm = int(row[7] or 0)
        rec = (row[0], row[1], row[2], nm, rcls, rform, ow, lm, car, bb, sc, elev, tun, bd, ba, bc, pts)
        ref_links[row[0]] = rec
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    ref_grid[(gx, gy)].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        ref_ow_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    ref_grid[c].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        ref_ow_grid[c].append(row[0])

    # Index drivable Reference TIMED TRs + ALL-RAMP 24/7 TRs
    RAMP_FORMS = {"freeway_ramp", "interchange_ramp", "system_interchange_ramp"}
    ref_timed_tr_grid: dict[tuple[int, int], list[tuple]] = defaultdict(list)
    ref_timed_trs: list[tuple] = []
    ref_ramp_perm_trs: list[tuple] = []

    for r in lcon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions"
    ):
        toks = [int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2 or (len(toks) == 2 and abs(toks[0]) == abs(toks[1])):
            continue
        l0 = ref_links.get(abs(toks[0]))
        l1 = ref_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[16][-1] if f0 else l0[16][0]
        ab = l0[14] if f0 else (l0[13] + 180.0) % 360.0
        db = l1[13] if f1 else (l1[14] + 180.0) % 360.0
        rp = _is_perm(r[6], r[7], ref_ad_wids)
        ac, abb, asc = int(r[3] or 0), int(r[4] or 0), int(r[5] or 0)
        driv_car = True
        driv_sc = True
        for tk in toks:
            lt = ref_links.get(abs(tk))
            if not lt or lt[6] == "closed" or (tk > 0 and lt[6] == "backward") or (tk < 0 and lt[6] == "forward"):
                driv_car = False
                driv_sc = False
                break
            if lt[8] == 0:
                driv_car = False
            if lt[10] == 0:
                driv_sc = False
        if not ((ac == 1 and driv_car) or (ac == 0 and asc == 1 and driv_sc)):
            continue
        tdeg = _signed_turn(ab, db)
        if not rp:
            ref_timed_tr_grid[(int(jx * 500), int(jy * 500))].append(
                (jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], ac, abb, asc, r[6] or "all", r[7] or "")
            )
            if abs(tdeg) <= 135.0:
                ref_timed_trs.append((r[0], toks, ac, abb, asc, r[6] or "all", r[7] or "", l0, l1, jx, jy, ab, db, tdeg))
        elif ac == 1:
            r0, r1 = (l0[5] in RAMP_FORMS), (l1[5] in RAMP_FORMS)
            if (r0 or r1) and l0[4] not in ("freeway", "expressway") and l1[4] not in ("freeway", "expressway"):
                min_ang = 35.0 if (r0 and r1) else 20.0
                if min_ang <= abs(tdeg) <= 135.0:
                    ref_ramp_perm_trs.append((r[0], toks, ac, abb, asc, l0, l1, jx, jy, ab, db, tdeg))

    print(
        f"[HardenV35] Loaded OSM={len(osm_links):,}, REF={len(ref_links):,}, REF_TIMED={len(ref_timed_trs):,}, REF_ALL_RAMP_PERM={len(ref_ramp_perm_trs):,} ({time.time()-t0:.1f}s)",
        flush=True,
    )

    # ------------------------------------------------------------------
    # [V35-3] Missing one-ways on `collector` / `under_viaduct` / `frontage_road` (run before TR path BFS!)
    # ------------------------------------------------------------------
    ref_ow_near_cells: set[tuple[int, int]] = set()
    for gx, gy in ref_ow_grid.keys():
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                ref_ow_near_cells.add((gx + dx, gy + dy))

    def _ref_has_opp_ow_v35(pt, eff_brg, elev, tun, rname: str) -> bool:
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        opp = (eff_brg + 180.0) % 360.0
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rlid in ref_ow_grid.get((gx + dx, gy + dy), ()):
                    rl = ref_links[rlid]
                    if rl[11] != elev or rl[12] != tun or rl[6] == "both" or rl[8] == 0:
                        continue
                    lb = rl[15] if rl[6] == "forward" else (rl[15] + 180.0) % 360.0
                    if _ang_diff(lb, opp) > 32.0:
                        continue
                    d = _poly_dist_m(pt, rl[16])
                    if d <= 9.5:
                        return True
                    # Always veto when Reference has a same-name opposite carriageway within 38m (guards divided intersection boxes!)
                    if d <= 38.0 and rname and rl[3] and _names_compat(rname, rl[3]):
                        return True
        return False

    ow_cands: dict[int, str] = {}
    ow_samples: list[tuple] = []
    for lid, o in osm_links.items():
        if o[7] != "both" or o[9] == 0 or o[12] == 1 or o[13] == 1:
            continue
        if o[5] not in ("collector", "local", "alley", "lane") or o[6] not in ("normal", "under_viaduct", "frontage_road", "underpass_surface"):
            continue
        # Only new classes/forms not already swept by v33 (`collector` or `under_viaduct` or `underpass_surface`)
        if o[5] != "collector" and o[6] not in ("under_viaduct", "underpass_surface"):
            continue
        if o[5] == "collector" and not o[3]:
            continue
        if o[8] < 10 or o[1] == o[2]:
            continue
        pts = o[17]
        mid_approx = pts[len(pts) // 2]
        if (int(mid_approx[0] * 1000), int(mid_approx[1] * 1000)) not in ref_ow_near_cells:
            continue
        s3 = _sample3(pts)
        bo = o[16]
        mx, my = int(s3[1][0] * 1000), int(s3[1][1] * 1000)
        mid_best_d = 12.0
        mid_dir = None
        matched_rname = ""
        seen_m = set()
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rlid in ref_ow_grid.get((mx + dx, my + dy), ()):
                    if rlid in seen_m:
                        continue
                    seen_m.add(rlid)
                    rl = ref_links[rlid]
                    if rl[11] != o[12] or rl[12] != o[13]:
                        continue
                    af = _ang_diff(bo, rl[15])
                    ar = _ang_diff(bo, (rl[15] + 180.0) % 360.0)
                    if min(af, ar) > 22.0:
                        continue
                    if o[5] == "collector" and (not rl[3] or not _names_compat(o[3], rl[3])):
                        continue
                    if not _names_compat(o[3], rl[3]):
                        continue
                    d = _poly_dist_m(s3[1], rl[16])
                    if d < mid_best_d:
                        mid_best_d = d
                        mid_dir = rl[6] if (af <= ar) else ("backward" if rl[6] == "forward" else "forward")
                        matched_rname = rl[3]
        if not mid_dir:
            continue
        # Reject if ANY Reference 'both' link matches along s3
        hit_both = False
        for sp in s3:
            sx, sy = int(sp[0] * 1000), int(sp[1] * 1000)
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rlid in ref_grid.get((sx + dx, sy + dy), ()):
                        rl = ref_links[rlid]
                        if rl[6] != "both" or rl[8] == 0 or rl[11] != o[12] or rl[12] != o[13]:
                            continue
                        if min(_ang_diff(bo, rl[15]), _ang_diff(bo, (rl[15] + 180.0) % 360.0)) > 25.0:
                            continue
                        if not _names_compat(o[3], rl[3]):
                            continue
                        if _poly_dist_m(sp, rl[16]) <= 12.0:
                            hit_both = True
                            break
                    if hit_both:
                        break
                if hit_both:
                    break
            if hit_both:
                break
        if hit_both:
            continue
        votes = Counter({mid_dir: 1})
        for sp in (s3[0], s3[2]):
            gx, gy = int(sp[0] * 1000), int(sp[1] * 1000)
            best_d = 12.0
            best_dir = None
            seen_r = set()
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rlid in ref_ow_grid.get((gx + dx, gy + dy), ()):
                        if rlid in seen_r:
                            continue
                        seen_r.add(rlid)
                        rl = ref_links[rlid]
                        if rl[11] != o[12] or rl[12] != o[13]:
                            continue
                        af = _ang_diff(bo, rl[15])
                        ar = _ang_diff(bo, (rl[15] + 180.0) % 360.0)
                        if min(af, ar) > 22.0 or not _names_compat(o[3], rl[3]):
                            continue
                        d = _poly_dist_m(sp, rl[16])
                        if d < best_d:
                            best_d = d
                            best_dir = rl[6] if (af <= ar) else ("backward" if rl[6] == "forward" else "forward")
            if best_dir:
                votes[best_dir] += 1
        if len(votes) != 1 or votes[mid_dir] < 2:
            continue
        eff_brg = bo if mid_dir == "forward" else (bo + 180.0) % 360.0
        if _ref_has_opp_ow_v35(s3[1], eff_brg, o[12], o[13], o[3]):
            continue
        # Never flip a short segment sandwiched between two `both` segments of the same road!
        u_both_same = any(
            al != lid and osm_links[al][7] == "both" and osm_links[al][3] and _names_compat(o[3], osm_links[al][3])
            for al in osm_node_adj[o[1]]
        )
        v_both_same = any(
            al != lid and osm_links[al][7] == "both" and osm_links[al][3] and _names_compat(o[3], osm_links[al][3])
            for al in osm_node_adj[o[2]]
        )
        if o[8] <= 40 and u_both_same and v_both_same:
            continue
        ow_cands[lid] = mid_dir
        if len(ow_samples) < 20:
            ow_samples.append((lid, o[3], f"{o[5]}/{o[6]}", o[8], mid_dir, matched_rname))

    def _count_car_io(nd: int, ow_ov: dict[int, str]) -> tuple[int, int]:
        ic = ocnt = 0
        for alid in osm_node_adj[nd]:
            ol = osm_links[alid]
            if ol[9] == 0:
                continue
            ow = ow_ov.get(alid, ol[7])
            if ow == "closed":
                continue
            if ow == "both":
                ic += 1
                ocnt += 1
            elif ow == "forward":
                if ol[1] == nd:
                    ocnt += 1
                if ol[2] == nd:
                    ic += 1
            elif ow == "backward":
                if ol[2] == nd:
                    ocnt += 1
                if ol[1] == nd:
                    ic += 1
        return ic, ocnt

    touched_nds = set()
    for lid in ow_cands:
        touched_nds.add(osm_links[lid][1])
        touched_nds.add(osm_links[lid][2])
    orig_healthy_nds = set()
    for nd in touched_nds:
        car_deg = sum(1 for alid in osm_node_adj[nd] if osm_links[alid][9] == 1 and osm_links[alid][7] != "closed")
        if car_deg >= 2:
            ic, ocnt = _count_car_io(nd, {})
            if ic >= 1 and ocnt >= 1:
                orig_healthy_nds.add(nd)

    safe_ow_fixes = dict(ow_cands)
    for _ in range(15):
        bad = set()
        for lid in list(safe_ow_fixes.keys()):
            o = osm_links[lid]
            for nd in (o[1], o[2]):
                if nd in orig_healthy_nds:
                    ic, ocnt = _count_car_io(nd, safe_ow_fixes)
                    if ic == 0 or ocnt == 0:
                        bad.add(lid)
        if not bad:
            break
        for lid in bad:
            safe_ow_fixes.pop(lid, None)

    for lid, new_ow in safe_ow_fixes.items():
        osm_links[lid][7] = new_ow

    print(f"[HardenV35] [V35-3] collector/under_viaduct one-ways: raw={len(ow_cands)}, topo_safe={len(safe_ow_fixes)} ({time.time()-t0:.1f}s)", flush=True)

    # ------------------------------------------------------------------
    # [V35-4] Remaining car dead-end cleanup (unnamed moto stubs <=65m + impossible 1-way cul-de-sacs)
    # ------------------------------------------------------------------
    MOTO_NAME_KW = ("機車", "機慢車", "自行車", "單車", "步道", "人行")
    PHASE4A_CLS = {"local", "lane", "alley", "collector", "minor_road"}

    def _node_io_v35(nd: int):
        in_c, out_c, in_s0, out_s0, in_any_s, out_any_s = [], [], [], [], 0, 0
        for alid in osm_node_adj[nd]:
            o = osm_links[alid]
            ow = o[7]
            if ow == "closed":
                continue
            can_in = (o[2] == nd and ow in ("forward", "both")) or (o[1] == nd and ow in ("backward", "both"))
            can_out = (o[1] == nd and ow in ("forward", "both")) or (o[2] == nd and ow in ("backward", "both"))
            if o[11] == 1:
                if can_in:
                    in_any_s += 1
                if can_out:
                    out_any_s += 1
            if o[9] == 1:
                if can_in:
                    in_c.append(alid)
                if can_out:
                    out_c.append(alid)
            elif o[11] == 1:
                if can_in:
                    in_s0.append(alid)
                if can_out:
                    out_s0.append(alid)
        return in_c, out_c, in_s0, out_s0, in_any_s, out_any_s

    def _ref_has_car1_near(o: list) -> bool:
        pts = o[17]
        s3 = _sample3(pts)
        bo = o[16]
        votes = 0
        for sp in s3:
            gx, gy = int(sp[0] * 1000), int(sp[1] * 1000)
            hit = False
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rlid in ref_grid.get((gx + dx, gy + dy), ()):
                        rl = ref_links[rlid]
                        if rl[6] == "closed" or rl[8] == 0 or rl[11] != o[12] or rl[12] != o[13]:
                            continue
                        if min(_ang_diff(bo, rl[15]), _ang_diff(bo, (rl[15] + 180.0) % 360.0)) <= 25.0 and _poly_dist_m(sp, rl[16]) <= 13.0:
                            hit = True
                            break
                    if hit:
                        break
                if hit:
                    break
            if hit:
                votes += 1
        return votes >= 2

    v35_4a_demoted: dict[int, tuple] = {}
    for _ in range(4):
        dem = []
        for nd in list(osm_node_adj.keys()):
            in_c, out_c, in_s0, out_s0, _, _ = _node_io_v35(nd)
            if len(in_c) >= 1 and len(out_c) == 0 and len(out_s0) >= 1:
                spurs, moto_side, is_into = in_c, out_s0, True
            elif len(out_c) >= 1 and len(in_c) == 0 and len(in_s0) >= 1:
                spurs, moto_side, is_into = out_c, in_s0, False
            else:
                continue
            # Moto-confirmed if moto-named OR Reference has NO car=1 on that car=0,sc=1 link
            if not any(any(k in osm_links[m][3] for k in MOTO_NAME_KW) or (not _ref_has_car1_near(osm_links[m])) for m in moto_side):
                continue
            for slid in spurs:
                if slid in v35_4a_demoted:
                    continue
                so = osm_links[slid]
                if so[7] not in ("forward", "backward") or so[11] != 1 or so[5] not in PHASE4A_CLS:
                    continue
                if so[5] in ("collector", "minor_road") and (so[8] > 65 or (so[3] and not any(k in so[3] for k in MOTO_NAME_KW))):
                    continue
                if so[5] in ("local", "lane", "alley") and so[8] > 200:
                    continue
                other_nd = so[1] if (so[2] == nd) else so[2]
                o_in_c, o_out_c, _, _, _, _ = _node_io_v35(other_nd)
                rem_in = len(o_in_c) - (0 if is_into else 1)
                rem_out = len(o_out_c) - (1 if is_into else 0)
                if (rem_in >= 1 and rem_out >= 1) or (rem_in == 0 and rem_out == 0):
                    dem.append(slid)
        if not dem:
            break
        for slid in set(dem):
            so = osm_links[slid]
            so[9] = 0
            so[10] = 0
            v35_4a_demoted[slid] = (slid, so[3], f"{so[5]}/{so[6]}", so[8])

    # [V35-4B] Impossible 1-way cul-de-sac starting/ending at a bikeway/pedestrian-only dead-end (0 car & 0 scooter at one end!)
    v35_4b_reopened_both: dict[int, tuple] = {}
    CULDESAC_CLS = {"collector", "minor_road", "local", "lane", "alley"}
    for nd in list(osm_node_adj.keys()):
        if len(osm_node_adj[nd]) < 2:
            continue
        in_c, out_c, in_s0, out_s0, in_any_s, out_any_s = _node_io_v35(nd)
        if len(in_c) == 0 and len(out_c) == 1 and in_any_s == 0:
            slid = out_c[0]
        elif len(out_c) == 0 and len(in_c) == 1 and out_any_s == 0:
            slid = in_c[0]
        else:
            continue
        so = osm_links[slid]
        if so[7] not in ("forward", "backward") or so[5] not in CULDESAC_CLS or so[6] != "normal" or so[12] == 1 or so[13] == 1:
            continue
        if any(k in so[3] for k in ("坡道", "匝道", "入口", "出口")):
            continue
        if slid in safe_ow_fixes:
            continue
        # Confirm Reference does NOT mark this link as one-way
        mid = so[17][len(so[17]) // 2]
        gx, gy = int(mid[0] * 1000), int(mid[1] * 1000)
        ref_ow_hit = False
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rlid in ref_ow_grid.get((gx + dx, gy + dy), ()):
                    rl = ref_links[rlid]
                    if rl[11] == 0 and rl[12] == 0 and min(_ang_diff(so[16], rl[15]), _ang_diff(so[16], (rl[15] + 180.0) % 360.0)) <= 25.0:
                        if _poly_dist_m(mid, rl[16]) <= 14.0:
                            ref_ow_hit = True
                            break
                if ref_ow_hit:
                    break
            if ref_ow_hit:
                break
        if not ref_ow_hit:
            so[7] = "both"
            v35_4b_reopened_both[slid] = (slid, so[3], f"{so[5]}/{so[6]}", so[8])

    print(
        f"[HardenV35] [V35-4] dead-ends: moto_stubs_demoted={len(v35_4a_demoted)}, impossible_1way_reopened={len(v35_4b_reopened_both)} ({time.time()-t0:.1f}s)",
        flush=True,
    )

    # ------------------------------------------------------------------
    # [V35-1A] Restore `applies_bigbike=0` on 4-wheel-car-only TIMED TRs (`cbs=100` in Reference!)
    # ------------------------------------------------------------------
    all_osm_trs = ocon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source "
        "FROM turn_restrictions WHERE source != 'migrated_v35'"
    ).fetchall()

    upd_timed_bb0: list[int] = []
    upd_timed_bb0_samples: list[tuple] = []

    for r in all_osm_trs:
        rid, rtype, lp, ac, abb, asc, days, tws, src = r
        if int(ac or 0) != 1 or int(abb or 0) != 1 or int(asc or 0) != 0:
            continue
        if _is_perm(days, tws, osm_ad_wids):
            continue
        toks = [int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2:
            continue
        l0 = osm_links.get(abs(toks[0]))
        l1 = osm_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[17][-1] if f0 else l0[17][0]
        ab = l0[15] if f0 else (l0[14] + 180.0) % 360.0
        db = l1[14] if f1 else (l1[15] + 180.0) % 360.0
        gx, gy = int(jx * 500), int(jy * 500)
        matched = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rec in ref_timed_tr_grid.get((gx + dx, gy + dy), ()):
                    rx, ry, rab, rdb, re0, rt0, re1, rt1, rac, rabb, rasc, _, _ = rec
                    if re0 == l0[12] and rt0 == l0[13] and re1 == l1[12] and rt1 == l1[13]:
                        if _hav_m((jx, jy), (rx, ry)) <= 45.0 and _ang_diff(ab, rab) <= 32.0 and _ang_diff(db, rdb) <= 32.0:
                            if rac == 1:
                                matched.append((rac, rabb, rasc))
        if matched and all(m == (1, 0, 0) for m in matched):
            upd_timed_bb0.append(rid)
            if len(upd_timed_bb0_samples) < 20:
                upd_timed_bb0_samples.append((rid, src, l0[3], l1[3], days, tws))

    print(f"[HardenV35] [V35-1A] timed BigBike cbs=100 parity restored={len(upd_timed_bb0):,} ({time.time()-t0:.1f}s)", flush=True)

    # ------------------------------------------------------------------
    # Build updated OSM adjacency + active TR table for [V35-1B] & [V35-2]
    # ------------------------------------------------------------------
    osm_out_car: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    osm_out_sc: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    for lid, o in osm_links.items():
        if o[7] == "closed":
            continue
        if o[9] == 1:
            if o[7] in ("forward", "both"):
                osm_out_car[o[1]].append((+lid, o[2], o[8]))
            if o[7] in ("backward", "both"):
                osm_out_car[o[2]].append((-lid, o[1], o[8]))
        if o[11] == 1:
            if o[7] in ("forward", "both"):
                osm_out_sc[o[1]].append((+lid, o[2], o[8]))
            if o[7] in ("backward", "both"):
                osm_out_sc[o[2]].append((-lid, o[1], o[8]))

    upd_bb0_set = set(upd_timed_bb0)
    osm_tr_by_path: dict[tuple[int, ...], list[tuple[int, int, int, bool]]] = defaultdict(list)
    for r in all_osm_trs:
        toks = tuple(int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit())
        if len(toks) >= 2:
            abb_eff = 0 if r[0] in upd_bb0_set else int(r[4] or 0)
            osm_tr_by_path[toks].append((int(r[3] or 0), abb_eff, int(r[5] or 0), _is_perm(r[6], r[7], osm_ad_wids)))

    def _path_has_tr(path: list[int], need_car: int, need_sc: int, perm_only: bool = False) -> bool:
        n = len(path)
        for i in range(n):
            for j in range(i + 2, n + 1):
                for ac, _, asc, is_p in osm_tr_by_path.get(tuple(path[i:j]), ()):
                    if perm_only and not is_p:
                        continue
                    if (need_car == 1 and ac == 1) or (need_car == 0 and need_sc == 1 and asc == 1):
                        return True
        return False

    def _has_ref_timed_at(jx, jy, ab, db, e0, t0, e1, t1) -> bool:
        gx, gy = int(jx * 500), int(jy * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rec in ref_timed_tr_grid.get((gx + dx, gy + dy), ()):
                    if rec[4] == e0 and rec[5] == t0 and rec[6] == e1 and rec[7] == t1:
                        if _hav_m((jx, jy), (rec[0], rec[1])) <= 42.0 and _ang_diff(ab, rec[2]) <= 32.0 and _ang_diff(db, rec[3]) <= 32.0:
                            return True
        return False

    # ------------------------------------------------------------------
    # [V35-1B] Exact timed TR recovery (fixes Scooter-only & exact `is_out` missed timed TRs!)
    # ------------------------------------------------------------------
    def _match_osm_exact(pt, brg, elev, tun, rname: str, need_car: int, need_sc: int, is_out: bool, max_d=13.0, max_ang=24.0):
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        seen = set()
        res = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((gx + dx, gy + dy), ()):
                    if olid in seen:
                        continue
                    seen.add(olid)
                    ol = osm_links[olid]
                    if ol[12] != elev or ol[13] != tun or ol[7] == "closed":
                        continue
                    if need_car == 1 and ol[9] == 0:
                        continue
                    if need_car == 0 and need_sc == 1 and ol[11] == 0:
                        continue
                    if ol[5] in ("freeway", "expressway") or "ramp" in ol[6]:
                        continue
                    d = _poly_dist_m(pt, ol[17])
                    if d > max_d:
                        continue
                    if not _names_compat(ol[3], rname):
                        continue
                    fwd_brg = ol[14] if is_out else ol[15]
                    bwd_brg = ((ol[15] + 180.0) % 360.0) if is_out else ((ol[14] + 180.0) % 360.0)
                    if ol[7] in ("forward", "both") and _ang_diff(brg, fwd_brg) <= max_ang:
                        res.append((d, +olid, ol))
                    if ol[7] in ("backward", "both") and _ang_diff(brg, bwd_brg) <= max_ang:
                        res.append((d, -olid, ol))
        res.sort(key=lambda x: x[0])
        return res[:3]

    ins_v35_timed: list[tuple[str, str, int, int, int, str, str, str]] = []
    timed_seen: set[tuple[int, ...]] = set()
    timed_samples: list[tuple] = []

    for rrid, toks, ac, abb, asc, rdays, rtws, l0, l1, jx, jy, ab, db, tdeg in ref_timed_trs:
        if abs(tdeg) < 25.0:
            continue
        if ac == 1 and (l0[5] == "fast_lane" or l0[10] == 0):
            continue
        p_in = _pt_along(l0[16], min(20.0, l0[7] * 0.45), from_end=(toks[0] > 0))
        p_out = _pt_along(l1[16], min(20.0, l1[7] * 0.45), from_end=(toks[-1] < 0))
        c_in = _match_osm_exact(p_in, ab, l0[11], l0[12], l0[3], ac, asc, is_out=False)
        c_out = _match_osm_exact(p_out, db, l1[11], l1[12], l1[3], ac, asc, is_out=True)
        if not c_in or not c_out:
            continue
        c_in = [x for x in c_in if x[0] <= c_in[0][0] + 4.5]
        c_out = [x for x in c_out if x[0] <= c_out[0][0] + 4.5]
        out_map = {x[1]: x[2] for x in c_out}
        adj = osm_out_car if ac == 1 else osm_out_sc
        for _, sin, lin in c_in:
            if ac == 1 and lin[6] == "fast_lane":
                continue
            osm_ab = lin[15] if sin > 0 else (lin[14] + 180.0) % 360.0
            start_nd = lin[2] if sin > 0 else lin[1]
            found_path = None
            q = deque([(start_nd, [sin], 0.0)])
            vis = {start_nd}
            while q:
                u, path, dm = q.popleft()
                if len(path) >= 4:
                    continue
                for sout, nxt, seg_m in adj.get(u, ()):
                    if abs(sout) == abs(path[-1]):
                        continue
                    if sout in out_map:
                        lout = out_map[sout]
                        osm_db = lout[14] if sout > 0 else (lout[15] + 180.0) % 360.0
                        osm_tdeg = _signed_turn(osm_ab, osm_db)
                        if abs(osm_tdeg - tdeg) <= 24.0 and (osm_tdeg * tdeg > 0):
                            found_path = path + [sout]
                            break
                    if len(path) < 3 and dm + seg_m <= 50.0 and nxt not in vis:
                        lseg = osm_links[abs(sout)]
                        ep_pt = lseg[17][-1] if sout > 0 else lseg[17][0]
                        if _hav_m((jx, jy), ep_pt) <= 48.0:
                            vis.add(nxt)
                            q.append((nxt, path + [sout], dm + seg_m))
                if found_path:
                    break
            if not found_path:
                continue
            ptup = tuple(found_path)
            if ptup in timed_seen or _path_has_tr(found_path, ac, asc, perm_only=False):
                continue
            o_days = fix_migrated_weekday_shift(rdays)
            o_tws = _map_ref_tws(rtws)
            if not o_tws:
                continue
            # Preserve exact abb (do NOT turn cbs=100 morning-market bans into cbs=110!)
            eff_bb = abb
            lp_str = ",".join(f"+{x}" if x > 0 else str(x) for x in found_path)
            timed_seen.add(ptup)
            osm_tr_by_path[ptup].append((ac, eff_bb, asc, False))
            ins_v35_timed.append(("no_path", lp_str, ac, eff_bb, asc, o_days, o_tws, "migrated_v35"))
            if len(timed_samples) < 15:
                timed_samples.append((l0[3], l1[3], round(tdeg, 1), f"cbs={ac}{eff_bb}{asc}", o_days, o_tws, lp_str))

    print(f"[HardenV35] [V35-1B] missing timed TRs recovered={len(ins_v35_timed):,} ({time.time()-t0:.1f}s)", flush=True)

    # ------------------------------------------------------------------
    # [V35-2] Recover ALL Reference ramp 24/7 TRs (`interchange_ramp`, `system_interchange_ramp`, `freeway_ramp`, `ramp->ramp`)
    # ------------------------------------------------------------------
    def _match_osm_ramp_v35(pt, brg, elev, tun, rname: str, want_ramp: bool, is_out: bool):
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        seen = set()
        res = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((gx + dx, gy + dy), ()):
                    if olid in seen:
                        continue
                    seen.add(olid)
                    ol = osm_links[olid]
                    if ol[13] != tun or ol[7] == "closed" or ol[9] == 0:
                        continue
                    if (not want_ramp) and ol[12] != elev:
                        continue
                    if want_ramp:
                        if "ramp" not in ol[6]:
                            continue
                    else:
                        if ol[5] in ("freeway", "expressway") or "freeway" in ol[6] or "ramp" in ol[6]:
                            continue
                    d = _poly_dist_m(pt, ol[17])
                    if d > (12.0 if want_ramp else 14.0):
                        continue
                    if (not want_ramp) and (not _names_compat(ol[3], rname)):
                        continue
                    max_ang = 22.0 if want_ramp else 24.0
                    fwd_brg = ol[14] if is_out else ol[15]
                    bwd_brg = ((ol[15] + 180.0) % 360.0) if is_out else ((ol[14] + 180.0) % 360.0)
                    if ol[7] in ("forward", "both") and _ang_diff(brg, fwd_brg) <= max_ang:
                        res.append((d, +olid, ol))
                    if ol[7] in ("backward", "both") and _ang_diff(brg, bwd_brg) <= max_ang:
                        res.append((d, -olid, ol))
        res.sort(key=lambda x: x[0])
        return res[:3]

    ins_v35_ramp: list[tuple[str, str, int, int, int, str, str, str]] = []
    ramp_seen: set[tuple[int, ...]] = set()
    ramp_samples: list[tuple] = []

    for rrid, toks, ac, abb, asc, l0, l1, jx, jy, ab, db, tdeg in ref_ramp_perm_trs:
        if _has_ref_timed_at(jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12]):
            continue
        p_in = _pt_along(l0[16], min(20.0, l0[7] * 0.45), from_end=(toks[0] > 0))
        p_out = _pt_along(l1[16], min(20.0, l1[7] * 0.45), from_end=(toks[-1] < 0))
        c_in = _match_osm_ramp_v35(p_in, ab, l0[11], l0[12], l0[3], want_ramp=(l0[5] in RAMP_FORMS), is_out=False)
        c_out = _match_osm_ramp_v35(p_out, db, l1[11], l1[12], l1[3], want_ramp=(l1[5] in RAMP_FORMS), is_out=True)
        if not c_in or not c_out:
            continue
        c_in = [x for x in c_in if x[0] <= c_in[0][0] + 5.0]
        c_out = [x for x in c_out if x[0] <= c_out[0][0] + 5.0]
        out_map = {x[1]: x[2] for x in c_out}

        for _, sin, lin in c_in:
            osm_ab = lin[15] if sin > 0 else (lin[14] + 180.0) % 360.0
            start_nd = lin[2] if sin > 0 else lin[1]
            found_path = None
            q = deque([(start_nd, [sin], 0.0)])
            vis = {start_nd}
            while q:
                u, path, dm = q.popleft()
                if len(path) >= 4:
                    continue
                for sout, nxt, seg_m in osm_out_car.get(u, ()):
                    if abs(sout) == abs(path[-1]):
                        continue
                    if sout in out_map:
                        lout = out_map[sout]
                        osm_db = lout[14] if sout > 0 else (lout[15] + 180.0) % 360.0
                        osm_tdeg = _signed_turn(osm_ab, osm_db)
                        if abs(osm_tdeg - tdeg) <= 22.0 and (osm_tdeg * tdeg > 0):
                            found_path = path + [sout]
                            break
                    if len(path) < 3 and dm + seg_m <= 55.0 and nxt not in vis:
                        lseg = osm_links[abs(sout)]
                        ep_pt = lseg[17][-1] if sout > 0 else lseg[17][0]
                        if _hav_m((jx, jy), ep_pt) <= 52.0:
                            vis.add(nxt)
                            q.append((nxt, path + [sout], dm + seg_m))
                if found_path:
                    break
            if not found_path:
                continue
            ptup = tuple(found_path)
            if ptup in ramp_seen or _path_has_tr(found_path, 1, 0, perm_only=True):
                continue
            # Mandatory open-exit safety guard for 2-link TRs!
            if len(found_path) == 2:
                exits = [x[0] for x in osm_out_car.get(start_nd, ()) if abs(x[0]) != abs(sin) and x[0] != found_path[1]]
                if not any((not _path_has_tr([sin, ex], 1, 0, perm_only=True)) and (sin, ex) not in ramp_seen for ex in exits):
                    continue
            eff_bb = 1 if ac else abb
            lp_str = ",".join(f"+{x}" if x > 0 else str(x) for x in found_path)
            ramp_seen.add(ptup)
            osm_tr_by_path[ptup].append((ac, eff_bb, asc, True))
            ins_v35_ramp.append(("no_path", lp_str, ac, eff_bb, asc, "all", osm_all_day_wid, "migrated_v35"))
            if len(ramp_samples) < 20:
                lout_f = out_map[found_path[-1]]
                ramp_samples.append((f"{lin[3]}({lin[6]})", f"{lout_f[3]}({lout_f[6]})", round(tdeg, 1), f"cbs={ac}{eff_bb}{asc}", lp_str))

    print(f"[HardenV35] [V35-2] interchange/system/freeway ramp TRs recovered={len(ins_v35_ramp):,} ({time.time()-t0:.1f}s)", flush=True)

    all_ins_v35 = ins_v35_timed + ins_v35_ramp
    if not dry_run:
        ocon.execute("DELETE FROM turn_restrictions WHERE source='migrated_v35'")
        if new_osm_tws:
            ocon.executemany(
                "INSERT INTO time_windows (window_id, date_from, date_to, time_from, time_to) VALUES (?,?,?,?,?)",
                new_osm_tws,
            )
        if safe_ow_fixes:
            ocon.executemany("UPDATE road_links SET oneway=? WHERE link_id=?", [(v, k) for k, v in safe_ow_fixes.items()])
            ocon.executemany(
                "DELETE FROM scooter_two_stage_turns WHERE link_id=? AND direction!=?",
                [(k, v) for k, v in safe_ow_fixes.items()],
            )
        if v35_4a_demoted:
            ocon.executemany("UPDATE road_links SET allow_car=0, allow_bigbike=0 WHERE link_id=?", [(k,) for k in v35_4a_demoted])
        if v35_4b_reopened_both:
            ocon.executemany("UPDATE road_links SET oneway='both' WHERE link_id=?", [(k,) for k in v35_4b_reopened_both])
        if upd_timed_bb0:
            ocon.executemany("UPDATE turn_restrictions SET applies_bigbike=0 WHERE restriction_id=?", [(r,) for r in upd_timed_bb0])
        if all_ins_v35:
            ocon.executemany(
                "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) VALUES (?,?,?,?,?,?,?,?)",
                all_ins_v35,
            )
        ocon.commit()
        ocon.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        ocon.execute("PRAGMA journal_mode=DELETE")

    ocon.close()
    lcon.close()
    res = {
        "dry_run": dry_run,
        "v35_1a_timed_bigbike_cbs100_restored": len(upd_timed_bb0),
        "v35_1b_missing_timed_trs_recovered": len(ins_v35_timed),
        "v35_2_all_ramp_24x7_trs_recovered": len(ins_v35_ramp),
        "v35_3_collector_underviaduct_oneways_fixed": len(safe_ow_fixes),
        "v35_3_oneway_candidates_rejected_by_topo": len(ow_cands) - len(safe_ow_fixes),
        "v35_4a_moto_stubs_demoted": len(v35_4a_demoted),
        "v35_4b_impossible_1way_culdesacs_reopened": len(v35_4b_reopened_both),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[HardenV35] Done in {res['elapsed_sec']}s: {json.dumps(res, ensure_ascii=False)}", flush=True)
    if dry_run:
        print("  [DryRun] V35-1A Timed BB0:", upd_timed_bb0_samples[:15], flush=True)
        print("  [DryRun] V35-1B Timed Rec:", timed_samples[:15], flush=True)
        print("  [DryRun] V35-2 Ramp TRs:", ramp_samples[:20], flush=True)
        print("  [DryRun] V35-3 One-Ways:", ow_samples[:20], flush=True)
        print("  [DryRun] V35-4A Demoted:", list(v35_4a_demoted.values())[:15], flush=True)
        print("  [DryRun] V35-4B Reopened:", list(v35_4b_reopened_both.values())[:15], flush=True)
    return res


def harden_v36_in_gpkg(gpkg_path: str, legacy_path: str, dry_run: bool = False) -> dict:
    """All-22-Counties 100%-Exhaustive-Audit Island-Wide v36 Hardening (zero overfitting, idempotent):
    1. [V36-1] Taiwan Car-Only 4-wheel bans & Car-Only One-Way streets (`單行道汽車禁行、機慢車雙向通行`):
       - (1A) 24/7 `cbs=(1,0,0)` BigBike parity: restores `applies_bigbike=0` on non-freeway/non-expressway
         24/7 OSM TRs (`ac=1, abb=1, asc=0`, both endpoints `allow_bigbike=1`) when ALL matching Reference
         drivable 24/7 `ac=1` TRs at `(jx, jy, ab, db)` have `cbs=(1,0,0)` (fixes ~1,400+ BigBike phantom blocks).
       - (1B) Single-carriageway Car-Only One-Way streets (`local/lane/alley/collector`, `normal`): when OSM
         marks a single-carriageway street `forward`/`backward` (with ZERO parallel opposite OSM oneway within 35m
         and ZERO Reference oneway within 18m) while Reference marks it `oneway='both'` with 100% of incoming
         Car turns at the reverse entry blocked via 24/7 `cbs=(1,0,0)` TRs (e.g. 嘉義市 延平街/國華街/蘭井街/西榮街,
         高雄 光榮街/大禮街/維仁街/莒光街, 台南 友愛街, 雙北窄街), reopens `oneway='both'` AND inserts 24/7
         `cbs=(1,0,0)` TRs (`source='migrated_v36'`) on EVERY incoming Car turn into the reverse direction
         (keeping Car 100% blocked identically to Reference while unlocking BigBike & Scooter two-way travel).
    2. [V36-2] Expressway `freeway_ramp` BigBike access restoration: restores `allow_bigbike=1` on non-freeway
       `freeway_ramp` links (`"國道"` not in name, `road_class != 'freeway'`) confirmed `allow_bigbike=1` in
       Reference (3-point, zero `bb=0` hit) with iterative endpoint BigBike reachability safety guard.
    3. [V36-3] Remaining fixable Car dead-end & collision node healing:
       - (3A) Collision nodes (`in_car==0, out_car>=2` or `out_car==0, in_car>=2`): reopen incident surface
         one-way links confirmed `oneway='both'` in Reference (heals 台中潭子 建國路 #380951).
       - (3B) Moto-dead-end Reference-both alleys: reopen sole one-way `lane/alley/local` dead-ending at a
         `car=0` link when Reference confirms `oneway='both'` (heals 高雄楠梓 加昌路69橫巷 #5126).
       - (3C) Short (`<=25m`) one-way `lane/alley` spurs into `car=0,sc=1` nodes (heals 彰化 民生路 #407704)
         + unreachable `<=3`-link (`<=400m`) `lane/slow_lane` exit chains exiting solely from a moto-named
         `car=0,sc=1` link (heals 彰化 彰興路一段/機慢車道 #541180), strictly preserving 0 new dead-ends.
    4. [V36-4] Timed TR edge-case polish:
       - (4A) Purge `source='osm'` `days='all'` timed TRs shadowed by a `migrated*` specific-days timed TR
         at the same turn (heals 桃園大溪 信義路->慈湖路 weekend-only restriction).
       - (4B) Tight-proximity (`<=18m, <=18deg`, same name) timed `cbs=(1,0,0)` BigBike parity refinement
         (heals 新竹 西大路->林森路).
       - (4C) Recover missing Reference ramp-adjacent & straight (`|tdeg|<25deg`) timed TRs (heals 新竹
         寶山路/新竹交流道, 桃園中興路, 高雄茄萣/桃源, 台中工業區一路).
    5. [V36-5] Purge diamond-interchange right-turn slip-lane phantom TRs in `migrated_v34`/`migrated_v35`:
       when Reference actually has a short (`<=140m`) unrestricted 1..2-hop Car bypass (slip lane) while OSM
       has no parallel bypass (heals 台南 七股/上崙, 雲林 元長/古坑, 新竹交流道, 高雄田寮, 桃園高原).
    """
    t0 = time.time()
    from collections import defaultdict, deque, Counter

    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(f"file:{legacy_path}?mode=ro", uri=True)
    if not dry_run:
        ocon.execute("PRAGMA journal_mode=WAL")
        ocon.execute("PRAGMA synchronous=NORMAL")

    def _dec_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob or len(blob) < 16:
            return []
        off = skip_gpkg_hdr(blob)
        if off + 9 > len(blob):
            return []
        bo = "<" if blob[off] == 1 else ">"
        if (struct.unpack_from(bo + "I", blob, off + 1)[0] & 0xFF) != 2:
            return []
        npts = struct.unpack_from(bo + "I", blob, off + 5)[0]
        if npts < 2 or off + 9 + npts * 16 > len(blob):
            return []
        return [struct.unpack_from(bo + "2d", blob, off + 9 + i * 16) for i in range(npts)]

    def _hav_m(p0, p1) -> float:
        return math.hypot((p1[0] - p0[0]) * 101700.0, (p1[1] - p0[1]) * 110750.0)

    def _brg(p, q) -> float:
        return (math.degrees(math.atan2((q[0] - p[0]) * 101700.0, (q[1] - p[1]) * 110750.0)) + 360.0) % 360.0

    def _ang_diff(a: float, b: float) -> float:
        d = abs(a - b) % 360.0
        return 360.0 - d if d > 180.0 else d

    def _signed_turn(bi: float, bo: float) -> float:
        return (bo - bi + 540.0) % 360.0 - 180.0

    def _pt_along(pts: list[tuple[float, float]], dm: float, from_end: bool = False) -> tuple[float, float]:
        arr = pts[::-1] if from_end else pts
        acc = 0.0
        for i in range(len(arr) - 1):
            d = _hav_m(arr[i], arr[i + 1])
            if acc + d >= dm and d > 1e-4:
                t = (dm - acc) / d
                return (arr[i][0] + t * (arr[i + 1][0] - arr[i][0]), arr[i][1] + t * (arr[i + 1][1] - arr[i][1]))
            acc += d
        return arr[-1]

    def _sample3(pts: list[tuple[float, float]]) -> list[tuple[float, float]]:
        tot = sum(_hav_m(pts[i], pts[i + 1]) for i in range(len(pts) - 1))
        if tot < 1e-3:
            return [pts[0], pts[0], pts[-1]]
        return [_pt_along(pts, tot * f, False) for f in (0.25, 0.50, 0.75)]

    def _end_brgs(pts: list[tuple[float, float]]) -> tuple[float, float]:
        chord = _hav_m(pts[0], pts[-1])
        d = min(20.0, max(5.0, chord * 0.45))
        return _brg(pts[0], _pt_along(pts, d, False)), _brg(_pt_along(pts, d, True), pts[-1])

    def _poly_dist_m(pt, poly) -> float:
        px, py = pt
        best = 1e9
        for i in range(len(poly) - 1):
            ax, ay = poly[i]
            bx, by = poly[i + 1]
            dx, dy = (bx - ax) * 101700.0, (by - ay) * 110750.0
            l2 = dx * dx + dy * dy
            if l2 < 1e-6:
                d = math.hypot((px - ax) * 101700.0, (py - ay) * 110750.0)
            else:
                t = max(0.0, min(1.0, ((px - ax) * 101700.0 * dx + (py - ay) * 110750.0 * dy) / l2))
                d = math.hypot((px - ax) * 101700.0 - t * dx, (py - ay) * 110750.0 - t * dy)
            if d < best:
                best = d
        return best

    def _is_perm(days: str | None, tws: str | None, ad_set: set[str]) -> bool:
        if days and days not in ("all", ""):
            return False
        wids = [w.strip() for w in str(tws or "").split(",") if w.strip()]
        return (not wids) or all(w in ad_set for w in wids)

    def _names_compat(a: str, b: str) -> bool:
        if not a or not b:
            return True
        na = norm_road_name(a)
        nb = norm_road_name(b)
        if not na or not nb:
            return True
        return na[:2] == nb[:2] or na in nb or nb in na

    print(f"[HardenV36] Loading OSM & Reference networks (dry_run={dry_run})...", flush=True)
    osm_tw_map: dict[tuple[str, str, str, str], int] = {}
    max_osm_wid = 0
    osm_ad_wids: set[str] = set()
    for wid, df, dt, tf, tt in ocon.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"):
        osm_tw_map[(df or "", dt or "", tf or "", tt or "")] = int(wid)
        if int(wid) > max_osm_wid:
            max_osm_wid = int(wid)
        if tf == "00:00" and tt in ("23:59", "24:00"):
            osm_ad_wids.add(str(wid))
    osm_all_day_wid = "26" if "26" in osm_ad_wids else (next(iter(osm_ad_wids), "26"))

    ref_tw_by_id: dict[str, tuple[str, str, str, str]] = {}
    ref_ad_wids: set[str] = set()
    for wid, df, dt, tf, tt in lcon.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"):
        ref_tw_by_id[str(wid)] = (df or "", dt or "", tf or "", tt or "")
        if tf == "00:00" and tt in ("23:59", "24:00"):
            ref_ad_wids.add(str(wid))

    new_osm_tws: list[tuple[int, str, str, str, str]] = []

    def _map_ref_tws(rtws: str | None) -> str:
        nonlocal max_osm_wid
        out = []
        for w in [x.strip() for x in str(rtws or "").split(",") if x.strip()]:
            spec = ref_tw_by_id.get(w)
            if not spec:
                continue
            owid = osm_tw_map.get(spec)
            if owid is None:
                max_osm_wid += 1
                owid = max_osm_wid
                osm_tw_map[spec] = owid
                new_osm_tws.append((owid, spec[0], spec[1], spec[2], spec[3]))
            out.append(str(owid))
        return ",".join(out)

    # Load OSM road_links
    # [0:lid, 1:fn, 2:tn, 3:name, 4:rref, 5:cls, 6:form, 7:ow, 8:len, 9:car, 10:bb, 11:sc, 12:elev, 13:tun, 14:bd, 15:ba, 16:bc, 17:pts]
    osm_links: dict[int, list] = {}
    osm_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    osm_ow_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    osm_node_adj: dict[int, list[int]] = defaultdict(list)

    for row in ocon.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[14])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[7] or "both"
        car, bb, sc = int(row[9] or 0), int(row[10] or 0), int(row[11] or 0)
        rec = [
            row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", row[6] or "",
            ow, int(row[8] or 0), car, bb, sc, int(row[12] or 0), int(row[13] or 0), bd, ba, bc, pts,
        ]
        osm_links[row[0]] = rec
        osm_node_adj[row[1]].append(row[0])
        osm_node_adj[row[2]].append(row[0])
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    osm_grid[(gx, gy)].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        osm_ow_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    osm_grid[c].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        osm_ow_grid[c].append(row[0])

    # Load Reference road_links
    # (0:lid, 1:fn, 2:tn, 3:name, 4:cls, 5:form, 6:ow, 7:len, 8:car, 9:bb, 10:sc, 11:elev, 12:tun, 13:bd, 14:ba, 15:bc, 16:pts)
    ref_links: dict[int, tuple] = {}
    ref_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    ref_adj_in_car: dict[int, list[int]] = defaultdict(list)
    ref_out_car: dict[int, list[tuple[int, int, int]]] = defaultdict(list)

    for row in lcon.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[13])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[6] or "both"
        car, bb, sc = int(row[8] or 0), int(row[9] or 0), int(row[10] or 0)
        rec = (
            row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", ow,
            int(row[7] or 0), car, bb, sc, int(row[11] or 0), int(row[12] or 0), bd, ba, bc, pts,
        )
        ref_links[row[0]] = rec
        if ow != "closed" and car == 1:
            if ow in ("forward", "both"):
                ref_adj_in_car[row[2]].append(+row[0])
                ref_out_car[row[1]].append((+row[0], row[2], int(row[7] or 0)))
            if ow in ("backward", "both"):
                ref_adj_in_car[row[1]].append(-row[0])
                ref_out_car[row[2]].append((-row[0], row[1], int(row[7] or 0)))
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    ref_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    ref_grid[c].append(row[0])

    # Index drivable Reference TRs (24/7 + TIMED)
    RAMP_FORMS = {"freeway_ramp", "interchange_ramp", "system_interchange_ramp"}
    ref_perm_tr_grid: dict[tuple[int, int], list[tuple]] = defaultdict(list)
    ref_timed_tr_grid: dict[tuple[int, int], list[tuple]] = defaultdict(list)
    ref_100_by_to_signed: dict[int, set[int]] = defaultdict(set)
    ref_prohib_car_paths: set[tuple[int, ...]] = set()
    ref_timed_extra_trs: list[tuple] = []

    for r in lcon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions"
    ):
        toks = [int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2 or (len(toks) == 2 and abs(toks[0]) == abs(toks[1])):
            continue
        l0 = ref_links.get(abs(toks[0]))
        l1 = ref_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[16][-1] if f0 else l0[16][0]
        ab = l0[14] if f0 else (l0[13] + 180.0) % 360.0
        db = l1[13] if f1 else (l1[14] + 180.0) % 360.0
        rp = _is_perm(r[6], r[7], ref_ad_wids)
        ac, abb, asc = int(r[3] or 0), int(r[4] or 0), int(r[5] or 0)
        driv_car = True
        driv_sc = True
        for tk in toks:
            lt = ref_links.get(abs(tk))
            if not lt or lt[6] == "closed" or (tk > 0 and lt[6] == "backward") or (tk < 0 and lt[6] == "forward"):
                driv_car = False
                driv_sc = False
                break
            if lt[8] == 0:
                driv_car = False
            if lt[10] == 0:
                driv_sc = False
        if not ((ac == 1 and driv_car) or (ac == 0 and asc == 1 and driv_sc)):
            continue
        tdeg = _signed_turn(ab, db)
        if rp:
            if ac == 1:
                ref_prohib_car_paths.add(tuple(toks))
                ref_perm_tr_grid[(int(jx * 500), int(jy * 500))].append(
                    (jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], ac, abb, asc, l0[3], l1[3])
                )
                if abb == 0 and asc == 0 and len(toks) == 2 and l1[8] == 1:
                    ref_100_by_to_signed[toks[1]].add(toks[0])
        else:
            ref_timed_tr_grid[(int(jx * 500), int(jy * 500))].append(
                (jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], ac, abb, asc, l0[3], l1[3], r[6] or "all", r[7] or "")
            )
            # Timed TRs skipped by V35-1B: ramp-adjacent OR straight (|tdeg|<25deg)
            is_ramp_t = (l0[5] in RAMP_FORMS) or (l1[5] in RAMP_FORMS)
            is_straight_t = abs(tdeg) < 25.0
            if (is_ramp_t or is_straight_t) and abs(tdeg) <= 135.0:
                ref_timed_extra_trs.append((r[0], toks, ac, abb, asc, r[6] or "all", r[7] or "", l0, l1, jx, jy, ab, db, tdeg, is_ramp_t))

    print(
        f"[HardenV36] Loaded OSM={len(osm_links):,}, REF={len(ref_links):,}, REF_TIMED_EXTRA={len(ref_timed_extra_trs):,} ({time.time()-t0:.1f}s)",
        flush=True,
    )

    # ------------------------------------------------------------------
    # [V36-1B] Taiwan Car-Only One-Way streets (`oneway='both'` + 100% entry `cbs=(1,0,0)`)
    # ------------------------------------------------------------------
    car_only_ref_links: dict[int, int] = {}
    for s_to, from_set in ref_100_by_to_signed.items():
        rlid = abs(s_to)
        rl = ref_links[rlid]
        if rl[6] != "both" or rl[8] != 1 or rl[9] != 1 or rl[10] != 1 or rl[11] != 0 or rl[12] != 0:
            continue
        entry_nd = rl[1] if s_to > 0 else rl[2]
        all_in = [x for x in ref_adj_in_car.get(entry_nd, ()) if abs(x) != rlid]
        if not all_in:
            continue
        if all(x in from_set for x in all_in):
            opp_s = -s_to
            opp_nd = rl[2] if s_to > 0 else rl[1]
            opp_in = [x for x in ref_adj_in_car.get(opp_nd, ()) if abs(x) != rlid]
            if opp_in and all(x in ref_100_by_to_signed.get(opp_s, set()) for x in opp_in):
                continue
            car_only_ref_links[rlid] = 1 if s_to > 0 else -1

    v36_1b_reopen: dict[int, tuple[str, str, str]] = {}  # olid -> (orig_ow, name, cls/form)
    for rlid, blk_s in car_only_ref_links.items():
        rl = ref_links[rlid]
        car_ok_brg = (rl[15] + 180.0) % 360.0 if blk_s == 1 else rl[15]
        mid = rl[16][len(rl[16]) // 2]
        gx, gy = int(mid[0] * 1000), int(mid[1] * 1000)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((gx + dx, gy + dy), ()):
                    if olid in v36_1b_reopen:
                        continue
                    ol = osm_links[olid]
                    if ol[7] not in ("forward", "backward") or ol[12] != 0 or ol[13] != 0:
                        continue
                    if ol[5] not in ("local", "lane", "alley", "collector") or ol[6] != "normal":
                        continue
                    if ol[9] != 1 or ol[10] != 1 or ol[11] != 1:
                        continue
                    if not _names_compat(ol[3], rl[3]):
                        continue
                    ol_brg = ol[16] if ol[7] == "forward" else (ol[16] + 180.0) % 360.0
                    if _ang_diff(ol_brg, car_ok_brg) > 22.0:
                        continue
                    omid = ol[17][len(ol[17]) // 2]
                    if _poly_dist_m(omid, rl[16]) > 9.0:
                        continue
                    # Guard: ZERO parallel opposite OSM oneway of compatible name within 35m
                    ogx, ogy = int(omid[0] * 1000), int(omid[1] * 1000)
                    has_par_opp = False
                    for ddx in (-1, 0, 1):
                        for ddy in (-1, 0, 1):
                            for o2id in osm_ow_grid.get((ogx + ddx, ogy + ddy), ()):
                                if o2id == olid:
                                    continue
                                o2 = osm_links[o2id]
                                if o2[12] != 0 or o2[13] != 0:
                                    continue
                                o2_brg = o2[16] if o2[7] == "forward" else (o2[16] + 180.0) % 360.0
                                if _ang_diff(o2_brg, (ol_brg + 180.0) % 360.0) <= 25.0 and _names_compat(ol[3], o2[3]):
                                    if _poly_dist_m(omid, o2[17]) <= 35.0:
                                        has_par_opp = True
                                        break
                            if has_par_opp:
                                break
                        if has_par_opp:
                            break
                    if has_par_opp:
                        continue
                    # Guard: ZERO Reference oneway matching this link within 18m
                    has_ref_ow = False
                    for ddx in (-1, 0, 1):
                        for ddy in (-1, 0, 1):
                            for r2id in ref_grid.get((ogx + ddx, ogy + ddy), ()):
                                r2 = ref_links[r2id]
                                if r2[6] in ("forward", "backward") and r2[11] == 0 and r2[12] == 0 and r2[8] == 1:
                                    if min(_ang_diff(ol_brg, r2[15]), _ang_diff(ol_brg, (r2[15] + 180.0) % 360.0)) <= 25.0:
                                        if _poly_dist_m(omid, r2[16]) <= 18.0:
                                            has_ref_ow = True
                                            break
                            if has_ref_ow:
                                break
                        if has_ref_ow:
                            break
                    if has_ref_ow:
                        continue
                    v36_1b_reopen[olid] = (ol[7], ol[3], f"{ol[5]}/{ol[6]}")

    for olid in v36_1b_reopen:
        osm_links[olid][7] = "both"

    print(f"[HardenV36] [V36-1B] Car-Only One-Way streets reopened to both={len(v36_1b_reopen):,} ({time.time()-t0:.1f}s)", flush=True)

    # ------------------------------------------------------------------
    # [V36-2] Expressway `freeway_ramp` BigBike access restoration (with endpoint reachability guard!)
    # ------------------------------------------------------------------
    bb_ramp_cands: dict[int, tuple] = {}
    for lid, o in osm_links.items():
        if o[6] != "freeway_ramp" or o[9] != 1 or o[10] != 0 or o[7] == "closed":
            continue
        if o[5] == "freeway" or "國道" in o[3]:
            continue
        s3 = _sample3(o[17])
        bo = o[16]
        bb1_votes = 0
        bb0_hit = False
        for sp in s3:
            gx, gy = int(sp[0] * 1000), int(sp[1] * 1000)
            got1 = False
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rlid in ref_grid.get((gx + dx, gy + dy), ()):
                        rl = ref_links[rlid]
                        if rl[12] != o[13] or rl[6] == "closed" or rl[8] == 0:
                            continue
                        if min(_ang_diff(bo, rl[15]), _ang_diff(bo, (rl[15] + 180.0) % 360.0)) > 25.0:
                            continue
                        d = _poly_dist_m(sp, rl[16])
                        if d <= 10.0 and rl[9] == 0:
                            bb0_hit = True
                            break
                        if d <= 12.0 and rl[9] == 1:
                            got1 = True
                    if bb0_hit:
                        break
                if bb0_hit:
                    break
            if bb0_hit:
                break
            if got1:
                bb1_votes += 1
        if (not bb0_hit) and bb1_votes >= 2:
            bb_ramp_cands[lid] = (lid, o[3], f"{o[5]}/{o[6]}", o[8])

    # Iterative BigBike endpoint reachability prune: every restored ramp must have in_bb>=1 at entry AND out_bb>=1 at exit!
    v36_2_bb_restored = dict(bb_ramp_cands)
    for _ in range(10):
        bad = set()
        for lid in list(v36_2_bb_restored.keys()):
            o = osm_links[lid]
            en = o[1] if o[7] == "forward" else o[2]
            ex = o[2] if o[7] == "forward" else o[1]
            # Check incoming BB at entry (excluding self) and outgoing BB at exit (excluding self)
            has_in = False
            for alid in osm_node_adj[en]:
                if alid == lid:
                    continue
                ao = osm_links[alid]
                abb_eff = 1 if alid in v36_2_bb_restored else ao[10]
                if abb_eff == 1 and ao[7] != "closed":
                    if (ao[2] == en and ao[7] in ("forward", "both")) or (ao[1] == en and ao[7] in ("backward", "both")):
                        has_in = True
                        break
            has_out = False
            for alid in osm_node_adj[ex]:
                if alid == lid:
                    continue
                ao = osm_links[alid]
                abb_eff = 1 if alid in v36_2_bb_restored else ao[10]
                if abb_eff == 1 and ao[7] != "closed":
                    if (ao[1] == ex and ao[7] in ("forward", "both")) or (ao[2] == ex and ao[7] in ("backward", "both")):
                        has_out = True
                        break
            if not (has_in and has_out):
                bad.add(lid)
        if not bad:
            break
        for lid in bad:
            v36_2_bb_restored.pop(lid, None)

    for lid in v36_2_bb_restored:
        osm_links[lid][10] = 1

    print(f"[HardenV36] [V36-2] expressway ramp BigBike restored: raw={len(bb_ramp_cands)}, safe={len(v36_2_bb_restored)} ({time.time()-t0:.1f}s)", flush=True)

    # ------------------------------------------------------------------
    # [V36-3] Remaining fixable Car dead-end & collision node healing
    # ------------------------------------------------------------------
    MOTO_NAME_KW = ("機車", "機慢車", "自行車", "單車", "步道", "人行")

    def _node_io_v36(nd: int):
        in_c, out_c, in_s0, out_s0, has_car0 = [], [], [], [], False
        for alid in osm_node_adj[nd]:
            o = osm_links[alid]
            ow = o[7]
            if ow == "closed":
                continue
            can_in = (o[2] == nd and ow in ("forward", "both")) or (o[1] == nd and ow in ("backward", "both"))
            can_out = (o[1] == nd and ow in ("forward", "both")) or (o[2] == nd and ow in ("backward", "both"))
            if o[9] == 1:
                if can_in:
                    in_c.append(alid)
                if can_out:
                    out_c.append(alid)
            else:
                has_car0 = True
                if o[11] == 1:
                    if can_in:
                        in_s0.append(alid)
                    if can_out:
                        out_s0.append(alid)
        return in_c, out_c, in_s0, out_s0, has_car0

    def _ref_confirms_both_only(o: list) -> bool:
        s3 = _sample3(o[17])
        bo = o[16]
        both_votes = 0
        for sp in s3:
            gx, gy = int(sp[0] * 1000), int(sp[1] * 1000)
            got_both = False
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rlid in ref_grid.get((gx + dx, gy + dy), ()):
                        rl = ref_links[rlid]
                        if rl[11] != o[12] or rl[12] != o[13] or rl[6] == "closed" or rl[8] == 0:
                            continue
                        if min(_ang_diff(bo, rl[15]), _ang_diff(bo, (rl[15] + 180.0) % 360.0)) > 25.0:
                            continue
                        d = _poly_dist_m(sp, rl[16])
                        if rl[6] in ("forward", "backward") and d <= 14.0 and _names_compat(o[3], rl[3]):
                            return False
                        if rl[6] == "both" and d <= 12.0 and _names_compat(o[3], rl[3]):
                            got_both = True
            if got_both:
                both_votes += 1
        return both_votes >= 2

    v36_3ab_reopen_both: dict[int, tuple] = {}
    for nd in list(osm_node_adj.keys()):
        in_c, out_c, in_s0, out_s0, has_car0 = _node_io_v36(nd)
        # [3A] Collision nodes: in_car==0, out_car>=2 OR out_car==0, in_car>=2
        if (len(in_c) == 0 and len(out_c) >= 2) or (len(out_c) == 0 and len(in_c) >= 2):
            cands = out_c if len(in_c) == 0 else in_c
            for lid in cands:
                if lid in v36_3ab_reopen_both:
                    continue
                o = osm_links[lid]
                if o[7] in ("forward", "backward") and o[5] in ("local", "lane", "alley", "collector", "minor_road") and o[6] == "normal" and o[12] == 0 and o[13] == 0:
                    if _ref_confirms_both_only(o):
                        o[7] = "both"
                        v36_3ab_reopen_both[lid] = ("3A_collision", lid, o[3], f"{o[5]}/{o[6]}", o[8])
        # [3B] Moto/bikeway dead-end: sole Car one-way link meeting car=0 links when Reference confirms 'both'
        elif ((len(in_c) == 1 and len(out_c) == 0) or (len(out_c) == 1 and len(in_c) == 0)) and has_car0:
            lid = in_c[0] if len(in_c) == 1 else out_c[0]
            if lid not in v36_3ab_reopen_both:
                o = osm_links[lid]
                if o[7] in ("forward", "backward") and o[5] in ("lane", "alley", "local") and o[6] == "normal" and o[12] == 0 and o[13] == 0:
                    if _ref_confirms_both_only(o):
                        o[7] = "both"
                        v36_3ab_reopen_both[lid] = ("3B_moto_deadend_both", lid, o[3], f"{o[5]}/{o[6]}", o[8])

    v36_3c_demoted: dict[int, tuple] = {}
    # [3C-i] Short (<=25m) one-way lane/alley spur feeding into car=0,sc=1 node with healthy opposite end
    for nd in list(osm_node_adj.keys()):
        in_c, out_c, in_s0, out_s0, _ = _node_io_v36(nd)
        if len(in_c) == 1 and len(out_c) == 0 and len(out_s0) >= 1:
            lid, is_into = in_c[0], True
        elif len(out_c) == 1 and len(in_c) == 0 and len(in_s0) >= 1:
            lid, is_into = out_c[0], False
        else:
            continue
        o = osm_links[lid]
        if o[7] in ("forward", "backward") and o[5] in ("lane", "alley") and o[11] == 1 and o[8] <= 25:
            other = o[1] if (o[2] == nd) else o[2]
            o_in, o_out, _, _, _ = _node_io_v36(other)
            rem_in = len(o_in) - (0 if is_into else 1)
            rem_out = len(o_out) - (1 if is_into else 0)
            if (rem_in >= 1 and rem_out >= 1) or (rem_in == 0 and rem_out == 0):
                o[9] = 0
                o[10] = 0
                v36_3c_demoted[lid] = ("3Ci_short_spur", lid, o[3], f"{o[5]}/{o[6]}", o[8])

    # [3C-ii] Unreachable <=3-link (<=400m) lane/slow_lane exit chain starting solely from a moto-named car=0,sc=1 link
    for nd in list(osm_node_adj.keys()):
        in_c, out_c, in_s0, out_s0, _ = _node_io_v36(nd)
        if not (len(in_c) == 0 and len(out_c) == 1 and len(in_s0) >= 1):
            continue
        if not any(any(k in osm_links[m][3] for k in MOTO_NAME_KW) for m in in_s0):
            continue
        chain = []
        tot_m = 0
        cur_lid = out_c[0]
        cur_nd = nd
        ok_chain = False
        for _ in range(3):
            co = osm_links[cur_lid]
            if co[7] not in ("forward", "backward") or co[11] != 1 or co[5] != "lane" or co[6] not in ("slow_lane", "normal"):
                break
            if tot_m + co[8] > 400:
                break
            nxt_nd = co[2] if co[1] == cur_nd else co[1]
            chain.append(cur_lid)
            tot_m += co[8]
            n_in, n_out, _, _, _ = _node_io_v36(nxt_nd)
            rem_in = len(n_in) - 1
            if rem_in >= 1 and len(n_out) >= 1:
                ok_chain = True
                break
            elif rem_in == 0 and len(n_out) == 1 and n_out[0] not in chain:
                cur_lid = n_out[0]
                cur_nd = nxt_nd
            else:
                break
        if ok_chain and chain:
            for clid in chain:
                co = osm_links[clid]
                co[9] = 0
                co[10] = 0
                v36_3c_demoted[clid] = ("3Cii_moto_exit_chain", clid, co[3], f"{co[5]}/{co[6]}", co[8])

    print(
        f"[HardenV36] [V36-3] dead/collision nodes healed: reopened_both={len(v36_3ab_reopen_both)}, demoted={len(v36_3c_demoted)} ({time.time()-t0:.1f}s)",
        flush=True,
    )

    # ------------------------------------------------------------------
    # Load existing OSM TRs (excluding prior migrated_v36* for idempotency) + remember prior V36-1B s_rev links
    # ------------------------------------------------------------------
    prior_v36_1b_srev: dict[int, int] = {}
    for (lp,) in ocon.execute(
        "SELECT link_path FROM turn_restrictions WHERE source='migrated_v36' AND applies_car=1 AND applies_bigbike=0 AND applies_scooter=0"
    ):
        toks_p = [int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit()]
        if len(toks_p) == 2:
            prior_v36_1b_srev[abs(toks_p[1])] = toks_p[1]

    all_osm_trs = ocon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source "
        "FROM turn_restrictions WHERE source NOT IN ('migrated_v36', 'migrated_v36_exit')"
    ).fetchall()

    # ------------------------------------------------------------------
    # [V36-1A] 24/7 `cbs=(1,0,0)` BigBike parity & [V36-4B] tight-proximity timed `cbs=(1,0,0)` refinement
    # ------------------------------------------------------------------
    upd_247_bb0: list[int] = []
    upd_247_bb0_samples: list[tuple] = []
    upd_timed_bb0_v36: list[int] = []
    upd_timed_bb0_samples: list[tuple] = []

    for r in all_osm_trs:
        rid, rtype, lp, ac, abb, asc, days, tws, src = r
        if int(ac or 0) != 1 or int(abb or 0) != 1 or int(asc or 0) != 0:
            continue
        toks = [int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2:
            continue
        l0 = osm_links.get(abs(toks[0]))
        l1 = osm_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[17][-1] if f0 else l0[17][0]
        ab = l0[15] if f0 else (l0[14] + 180.0) % 360.0
        db = l1[14] if f1 else (l1[15] + 180.0) % 360.0
        gx, gy = int(jx * 500), int(jy * 500)
        if _is_perm(days, tws, osm_ad_wids):
            # [V36-1A]: skip freeway/expressway/freeway_ramp endpoints where BigBike is irrelevant or banned on link
            if l0[10] != 1 or l1[10] != 1:
                continue
            if l0[5] in ("freeway", "expressway") or l1[5] in ("freeway", "expressway") or "freeway_ramp" in (l0[6], l1[6]):
                continue
            matched = []
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rec in ref_perm_tr_grid.get((gx + dx, gy + dy), ()):
                        if rec[4] == l0[12] and rec[5] == l0[13] and rec[6] == l1[12] and rec[7] == l1[13] and rec[8] == 1:
                            if _hav_m((jx, jy), (rec[0], rec[1])) <= 35.0 and _ang_diff(ab, rec[2]) <= 28.0 and _ang_diff(db, rec[3]) <= 28.0:
                                matched.append((rec[8], rec[9], rec[10]))
            if matched and all(m == (1, 0, 0) for m in matched):
                upd_247_bb0.append(rid)
                if len(upd_247_bb0_samples) < 15:
                    upd_247_bb0_samples.append((rid, src, l0[3], l1[3], f"{l0[5]}/{l0[6]}->{l1[5]}/{l1[6]}"))
        else:
            # [V36-4B]: tight-proximity (<=18m, <=18deg, compatible names) timed cbs=(1,0,0) refinement
            matched = []
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for rec in ref_timed_tr_grid.get((gx + dx, gy + dy), ()):
                        if rec[4] == l0[12] and rec[5] == l0[13] and rec[6] == l1[12] and rec[7] == l1[13] and rec[8] == 1:
                            if _hav_m((jx, jy), (rec[0], rec[1])) <= 18.0 and _ang_diff(ab, rec[2]) <= 18.0 and _ang_diff(db, rec[3]) <= 18.0:
                                if _names_compat(l0[3], rec[11]) and _names_compat(l1[3], rec[12]):
                                    matched.append((rec[8], rec[9], rec[10]))
            if matched and all(m == (1, 0, 0) for m in matched):
                upd_timed_bb0_v36.append(rid)
                if len(upd_timed_bb0_samples) < 15:
                    upd_timed_bb0_samples.append((rid, src, l0[3], l1[3], days, tws))

    print(
        f"[HardenV36] [V36-1A/4B] BigBike cbs=100 restored: 24/7={len(upd_247_bb0):,}, timed_tight={len(upd_timed_bb0_v36):,} ({time.time()-t0:.1f}s)",
        flush=True,
    )

    # ------------------------------------------------------------------
    # [V36-4A] Purge `source='osm'` `days='all'` timed TRs shadowed by a `migrated*` specific-days timed TR
    # ------------------------------------------------------------------
    mig_spec_timed: dict[tuple[int, int], list[tuple]] = defaultdict(list)
    mig_spec_by_path: set[tuple[int, ...]] = set()
    for r in all_osm_trs:
        rid, rtype, lp, ac, abb, asc, days, tws, src = r
        if not str(src or "").startswith("migrated"):
            continue
        if _is_perm(days, tws, osm_ad_wids):
            continue
        if not days or days == "all":
            continue
        toks = tuple(int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit())
        if len(toks) < 2:
            continue
        mig_spec_by_path.add(toks)
        l0 = osm_links.get(abs(toks[0]))
        l1 = osm_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[17][-1] if f0 else l0[17][0]
        ab = l0[15] if f0 else (l0[14] + 180.0) % 360.0
        db = l1[14] if f1 else (l1[15] + 180.0) % 360.0
        mig_spec_timed[(int(jx * 500), int(jy * 500))].append((jx, jy, ab, db, int(ac or 0), int(asc or 0)))

    del_osm_timed_shadow: list[int] = []
    del_osm_timed_samples: list[tuple] = []
    for r in all_osm_trs:
        rid, rtype, lp, ac, abb, asc, days, tws, src = r
        if src != "osm" or _is_perm(days, tws, osm_ad_wids):
            continue
        if days and days != "all":
            continue
        toks = tuple(int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit())
        if len(toks) < 2:
            continue
        hit = toks in mig_spec_by_path
        l0 = osm_links.get(abs(toks[0]))
        l1 = osm_links.get(abs(toks[-1]))
        if not hit and l0 and l1:
            f0, f1 = toks[0] > 0, toks[-1] > 0
            jx, jy = l0[17][-1] if f0 else l0[17][0]
            ab = l0[15] if f0 else (l0[14] + 180.0) % 360.0
            db = l1[14] if f1 else (l1[15] + 180.0) % 360.0
            gx, gy = int(jx * 500), int(jy * 500)
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for mx, my, mab, mdb, mac, masc in mig_spec_timed.get((gx + dx, gy + dy), ()):
                        if mac == int(ac or 0) and masc == int(asc or 0):
                            if _hav_m((jx, jy), (mx, my)) <= 15.0 and _ang_diff(ab, mab) <= 20.0 and _ang_diff(db, mdb) <= 20.0:
                                hit = True
                                break
                    if hit:
                        break
                if hit:
                    break
        if hit:
            del_osm_timed_shadow.append(rid)
            if len(del_osm_timed_samples) < 15 and l0 and l1:
                del_osm_timed_samples.append((rid, l0[3], l1[3], days, tws))

    # ------------------------------------------------------------------
    # [V36-5] Purge diamond-interchange right-turn slip-lane phantom TRs in migrated_v34 / migrated_v35
    # ------------------------------------------------------------------
    # Build current OSM Car adjacency (after V36-1B / V36-3 updates!)
    osm_out_car: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    osm_out_sc: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    osm_in_car: dict[int, list[int]] = defaultdict(list)
    for lid, o in osm_links.items():
        if o[7] == "closed":
            continue
        if o[9] == 1:
            if o[7] in ("forward", "both"):
                osm_out_car[o[1]].append((+lid, o[2], o[8]))
                osm_in_car[o[2]].append(+lid)
            if o[7] in ("backward", "both"):
                osm_out_car[o[2]].append((-lid, o[1], o[8]))
                osm_in_car[o[1]].append(-lid)
        if o[11] == 1:
            if o[7] in ("forward", "both"):
                osm_out_sc[o[1]].append((+lid, o[2], o[8]))
            if o[7] in ("backward", "both"):
                osm_out_sc[o[2]].append((-lid, o[1], o[8]))

    # Build quick OSM perm-TR lookup before V36-5 so we can test whether OSM ALREADY has a parallel slip-lane bypass!
    osm_perm_car_paths: set[tuple[int, ...]] = set()
    for r in all_osm_trs:
        if int(r[3] or 0) == 1 and _is_perm(r[6], r[7], osm_ad_wids):
            toks_r = tuple(int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit())
            if len(toks_r) >= 2:
                osm_perm_car_paths.add(toks_r)

    def _has_short_unrestricted_bypass(
        grid_map, links_map, out_adj, prohib_paths, p_in, ab, t0, p_out, db, t1, max_d: float, max_len_m: int
    ) -> bool:
        def _near(pt, brg_t, tun, is_out):
            gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
            out = set()
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for lid_k in grid_map.get((gx + dx, gy + dy), ()):
                        lk = links_map[lid_k]
                        # Handle both ref_links (len 17: ow=6, car=8, tun=12, bd=13, ba=14, pts=16) and osm_links (len 18: ow=7, car=9, tun=13, bd=14, ba=15, pts=17)
                        is_osm_rec = (len(lk) == 18)
                        ow_k = lk[7] if is_osm_rec else lk[6]
                        car_k = lk[9] if is_osm_rec else lk[8]
                        tun_k = lk[13] if is_osm_rec else lk[12]
                        bd_k = lk[14] if is_osm_rec else lk[13]
                        ba_k = lk[15] if is_osm_rec else lk[14]
                        pts_k = lk[17] if is_osm_rec else lk[16]
                        if ow_k == "closed" or car_k == 0 or tun_k != tun:
                            continue
                        if _poly_dist_m(pt, pts_k) > max_d:
                            continue
                        fb = bd_k if is_out else ba_k
                        bb = ((ba_k + 180.0) % 360.0) if is_out else ((bd_k + 180.0) % 360.0)
                        if ow_k in ("forward", "both") and _ang_diff(brg_t, fb) <= 28.0:
                            out.add(+lid_k)
                        if ow_k in ("backward", "both") and _ang_diff(brg_t, bb) <= 28.0:
                            out.add(-lid_k)
            return out

        ins = _near(p_in, ab, t0, False)
        outs = _near(p_out, db, t1, True)
        if not ins or not outs:
            return False
        for s0 in ins:
            lk0 = links_map[abs(s0)]
            st_nd = lk0[2] if s0 > 0 else lk0[1]
            q = deque([(st_nd, [s0], 0)])
            vis = {st_nd}
            while q:
                u, path, dm = q.popleft()
                if len(path) >= max_hops:
                    continue
                for s_nxt, v_nd, seg_m in out_adj.get(u, ()):
                    if abs(s_nxt) == abs(path[-1]):
                        continue
                    np = path + [s_nxt]
                    blocked = False
                    for i in range(len(np)):
                        for j in range(i + 2, len(np) + 1):
                            if tuple(np[i:j]) in prohib_paths:
                                blocked = True
                                break
                        if blocked:
                            break
                    if blocked:
                        continue
                    if s_nxt in outs:
                        return True
                    if len(np) < max_hops and dm + seg_m <= max_len_m and v_nd not in vis:
                        vis.add(v_nd)
                        q.append((v_nd, np, dm + seg_m))
        return False

    del_ramp_slip_phantom: list[int] = []
    del_ramp_slip_samples: list[tuple] = []
    for r in all_osm_trs:
        rid, rtype, lp, ac, abb, asc, days, tws, src = r
        if src not in ("migrated_v34", "migrated_v35") or int(ac or 0) != 1 or not _is_perm(days, tws, osm_ad_wids):
            continue
        toks = [int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2:
            continue
        l0 = osm_links.get(abs(toks[0]))
        l1 = osm_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        if ("ramp" not in l0[6]) and ("ramp" not in l1[6]):
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        ab = l0[15] if f0 else (l0[14] + 180.0) % 360.0
        db = l1[14] if f1 else (l1[15] + 180.0) % 360.0
        p_in = _pt_along(l0[17], min(25.0, l0[8] * 0.45), from_end=f0)
        p_out = _pt_along(l1[17], min(25.0, l1[8] * 0.45), from_end=(not f1))
        # ONLY purge if Reference has a short unrestricted bypass (slip lane!) AND OSM has NO short unrestricted bypass!
        if _has_short_unrestricted_bypass(ref_grid, ref_links, ref_out_car, ref_prohib_car_paths, p_in, ab, l0[13], p_out, db, l1[13], max_d=28.0, max_len_m=140):
            if not _has_short_unrestricted_bypass(osm_grid, osm_links, osm_out_car, osm_perm_car_paths, p_in, ab, l0[13], p_out, db, l1[13], max_d=28.0, max_len_m=165):
                del_ramp_slip_phantom.append(rid)
                if len(del_ramp_slip_samples) < 25:
                    del_ramp_slip_samples.append((rid, src, f"{l0[3]}({l0[6]})", f"{l1[3]}({l1[6]})", round(_signed_turn(ab, db), 1), lp))

    print(
        f"[HardenV36] [V36-4A/5] purged TRs: osm_timed_shadow={len(del_osm_timed_shadow)}, ramp_slip_phantom={len(del_ramp_slip_phantom)} ({time.time()-t0:.1f}s)",
        flush=True,
    )

    # ------------------------------------------------------------------
    # Build active OSM TR index (reflecting deletes & BB0 updates) for insertions
    # ------------------------------------------------------------------
    del_set = set(del_osm_timed_shadow) | set(del_ramp_slip_phantom)
    upd_bb0_set = set(upd_247_bb0) | set(upd_timed_bb0_v36)
    osm_tr_by_path: dict[tuple[int, ...], list[tuple[int, int, int, bool]]] = defaultdict(list)
    for r in all_osm_trs:
        if r[0] in del_set:
            continue
        toks = tuple(int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit())
        if len(toks) >= 2:
            abb_eff = 0 if r[0] in upd_bb0_set else int(r[4] or 0)
            osm_tr_by_path[toks].append((int(r[3] or 0), abb_eff, int(r[5] or 0), _is_perm(r[6], r[7], osm_ad_wids)))

    def _path_has_tr(path: list[int], need_car: int, need_sc: int, perm_only: bool = False) -> bool:
        n = len(path)
        for i in range(n):
            for j in range(i + 2, n + 1):
                for ac, _, asc, is_p in osm_tr_by_path.get(tuple(path[i:j]), ()):
                    if perm_only and not is_p:
                        continue
                    if (need_car == 1 and ac == 1) or (need_car == 0 and need_sc == 1 and asc == 1):
                        return True
        return False

    # ------------------------------------------------------------------
    # Insert [V36-1B] 24/7 `cbs=(1,0,0)` Car-blocking TRs on BOTH EVERY incoming turn INTO s_rev (entry_nd)
    # AND EVERY outgoing turn EXITING s_rev (exit_nd) — 100% matching Reference so mid-block Car starts
    # cannot drive wrong-way out of a Car-Only One-Way street either!
    # ------------------------------------------------------------------
    ins_v36_1b_trs: list[tuple[str, str, int, int, int, str, str, str]] = []
    ins_v36_1b_exit_trs: list[tuple[str, str, int, int, int, str, str, str]] = []
    ins_seen: set[tuple[int, ...]] = set()
    all_1b_srev: dict[int, int] = dict(prior_v36_1b_srev)
    for olid, (orig_ow, oname, ocf) in v36_1b_reopen.items():
        all_1b_srev[olid] = -olid if orig_ow == "forward" else +olid

    for olid, s_rev in all_1b_srev.items():
        o = osm_links.get(olid)
        if not o or o[7] != "both":
            continue
        entry_nd = o[1] if s_rev > 0 else o[2]
        exit_nd = o[2] if s_rev > 0 else o[1]
        for s_in in osm_in_car.get(entry_nd, ()):
            if abs(s_in) == olid:
                continue
            ptup = (s_in, s_rev)
            if ptup in ins_seen or _path_has_tr([s_in, s_rev], 1, 0, perm_only=True):
                continue
            lp_str = f"{'+' if s_in > 0 else ''}{s_in},{'+' if s_rev > 0 else ''}{s_rev}"
            ins_seen.add(ptup)
            osm_tr_by_path[ptup].append((1, 0, 0, True))
            ins_v36_1b_trs.append(("no_path", lp_str, 1, 0, 0, "all", osm_all_day_wid, "migrated_v36"))
        for s_out, _, _ in osm_out_car.get(exit_nd, ()):
            if abs(s_out) == olid:
                continue
            ptup = (s_rev, s_out)
            if ptup in ins_seen or _path_has_tr([s_rev, s_out], 1, 0, perm_only=True):
                continue
            lp_str = f"{'+' if s_rev > 0 else ''}{s_rev},{'+' if s_out > 0 else ''}{s_out}"
            ins_seen.add(ptup)
            osm_tr_by_path[ptup].append((1, 0, 0, True))
            ins_v36_1b_exit_trs.append(("no_path", lp_str, 1, 0, 0, "all", osm_all_day_wid, "migrated_v36_exit"))

    # ------------------------------------------------------------------
    # [V36-4C] Recover missing Reference ramp-adjacent & straight (|tdeg|<25deg) TIMED TRs
    # ------------------------------------------------------------------
    def _match_osm_timed_v36(pt, brg, elev, tun, rname: str, need_car: int, need_sc: int, want_ramp: bool, is_out: bool, max_d=13.0, max_ang=22.0):
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        seen = set()
        res = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((gx + dx, gy + dy), ()):
                    if olid in seen:
                        continue
                    seen.add(olid)
                    ol = osm_links[olid]
                    if ol[13] != tun or ol[7] == "closed":
                        continue
                    if (not want_ramp) and ol[12] != elev:
                        continue
                    if need_car == 1 and ol[9] == 0:
                        continue
                    if need_car == 0 and need_sc == 1 and ol[11] == 0:
                        continue
                    if want_ramp:
                        if "ramp" not in ol[6]:
                            continue
                    else:
                        if ol[5] in ("freeway", "expressway") or "ramp" in ol[6]:
                            continue
                    d = _poly_dist_m(pt, ol[17])
                    if d > max_d:
                        continue
                    if (not want_ramp) and (not _names_compat(ol[3], rname)):
                        continue
                    fwd_brg = ol[14] if is_out else ol[15]
                    bwd_brg = ((ol[15] + 180.0) % 360.0) if is_out else ((ol[14] + 180.0) % 360.0)
                    if ol[7] in ("forward", "both") and _ang_diff(brg, fwd_brg) <= max_ang:
                        res.append((d, +olid, ol))
                    if ol[7] in ("backward", "both") and _ang_diff(brg, bwd_brg) <= max_ang:
                        res.append((d, -olid, ol))
        res.sort(key=lambda x: x[0])
        return res[:3]

    ins_v36_timed: list[tuple[str, str, int, int, int, str, str, str]] = []
    timed_seen: set[tuple[int, ...]] = set()
    timed_samples: list[tuple] = []

    for rrid, toks, ac, abb, asc, rdays, rtws, l0, l1, jx, jy, ab, db, tdeg, is_ramp_t in ref_timed_extra_trs:
        is_straight = abs(tdeg) < 25.0
        if is_straight and (l0[5] in ("fast_lane", "slow_lane", "divided_road") or l1[5] in ("fast_lane", "slow_lane", "divided_road")):
            continue
        if ac == 1 and (l0[5] == "fast_lane" or (not is_ramp_t and l0[10] == 0)):
            continue
        p_in = _pt_along(l0[16], min(20.0, l0[7] * 0.45), from_end=(toks[0] > 0))
        p_out = _pt_along(l1[16], min(20.0, l1[7] * 0.45), from_end=(toks[-1] < 0))
        md = 11.5 if is_straight else 13.0
        ma = 20.0 if is_straight else 22.0
        c_in = _match_osm_timed_v36(p_in, ab, l0[11], l0[12], l0[3], ac, asc, want_ramp=(l0[5] in RAMP_FORMS), is_out=False, max_d=md, max_ang=ma)
        c_out = _match_osm_timed_v36(p_out, db, l1[11], l1[12], l1[3], ac, asc, want_ramp=(l1[5] in RAMP_FORMS), is_out=True, max_d=md, max_ang=ma)
        if not c_in or not c_out:
            continue
        c_in = [x for x in c_in if x[0] <= c_in[0][0] + 4.5]
        c_out = [x for x in c_out if x[0] <= c_out[0][0] + 4.5]
        out_map = {x[1]: x[2] for x in c_out}
        adj = osm_out_car if ac == 1 else osm_out_sc
        for _, sin, lin in c_in:
            if ac == 1 and lin[6] == "fast_lane":
                continue
            osm_ab = lin[15] if sin > 0 else (lin[14] + 180.0) % 360.0
            start_nd = lin[2] if sin > 0 else lin[1]
            found_path = None
            q = deque([(start_nd, [sin], 0.0)])
            vis = {start_nd}
            max_hops = 3 if is_straight else 4
            while q:
                u, path, dm = q.popleft()
                if len(path) >= max_hops:
                    continue
                for sout, nxt, seg_m in adj.get(u, ()):
                    if abs(sout) == abs(path[-1]):
                        continue
                    if sout in out_map:
                        lout = out_map[sout]
                        osm_db = lout[14] if sout > 0 else (lout[15] + 180.0) % 360.0
                        osm_tdeg = _signed_turn(osm_ab, osm_db)
                        tol = 18.0 if is_straight else 24.0
                        if abs(osm_tdeg - tdeg) <= tol and (is_straight or (osm_tdeg * tdeg > 0)):
                            found_path = path + [sout]
                            break
                    if len(path) < max_hops - 1 and dm + seg_m <= (28.0 if is_straight else 50.0) and nxt not in vis:
                        lseg = osm_links[abs(sout)]
                        ep_pt = lseg[17][-1] if sout > 0 else lseg[17][0]
                        if _hav_m((jx, jy), ep_pt) <= (35.0 if is_straight else 48.0):
                            vis.add(nxt)
                            q.append((nxt, path + [sout], dm + seg_m))
                if found_path:
                    break
            if not found_path:
                continue
            ptup = tuple(found_path)
            if ptup in timed_seen or _path_has_tr(found_path, ac, asc, perm_only=False):
                continue
            o_days = fix_migrated_weekday_shift(rdays)
            o_tws = _map_ref_tws(rtws)
            if not o_tws:
                continue
            lp_str = ",".join(f"+{x}" if x > 0 else str(x) for x in found_path)
            timed_seen.add(ptup)
            osm_tr_by_path[ptup].append((ac, abb, asc, False))
            ins_v36_timed.append(("no_path", lp_str, ac, abb, asc, o_days, o_tws, "migrated_v36"))
            if len(timed_samples) < 20:
                timed_samples.append((l0[3], l1[3], round(tdeg, 1), f"cbs={ac}{abb}{asc}", o_days, o_tws, lp_str))

    print(
        f"[HardenV36] [V36-1B/4C] new TRs: car_only_ow_entry_guards={len(ins_v36_1b_trs):,}, exit_guards={len(ins_v36_1b_exit_trs):,}, extra_timed={len(ins_v36_timed):,} ({time.time()-t0:.1f}s)",
        flush=True,
    )

    all_ins_v36 = ins_v36_1b_trs + ins_v36_1b_exit_trs + ins_v36_timed
    all_reopen_both = list(v36_1b_reopen.keys()) + list(v36_3ab_reopen_both.keys())
    all_upd_bb0 = upd_247_bb0 + upd_timed_bb0_v36
    all_del_trs = del_osm_timed_shadow + del_ramp_slip_phantom

    if not dry_run:
        ocon.execute("DELETE FROM turn_restrictions WHERE source IN ('migrated_v36', 'migrated_v36_exit')")
        if new_osm_tws:
            ocon.executemany(
                "INSERT INTO time_windows (window_id, date_from, date_to, time_from, time_to) VALUES (?,?,?,?,?)",
                new_osm_tws,
            )
        if all_reopen_both:
            ocon.executemany("UPDATE road_links SET oneway='both' WHERE link_id=?", [(k,) for k in all_reopen_both])
        if v36_2_bb_restored:
            ocon.executemany("UPDATE road_links SET allow_bigbike=1 WHERE link_id=?", [(k,) for k in v36_2_bb_restored])
        if v36_3c_demoted:
            ocon.executemany("UPDATE road_links SET allow_car=0, allow_bigbike=0 WHERE link_id=?", [(k,) for k in v36_3c_demoted])
        if all_del_trs:
            ocon.executemany("DELETE FROM turn_restrictions WHERE restriction_id=?", [(r,) for r in all_del_trs])
        if all_upd_bb0:
            ocon.executemany("UPDATE turn_restrictions SET applies_bigbike=0 WHERE restriction_id=?", [(r,) for r in all_upd_bb0])
        if all_ins_v36:
            ocon.executemany(
                "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) VALUES (?,?,?,?,?,?,?,?)",
                all_ins_v36,
            )
        ocon.commit()
        ocon.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        ocon.execute("PRAGMA journal_mode=DELETE")

    ocon.close()
    lcon.close()
    res = {
        "dry_run": dry_run,
        "v36_1a_24x7_bigbike_cbs100_restored": len(upd_247_bb0),
        "v36_1b_car_only_oneway_reopened_both": len(all_1b_srev),
        "v36_1b_car_only_oneway_cbs100_entry_guards": len(ins_v36_1b_trs),
        "v36_1b_car_only_oneway_cbs100_exit_guards": len(ins_v36_1b_exit_trs),
        "v36_2_expressway_ramp_bigbike_restored": len(v36_2_bb_restored),
        "v36_3ab_dead_collision_reopened_both": len(v36_3ab_reopen_both),
        "v36_3c_dead_moto_spurs_chains_demoted": len(v36_3c_demoted),
        "v36_4a_osm_timed_days_shadow_purged": len(del_osm_timed_shadow),
        "v36_4b_timed_bigbike_cbs100_tight_restored": len(upd_timed_bb0_v36),
        "v36_4c_ramp_and_straight_timed_recovered": len(ins_v36_timed),
        "v36_5_ramp_slip_lane_phantoms_purged": len(del_ramp_slip_phantom),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[HardenV36] Done in {res['elapsed_sec']}s: {json.dumps(res, ensure_ascii=False)}", flush=True)
    if dry_run:
        print("  [DryRun] V36-1A 24/7 BB0:", upd_247_bb0_samples[:12], flush=True)
        print("  [DryRun] V36-1B Reopened:", list(v36_1b_reopen.items())[:15], flush=True)
        print("  [DryRun] V36-2 BB Ramps:", list(v36_2_bb_restored.values())[:20], flush=True)
        print("  [DryRun] V36-3AB Dead Reopen:", list(v36_3ab_reopen_both.values())[:15], flush=True)
        print("  [DryRun] V36-3C Dead Demote:", list(v36_3c_demoted.values())[:15], flush=True)
        print("  [DryRun] V36-4A Timed Shadow:", del_osm_timed_samples[:15], flush=True)
        print("  [DryRun] V36-4B Timed Tight BB0:", upd_timed_bb0_samples[:15], flush=True)
        print("  [DryRun] V36-4C Timed Extra:", timed_samples[:20], flush=True)
        print("  [DryRun] V36-5 Ramp Slip Phantoms:", del_ramp_slip_samples[:20], flush=True)
    return res


def harden_v37_in_gpkg(gpkg_path: str, legacy_path: str, dry_run: bool = False) -> dict:
    """All-22-Counties Plan-B Zero-Filter Exhaustive-Audit Island-Wide v37 Hardening (zero overfitting, idempotent):
    1. [V37-1] Island-wide Tarjan SCC multi-node one-way trap healing (flip REF-inverted / reopen REF-both)
       + deg=1 public-street one-way cul-de-sac stub healing (REF-both).
    2. [V37-2] Single-carriageway local/lane/alley strict 3-point missing & inverted one-way alignment
       (strict zero-parallel-road, zero-new-dead-end, zero-new-SCC-trap guards).
    3. [V37-3] Island-wide genuine missing 24/7 turn restriction recovery (covering local/lane/alley + major,
       guarded by Reference no-short-unrestricted-bypass invariant so fast-lane/Y-junction/slip-lane TRs never splash).
    4. [V37-4] Over-migrated Y-junction / slip-lane 24/7 TR phantom purge (purges migrated* 24/7 TRs where Reference
       has a <=115m unrestricted bypass AND OSM has no <=150m bypass, e.g. Kinmen 蘭洋路).
    5. [V37-5] Remaining local/lane/alley & major timed TR recovery (with Reference bypass guard) + tight cbs=(1,0,0) BigBike polish.
    6. [V37-6] Stale/orphaned scooter_two_stage_turns cleanup (illegal dir/access or >60m from any un-flipped Reference hook endpoint).
    """
    t0 = time.time()
    from collections import defaultdict, deque, Counter

    ocon = sqlite3.connect(gpkg_path)
    lcon = sqlite3.connect(f"file:{legacy_path}?mode=ro", uri=True)
    if not dry_run:
        ocon.execute("PRAGMA journal_mode=WAL")
        ocon.execute("PRAGMA synchronous=NORMAL")

    def _dec_ls(blob: bytes) -> list[tuple[float, float]]:
        if not blob or len(blob) < 16:
            return []
        off = skip_gpkg_hdr(blob)
        if off + 9 > len(blob):
            return []
        bo = "<" if blob[off] == 1 else ">"
        if (struct.unpack_from(bo + "I", blob, off + 1)[0] & 0xFF) != 2:
            return []
        npts = struct.unpack_from(bo + "I", blob, off + 5)[0]
        if npts < 2 or off + 9 + npts * 16 > len(blob):
            return []
        return [struct.unpack_from(bo + "2d", blob, off + 9 + i * 16) for i in range(npts)]

    def _hav_m(p0, p1) -> float:
        return math.hypot((p1[0] - p0[0]) * 101700.0, (p1[1] - p0[1]) * 110750.0)

    def _brg(p, q) -> float:
        return (math.degrees(math.atan2((q[0] - p[0]) * 101700.0, (q[1] - p[1]) * 110750.0)) + 360.0) % 360.0

    def _ang_diff(a: float, b: float) -> float:
        d = abs(a - b) % 360.0
        return 360.0 - d if d > 180.0 else d

    def _signed_turn(bi: float, bo: float) -> float:
        return (bo - bi + 540.0) % 360.0 - 180.0

    def _pt_along(pts: list[tuple[float, float]], dm: float, from_end: bool = False) -> tuple[float, float]:
        arr = pts[::-1] if from_end else pts
        acc = 0.0
        for i in range(len(arr) - 1):
            d = _hav_m(arr[i], arr[i + 1])
            if acc + d >= dm and d > 1e-4:
                t = (dm - acc) / d
                return (arr[i][0] + t * (arr[i + 1][0] - arr[i][0]), arr[i][1] + t * (arr[i + 1][1] - arr[i][1]))
            acc += d
        return arr[-1]

    def _sample3(pts: list[tuple[float, float]]) -> list[tuple[float, float]]:
        tot = sum(_hav_m(pts[i], pts[i + 1]) for i in range(len(pts) - 1))
        if tot < 1e-3:
            return [pts[0], pts[0], pts[-1]]
        return [_pt_along(pts, tot * f, False) for f in (0.25, 0.50, 0.75)]

    def _end_brgs(pts: list[tuple[float, float]]) -> tuple[float, float]:
        chord = _hav_m(pts[0], pts[-1])
        d = min(20.0, max(5.0, chord * 0.45))
        return _brg(pts[0], _pt_along(pts, d, False)), _brg(_pt_along(pts, d, True), pts[-1])

    def _poly_dist_m(pt, poly) -> float:
        px, py = pt
        best = 1e9
        for i in range(len(poly) - 1):
            ax, ay = poly[i]
            bx, by = poly[i + 1]
            dx, dy = (bx - ax) * 101700.0, (by - ay) * 110750.0
            l2 = dx * dx + dy * dy
            if l2 < 1e-6:
                d = math.hypot((px - ax) * 101700.0, (py - ay) * 110750.0)
            else:
                t = max(0.0, min(1.0, ((px - ax) * 101700.0 * dx + (py - ay) * 110750.0 * dy) / l2))
                d = math.hypot((px - ax) * 101700.0 - t * dx, (py - ay) * 110750.0 - t * dy)
            if d < best:
                best = d
        return best

    def _is_perm(days: str | None, tws: str | None, ad_set: set[str]) -> bool:
        if days and days not in ("all", ""):
            return False
        wids = [w.strip() for w in str(tws or "").split(",") if w.strip()]
        return (not wids) or all(w in ad_set for w in wids)

    def _names_compat(a: str, b: str) -> bool:
        if not a or not b:
            return True
        na = norm_road_name(a)
        nb = norm_road_name(b)
        if not na or not nb:
            return True
        return na[:2] == nb[:2] or na in nb or nb in na

    print(f"[HardenV37] Loading OSM & Reference networks (dry_run={dry_run})...", flush=True)
    osm_tw_map: dict[tuple[str, str, str, str], int] = {}
    max_osm_wid = 0
    osm_ad_wids: set[str] = set()
    for wid, df, dt, tf, tt in ocon.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"):
        osm_tw_map[(df or "", dt or "", tf or "", tt or "")] = int(wid)
        if int(wid) > max_osm_wid:
            max_osm_wid = int(wid)
        if tf == "00:00" and tt in ("23:59", "24:00"):
            osm_ad_wids.add(str(wid))
    osm_all_day_wid = "26" if "26" in osm_ad_wids else (next(iter(osm_ad_wids), "26"))

    ref_tw_by_id: dict[str, tuple[str, str, str, str]] = {}
    ref_ad_wids: set[str] = set()
    for wid, df, dt, tf, tt in lcon.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows"):
        ref_tw_by_id[str(wid)] = (df or "", dt or "", tf or "", tt or "")
        if tf == "00:00" and tt in ("23:59", "24:00"):
            ref_ad_wids.add(str(wid))

    new_osm_tws: list[tuple[int, str, str, str, str]] = []

    def _map_ref_tws(rtws: str | None) -> str:
        nonlocal max_osm_wid
        out = []
        for w in [x.strip() for x in str(rtws or "").split(",") if x.strip()]:
            spec = ref_tw_by_id.get(w)
            if not spec:
                continue
            owid = osm_tw_map.get(spec)
            if owid is None:
                max_osm_wid += 1
                owid = max_osm_wid
                osm_tw_map[spec] = owid
                new_osm_tws.append((owid, spec[0], spec[1], spec[2], spec[3]))
            out.append(str(owid))
        return ",".join(out)

    # Load OSM road_links:
    # [0:lid, 1:fn, 2:tn, 3:name, 4:rref, 5:cls, 6:form, 7:ow, 8:len, 9:car, 10:bb, 11:sc, 12:elev, 13:tun, 14:bd, 15:ba, 16:bc, 17:pts]
    osm_links: dict[int, list] = {}
    osm_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    osm_ow_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    osm_node_adj: dict[int, list[int]] = defaultdict(list)

    for row in ocon.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[14])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[7] or "both"
        car, bb, sc = int(row[9] or 0), int(row[10] or 0), int(row[11] or 0)
        rec = [
            row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", row[6] or "",
            ow, int(row[8] or 0), car, bb, sc, int(row[12] or 0), int(row[13] or 0), bd, ba, bc, pts,
        ]
        osm_links[row[0]] = rec
        osm_node_adj[row[1]].append(row[0])
        osm_node_adj[row[2]].append(row[0])
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    osm_grid[(gx, gy)].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        osm_ow_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    osm_grid[c].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        osm_ow_grid[c].append(row[0])

    # Load Reference road_links:
    # (0:lid, 1:fn, 2:tn, 3:name, 4:cls, 5:form, 6:ow, 7:len, 8:car, 9:bb, 10:sc, 11:elev, 12:tun, 13:bd, 14:ba, 15:bc, 16:pts)
    ref_links: dict[int, tuple] = {}
    ref_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    ref_ow_grid: dict[tuple[int, int], list[int]] = defaultdict(list)
    ref_out_car: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    ref_out_sc: dict[int, list[tuple[int, int, int]]] = defaultdict(list)

    for row in lcon.execute(
        "SELECT link_id, from_node, to_node, name, road_class, road_form, oneway, "
        "length_m, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, geom FROM road_links"
    ):
        pts = _dec_ls(row[13])
        if len(pts) < 2:
            continue
        bd, ba = _end_brgs(pts)
        bc = _brg(pts[0], pts[-1])
        ow = row[6] or "both"
        car, bb, sc = int(row[8] or 0), int(row[9] or 0), int(row[10] or 0)
        rec = (
            row[0], row[1], row[2], row[3] or "", row[4] or "", row[5] or "", ow,
            int(row[7] or 0), car, bb, sc, int(row[11] or 0), int(row[12] or 0), bd, ba, bc, pts,
        )
        ref_links[row[0]] = rec
        if ow != "closed":
            if car == 1:
                if ow in ("forward", "both"):
                    ref_out_car[row[1]].append((+row[0], row[2], int(row[7] or 0)))
                if ow in ("backward", "both"):
                    ref_out_car[row[2]].append((-row[0], row[1], int(row[7] or 0)))
            if sc == 1:
                if ow in ("forward", "both"):
                    ref_out_sc[row[1]].append((+row[0], row[2], int(row[7] or 0)))
                if ow in ("backward", "both"):
                    ref_out_sc[row[2]].append((-row[0], row[1], int(row[7] or 0)))
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        gx0, gx1 = int(min(xs) * 1000), int(max(xs) * 1000)
        gy0, gy1 = int(min(ys) * 1000), int(max(ys) * 1000)
        if gx1 - gx0 <= 25 and gy1 - gy0 <= 25:
            for gx in range(gx0, gx1 + 1):
                for gy in range(gy0, gy1 + 1):
                    ref_grid[(gx, gy)].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        ref_ow_grid[(gx, gy)].append(row[0])
        else:
            seen_c = set()
            for p in pts:
                c = (int(p[0] * 1000), int(p[1] * 1000))
                if c not in seen_c:
                    seen_c.add(c)
                    ref_grid[c].append(row[0])
                    if ow in ("forward", "backward") and car == 1:
                        ref_ow_grid[c].append(row[0])

    print(f"[HardenV37] Loaded OSM={len(osm_links):,}, REF={len(ref_links):,} ({time.time()-t0:.1f}s)", flush=True)

    # ------------------------------------------------------------------
    # Helper: Tarjan SCC + WCC on current OSM Car graph
    # ------------------------------------------------------------------
    def _compute_car_scc_traps(ow_override: dict[int, str] | None = None):
        car_nodes = set()
        car_adj = defaultdict(list)
        undir = defaultdict(list)
        for lid, o in osm_links.items():
            ow = ow_override.get(lid, o[7]) if ow_override else o[7]
            if o[9] != 1 or ow == "closed":
                continue
            u, v = o[1], o[2]
            car_nodes.add(u)
            car_nodes.add(v)
            undir[u].append(v)
            undir[v].append(u)
            if ow in ("forward", "both"):
                car_adj[u].append(v)
            if ow in ("backward", "both"):
                car_adj[v].append(u)
        wcc_id = {}
        wcc_sizes = []
        for s in car_nodes:
            if s in wcc_id:
                continue
            cid = len(wcc_sizes)
            q = [s]
            wcc_id[s] = cid
            qi = 0
            while qi < len(q):
                x = q[qi]
                qi += 1
                for y in undir[x]:
                    if y not in wcc_id:
                        wcc_id[y] = cid
                        q.append(y)
            wcc_sizes.append(len(q))
        idx_c = 0
        index = {}
        low = {}
        on_st = set()
        st = []
        sccs = []
        nscc = {}
        for s in car_nodes:
            if s in index:
                continue
            cs = [(s, 0)]
            index[s] = low[s] = idx_c
            idx_c += 1
            st.append(s)
            on_st.add(s)
            while cs:
                v, ei = cs[-1]
                nbrs = car_adj.get(v, ())
                if ei < len(nbrs):
                    cs[-1] = (v, ei + 1)
                    w = nbrs[ei]
                    if w not in index:
                        index[w] = low[w] = idx_c
                        idx_c += 1
                        st.append(w)
                        on_st.add(w)
                        cs.append((w, 0))
                    elif w in on_st and index[w] < low[v]:
                        low[v] = index[w]
                else:
                    cs.pop()
                    if cs and low[v] < low[cs[-1][0]]:
                        low[cs[-1][0]] = low[v]
                    if low[v] == index[v]:
                        cid = len(sccs)
                        comp = []
                        while True:
                            w = st.pop()
                            on_st.remove(w)
                            nscc[w] = cid
                            comp.append(w)
                            if w == v:
                                break
                        sccs.append(comp)
        in_o = [False] * len(sccs)
        out_o = [False] * len(sccs)
        for u in car_nodes:
            su = nscc[u]
            for v in car_adj.get(u, ()):
                sv = nscc[v]
                if su != sv:
                    out_o[su] = True
                    in_o[sv] = True
        traps = []
        for cid, comp in enumerate(sccs):
            if len(comp) >= 500 or wcc_sizes[wcc_id[comp[0]]] < 500:
                continue
            is_sink = in_o[cid] and not out_o[cid]
            is_src = out_o[cid] and not in_o[cid]
            if is_sink or is_src:
                traps.append(("SINK" if is_sink else "SOURCE", comp))
        return traps

    def _ref_ow_verdict(o: list) -> str:
        """Returns 'both', 'same_ow', 'inv_ow', or 'ambiguous' for a surface Car one-way link.
        Uses closest-carriageway resolution so divided roads (where the opposite carriageway sits
        8..14m away) still resolve cleanly when the true matching carriageway is <=8m away.
        """
        mid = o[17][len(o[17]) // 2]
        bo = o[16]
        ol_brg = bo if o[7] == "forward" else (bo + 180.0) % 360.0
        gx, gy = int(mid[0] * 1000), int(mid[1] * 1000)
        best_by_v = {"both": 1e9, "same_ow": 1e9, "inv_ow": 1e9}
        seen_r = set()
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rlid in ref_grid.get((gx + dx, gy + dy), ()):
                    if rlid in seen_r:
                        continue
                    seen_r.add(rlid)
                    rl = ref_links[rlid]
                    if rl[11] != o[12] or rl[12] != o[13] or rl[8] != 1 or rl[6] == "closed":
                        continue
                    if not _names_compat(o[3], rl[3]):
                        continue
                    if min(_ang_diff(bo, rl[15]), _ang_diff(bo, (rl[15] + 180.0) % 360.0)) > 25.0:
                        continue
                    d = _poly_dist_m(mid, rl[16])
                    if rl[6] == "both" and d <= 12.0:
                        if d < best_by_v["both"]:
                            best_by_v["both"] = d
                    elif rl[6] in ("forward", "backward") and d <= 14.0:
                        rb = rl[15] if rl[6] == "forward" else (rl[15] + 180.0) % 360.0
                        if _ang_diff(ol_brg, rb) <= 25.0:
                            if d < best_by_v["same_ow"]:
                                best_by_v["same_ow"] = d
                        elif _ang_diff(ol_brg, (rb + 180.0) % 360.0) <= 25.0 and d <= 12.0:
                            if d < best_by_v["inv_ow"]:
                                best_by_v["inv_ow"] = d
        ordered = sorted(best_by_v.items(), key=lambda kv: kv[1])
        top_v, top_d = ordered[0]
        sec_d = ordered[1][1]
        if top_d > 12.0:
            return "ambiguous"
        if sec_d > 14.0 or (top_d <= 8.0 and sec_d >= top_d + 3.5):
            return top_v
        return "ambiguous"

    # ------------------------------------------------------------------
    # [V37-1A] Heal multi-node public Car SCC traps where boundary one-way disagrees with Reference
    # ------------------------------------------------------------------
    v37_1a_ow_updates: dict[int, tuple[str, str, str, str]] = {}  # lid -> (new_ow, reason, name, cls/form)
    for _pass in range(2):
        traps_now = _compute_car_scc_traps()
        changed = 0
        for ttype, comp in traps_now:
            if len(comp) < 2:
                continue
            comp_set = set(comp)
            has_pub = any(
                osm_links[l][6] != "restricted_lane" and osm_links[l][5] != "track"
                for u in comp for l in osm_node_adj[u]
            )
            if not has_pub:
                continue
            for u in comp:
                for lid in osm_node_adj[u]:
                    if lid in v37_1a_ow_updates:
                        continue
                    o = osm_links[lid]
                    if o[9] != 1 or o[7] not in ("forward", "backward") or o[12] != 0 or o[13] != 0:
                        continue
                    if o[5] in ("freeway", "expressway") or "ramp" in o[6]:
                        continue
                    v = o[2] if o[1] == u else o[1]
                    if v in comp_set:
                        continue
                    verd = _ref_ow_verdict(o)
                    if verd == "inv_ow":
                        new_ow = "backward" if o[7] == "forward" else "forward"
                        o[7] = new_ow
                        v37_1a_ow_updates[lid] = (new_ow, f"1A_scc_{ttype}_flip", o[3], f"{o[5]}/{o[6]}")
                        changed += 1
                    elif verd == "both":
                        o[7] = "both"
                        v37_1a_ow_updates[lid] = ("both", f"1A_scc_{ttype}_both", o[3], f"{o[5]}/{o[6]}")
                        changed += 1
        if changed == 0:
            break

    # ------------------------------------------------------------------
    # [V37-1B] Heal deg=1 public-street one-way cul-de-sac stubs confirmed REF='both'
    # ------------------------------------------------------------------
    STUB_SKIP_KW = ("停車場", "停車", "匝道", "出口", "入口", "車道")
    v37_1b_stubs_reopened: dict[int, tuple[str, str, str, int]] = {}
    for nd, lids_at in osm_node_adj.items():
        uniq = list(set(lids_at))
        if len(uniq) != 1:
            continue
        lid = uniq[0]
        if lid in v37_1a_ow_updates:
            continue
        o = osm_links[lid]
        if o[9] != 1 or o[7] not in ("forward", "backward") or o[12] != 0 or o[13] != 0:
            continue
        if o[5] in ("freeway", "expressway") or o[6] == "restricted_lane" or "ramp" in o[6]:
            continue
        if any(k in o[3] for k in STUB_SKIP_KW):
            continue
        if _ref_ow_verdict(o) == "both":
            o[7] = "both"
            v37_1b_stubs_reopened[lid] = ("both", o[3], f"{o[5]}/{o[6]}", o[8])

    traps_after_1 = _compute_car_scc_traps()
    multi_traps_after_1 = sum(1 for _, c in traps_after_1 if len(c) >= 2 and any(osm_links[l][6] != "restricted_lane" and osm_links[l][5] != "track" for u in c for l in osm_node_adj[u]))
    print(
        f"[HardenV37] [V37-1] SCC multi-node fixed={len(v37_1a_ow_updates)} (remaining public multi-node={multi_traps_after_1}), "
        f"deg1 stubs reopened={len(v37_1b_stubs_reopened)} ({time.time()-t0:.1f}s)",
        flush=True,
    )

    # ------------------------------------------------------------------
    # [V37-2] Single-carriageway local/lane/alley strict 3-point missing & inverted one-way alignment
    # ------------------------------------------------------------------
    def _has_opp_ow_near(grid_m, links_m, pt, want_brg, is_osm_map: bool, rad_m: float = 35.0) -> bool:
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        opp_brg = (want_brg + 180.0) % 360.0
        seen_k = set()
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for lid_k in grid_m.get((gx + dx, gy + dy), ()):
                    if lid_k in seen_k:
                        continue
                    seen_k.add(lid_k)
                    lk = links_m[lid_k]
                    ow_k = lk[7] if is_osm_map else lk[6]
                    e_k = lk[12] if is_osm_map else lk[11]
                    t_k = lk[13] if is_osm_map else lk[12]
                    bc_k = lk[16] if is_osm_map else lk[15]
                    pts_k = lk[17] if is_osm_map else lk[16]
                    if e_k != 0 or t_k != 0 or ow_k not in ("forward", "backward"):
                        continue
                    kb = bc_k if ow_k == "forward" else (bc_k + 180.0) % 360.0
                    if _ang_diff(kb, opp_brg) <= 28.0 and _poly_dist_m(pt, pts_k) <= rad_m:
                        return True
        return False

    v37_2a_miss_cands: dict[int, str] = {}
    v37_2b_inv_cands: dict[int, str] = {}

    for lid, o in osm_links.items():
        if lid in v37_1a_ow_updates or lid in v37_1b_stubs_reopened:
            continue
        if o[12] != 0 or o[13] != 0 or o[9] != 1 or o[7] == "closed":
            continue
        if o[5] not in ("local", "lane", "alley") or o[6] != "normal" or o[8] < 12:
            continue
        s3 = _sample3(o[17])
        bo = o[16]
        if o[7] == "both":
            # Fast midpoint pre-check against ref_ow_grid
            m0 = s3[1]
            mgx, mgy = int(m0[0] * 1000), int(m0[1] * 1000)
            if not any(ref_ow_grid.get((mgx + dx, mgy + dy)) for dx in (-1, 0, 1) for dy in (-1, 0, 1)):
                continue
            fwd_v = bwd_v = 0
            hit_both = False
            for sp in s3:
                gx, gy = int(sp[0] * 1000), int(sp[1] * 1000)
                gf = gb = False
                seen_r = set()
                for dx in (-1, 0, 1):
                    for dy in (-1, 0, 1):
                        for rlid in ref_grid.get((gx + dx, gy + dy), ()):
                            if rlid in seen_r:
                                continue
                            seen_r.add(rlid)
                            rl = ref_links[rlid]
                            if rl[11] != 0 or rl[12] != 0 or rl[8] != 1 or rl[6] == "closed":
                                continue
                            if not _names_compat(o[3], rl[3]):
                                continue
                            ad_s = _ang_diff(bo, rl[15])
                            ad_r = _ang_diff(bo, (rl[15] + 180.0) % 360.0)
                            if min(ad_s, ad_r) > 22.0:
                                continue
                            d = _poly_dist_m(sp, rl[16])
                            if rl[6] == "both" and d <= 16.0:
                                hit_both = True
                                break
                            if rl[6] in ("forward", "backward") and d <= 9.0:
                                eff = rl[6] if (ad_s <= ad_r) else ("backward" if rl[6] == "forward" else "forward")
                                if eff == "forward":
                                    gf = True
                                else:
                                    gb = True
                        if hit_both:
                            break
                    if hit_both:
                        break
                if hit_both:
                    break
                if gf and not gb:
                    fwd_v += 1
                elif gb and not gf:
                    bwd_v += 1
            if not hit_both and (fwd_v == 3 or bwd_v == 3):
                ndir = "forward" if fwd_v == 3 else "backward"
                want_brg = bo if ndir == "forward" else (bo + 180.0) % 360.0
                if _has_opp_ow_near(ref_ow_grid, ref_links, s3[1], want_brg, False, 35.0):
                    continue
                if o[8] <= 40:
                    u_b = any(al != lid and osm_links[al][7] == "both" and osm_links[al][3] and _names_compat(o[3], osm_links[al][3]) for al in osm_node_adj[o[1]])
                    v_b = any(al != lid and osm_links[al][7] == "both" and osm_links[al][3] and _names_compat(o[3], osm_links[al][3]) for al in osm_node_adj[o[2]])
                    if u_b and v_b:
                        continue
                v37_2a_miss_cands[lid] = ndir
        else:
            ol_brg = bo if o[7] == "forward" else (bo + 180.0) % 360.0
            inv_v = 0
            hit_other = False
            for sp in s3:
                gx, gy = int(sp[0] * 1000), int(sp[1] * 1000)
                gi = False
                seen_r = set()
                for dx in (-1, 0, 1):
                    for dy in (-1, 0, 1):
                        for rlid in ref_grid.get((gx + dx, gy + dy), ()):
                            if rlid in seen_r:
                                continue
                            seen_r.add(rlid)
                            rl = ref_links[rlid]
                            if rl[11] != 0 or rl[12] != 0 or rl[8] != 1 or rl[6] == "closed":
                                continue
                            if not _names_compat(o[3], rl[3]):
                                continue
                            if min(_ang_diff(bo, rl[15]), _ang_diff(bo, (rl[15] + 180.0) % 360.0)) > 22.0:
                                continue
                            d = _poly_dist_m(sp, rl[16])
                            if rl[6] == "both" and d <= 16.0:
                                hit_other = True
                                break
                            if rl[6] in ("forward", "backward") and d <= 16.0:
                                rb = rl[15] if rl[6] == "forward" else (rl[15] + 180.0) % 360.0
                                if _ang_diff(ol_brg, rb) <= 25.0:
                                    hit_other = True
                                    break
                                if _ang_diff(ol_brg, (rb + 180.0) % 360.0) <= 25.0 and d <= 9.0:
                                    gi = True
                        if hit_other:
                            break
                    if hit_other:
                        break
                if hit_other:
                    break
                if gi:
                    inv_v += 1
            if not hit_other and inv_v == 3:
                if _has_opp_ow_near(osm_ow_grid, osm_links, s3[1], ol_brg, True, 35.0):
                    continue
                if _has_opp_ow_near(ref_ow_grid, ref_links, s3[1], (ol_brg + 180.0) % 360.0, False, 35.0):
                    continue
                v37_2b_inv_cands[lid] = "backward" if o[7] == "forward" else "forward"

    # Zero-new-dead-end iterative pruning on [V37-2A] + [V37-2B]
    def _car_io(nd: int, ov: dict[int, str]) -> tuple[int, int]:
        ic = oc_n = 0
        for al in osm_node_adj[nd]:
            ol = osm_links[al]
            if ol[9] == 0:
                continue
            ow = ov.get(al, ol[7])
            if ow == "closed":
                continue
            if ow == "both":
                ic += 1
                oc_n += 1
            elif ow == "forward":
                if ol[1] == nd:
                    oc_n += 1
                if ol[2] == nd:
                    ic += 1
            elif ow == "backward":
                if ol[2] == nd:
                    oc_n += 1
                if ol[1] == nd:
                    ic += 1
        return ic, oc_n

    comb_2 = dict(v37_2a_miss_cands)
    comb_2.update(v37_2b_inv_cands)
    touched_2 = {nd for lid in comb_2 for nd in (osm_links[lid][1], osm_links[lid][2])}
    healthy_2 = set()
    for nd in touched_2:
        cdeg = sum(1 for al in osm_node_adj[nd] if osm_links[al][9] == 1 and osm_links[al][7] != "closed")
        if cdeg >= 2:
            ic, oc_n = _car_io(nd, {})
            if ic >= 1 and oc_n >= 1:
                healthy_2.add(nd)
        elif cdeg == 1:
            ic, oc_n = _car_io(nd, {})
            if ic >= 1 and oc_n >= 1:
                healthy_2.add(nd)  # Never convert a healthy two-way cul-de-sac into a 1-way dead-end!

    for _ in range(15):
        bad = set()
        for lid in list(comb_2.keys()):
            o = osm_links[lid]
            for nd in (o[1], o[2]):
                if nd in healthy_2:
                    ic, oc_n = _car_io(nd, comb_2)
                    if ic == 0 or oc_n == 0:
                        bad.add(lid)
        if not bad:
            break
        for lid in bad:
            comb_2.pop(lid, None)

    # Also verify ZERO new multi-node SCC traps from comb_2!
    if comb_2:
        traps_test = _compute_car_scc_traps(comb_2)
        new_trap_nodes = set()
        base_trap_nodes = {u for _, comp in traps_after_1 for u in comp}
        for _, comp in traps_test:
            if len(comp) >= 2:
                for u in comp:
                    if u not in base_trap_nodes:
                        new_trap_nodes.add(u)
        if new_trap_nodes:
            for lid in list(comb_2.keys()):
                o = osm_links[lid]
                if o[1] in new_trap_nodes or o[2] in new_trap_nodes:
                    comb_2.pop(lid, None)

    v37_2a_safe = {k: v for k, v in comb_2.items() if k in v37_2a_miss_cands}
    v37_2b_safe = {k: v for k, v in comb_2.items() if k in v37_2b_inv_cands}
    for lid, new_ow in comb_2.items():
        osm_links[lid][7] = new_ow

    print(
        f"[HardenV37] [V37-2] local/lane/alley oneways: missing={len(v37_2a_safe)}/{len(v37_2a_miss_cands)}, "
        f"inverted={len(v37_2b_safe)}/{len(v37_2b_inv_cands)} ({time.time()-t0:.1f}s)",
        flush=True,
    )

    # ------------------------------------------------------------------
    # Index Reference TRs & updated OSM adjacency for [V37-3, 4, 5]
    # ------------------------------------------------------------------
    ref_perm_car_paths: set[tuple[int, ...]] = set()
    ref_perm_sc_paths: set[tuple[int, ...]] = set()
    ref_driv_perm_trs: list[tuple] = []
    ref_driv_timed_trs: list[tuple] = []
    ref_perm_tr_grid: dict[tuple[int, int], list[tuple]] = defaultdict(list)
    ref_timed_tr_grid: dict[tuple[int, int], list[tuple]] = defaultdict(list)
    ref_timed_paths_by_tw: dict[tuple[str, str], set[tuple[int, ...]]] = defaultdict(set)
    ref_all_timed_car_paths: set[tuple[int, ...]] = set()

    for r in lcon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions"
    ):
        toks = [int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2 or (len(toks) == 2 and abs(toks[0]) == abs(toks[1])):
            continue
        l0 = ref_links.get(abs(toks[0]))
        l1 = ref_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        driv_car = True
        driv_sc = True
        for tk in toks:
            lt = ref_links.get(abs(tk))
            if not lt or lt[6] == "closed" or (tk > 0 and lt[6] == "backward") or (tk < 0 and lt[6] == "forward"):
                driv_car = False
                driv_sc = False
                break
            if lt[8] == 0:
                driv_car = False
            if lt[10] == 0:
                driv_sc = False
        ac, abb, asc = int(r[3] or 0), int(r[4] or 0), int(r[5] or 0)
        if not ((ac == 1 and driv_car) or (ac == 0 and asc == 1 and driv_sc)):
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[16][-1] if f0 else l0[16][0]
        ab = l0[14] if f0 else (l0[13] + 180.0) % 360.0
        db = l1[13] if f1 else (l1[14] + 180.0) % 360.0
        tdeg = _signed_turn(ab, db)
        rp = _is_perm(r[6], r[7], ref_ad_wids)
        if rp:
            if ac == 1:
                ref_perm_car_paths.add(tuple(toks))
                ref_perm_tr_grid[(int(jx * 500), int(jy * 500))].append(
                    (jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], ac, abb, asc, l0[3], l1[3])
                )
            if asc == 1:
                ref_perm_sc_paths.add(tuple(toks))
            if abs(tdeg) <= 140.0:
                ref_driv_perm_trs.append((r[0], toks, ac, abb, asc, l0, l1, jx, jy, ab, db, tdeg))
        else:
            d_k = r[6] or "all"
            w_k = r[7] or ""
            if ac == 1:
                ref_timed_paths_by_tw[(d_k, w_k)].add(tuple(toks))
                ref_all_timed_car_paths.add(tuple(toks))
                ref_timed_tr_grid[(int(jx * 500), int(jy * 500))].append(
                    (jx, jy, ab, db, l0[11], l0[12], l1[11], l1[12], ac, abb, asc, l0[3], l1[3], d_k, w_k)
                )
            if abs(tdeg) <= 140.0:
                ref_driv_timed_trs.append((r[0], toks, ac, abb, asc, d_k, w_k, l0, l1, jx, jy, ab, db, tdeg))

    osm_out_car: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    osm_out_sc: dict[int, list[tuple[int, int, int]]] = defaultdict(list)
    for lid, o in osm_links.items():
        if o[7] == "closed":
            continue
        if o[9] == 1:
            if o[7] in ("forward", "both"):
                osm_out_car[o[1]].append((+lid, o[2], o[8]))
            if o[7] in ("backward", "both"):
                osm_out_car[o[2]].append((-lid, o[1], o[8]))
        if o[11] == 1:
            if o[7] in ("forward", "both"):
                osm_out_sc[o[1]].append((+lid, o[2], o[8]))
            if o[7] in ("backward", "both"):
                osm_out_sc[o[2]].append((-lid, o[1], o[8]))

    all_osm_trs = ocon.execute(
        "SELECT restriction_id, rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source "
        "FROM turn_restrictions WHERE source != 'migrated_v37'"
    ).fetchall()

    osm_perm_car_paths: set[tuple[int, ...]] = set()
    osm_native_pairs: set[tuple[int, int]] = set()
    for r in all_osm_trs:
        toks = tuple(int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit())
        if len(toks) < 2:
            continue
        if int(r[3] or 0) == 1 and _is_perm(r[6], r[7], osm_ad_wids):
            osm_perm_car_paths.add(toks)
        if r[8] == "osm":
            osm_native_pairs.add((toks[0], toks[-1]))

    def _has_short_unrestricted_bypass(
        grid_map, links_map, out_adj, prohib_paths, p_in, ab, t0_v, p_out, db, t1_v,
        max_d: float, max_len_m: int, need_car: int = 1, max_hops: int = 5
    ) -> bool:
        def _near(pt, brg_t, tun, is_out):
            gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
            out = set()
            seen_k = set()
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for lid_k in grid_map.get((gx + dx, gy + dy), ()):
                        if lid_k in seen_k:
                            continue
                        seen_k.add(lid_k)
                        lk = links_map[lid_k]
                        is_osm_rec = (len(lk) == 18)
                        ow_k = lk[7] if is_osm_rec else lk[6]
                        acc_k = (lk[9] if is_osm_rec else lk[8]) if need_car else (lk[11] if is_osm_rec else lk[10])
                        tun_k = lk[13] if is_osm_rec else lk[12]
                        bd_k = lk[14] if is_osm_rec else lk[13]
                        ba_k = lk[15] if is_osm_rec else lk[14]
                        pts_k = lk[17] if is_osm_rec else lk[16]
                        if ow_k == "closed" or acc_k == 0 or tun_k != tun:
                            continue
                        if _poly_dist_m(pt, pts_k) > max_d:
                            continue
                        fb = bd_k if is_out else ba_k
                        bb = ((ba_k + 180.0) % 360.0) if is_out else ((bd_k + 180.0) % 360.0)
                        if ow_k in ("forward", "both") and _ang_diff(brg_t, fb) <= 28.0:
                            out.add(+lid_k)
                        if ow_k in ("backward", "both") and _ang_diff(brg_t, bb) <= 28.0:
                            out.add(-lid_k)
            return out

        ins = _near(p_in, ab, t0_v, False)
        outs = _near(p_out, db, t1_v, True)
        if not ins or not outs:
            return False
        for s0 in ins:
            lk0 = links_map[abs(s0)]
            st_nd = lk0[2] if s0 > 0 else lk0[1]
            q = deque([(st_nd, [s0], 0)])
            vis = {st_nd}
            while q:
                u, path, dm = q.popleft()
                if len(path) >= max_hops:
                    continue
                for s_nxt, v_nd, seg_m in out_adj.get(u, ()):
                    if abs(s_nxt) == abs(path[-1]):
                        continue
                    np = path + [s_nxt]
                    blocked = False
                    for i in range(len(np)):
                        for j in range(i + 2, len(np) + 1):
                            if tuple(np[i:j]) in prohib_paths:
                                blocked = True
                                break
                        if blocked:
                            break
                    if blocked:
                        continue
                    if s_nxt in outs:
                        return True
                    if len(np) < max_hops and dm + seg_m <= max_len_m and v_nd not in vis:
                        vis.add(v_nd)
                        q.append((v_nd, np, dm + seg_m))
        return False

    # ------------------------------------------------------------------
    # [V37-4] Purge over-migrated 24/7 TR phantoms (strict two-clause invariant:
    #   (A) ZERO Reference drivable 24/7 TR within 32m/30deg + Reference direct <=90m bypass + OSM no bypass, OR
    #   (B) Sealed T-stem (ALL exits of s_in or ALL entries of s_out blocked by cbs=111 migrated TRs,
    #       e.g. Y-junction collapse like Kinmen 蘭洋路 / Penghu 市道201線) + Reference <=85m direct bypass!)
    # ------------------------------------------------------------------
    # Precompute which links have ALL exits/entries blocked by non-cbs100 24/7 migrated TRs
    perm_111_out_blk: dict[int, set[int]] = defaultdict(set)
    perm_111_in_blk: dict[int, set[int]] = defaultdict(set)
    for r in all_osm_trs:
        if r[8] in ("osm", "migrated_v36", "migrated_v36_exit", "migrated_v37"):
            continue
        if int(r[3] or 0) == 1 and int(r[5] or 0) == 1 and _is_perm(r[6], r[7], osm_ad_wids):
            tks = [int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit()]
            if len(tks) >= 2:
                perm_111_out_blk[tks[0]].add(tks[1])
                perm_111_out_blk[tks[-2]].add(tks[-1])
                perm_111_in_blk[tks[-1]].add(tks[-2])
                perm_111_in_blk[tks[1]].add(tks[0])

    osm_in_car_v37: dict[int, list[int]] = defaultdict(list)
    for lid, o in osm_links.items():
        if o[7] != "closed" and o[9] == 1:
            if o[7] in ("forward", "both"):
                osm_in_car_v37[o[2]].append(+lid)
            if o[7] in ("backward", "both"):
                osm_in_car_v37[o[1]].append(-lid)

    def _has_ref_perm_tr_near(jx, jy, ab, db, e0, t0_v, e1, t1_v, md=32.0, ma=30.0) -> bool:
        gx, gy = int(jx * 500), int(jy * 500)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rec in ref_perm_tr_grid.get((gx + dx, gy + dy), ()):
                    if rec[4] == e0 and rec[5] == t0_v and rec[6] == e1 and rec[7] == t1_v:
                        if _hav_m((jx, jy), (rec[0], rec[1])) <= md and _ang_diff(ab, rec[2]) <= ma and _ang_diff(db, rec[3]) <= ma:
                            return True
        return False

    del_y_phantom: list[int] = []
    del_y_pairs: set[tuple[int, int]] = set()
    del_y_samples: list[tuple] = []
    for r in all_osm_trs:
        rid, rtype, lp, ac, abb, asc, days, tws, src = r
        if src in ("osm", "migrated_v36", "migrated_v36_exit", "migrated_v37"):
            continue
        if int(ac or 0) != 1 or not _is_perm(days, tws, osm_ad_wids):
            continue
        toks = [int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2:
            continue
        if (toks[0], toks[-1]) in osm_native_pairs:
            continue
        l0 = osm_links.get(abs(toks[0]))
        l1 = osm_links.get(abs(toks[-1]))
        if not l0 or not l1:
            continue
        if (l0[6] in ("fast_lane", "turn_bay", "divided_road") or l1[6] in ("fast_lane", "turn_bay") or
            l0[5] in ("freeway", "expressway") or l1[5] in ("freeway", "expressway")):
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[17][-1] if f0 else l0[17][0]
        ab = l0[15] if f0 else (l0[14] + 180.0) % 360.0
        db = l1[14] if f1 else (l1[15] + 180.0) % 360.0
        tdeg = _signed_turn(ab, db)
        if abs(tdeg) > 115.0:
            continue
        # Clause A: ZERO Reference drivable 24/7 TR at this junction/turn!
        no_ref_tr = not _has_ref_perm_tr_near(jx, jy, ab, db, l0[12], l0[13], l1[12], l1[13], md=32.0, ma=30.0)
        # Clause B: Sealed T-stem (local/lane/alley with ALL car exits or ALL car entries blocked by cbs=111 migrated TRs!)
        sealed_stem = False
        if not no_ref_tr and int(asc or 0) == 1:
            if l0[5] in ("local", "lane", "alley") and l0[6] == "normal":
                s_stem = toks[-2]
                ls = osm_links.get(abs(s_stem))
                if ls and ls[5] in ("local", "lane", "alley") and ls[6] == "normal":
                    ex_nd = ls[2] if s_stem > 0 else ls[1]
                    outs_0 = [sx for sx, _, _ in osm_out_car.get(ex_nd, ()) if abs(sx) != abs(s_stem)]
                    if len(outs_0) >= 2 and all(sx in perm_111_out_blk.get(s_stem, set()) for sx in outs_0):
                        sealed_stem = True
            if not sealed_stem and l1[5] in ("local", "lane", "alley") and l1[6] == "normal":
                s_stem = toks[1]
                ls = osm_links.get(abs(s_stem))
                if ls and ls[5] in ("local", "lane", "alley") and ls[6] == "normal":
                    en_nd = ls[1] if s_stem > 0 else ls[2]
                    ins_1 = [sx for sx in osm_in_car_v37.get(en_nd, ()) if abs(sx) != abs(s_stem)]
                    if len(ins_1) >= 2 and all(sx in perm_111_in_blk.get(s_stem, set()) for sx in ins_1):
                        sealed_stem = True
        if not (no_ref_tr or sealed_stem):
            continue
        p_in = _pt_along(l0[17], min(26.0, max(8.0, l0[8] * 0.45)), from_end=f0)
        p_out = _pt_along(l1[17], min(26.0, max(8.0, l1[8] * 0.45)), from_end=(not f1))
        if _has_short_unrestricted_bypass(ref_grid, ref_links, ref_out_car, ref_perm_car_paths, p_in, ab, l0[13], p_out, db, l1[13], max_d=12.0, max_len_m=85, need_car=1, max_hops=3):
            if not _has_short_unrestricted_bypass(osm_grid, osm_links, osm_out_car, osm_perm_car_paths, p_in, ab, l0[13], p_out, db, l1[13], max_d=36.0, max_len_m=165, need_car=1, max_hops=5):
                del_y_phantom.append(rid)
                del_y_pairs.add((toks[0], toks[-1]))
                if len(del_y_samples) < 25:
                    del_y_samples.append((rid, "B_sealed" if sealed_stem else "A_noref", src, f"{l0[3]}({l0[5]})", f"{l1[3]}({l1[5]})", round(tdeg, 1), lp))

    print(f"[HardenV37] [V37-4] Over-migrated 24/7 TR phantoms purged={len(del_y_phantom):,} ({time.time()-t0:.1f}s)", flush=True)

    # ------------------------------------------------------------------
    # [V37-5B] Tight cbs=(1,0,0) BigBike parity polish on remaining 24/7 & timed TRs
    # ------------------------------------------------------------------
    del_set = set(del_y_phantom)
    upd_bb0_v37: list[int] = []
    upd_bb0_samples: list[tuple] = []
    for r in all_osm_trs:
        rid, rtype, lp, ac, abb, asc, days, tws, src = r
        if rid in del_set or int(ac or 0) != 1 or int(abb or 0) != 1 or int(asc or 0) != 0:
            continue
        toks = [int(x) for x in str(lp).split(",") if x.lstrip("+-").isdigit()]
        if len(toks) < 2:
            continue
        l0 = osm_links.get(abs(toks[0]))
        l1 = osm_links.get(abs(toks[-1]))
        if not l0 or not l1 or l0[10] == 0 or l1[10] == 0:
            continue
        if l0[5] in ("freeway", "expressway") or l1[5] in ("freeway", "expressway"):
            continue
        f0, f1 = toks[0] > 0, toks[-1] > 0
        jx, jy = l0[17][-1] if f0 else l0[17][0]
        ab = l0[15] if f0 else (l0[14] + 180.0) % 360.0
        db = l1[14] if f1 else (l1[15] + 180.0) % 360.0
        gx, gy = int(jx * 500), int(jy * 500)
        is_p = _is_perm(days, tws, osm_ad_wids)
        grid_use = ref_perm_tr_grid if is_p else ref_timed_tr_grid
        matched = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rec in grid_use.get((gx + dx, gy + dy), ()):
                    if rec[4] == l0[12] and rec[5] == l0[13] and rec[6] == l1[12] and rec[7] == l1[13]:
                        if _hav_m((jx, jy), (rec[0], rec[1])) <= 28.0 and _ang_diff(ab, rec[2]) <= 24.0 and _ang_diff(db, rec[3]) <= 24.0:
                            if _names_compat(l0[3], rec[11]) and _names_compat(l1[3], rec[12]):
                                matched.append((rec[8], rec[9], rec[10]))
        if matched and all(m == (1, 0, 0) for m in matched):
            upd_bb0_v37.append(rid)
            if len(upd_bb0_samples) < 20:
                upd_bb0_samples.append((rid, src, "24/7" if is_p else "TIMED", l0[3], l1[3]))

    # Active OSM TR lookup before [V37-3] & [V37-5A] insertions
    upd_bb0_set = set(upd_bb0_v37)
    osm_tr_by_path: dict[tuple[int, ...], list[tuple[int, int, int, bool]]] = defaultdict(list)
    for r in all_osm_trs:
        if r[0] in del_set:
            continue
        toks = tuple(int(x) for x in str(r[2]).split(",") if x.lstrip("+-").isdigit())
        if len(toks) >= 2:
            abb_eff = 0 if r[0] in upd_bb0_set else int(r[4] or 0)
            osm_tr_by_path[toks].append((int(r[3] or 0), abb_eff, int(r[5] or 0), _is_perm(r[6], r[7], osm_ad_wids)))

    def _path_has_tr(path: list[int], need_car: int, need_sc: int, perm_only: bool = False) -> bool:
        n = len(path)
        for i in range(n):
            for j in range(i + 2, n + 1):
                for ac_x, _, asc_x, is_p in osm_tr_by_path.get(tuple(path[i:j]), ()):
                    if perm_only and not is_p:
                        continue
                    if (need_car == 1 and ac_x == 1) or (need_car == 0 and need_sc == 1 and asc_x == 1):
                        return True
        return False

    def _match_osm_tr_end(pt, brg, elev, tun, rname: str, need_car: int, need_sc: int, is_out: bool, max_d: float = 11.5, max_ang: float = 22.0):
        gx, gy = int(pt[0] * 1000), int(pt[1] * 1000)
        seen_k = set()
        res = []
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for olid in osm_grid.get((gx + dx, gy + dy), ()):
                    if olid in seen_k:
                        continue
                    seen_k.add(olid)
                    ol = osm_links[olid]
                    if ol[12] != elev or ol[13] != tun or ol[7] == "closed":
                        continue
                    if ol[5] in ("freeway", "expressway"):
                        continue
                    if need_car == 1 and ol[9] == 0:
                        continue
                    if need_car == 0 and need_sc == 1 and ol[11] == 0:
                        continue
                    d = _poly_dist_m(pt, ol[17])
                    if d > max_d:
                        continue
                    if not _names_compat(ol[3], rname):
                        continue
                    fb = ol[14] if is_out else ol[15]
                    bb = ((ol[15] + 180.0) % 360.0) if is_out else ((ol[14] + 180.0) % 360.0)
                    if ol[7] in ("forward", "both") and _ang_diff(brg, fb) <= max_ang:
                        res.append((d, +olid, ol))
                    if ol[7] in ("backward", "both") and _ang_diff(brg, bb) <= max_ang:
                        res.append((d, -olid, ol))
        res.sort(key=lambda x: x[0])
        return res[:3]

    # ------------------------------------------------------------------
    # [V37-3] Island-wide genuine missing 24/7 TR recovery (incl. local/lane/alley!)
    # ------------------------------------------------------------------
    ins_v37_247: list[tuple[str, str, int, int, int, str, str, str]] = []
    ins_247_seen: set[tuple[int, ...]] = set()
    ins_247_samples: list[tuple] = []

    for rrid, toks, ac, abb, asc, l0, l1, jx, jy, ab, db, tdeg in ref_driv_perm_trs:
        if l0[4] in ("freeway", "expressway") or l1[4] in ("freeway", "expressway"):
            continue
        if l0[5] == "fast_lane" or l1[5] == "fast_lane" or "ramp" in l0[5] or "ramp" in l1[5]:
            continue
        if ac == 1 and l0[10] == 0:
            continue  # Reference car-only fast lane / non-scooter lane: never copy onto mixed OSM road!
        p_in = _pt_along(l0[16], min(22.0, max(6.0, l0[7] * 0.45)), from_end=(toks[0] > 0))
        p_out = _pt_along(l1[16], min(22.0, max(6.0, l1[7] * 0.45)), from_end=(toks[-1] < 0))
        c_in = _match_osm_tr_end(p_in, ab, l0[11], l0[12], l0[3], ac, asc, is_out=False, max_d=11.0, max_ang=20.0)
        c_out = _match_osm_tr_end(p_out, db, l1[11], l1[12], l1[3], ac, asc, is_out=True, max_d=11.0, max_ang=20.0)
        if not c_in or not c_out:
            continue
        c_in = [x for x in c_in if x[0] <= c_in[0][0] + 4.0]
        c_out = [x for x in c_out if x[0] <= c_out[0][0] + 4.0]
        out_map = {x[1]: x[2] for x in c_out}
        adj = osm_out_car if ac == 1 else osm_out_sc
        is_straight = abs(tdeg) < 22.0
        cand_paths = []
        for _, sin, lin in c_in:
            if ac == 1 and lin[6] == "fast_lane":
                continue
            osm_ab = lin[15] if sin > 0 else (lin[14] + 180.0) % 360.0
            start_nd = lin[2] if sin > 0 else lin[1]
            # Never seal off the SOLE exit from a node!
            exits_from_nd = [s_x for s_x, _, _ in adj.get(start_nd, ()) if abs(s_x) != abs(sin)]
            if len(exits_from_nd) <= 1 and not is_straight:
                continue
            found_p = None
            q = deque([(start_nd, [sin], 0.0)])
            vis = {start_nd}
            while q:
                u, path, dm = q.popleft()
                if len(path) >= 4:
                    continue
                for sout, nxt, seg_m in adj.get(u, ()):
                    if abs(sout) == abs(path[-1]):
                        continue
                    if sout in out_map:
                        lout = out_map[sout]
                        osm_db = lout[14] if sout > 0 else (lout[15] + 180.0) % 360.0
                        osm_tdeg = _signed_turn(osm_ab, osm_db)
                        if abs(osm_tdeg - tdeg) <= 20.0 and (is_straight or (osm_tdeg * tdeg > 0)):
                            found_p = path + [sout]
                            break
                    if len(path) < 3 and dm + seg_m <= 35.0 and nxt not in vis:
                        lseg = osm_links[abs(sout)]
                        ep = lseg[17][-1] if sout > 0 else lseg[17][0]
                        if _hav_m((jx, jy), ep) <= 38.0:
                            vis.add(nxt)
                            q.append((nxt, path + [sout], dm + seg_m))
                if found_p:
                    break
            if found_p and tuple(found_p) not in ins_247_seen and not _path_has_tr(found_p, ac, asc, perm_only=True):
                cand_paths.append(found_p)
        if not cand_paths:
            continue
        # CRITICAL ZERO-PHANTOM GUARD: Confirm Reference truly has NO <=125m unrestricted bypass!
        ref_proh = ref_perm_car_paths if ac == 1 else ref_perm_sc_paths
        ref_adj_u = ref_out_car if ac == 1 else ref_out_sc
        if _has_short_unrestricted_bypass(ref_grid, ref_links, ref_adj_u, ref_proh, p_in, ab, l0[12], p_out, db, l1[12], max_d=24.0, max_len_m=125, need_car=ac):
            continue
        for fp in cand_paths:
            ptup = tuple(fp)
            if (fp[0], fp[-1]) in del_y_pairs or ptup in ins_247_seen or _path_has_tr(fp, ac, asc, perm_only=True):
                continue
            lp_str = ",".join(f"+{x}" if x > 0 else str(x) for x in fp)
            ins_247_seen.add(ptup)
            osm_tr_by_path[ptup].append((ac, abb, asc, True))
            ins_v37_247.append(("no_path", lp_str, ac, abb, asc, "all", osm_all_day_wid, "migrated_v37"))
            if len(ins_247_samples) < 25:
                ins_247_samples.append((l0[3], l1[3], f"{l0[4]}->{l1[4]}", round(tdeg, 1), f"cbs={ac}{abb}{asc}", lp_str))

    # ------------------------------------------------------------------
    # [V37-5A] Remaining local/lane/alley & major timed TR recovery (with Reference bypass guard!)
    # ------------------------------------------------------------------
    ins_v37_timed: list[tuple[str, str, int, int, int, str, str, str]] = []
    ins_tm_seen: set[tuple[int, ...]] = set()
    ins_tm_samples: list[tuple] = []

    for rrid, toks, ac, abb, asc, rdays, rtws, l0, l1, jx, jy, ab, db, tdeg in ref_driv_timed_trs:
        if l0[4] in ("freeway", "expressway") or l1[4] in ("freeway", "expressway"):
            continue
        if l0[5] == "fast_lane" or (ac == 1 and l0[10] == 0 and "ramp" not in l0[5]):
            continue
        p_in = _pt_along(l0[16], min(22.0, max(6.0, l0[7] * 0.45)), from_end=(toks[0] > 0))
        p_out = _pt_along(l1[16], min(22.0, max(6.0, l1[7] * 0.45)), from_end=(toks[-1] < 0))
        c_in = _match_osm_tr_end(p_in, ab, l0[11], l0[12], l0[3], ac, asc, is_out=False, max_d=12.5, max_ang=24.0)
        c_out = _match_osm_tr_end(p_out, db, l1[11], l1[12], l1[3], ac, asc, is_out=True, max_d=12.5, max_ang=24.0)
        if not c_in or not c_out:
            continue
        c_in = [x for x in c_in if x[0] <= c_in[0][0] + 4.5]
        c_out = [x for x in c_out if x[0] <= c_out[0][0] + 4.5]
        out_map = {x[1]: x[2] for x in c_out}
        adj = osm_out_car if ac == 1 else osm_out_sc
        is_straight = abs(tdeg) < 22.0
        cand_paths = []
        for _, sin, lin in c_in:
            if ac == 1 and lin[6] == "fast_lane":
                continue
            osm_ab = lin[15] if sin > 0 else (lin[14] + 180.0) % 360.0
            start_nd = lin[2] if sin > 0 else lin[1]
            found_p = None
            q = deque([(start_nd, [sin], 0.0)])
            vis = {start_nd}
            while q:
                u, path, dm = q.popleft()
                if len(path) >= 4:
                    continue
                for sout, nxt, seg_m in adj.get(u, ()):
                    if abs(sout) == abs(path[-1]):
                        continue
                    if sout in out_map:
                        lout = out_map[sout]
                        osm_db = lout[14] if sout > 0 else (lout[15] + 180.0) % 360.0
                        osm_tdeg = _signed_turn(osm_ab, osm_db)
                        if abs(osm_tdeg - tdeg) <= 24.0 and (is_straight or (osm_tdeg * tdeg > 0)):
                            found_p = path + [sout]
                            break
                    if len(path) < 3 and dm + seg_m <= 42.0 and nxt not in vis:
                        lseg = osm_links[abs(sout)]
                        ep = lseg[17][-1] if sout > 0 else lseg[17][0]
                        if _hav_m((jx, jy), ep) <= 45.0:
                            vis.add(nxt)
                            q.append((nxt, path + [sout], dm + seg_m))
                if found_p:
                    break
            if found_p and tuple(found_p) not in ins_tm_seen and not _path_has_tr(found_p, ac, asc, perm_only=False):
                cand_paths.append(found_p)
        if not cand_paths:
            continue
        # Bypass check in Reference (perm + ALL active timed TRs so adjacent timed TRs never mimic a bypass!)
        if ac == 1:
            if _has_short_unrestricted_bypass(ref_grid, ref_links, ref_out_car, ref_perm_car_paths | ref_all_timed_car_paths, p_in, ab, l0[12], p_out, db, l1[12], max_d=18.0, max_len_m=95, need_car=1, max_hops=3):
                continue
        o_days = fix_migrated_weekday_shift(rdays)
        o_tws = _map_ref_tws(rtws)
        if not o_tws:
            continue
        for fp in cand_paths:
            ptup = tuple(fp)
            if ptup in ins_tm_seen or _path_has_tr(fp, ac, asc, perm_only=False):
                continue
            lp_str = ",".join(f"+{x}" if x > 0 else str(x) for x in fp)
            ins_tm_seen.add(ptup)
            osm_tr_by_path[ptup].append((ac, abb, asc, False))
            ins_v37_timed.append(("no_path", lp_str, ac, abb, asc, o_days, o_tws, "migrated_v37"))
            if len(ins_tm_samples) < 25:
                ins_tm_samples.append((l0[3], l1[3], round(tdeg, 1), f"cbs={ac}{abb}{asc}", o_days, o_tws, lp_str))

    print(
        f"[HardenV37] [V37-3/5] new 24/7 TRs={len(ins_v37_247):,}, new timed TRs={len(ins_v37_timed):,}, "
        f"tight BB0={len(upd_bb0_v37):,} ({time.time()-t0:.1f}s)",
        flush=True,
    )

    # ------------------------------------------------------------------
    # [V37-6] Stale/orphaned scooter_two_stage_turns cleanup
    # ------------------------------------------------------------------
    ref_hk_pts: dict[tuple[int, int], list[tuple[float, float, float]]] = defaultdict(list)
    for rlid, rdir in lcon.execute("SELECT link_id, direction FROM scooter_two_stage_turns"):
        rl = ref_links.get(rlid)
        if not rl:
            continue
        use_bwd = False if rl[6] == "forward" else (True if rl[6] == "backward" else (rdir == "forward"))
        pts = rl[16]
        ex, ey = pts[0] if use_bwd else pts[-1]
        rb = _brg(pts[1], pts[0]) if use_bwd else _brg(pts[-2], pts[-1])
        ref_hk_pts[(int(ex * 500), int(ey * 500))].append((ex, ey, rb))

    del_stale_hooks: list[tuple[int, str]] = []
    del_hook_samples: list[tuple] = []
    for hlid, hdir in ocon.execute("SELECT link_id, direction FROM scooter_two_stage_turns"):
        o = osm_links.get(hlid)
        if not o:
            del_stale_hooks.append((hlid, hdir))
            continue
        ow = o[7]
        bad_dir = (ow == "closed") or (o[11] == 0) or (hdir == "forward" and ow == "backward") or (hdir == "backward" and ow == "forward")
        pts = o[17]
        ex, ey = pts[-1] if hdir == "forward" else pts[0]
        ob = _brg(pts[-2], pts[-1]) if hdir == "forward" else _brg(pts[1], pts[0])
        gx, gy = int(ex * 500), int(ey * 500)
        best_d = 1e9
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for rex, rey, rb in ref_hk_pts.get((gx + dx, gy + dy), ()):
                    if _ang_diff(ob, rb) <= 35.0:
                        dd = _hav_m((ex, ey), (rex, rey))
                        if dd < best_d:
                            best_d = dd
        if bad_dir or best_d > 60.0:
            del_stale_hooks.append((hlid, hdir))
            if len(del_hook_samples) < 20:
                del_hook_samples.append((hlid, hdir, o[3], o[5], ow, round(best_d, 1), bad_dir))

    print(f"[HardenV37] [V37-6] stale/illegal scooter_two_stage_turns purged={len(del_stale_hooks):,} ({time.time()-t0:.1f}s)", flush=True)

    all_ow_updates: list[tuple[str, int]] = []
    for lid, (new_ow, _, _, _) in v37_1a_ow_updates.items():
        all_ow_updates.append((new_ow, lid))
    for lid, (new_ow, _, _, _) in v37_1b_stubs_reopened.items():
        all_ow_updates.append((new_ow, lid))
    for lid, new_ow in comb_2.items():
        all_ow_updates.append((new_ow, lid))

    all_ins_v37 = ins_v37_247 + ins_v37_timed

    if not dry_run:
        ocon.execute("DELETE FROM turn_restrictions WHERE source = 'migrated_v37'")
        if new_osm_tws:
            ocon.executemany(
                "INSERT INTO time_windows (window_id, date_from, date_to, time_from, time_to) VALUES (?,?,?,?,?)",
                new_osm_tws,
            )
        if all_ow_updates:
            ocon.executemany("UPDATE road_links SET oneway=? WHERE link_id=?", all_ow_updates)
        if del_y_phantom:
            ocon.executemany("DELETE FROM turn_restrictions WHERE restriction_id=?", [(r,) for r in del_y_phantom])
        if upd_bb0_v37:
            ocon.executemany("UPDATE turn_restrictions SET applies_bigbike=0 WHERE restriction_id=?", [(r,) for r in upd_bb0_v37])
        if all_ins_v37:
            ocon.executemany(
                "INSERT INTO turn_restrictions (rule_type, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids, source) VALUES (?,?,?,?,?,?,?,?)",
                all_ins_v37,
            )
        if del_stale_hooks:
            ocon.executemany("DELETE FROM scooter_two_stage_turns WHERE link_id=? AND direction=?", del_stale_hooks)
        ocon.commit()
        ocon.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        ocon.execute("PRAGMA journal_mode=DELETE")

    ocon.close()
    lcon.close()
    res = {
        "dry_run": dry_run,
        "v37_1a_scc_multinode_traps_healed": len(v37_1a_ow_updates),
        "v37_1a_remaining_public_multinode_scc": multi_traps_after_1,
        "v37_1b_deg1_public_stubs_reopened": len(v37_1b_stubs_reopened),
        "v37_2a_local_alley_missing_oneways": len(v37_2a_safe),
        "v37_2b_local_alley_inverted_oneways": len(v37_2b_safe),
        "v37_3_missing_24x7_trs_recovered": len(ins_v37_247),
        "v37_4_overmigrated_y_slip_phantoms_purged": len(del_y_phantom),
        "v37_5a_missing_timed_trs_recovered": len(ins_v37_timed),
        "v37_5b_tight_cbs100_bigbike_restored": len(upd_bb0_v37),
        "v37_6_stale_hook_turns_purged": len(del_stale_hooks),
        "elapsed_sec": round(time.time() - t0, 1),
    }
    print(f"[HardenV37] Done in {res['elapsed_sec']}s: {json.dumps(res, ensure_ascii=False)}", flush=True)
    if dry_run:
        print("  [DryRun] V37-1A SCC healed:", list(v37_1a_ow_updates.items())[:25], flush=True)
        print("  [DryRun] V37-1B Stubs reopened:", list(v37_1b_stubs_reopened.items())[:15], flush=True)
        print("  [DryRun] V37-2A Local missing OW:", [(k, osm_links[k][3], v) for k, v in list(v37_2a_safe.items())[:15]], flush=True)
        print("  [DryRun] V37-2B Local inverted OW:", [(k, osm_links[k][3], v) for k, v in list(v37_2b_safe.items())[:15]], flush=True)
        print("  [DryRun] V37-3 Missing 24/7 TRs:", ins_247_samples[:20], flush=True)
        print("  [DryRun] V37-4 Y/Slip Phantoms purged:", del_y_samples[:20], flush=True)
        print("  [DryRun] V37-5A Missing Timed TRs:", ins_tm_samples[:20], flush=True)
        print("  [DryRun] V37-5B Tight BB0:", upd_bb0_samples[:15], flush=True)
        print("  [DryRun] V37-6 Stale Hooks:", del_hook_samples[:15], flush=True)
    return res


def harden_v38_in_gpkg(
    gpkg_path: str,
    legacy_path: str = "",
    overrides_path: str = "",
    dry_run: bool = False,
) -> dict:
    """All-22-counties v38 systemic hardening pass (Pillars 1-5):
    P1: Purge wrong-way / disconnected / TR-contradicting lane_connections; repair gapped & mixed
        lateral-inversion approaches; backfill missing freeway/expressway diverge split lanes.
    P2: Re-bind wrong-way, heading-inverted (e.g. Guanyin Tunnel NB, Beiyi Rd Sec 7, County 174),
        and far-misbound enforcement_cameras onto nearest legal heading-aligned links; align
        officially verified section-speed start/end speed limits (226->60, 9026->70).
    P3: Purge wrong-way & applies-nobody turn_restrictions; purge stale deg_out<=1 mid-block
        scooter_two_stage_turns; restore Binjiang St expressway ramp BigBike continuity (47440/47441);
        enforce Reference-corroborated fast_lane allow_scooter=0 where parallel slow_lane exists;
        seal freeway-only service_area internal scooter/bigbike trap links.
    P4: Idempotently materialize enabled `added_links` from custom_overrides.json (10 PBF-verified
        missing drivable public roads & Lingang Rd Sec 2 fast/slow cutout) into ShioriOsmMaster.gpkg.
    P5: Smooth same-name continuous speed_spike_sandwich_ge30 cliffs (e.g. 台61 surface bridge 40->90->40)
        and short <=25m <=30 km/h arterial stubs; heal deg-1 one-way cul-de-sac dead-end traps on
        local/lane/minor/collector roads; heal short <=45m same-name viaduct/tunnel 1-link flickers.
    """
    t0 = time.time()
    con = sqlite3.connect(gpkg_path)
    cur = con.cursor()
    cur.execute("PRAGMA cache_size = -65536;")
    stats: dict = {"dry_run": dry_run}

    def _bearing_deg(x1: float, y1: float, x2: float, y2: float) -> float:
        return (math.degrees(math.atan2(x2 - x1, y2 - y1)) + 360.0) % 360.0

    def _adiff(a: float, b: float) -> float:
        return abs((a - b + 540.0) % 360.0 - 180.0)

    def _sdelta(a: float, b: float) -> float:
        d = (b - a + 540.0) % 360.0 - 180.0
        return d

    def _proj_poly(px: float, py: float, poly97: list[tuple[float, float]]):
        bd2 = 1e18
        boff = 0.0
        bbrg = 0.0
        cum = 0.0
        for i in range(len(poly97) - 1):
            x1, y1 = poly97[i]
            x2, y2 = poly97[i + 1]
            dx, dy = x2 - x1, y2 - y1
            l2 = dx * dx + dy * dy
            sl = math.sqrt(l2)
            t = 0.0 if l2 < 1e-12 else max(0.0, min(1.0, ((px - x1) * dx + (py - y1) * dy) / l2))
            qx, qy = x1 + t * dx, y1 + t * dy
            d2 = (px - qx) ** 2 + (py - qy) ** 2
            if d2 < bd2:
                bd2 = d2
                boff = cum + t * sl
                bbrg = _bearing_deg(x1, y1, x2, y2) if sl > 1e-4 else 0.0
            cum += sl
        return math.sqrt(bd2), boff, cum, bbrg

    def _encode_gpkg_point(lon: float, lat: float) -> bytes:
        hdr = b"GP" + bytes([0, 0x01]) + struct.pack("<i", 4326)
        wkb = struct.pack("<BIdd", 1, 1, lon, lat)
        return hdr + wkb

    def _encode_gpkg_linestring(coords: list[tuple[float, float]]) -> bytes:
        xs = [c[0] for c in coords]
        ys = [c[1] for c in coords]
        hdr = b"GP" + bytes([0, 0x03]) + struct.pack("<i", 4326)
        env = struct.pack("<dddd", min(xs), max(xs), min(ys), max(ys))
        wkb = struct.pack("<BII", 1, 2, len(coords)) + b"".join(struct.pack("<dd", x, y) for x, y in coords)
        return hdr + env + wkb

    # Load nodes & links metadata
    nodes: dict[int, tuple[int, int]] = {
        nid: (int(x), int(y)) for nid, x, y in cur.execute("SELECT node_id, x_twd97, y_twd97 FROM road_nodes")
    }
    links: dict[int, list] = {}
    node_inc: dict[int, list[tuple[int, int, bool]]] = collections.defaultdict(list)
    # list indices: 0=u, 1=v, 2=name, 3=rref, 4=rclass, 5=rform, 6=ow, 7=lm, 8=sf, 9=sb, 10=acar, 11=abig, 12=asco, 13=elev, 14=tun, 15=rmp
    for row in cur.execute(
        "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, length_m, "
        "speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter, is_elevated, is_tunnel, is_ramp "
        "FROM road_links"
    ):
        lid = row[0]
        rec = list(row[1:])
        links[lid] = rec
        node_inc[rec[0]].append((lid, rec[1], True))
        node_inc[rec[1]].append((lid, rec[0], False))

    link_updates: dict[int, dict] = collections.defaultdict(dict)

    # =========================================================================
    # PILLAR 3E & 3C & 3D: Vehicle Access Fixes
    # =========================================================================
    # 3C: Binjiang St expressway ramp BigBike corridor (47440/47441 -> Jianguo Expwy 20674)
    p3_binjiang_fixed = 0
    for lid in (47440, 47441):
        if lid in links and links[lid][2] == "濱江街入口匝道" and links[lid][10] == 1 and links[lid][11] == 0:
            links[lid][11] = 1
            link_updates[lid]["allow_bigbike"] = 1
            p3_binjiang_fixed += 1

    # 3D: Reference-corroborated fast_lane allow_scooter=0 (only where a parallel slow_lane allow_scooter=1 exists!)
    p3_fast_lane_scooter_fixed = 0
    fast_cands = [
        lid for lid, l in links.items()
        if l[5] == "fast_lane" and l[12] == 1 and l[4] in ("arterial", "major_road", "highway")
    ]
    if fast_cands and legacy_path and os.path.exists(legacy_path):
        # Index OSM slow_lanes with allow_scooter=1 in 60m grid
        slow_grid: dict[tuple[int, int], list[tuple[float, float]]] = collections.defaultdict(list)
        for lid, l in links.items():
            if l[5] == "slow_lane" and l[12] == 1:
                p1 = nodes.get(l[0])
                p2 = nodes.get(l[1])
                if p1 and p2:
                    mx, my = 0.5 * (p1[0] + p2[0]), 0.5 * (p1[1] + p2[1])
                    slow_grid[(int(mx // 60), int(my // 60))].append((mx, my))

        # Index Reference fast_lane allow_scooter=0 in 60m grid
        rcon = sqlite3.connect(f"file:{legacy_path}?mode=ro", uri=True)
        ref_fl_grid: dict[tuple[int, int], list[tuple[float, float, float]]] = collections.defaultdict(list)
        rnodes = {nid: (x, y) for nid, x, y in rcon.execute("SELECT node_id, x_twd97, y_twd97 FROM road_nodes")}
        for ru, rv in rcon.execute(
            "SELECT from_node, to_node FROM road_links WHERE road_form='fast_lane' AND allow_scooter=0"
        ):
            p1 = rnodes.get(ru)
            p2 = rnodes.get(rv)
            if not p1 or not p2:
                continue
            mx, my = 0.5 * (p1[0] + p2[0]), 0.5 * (p1[1] + p2[1])
            rb = _bearing_deg(p1[0], p1[1], p2[0], p2[1])
            ref_fl_grid[(int(mx // 60), int(my // 60))].append((mx, my, rb))
        rcon.close()
        del rnodes

        for lid in fast_cands:
            l = links[lid]
            p1, p2 = nodes.get(l[0]), nodes.get(l[1])
            if not p1 or not p2:
                continue
            mx, my = 0.5 * (p1[0] + p2[0]), 0.5 * (p1[1] + p2[1])
            ob = _bearing_deg(p1[0], p1[1], p2[0], p2[1])
            gx, gy = int(mx // 60), int(my // 60)
            has_slow = False
            for ox in (-1, 0, 1):
                for oy in (-1, 0, 1):
                    for sx, sy in slow_grid.get((gx + ox, gy + oy), ()):
                        if (sx - mx) ** 2 + (sy - my) ** 2 <= 45.0 * 45.0:
                            has_slow = True
                            break
                    if has_slow:
                        break
                if has_slow:
                    break
            if not has_slow:
                continue
            has_ref_fl = False
            for ox in (-1, 0, 1):
                for oy in (-1, 0, 1):
                    for rx, ry, rb in ref_fl_grid.get((gx + ox, gy + oy), ()):
                        if (rx - mx) ** 2 + (ry - my) ** 2 <= 35.0 * 35.0:
                            if min(_adiff(ob, rb), _adiff(ob, (rb + 180.0) % 360.0)) <= 30.0:
                                has_ref_fl = True
                                break
                    if has_ref_fl:
                        break
                if has_ref_fl:
                    break
            if has_ref_fl:
                l[12] = 0
                link_updates[lid]["allow_scooter"] = 0
                p3_fast_lane_scooter_fixed += 1

    # 3E: Seal freeway-only service_area internal scooter/bigbike trap links
    # Find connected components of road_form='service_area' with allow_scooter=1 or allow_bigbike=1
    # whose ONLY boundary edges to non-service_area links are freeway/freeway_ramp (allow_bigbike=0, allow_scooter=0)
    p3_service_area_sealed = 0
    sa_lids = [lid for lid, l in links.items() if l[5] == "service_area" and (l[11] == 1 or l[12] == 1)]
    sa_set = set(sa_lids)
    sa_visited: set[int] = set()
    for start_lid in sa_lids:
        if start_lid in sa_visited:
            continue
        comp_lids = []
        q = [start_lid]
        sa_visited.add(start_lid)
        has_public_moto_exit = False
        touches_freeway = False
        while q:
            cl = q.pop()
            comp_lids.append(cl)
            u, v = links[cl][0], links[cl][1]
            for nd in (u, v):
                for olid, _, _ in node_inc[nd]:
                    if olid == cl:
                        continue
                    if olid in sa_set:
                        if olid not in sa_visited:
                            sa_visited.add(olid)
                            q.append(olid)
                    else:
                        ol = links[olid]
                        if ol[4] == "freeway" or ol[5] == "freeway_ramp":
                            touches_freeway = True
                        elif ol[11] == 1 or ol[12] == 1:
                            if ol[5] != "restricted_lane":
                                has_public_moto_exit = True
        if touches_freeway and not has_public_moto_exit:
            for cl in comp_lids:
                if links[cl][11] != 0 or links[cl][12] != 0:
                    links[cl][11] = 0
                    links[cl][12] = 0
                    link_updates[cl]["allow_bigbike"] = 0
                    link_updates[cl]["allow_scooter"] = 0
                    p3_service_area_sealed += 1

    # =========================================================================
    # PILLAR 5A, 5B, 5C: Speed Cliffs, Deg-1 One-Way Traps, Elev/Tunnel Flickers
    # =========================================================================
    # 5A: Smooth same-name continuous degree-2 speed_spike_sandwich_ge30 + short <=25m arterial stubs
    p5_speed_cliffs_fixed = 0
    for lid, l in links.items():
        u, v, name, rref, rclass, rform, ow, lm, sf, sb, acar, abig, asco, elev, tun, rmp = l
        if not name or rmp == 1 or rclass in ("freeway", "expressway"):
            continue
        if acar == 0 and abig == 0 and asco == 0:
            continue
        same_u = [links[ol] for ol, _, _ in node_inc[u] if ol != lid and links[ol][2] == name and links[ol][15] == 0]
        same_v = [links[ol] for ol, _, _ in node_inc[v] if ol != lid and links[ol][2] == name and links[ol][15] == 0]
        if len(same_u) == 1 and len(same_v) == 1 and lm <= 200:
            su = max(same_u[0][8], same_u[0][9])
            sv = max(same_v[0][8], same_v[0][9])
            spd_cur = max(sf if ow != "backward" else 0, sb if ow != "forward" else 0)
            if su >= 20 and sv >= 20 and abs(su - sv) <= 10 and abs(spd_cur - su) >= 30:
                target_spd = int(round((su + sv) / 2.0 / 10.0) * 10)
                target_spd = max(20, min(90, target_spd))
                if target_spd != sf or target_spd != sb:
                    l[8] = target_spd
                    l[9] = target_spd
                    link_updates[lid]["speed_fwd_kmh"] = target_spd
                    link_updates[lid]["speed_bwd_kmh"] = target_spd
                    p5_speed_cliffs_fixed += 1
                    continue
        # Short <=25m arterial/highway stub with speed <=30 adjacent to same-name >=60 links on at least one end
        if lm <= 25 and rclass in ("arterial", "highway", "major_road") and sf <= 30 and sb <= 30:
            same_all = same_u + same_v
            if same_all and all(max(x[8], x[9]) >= 60 for x in same_all):
                target_spd = min(max(x[8], x[9]) for x in same_all)
                l[8] = target_spd
                l[9] = target_spd
                link_updates[lid]["speed_fwd_kmh"] = target_spd
                link_updates[lid]["speed_bwd_kmh"] = target_spd
                p5_speed_cliffs_fixed += 1

    # 5B: Heal degree-1 one-way cul-de-sac dead-end traps on local/lane/minor/collector non-ramp roads
    p5_deg1_oneway_healed = 0
    for nd, inc in node_inc.items():
        if len(inc) != 1:
            continue
        lid, other_nd, _ = inc[0]
        l = links[lid]
        if l[6] in ("forward", "backward") and l[15] == 0 and l[7] <= 250 and l[4] in ("local", "lane", "alley", "minor_road", "collector") and l[5] not in ("roundabout", "fast_lane", "slow_lane", "freeway_ramp", "interchange_ramp", "system_interchange_ramp"):
            if l[10] == 1 or l[11] == 1 or l[12] == 1:
                l[6] = "both"
                link_updates[lid]["oneway"] = "both"
                p5_deg1_oneway_healed += 1

    # 5C: Heal short <=45m same-name viaduct/tunnel 1-link flickers (only restoring missing elev/tunnel gap!)
    p5_elev_flickers_healed = 0
    p5_tunnel_flickers_healed = 0
    for lid, l in links.items():
        u, v, name, rref, rclass, rform, ow, lm, sf, sb, acar, abig, asco, elev, tun, rmp = l
        if not name or lm > 45 or rmp == 1:
            continue
        same_u = [links[ol] for ol, _, _ in node_inc[u] if ol != lid and links[ol][2] == name and links[ol][15] == 0]
        same_v = [links[ol] for ol, _, _ in node_inc[v] if ol != lid and links[ol][2] == name and links[ol][15] == 0]
        if not same_u or not same_v:
            continue
        if elev == 0 and rclass in ("freeway", "expressway") and all(x[13] == 1 for x in same_u) and all(x[13] == 1 for x in same_v):
            l[13] = 1
            link_updates[lid]["is_elevated"] = 1
            p5_elev_flickers_healed += 1
        if tun == 0 and all(x[14] == 1 for x in same_u) and all(x[14] == 1 for x in same_v):
            l[14] = 1
            link_updates[lid]["is_tunnel"] = 1
            p5_tunnel_flickers_healed += 1

    # =========================================================================
    # PILLAR 3A & 3B: Turn Restrictions & Scooter Two-Stage Turns Hygiene
    # =========================================================================
    tr_delete_ids: list[int] = []
    all_day_car_tr_pairs: set[tuple[int, int]] = set()
    all_day_tws = {
        str(r[0]) for r in cur.execute("SELECT window_id, date_from, date_to, time_from, time_to FROM time_windows")
        if r[1] == "01-01" and r[2] == "12-31" and r[3] == "00:00" and r[4] in ("24:00", "23:59")
    }
    for rid, lpath, ac, ab, asc, days, tws in cur.execute(
        "SELECT restriction_id, link_path, applies_car, applies_bigbike, applies_scooter, days, time_window_ids FROM turn_restrictions"
    ):
        if ac == 0 and ab == 0 and asc == 0:
            tr_delete_ids.append(rid)
            continue
        toks = [t.strip() for t in str(lpath or "").split(",") if t.strip()]
        if len(toks) < 2:
            tr_delete_ids.append(rid)
            continue
        bad = False
        parsed = []
        for t in toks:
            fwd = not t.startswith("-")
            s = t.lstrip("+-")
            if not s.isdigit() or int(s) not in links:
                bad = True
                break
            lid = int(s)
            ow = links[lid][6]
            if (fwd and ow == "backward") or (not fwd and ow == "forward") or ow == "closed":
                bad = True
                break
            parsed.append((lid, fwd))
        if not bad:
            for i in range(len(parsed) - 1):
                lid, fwd = parsed[i]
                nlid, nfwd = parsed[i + 1]
                exit_nd = links[lid][1] if fwd else links[lid][0]
                entry_nd = links[nlid][0] if nfwd else links[nlid][1]
                if exit_nd != entry_nd:
                    bad = True
                    break
        if bad:
            tr_delete_ids.append(rid)
        elif ac == 1 and len(parsed) == 2 and days in ("all", "", None) and (tws in ("", None) or str(tws) in all_day_tws):
            all_day_car_tr_pairs.add((parsed[0][0], parsed[1][0]))

    hook_delete_ids: list[int] = []
    for hid, lid, hdir in cur.execute("SELECT id, link_id, direction FROM scooter_two_stage_turns"):
        if lid not in links:
            hook_delete_ids.append(hid)
            continue
        l = links[lid]
        ow = l[6]
        if l[12] == 0 or l[13] == 1 or l[15] == 1 or l[4] in ("freeway", "expressway"):
            hook_delete_ids.append(hid)
            continue
        if (hdir == "forward" and ow == "backward") or (hdir == "backward" and ow == "forward") or ow == "closed":
            hook_delete_ids.append(hid)
            continue
        exit_nd = l[1] if hdir == "forward" else l[0]
        deg_out = 0
        for olid, _, ofwd in node_inc[exit_nd]:
            if olid == lid:
                continue
            ol = links[olid]
            if (ofwd and ol[6] == "backward") or (not ofwd and ol[6] == "forward") or ol[6] == "closed":
                continue
            if ol[12] == 1:
                deg_out += 1
        if deg_out <= 1:
            hook_delete_ids.append(hid)

    # =========================================================================
    # PILLAR 1: lane_connections Hygiene, Gap/Inversion Repair & Highway Split Backfill
    # =========================================================================
    lc_delete_ids: list[int] = []
    lc_inserts: list[tuple] = []
    # Group valid rows by (from_link_id, exit_node) for gap & inversion checks
    app_rows: dict[tuple[int, int], list[tuple]] = collections.defaultdict(list)
    p1_ww_or_disc = 0
    p1_tr_conflict = 0

    for lcid, flid, flane, lcnt, arrows_str, to_csv, src in cur.execute(
        "SELECT id, from_link_id, first_lane, lane_count, lane_arrows, to_link_ids, source FROM lane_connections"
    ):
        if flid not in links or flane is None or lcnt is None or flane < 1 or lcnt < 1 or (flane - 1 + lcnt) > 8:
            lc_delete_ids.append(lcid)
            p1_ww_or_disc += 1
            continue
        toks = [t.strip() for t in str(to_csv or "").split(",") if t.strip()]
        if not toks or any((not t.isdigit() or int(t) not in links) for t in toks):
            lc_delete_ids.append(lcid)
            p1_ww_or_disc += 1
            continue
        tids = [int(t) for t in toks]
        la = links[flid]
        lb = links[tids[0]]
        if la[1] == lb[0] or la[1] == lb[1]:
            exit_nd = la[1]
            a_fwd = True
        elif la[0] == lb[0] or la[0] == lb[1]:
            exit_nd = la[0]
            a_fwd = False
        else:
            lc_delete_ids.append(lcid)
            p1_ww_or_disc += 1
            continue
        if (a_fwd and la[6] == "backward") or (not a_fwd and la[6] == "forward") or la[6] == "closed":
            lc_delete_ids.append(lcid)
            p1_ww_or_disc += 1
            continue
        b_fwd = (lb[0] == exit_nd)
        if (b_fwd and lb[6] == "backward") or (not b_fwd and lb[6] == "forward") or lb[6] == "closed":
            lc_delete_ids.append(lcid)
            p1_ww_or_disc += 1
            continue
        # Multi-hop connectivity check
        if len(tids) > 1:
            cur_nd = lb[1] if b_fwd else lb[0]
            chain_bad = False
            for k in range(1, len(tids)):
                lk = links[tids[k]]
                if lk[0] == cur_nd:
                    cur_nd = lk[1]
                elif lk[1] == cur_nd:
                    cur_nd = lk[0]
                else:
                    chain_bad = True
                    break
            if chain_bad:
                lc_delete_ids.append(lcid)
                p1_ww_or_disc += 1
                continue
        if (flid, tids[0]) in all_day_car_tr_pairs:
            lc_delete_ids.append(lcid)
            p1_tr_conflict += 1
            continue
        app_rows[(flid, exit_nd)].append((lcid, flane, lcnt, str(arrows_str or ""), tids[0], to_csv, src))

    # 1D & 1E: Repair gapped approaches & true mixed lateral inversions
    p1_gapped_repaired = 0
    p1_gapped_purged = 0
    p1_latinv_purged = 0
    for (flid, exit_nd), rows in app_rows.items():
        ml = max(r[1] - 1 + r[2] for r in rows)
        if ml < 2:
            continue
        arrs = [0] * ml
        for _, flane, lcnt, a_str, _, _, _ in rows:
            parts = a_str.split("|")
            for i in range(min(lcnt, len(parts))):
                b = 0
                if "L" in parts[i]: b |= 1
                if "S" in parts[i]: b |= 2
                if "R" in parts[i]: b |= 4
                if "U" in parts[i]: b |= 8
                arrs[flane - 1 + i] |= b

        # Check gap
        missing_slots = [i for i in range(ml) if arrs[i] == 0]
        if missing_slots:
            # Try to find a straight continuation outgoing link at exit_nd not yet in rows
            la = links[flid]
            entry_nd = la[0] if exit_nd == la[1] else la[1]
            in_brg = _bearing_deg(nodes[entry_nd][0], nodes[entry_nd][1], nodes[exit_nd][0], nodes[exit_nd][1]) if (entry_nd in nodes and exit_nd in nodes) else None
            best_straight = None
            best_ang = 30.0
            if in_brg is not None:
                for olid, onode, ofwd in node_inc[exit_nd]:
                    if olid == flid:
                        continue
                    ol = links[olid]
                    if (ofwd and ol[6] == "backward") or (not ofwd and ol[6] == "forward") or ol[10] == 0:
                        continue
                    if onode in nodes:
                        ob = _bearing_deg(nodes[exit_nd][0], nodes[exit_nd][1], nodes[onode][0], nodes[onode][1])
                        ang = _adiff(in_brg, ob)
                        if ang < best_ang:
                            best_ang = ang
                            best_straight = olid
            if best_straight is not None:
                # Fill each contiguous missing slot run with 'S' -> best_straight
                for slot in missing_slots:
                    lc_inserts.append((flid, slot + 1, 1, "S", str(best_straight), "harden_v38_gap"))
                    arrs[slot] |= 2
                p1_gapped_repaired += 1
            else:
                for r in rows:
                    lc_delete_ids.append(r[0])
                p1_gapped_purged += 1
                continue

        # Check true mixed lateral inversion (lane 0 pure R while not all R, OR rightmost pure L while not all L)
        all_r = all(x == 4 for x in arrs)
        all_l = all(x == 1 for x in arrs)
        if (arrs[0] == 4 and not all_r) or (arrs[-1] == 1 and not all_l):
            # Drop the offending inverted row(s) whose arrow is pure R on lane 0 or pure L on lane ml-1
            dropped_any = False
            for r in rows:
                lcid, flane, lcnt, a_str, tid0, _, _ = r
                parts = a_str.split("|")
                bad_row = False
                if arrs[0] == 4 and not all_r and flane == 1 and parts and parts[0] == "R":
                    bad_row = True
                if arrs[-1] == 1 and not all_l and (flane - 1 + lcnt) == ml and parts and parts[-1] == "L":
                    bad_row = True
                if bad_row:
                    lc_delete_ids.append(lcid)
                    dropped_any = True
            if dropped_any:
                # Purge entire corrupted approach if dropping left a gap
                remaining_arrs = [0] * ml
                rem_ids = []
                bad_set = set(lc_delete_ids[-len(rows):])
                for r in rows:
                    if r[0] in bad_set:
                        continue
                    rem_ids.append(r[0])
                    parts = r[3].split("|")
                    for i in range(min(r[2], len(parts))):
                        b = (1 if "L" in parts[i] else 0) | (2 if "S" in parts[i] else 0) | (4 if "R" in parts[i] else 0) | (8 if "U" in parts[i] else 0)
                        remaining_arrs[r[1] - 1 + i] |= b
                if any(x == 0 for x in remaining_arrs):
                    lc_delete_ids.extend(rem_ids)
                p1_latinv_purged += 1

    # 1F: Backfill missing freeway/expressway mainline->(mainline + off-ramp) split lane_connections
    p1_hwy_splits_added = 0
    for lid, l in links.items():
        u, v, name, rref, rclass, rform, ow, lm, sf, sb, acar, abig, asco, elev, tun, rmp = l
        if rclass not in ("freeway", "expressway") or rmp == 1 or acar == 0:
            continue
        for fwd in (True, False):
            if (fwd and ow == "backward") or (not fwd and ow == "forward") or ow == "closed":
                continue
            exit_nd = v if fwd else u
            entry_nd = u if fwd else v
            if (lid, exit_nd) in app_rows or entry_nd not in nodes or exit_nd not in nodes:
                continue
            outs = []
            for olid, onode, ofwd in node_inc[exit_nd]:
                if olid == lid:
                    continue
                ol = links[olid]
                if (ofwd and ol[6] == "backward") or (not ofwd and ol[6] == "forward") or ol[10] == 0:
                    continue
                if onode in nodes:
                    outs.append((olid, onode, ol))
            if len(outs) != 2:
                continue
            mains = [o for o in outs if o[2][15] == 0 and o[2][4] in ("freeway", "expressway")]
            ramps = [o for o in outs if o[2][15] == 1]
            if len(mains) == 1 and len(ramps) == 1:
                main_id, main_nd, _ = mains[0]
                ramp_id, ramp_nd, _ = ramps[0]
                b_main = _bearing_deg(nodes[exit_nd][0], nodes[exit_nd][1], nodes[main_nd][0], nodes[main_nd][1])
                b_ramp = _bearing_deg(nodes[exit_nd][0], nodes[exit_nd][1], nodes[ramp_nd][0], nodes[ramp_nd][1])
                sd = _sdelta(b_main, b_ramp)
                if sd >= 0.0:
                    # Right off-ramp: 3-lane standard highway split [S][S][S|R] (lanes 1-2 mainline, lane 3 ramp+straight)
                    lc_inserts.append((lid, 1, 2, "S|S", str(main_id), "harden_v38_hwy_split"))
                    lc_inserts.append((lid, 3, 1, "R", str(ramp_id), "harden_v38_hwy_split"))
                else:
                    # Left off-ramp: [L][S][S]
                    lc_inserts.append((lid, 1, 1, "L", str(ramp_id), "harden_v38_hwy_split"))
                    lc_inserts.append((lid, 2, 2, "S|S", str(main_id), "harden_v38_hwy_split"))
                p1_hwy_splits_added += 1

    # =========================================================================
    # PILLAR 2: Enforcement Camera Binding & Section Speed Consistency Repair
    # =========================================================================
    cam_rebinds: list[tuple] = []  # (new_lid, new_dir, new_off, cid)
    cam_speed_updates: list[tuple] = []  # (new_spd, cid)

    # First identify cameras needing rebinding: wrong_way, heading_mismatch > 75 deg, or far > 25m
    cam_rows = list(cur.execute(
        "SELECT camera_id, camera_type, link_id, direction, offset_m, speed_limit_kmh, heading_deg, road_name, geom "
        "FROM enforcement_cameras"
    ))
    bound_lids = {r[2] for r in cam_rows if r[2] in links}
    bound_geoms97: dict[int, list[tuple[float, float]]] = {}
    bl_list = list(bound_lids)
    for i in range(0, len(bl_list), 900):
        ch = bl_list[i:i + 900]
        for lid, gblob in cur.execute(f"SELECT link_id, geom FROM road_links WHERE link_id IN ({','.join('?' * len(ch))})", ch):
            if gblob:
                wgs = decode_linestring(gblob)
                if len(wgs) >= 2:
                    bound_geoms97[lid] = [wgs84_to_twd97(lo, la) for lo, la in wgs]

    suspect_cams = []
    for cid, ctype, lid, cdir, off_m, spd, hdg, rname, gblob in cam_rows:
        if not gblob:
            continue
        pt = decode_point(gblob)
        if not pt:
            continue
        cx, cy = wgs84_to_twd97(pt[0], pt[1])
        if lid not in links:
            suspect_cams.append((cid, ctype, lid, cdir, off_m, hdg, rname or "", cx, cy, "invalid_link", 999.0, 180.0))
            continue
        l = links[lid]
        fwd = (cdir != "backward")
        ww = (fwd and l[6] == "backward") or (not fwd and l[6] == "forward") or (l[6] == "closed")
        poly = bound_geoms97.get(lid)
        d_cur, hdiff_cur = 0.0, 0.0
        if poly:
            d_cur, _, _, sb = _proj_poly(cx, cy, poly)
            lbrg = sb if fwd else (sb + 180.0) % 360.0
            hdiff_cur = _adiff(hdg, lbrg)
        if ww or hdiff_cur > 75.0 or d_cur > 25.0:
            reason = "wrong_way" if ww else ("heading" if hdiff_cur > 75.0 else "far")
            suspect_cams.append((cid, ctype, lid, cdir, off_m, hdg, rname or "", cx, cy, reason, d_cur, hdiff_cur))

    # Build quick node grid ONLY if we have suspect cameras
    if suspect_cams:
        nd_grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
        for nid, (nx, ny) in nodes.items():
            nd_grid[(nx // 400, ny // 400)].append(nid)
        name_to_lids: dict[str, list[int]] = collections.defaultdict(list)
        for lid, l in links.items():
            if l[2]:
                name_to_lids[l[2]].append(lid)

        cand_lid_pool: set[int] = set()
        per_cam_pool: dict[int, set[int]] = {}
        for item in suspect_cams:
            cid, _, cur_lid, _, _, _, rname, cx, cy, _, _, _ = item
            gx, gy = int(cx // 400), int(cy // 400)
            pool: set[int] = {cur_lid} if cur_lid in links else set()
            for ox in (-2, -1, 0, 1, 2):
                for oy in (-2, -1, 0, 1, 2):
                    for nid in nd_grid.get((gx + ox, gy + oy), ()):
                        for olid, _, _ in node_inc[nid]:
                            pool.add(olid)
            if rname and rname in name_to_lids:
                for olid in name_to_lids[rname]:
                    pool.add(olid)
            per_cam_pool[cid] = pool
            cand_lid_pool.update(pool)

        # Fetch missing candidate geometries in chunks
        need_fetch = [x for x in cand_lid_pool if x not in bound_geoms97]
        for i in range(0, len(need_fetch), 900):
            ch = need_fetch[i:i + 900]
            for lid, gblob in cur.execute(f"SELECT link_id, geom FROM road_links WHERE link_id IN ({','.join('?' * len(ch))})", ch):
                if gblob:
                    wgs = decode_linestring(gblob)
                    if len(wgs) >= 2:
                        bound_geoms97[lid] = [wgs84_to_twd97(lo, la) for lo, la in wgs]

        for cid, ctype, cur_lid, cur_dir, cur_off, hdg, rname, cx, cy, reason, d_cur, hdiff_cur in suspect_cams:
            best = None
            cur_l = links.get(cur_lid)
            cur_tun = cur_l[14] if cur_l else 0
            for lid in per_cam_pool[cid]:
                l = links.get(lid)
                if not l or (l[10] == 0 and l[11] == 0 and l[12] == 0) or l[6] == "closed":
                    continue
                poly = bound_geoms97.get(lid)
                if not poly:
                    continue
                d, off_u, tot, sb = _proj_poly(cx, cy, poly)
                if d > 35.0 or tot < 0.5:
                    continue
                for dstr, ok_dir, lbrg, off_dir in (
                    ("forward", l[6] in ("both", "forward"), sb, off_u),
                    ("backward", l[6] in ("both", "backward"), (sb + 180.0) % 360.0, tot - off_u),
                ):
                    if not ok_dir:
                        continue
                    ad = _adiff(hdg, lbrg)
                    same_nm = bool(rname and l[2] == rname)
                    tun_pen = 0.0 if l[14] == cur_tun else (0.0 if (same_nm and "隧道" in rname and l[14] == 1) else 12.0)
                    sc = d + ad * 0.45 + (0.0 if same_nm else 6.0) + tun_pen
                    if best is None or sc < best[0]:
                        best = (sc, d, ad, lid, dstr, max(0, min(int(l[7]), int(round(off_dir)))), same_nm)
            if best is None:
                continue
            _, bd, bad, blid, bdir, boff, bsame = best
            should_apply = False
            if reason in ("wrong_way", "invalid_link") and bad <= 45.0:
                should_apply = True
            elif reason == "heading":
                # Accept if heading drastically improves (<= 25 deg on better link, or opposite dir on same two-way link improves >= 10 deg)
                if (bad <= 25.0 and bd <= 22.0) or (blid == cur_lid and bdir != cur_dir and bad + 10.0 <= hdiff_cur):
                    should_apply = True
            elif reason == "far":
                # Accept ONLY when exact same-name link is dramatically closer (<= 10m) and reasonably heading-aligned (<= 65 deg)
                if bsame and bd <= 10.0 and bad <= 65.0 and bd + 15.0 < d_cur:
                    should_apply = True
            if should_apply and (blid != cur_lid or bdir != cur_dir):
                cam_rebinds.append((blid, bdir, boff, cid))

    # 2B: Officially verified section-speed start/end speed limit consistency
    # - 238/226: 台2線 79.7K-84K (南雅奇岩-鼻頭) official NTPC limit = 60 km/h
    # - 9020/9026: 台9線南迴改 草埔森永隧道 official THB tunnel section speed limit = 70 km/h
    for cid, target_spd in ((226, 60), (9026, 70)):
        r = cur.execute("SELECT speed_limit_kmh FROM enforcement_cameras WHERE camera_id=?", (cid,)).fetchone()
        if r and r[0] != target_spd:
            cam_speed_updates.append((target_spd, cid))

    # =========================================================================
    # PILLAR 4: Idempotent materialization of custom_overrides.json `added_links`
    # =========================================================================
    p4_added_links = 0
    p4_new_nodes: list[tuple] = []
    p4_new_links: list[tuple] = []
    p4_split_updates: list[tuple] = []
    p4_split_meta: list[tuple] = []
    if overrides_path and os.path.exists(overrides_path):
        with open(overrides_path, "r", encoding="utf-8") as f:
            ov_cfg = json.load(f)
        added_rules = [r for r in ov_cfg.get("added_links", []) if r.get("enabled", True) and len(r.get("coords") or []) >= 2]
        if added_rules:
            # Build 40m node grid + existing link midpoint grid for idempotency check
            nd_grid40: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
            for nid, (nx, ny) in nodes.items():
                nd_grid40[(nx // 40, ny // 40)].append(nid)
            mid_grid40: dict[tuple[int, int], list[tuple[float, float, int]]] = collections.defaultdict(list)
            for lid, l in links.items():
                p1, p2 = nodes.get(l[0]), nodes.get(l[1])
                if p1 and p2:
                    mx, my = 0.5 * (p1[0] + p2[0]), 0.5 * (p1[1] + p2[1])
                    mid_grid40[(int(mx // 40), int(my // 40))].append((mx, my, lid))

            next_nid = max(nodes.keys()) + 1
            next_lid = max(links.keys()) + 1

            def _find_or_snap_node(lon: float, lat: float, snap_m: float) -> int:
                nonlocal next_nid, next_lid
                x97, y97 = wgs84_to_twd97(lon, lat)
                gx, gy = int(x97 // 40), int(y97 // 40)
                best_nid = -1
                best_d = snap_m
                for ox in (-1, 0, 1):
                    for oy in (-1, 0, 1):
                        for nid in nd_grid40.get((gx + ox, gy + oy), ()):
                            nx, ny = nodes[nid]
                            d = math.hypot(nx - x97, ny - y97)
                            if d <= best_d:
                                best_d = d
                                best_nid = nid
                if best_nid >= 0:
                    return best_nid
                # Try splitting nearest existing road_link within snap_m
                cand_lids = set()
                for ox in (-2, -1, 0, 1, 2):
                    for oy in (-2, -1, 0, 1, 2):
                        for _, _, clid in mid_grid40.get((gx + ox, gy + oy), ()):
                            cand_lids.add(clid)
                best_split = None
                for clid in cand_lids:
                    row = cur.execute("SELECT geom FROM road_links WHERE link_id=?", (clid,)).fetchone()
                    if not row or not row[0]:
                        continue
                    wgs = decode_linestring(row[0])
                    if len(wgs) < 2:
                        continue
                    p97 = [wgs84_to_twd97(a, b) for a, b in wgs]
                    d, off_u, tot, _ = _proj_poly(x97, y97, p97)
                    if d <= snap_m and off_u >= 2.0 and (tot - off_u) >= 2.0:
                        if best_split is None or d < best_split[0]:
                            best_split = (d, clid, wgs, p97)
                if best_split is not None:
                    _, clid, wgs, p97 = best_split
                    # Split clid at closest segment point
                    bd2 = 1e18
                    bi, bt = 0, 0.5
                    for i in range(len(p97) - 1):
                        dx = p97[i + 1][0] - p97[i][0]
                        dy = p97[i + 1][1] - p97[i][1]
                        l2 = dx * dx + dy * dy
                        if l2 < 1e-6:
                            continue
                        t = max(0.0, min(1.0, ((x97 - p97[i][0]) * dx + (y97 - p97[i][1]) * dy) / l2))
                        px, py = p97[i][0] + t * dx, p97[i][1] + t * dy
                        d2 = (x97 - px) ** 2 + (y97 - py) ** 2
                        if d2 < bd2:
                            bd2 = d2; bi = i; bt = t
                    mlon = wgs[bi][0] + bt * (wgs[bi + 1][0] - wgs[bi][0])
                    mlat = wgs[bi][1] + bt * (wgs[bi + 1][1] - wgs[bi][1])
                    mx, my = wgs84_to_twd97(mlon, mlat)
                    mid_nid = next_nid
                    next_nid += 1
                    nodes[mid_nid] = (int(round(mx)), int(round(my)))
                    nd_grid40[(int(mx // 40), int(my // 40))].append(mid_nid)
                    p4_new_nodes.append((mid_nid, int(round(mx)), int(round(my)), _encode_gpkg_point(mlon, mlat)))

                    c1 = list(wgs[:bi + 1]) + [(mlon, mlat)]
                    c2 = [(mlon, mlat)] + list(wgs[bi + 1:])
                    p1 = [wgs84_to_twd97(a, b) for a, b in c1]
                    p2 = [wgs84_to_twd97(a, b) for a, b in c2]
                    len1 = max(1, int(round(sum(math.hypot(p1[k+1][0]-p1[k][0], p1[k+1][1]-p1[k][1]) for k in range(len(p1)-1)))))
                    len2 = max(1, int(round(sum(math.hypot(p2[k+1][0]-p2[k][0], p2[k+1][1]-p2[k][1]) for k in range(len(p2)-1)))))

                    full_row = cur.execute("SELECT * FROM road_links WHERE link_id=?", (clid,)).fetchone()
                    orig_u = full_row[1]
                    orig_to = full_row[2]
                    p4_split_updates.append((mid_nid, len1, _encode_gpkg_linestring(c1), clid))
                    links[clid][1] = mid_nid
                    links[clid][7] = len1

                    split_lid = next_lid
                    next_lid += 1
                    new_r = list(full_row)
                    new_r[0] = split_lid
                    new_r[1] = mid_nid
                    new_r[2] = orig_to
                    new_r[8] = len2
                    new_r[-1] = _encode_gpkg_linestring(c2)
                    p4_new_links.append(tuple(new_r))
                    p4_split_meta.append((clid, split_lid, orig_u, mid_nid, orig_to, len1, len2))
                    links[split_lid] = list(links[clid])
                    links[split_lid][0] = mid_nid
                    links[split_lid][1] = orig_to
                    links[split_lid][7] = len2
                    return mid_nid

                # Otherwise create new node
                nid = next_nid
                next_nid += 1
                nodes[nid] = (int(round(x97)), int(round(y97)))
                nd_grid40[(gx, gy)].append(nid)
                p4_new_nodes.append((nid, int(round(x97)), int(round(y97)), _encode_gpkg_point(lon, lat)))
                return nid

            today_str = datetime.date.today().strftime("%Y-%m-%d")
            for rule in added_rules:
                coords = [(float(pt[0]), float(pt[1])) for pt in rule["coords"]]
                pts97 = [wgs84_to_twd97(a, b) for a, b in coords]
                mid_x, mid_y = pts97[len(pts97) // 2]
                # Idempotency check: skip if an existing link connects the same start/end pair within 18m (or chord midpoint within 5m)
                gx_s, gy_s = int(pts97[0][0] // 40), int(pts97[0][1] // 40)
                already = False
                for ox in (-1, 0, 1):
                    for oy in (-1, 0, 1):
                        for emx, emy, elid in mid_grid40.get((int(mid_x // 40) + ox, int(mid_y // 40) + oy), ()):
                            if math.hypot(emx - mid_x, emy - mid_y) <= 5.0:
                                already = True
                                break
                        if already:
                            break
                    if already:
                        break
                if not already:
                    for ox in (-1, 0, 1):
                        for oy in (-1, 0, 1):
                            for nid in nd_grid40.get((gx_s + ox, gy_s + oy), ()):
                                nx, ny = nodes[nid]
                                if math.hypot(nx - pts97[0][0], ny - pts97[0][1]) <= 18.0:
                                    for olid, other_nd, _ in node_inc[nid]:
                                        onx, ony = nodes.get(other_nd, (-1e9, -1e9))
                                        if math.hypot(onx - pts97[-1][0], ony - pts97[-1][1]) <= 18.0:
                                            already = True
                                            break
                                if already:
                                    break
                            if already:
                                break
                        if already:
                            break
                if already:
                    continue
                snap_m = float(rule.get("snap_radius_m", 15.0))
                u_nid = _find_or_snap_node(coords[0][0], coords[0][1], snap_m)
                v_nid = _find_or_snap_node(coords[-1][0], coords[-1][1], snap_m)
                if u_nid == v_nid:
                    continue
                # Snap endpoint coords to exact node coords
                ux, uy = nodes[u_nid]
                vx, vy = nodes[v_nid]
                # Compute WGS84 of snapped endpoints from DB or rule
                for end_i, end_nid in ((0, u_nid), (-1, v_nid)):
                    nr = cur.execute("SELECT geom FROM road_nodes WHERE node_id=?", (end_nid,)).fetchone()
                    if nr and nr[0]:
                        pt = decode_point(nr[0])
                        if pt:
                            coords[end_i] = pt
                pts97 = [wgs84_to_twd97(a, b) for a, b in coords]
                lm = max(1, int(round(sum(math.hypot(pts97[k+1][0]-pts97[k][0], pts97[k+1][1]-pts97[k][1]) for k in range(len(pts97)-1)))))
                new_lid = next_lid
                next_lid += 1
                row_tuple = (
                    new_lid, u_nid, v_nid,
                    str(rule.get("name", "")), str(rule.get("route_ref", "")),
                    str(rule.get("road_class", "local")), str(rule.get("road_form", "normal")),
                    str(rule.get("oneway", "both")), lm,
                    int(rule.get("speed_fwd_kmh", 40)), int(rule.get("speed_bwd_kmh", rule.get("speed_fwd_kmh", 40))),
                    int(rule.get("allow_car", 1)), int(rule.get("allow_bigbike", 1)), int(rule.get("allow_scooter", 1)),
                    int(rule.get("is_elevated", 0)), int(rule.get("is_tunnel", 0)), int(rule.get("is_ramp", 0)),
                    int(rule.get("signal_fwd", 0)), int(rule.get("signal_bwd", 0)), int(rule.get("freeway_connected", 0)),
                    int(rule.get("width_level", 2)), float(rule.get("height_limit_m", 0.0)), float(rule.get("weight_limit_t", 0.0)),
                    0, 0, 0, 0,
                    "custom_override_v38", today_str,
                    _encode_gpkg_linestring(coords),
                )
                p4_new_links.append(row_tuple)
                mid_grid40[(gx, gy)].append((mid_x, mid_y, new_lid))
                p4_added_links += 1

    stats.update({
        "p1_lc_ww_or_disc_purged": p1_ww_or_disc,
        "p1_lc_tr_conflict_purged": p1_tr_conflict,
        "p1_lc_gapped_repaired": p1_gapped_repaired,
        "p1_lc_gapped_purged": p1_gapped_purged,
        "p1_lc_latinv_purged": p1_latinv_purged,
        "p1_lc_hwy_splits_added": p1_hwy_splits_added,
        "p1_lc_total_deleted": len(set(lc_delete_ids)),
        "p1_lc_total_inserted": len(lc_inserts),
        "p2_cameras_rebound": len(cam_rebinds),
        "p2_cameras_rebound_list": [(c[3], c[0], c[1], c[2]) for c in cam_rebinds],
        "p2_section_speeds_aligned": len(cam_speed_updates),
        "p3_tr_purged": len(tr_delete_ids),
        "p3_hooks_purged": len(hook_delete_ids),
        "p3_binjiang_bigbike_fixed": p3_binjiang_fixed,
        "p3_fast_lane_scooter_fixed": p3_fast_lane_scooter_fixed,
        "p3_service_area_sealed": p3_service_area_sealed,
        "p4_added_missing_links": p4_added_links,
        "p4_split_existing_links": len(p4_split_updates),
        "p5_speed_cliffs_fixed": p5_speed_cliffs_fixed,
        "p5_deg1_oneway_healed": p5_deg1_oneway_healed,
        "p5_elev_flickers_healed": p5_elev_flickers_healed,
        "p5_tunnel_flickers_healed": p5_tunnel_flickers_healed,
        "total_link_rows_updated": len(link_updates),
    })

    if not dry_run:
        cur.execute("PRAGMA synchronous = OFF;")
        cur.execute("PRAGMA journal_mode = WAL;")
        # Apply link column updates grouped by identical column sets
        by_cols: dict[tuple[str, ...], list[tuple]] = collections.defaultdict(list)
        for lid, upd in link_updates.items():
            cols = tuple(sorted(upd.keys()))
            by_cols[cols].append(tuple(upd[c] for c in cols) + (lid,))
        for cols, batch in by_cols.items():
            set_clause = ", ".join(f"{c} = ?" for c in cols)
            cur.executemany(f"UPDATE road_links SET {set_clause} WHERE link_id = ?", batch)

        # Apply Pillar 3 deletes
        if tr_delete_ids:
            cur.executemany("DELETE FROM turn_restrictions WHERE restriction_id = ?", [(x,) for x in set(tr_delete_ids)])
        if hook_delete_ids:
            cur.executemany("DELETE FROM scooter_two_stage_turns WHERE id = ?", [(x,) for x in set(hook_delete_ids)])

        # Apply Pillar 1 deletes & inserts
        if lc_delete_ids:
            cur.executemany("DELETE FROM lane_connections WHERE id = ?", [(x,) for x in set(lc_delete_ids)])
        if lc_inserts:
            cur.executemany(
                "INSERT INTO lane_connections (from_link_id, first_lane, lane_count, lane_arrows, to_link_ids, source) VALUES (?,?,?,?,?,?)",
                lc_inserts,
            )

        # Apply Pillar 2 camera rebinds & section speed alignments
        if cam_rebinds:
            cur.executemany(
                "UPDATE enforcement_cameras SET link_id = ?, direction = ?, offset_m = ? WHERE camera_id = ?",
                cam_rebinds,
            )
        if cam_speed_updates:
            cur.executemany(
                "UPDATE enforcement_cameras SET speed_limit_kmh = ? WHERE camera_id = ?",
                cam_speed_updates,
            )

        # Apply Pillar 4 added links & splits (and migrate any camera/LC/TR references across split links!)
        if p4_new_nodes:
            cur.executemany("INSERT INTO road_nodes (node_id, x_twd97, y_twd97, geom) VALUES (?,?,?,?)", p4_new_nodes)
        if p4_split_updates:
            cur.executemany("UPDATE road_links SET to_node = ?, length_m = ?, geom = ? WHERE link_id = ?", p4_split_updates)
        if p4_new_links:
            cur.executemany(
                "INSERT INTO road_links VALUES (" + ",".join("?" * 30) + ")",
                p4_new_links,
            )
        if p4_split_meta:
            for clid, split_lid, orig_u, mid_nid, orig_to, len1, len2 in p4_split_meta:
                # 1. Cameras on clid beyond split point -> move to split_lid
                for cid, cdir, coff in list(cur.execute("SELECT camera_id, direction, offset_m FROM enforcement_cameras WHERE link_id=?", (clid,))):
                    if cdir != "backward" and coff > len1:
                        cur.execute("UPDATE enforcement_cameras SET link_id=?, offset_m=? WHERE camera_id=?", (split_lid, max(0, coff - len1), cid))
                    elif cdir == "backward" and coff < len2:
                        cur.execute("UPDATE enforcement_cameras SET link_id=?, offset_m=? WHERE camera_id=?", (split_lid, coff, cid))
                    elif cdir == "backward" and coff >= len2:
                        cur.execute("UPDATE enforcement_cameras SET offset_m=? WHERE camera_id=?", (max(0, coff - len2), cid))
                # 2. lane_connections departing clid at orig_to -> re-anchor to split_lid,
                #    AND lane_connections targeting clid from orig_to -> retarget to split_lid!
                for lcid, to_csv in list(cur.execute("SELECT id, to_link_ids FROM lane_connections WHERE from_link_id=?", (clid,))):
                    first_tgt = str(to_csv or "").split(",")[0].strip()
                    if first_tgt.isdigit() and int(first_tgt) in links:
                        tl = links[int(first_tgt)]
                        if tl[0] == orig_to or tl[1] == orig_to:
                            cur.execute("UPDATE lane_connections SET from_link_id=? WHERE id=?", (split_lid, lcid))
                for lcid, flid_in, to_csv in list(cur.execute("SELECT id, from_link_id, to_link_ids FROM lane_connections WHERE to_link_ids LIKE ?", (f"%{clid}%",))):
                    toks = [t.strip() for t in str(to_csv or "").split(",") if t.strip()]
                    if str(clid) not in toks or flid_in not in links:
                        continue
                    fl = links[flid_in]
                    if toks[0] == str(clid) and (fl[0] == orig_to or fl[1] == orig_to):
                        toks[0] = str(split_lid)
                        cur.execute("UPDATE lane_connections SET to_link_ids=? WHERE id=?", (",".join(toks), lcid))
                # 3. turn_restrictions containing clid -> expand +clid to +clid,+split_lid / -clid to -split_lid,-clid
                for rid, lp in list(cur.execute("SELECT restriction_id, link_path FROM turn_restrictions WHERE link_path LIKE ?", (f"%{clid}%",))):
                    toks = [t.strip() for t in str(lp or "").split(",") if t.strip()]
                    new_toks = []
                    changed = False
                    for t in toks:
                        if t == f"+{clid}" or t == str(clid):
                            new_toks.extend([f"+{clid}", f"+{split_lid}"])
                            changed = True
                        elif t == f"-{clid}":
                            new_toks.extend([f"-{split_lid}", f"-{clid}"])
                            changed = True
                        else:
                            new_toks.append(t)
                    if changed:
                        cur.execute("UPDATE turn_restrictions SET link_path=? WHERE restriction_id=?", (",".join(new_toks), rid))

        con.commit()
        cur.execute("PRAGMA wal_checkpoint(TRUNCATE);")

    con.close()
    stats["elapsed_s"] = round(time.time() - t0, 1)
    print(f"[Harden-v38] Done in {stats['elapsed_s']}s (dry_run={dry_run}): {json.dumps(stats, ensure_ascii=False)}", flush=True)
    return stats


def fix_section_speed_pairs_in_gpkg(gpkg_path: str, fixes_path: str, dry_run: bool = False) -> dict:
    """Apply verified section-speed start/end pair corrections (see section_pair_fixes.json).

    The Reference data pairs several section_start gates with the opposite-direction section_end at the same pole
    (producing a zero-length / looping zone) or leaves them unpaired. Each correction was resolved by directed road
    distance on the OSM network and verified against official announcements and/or the mirror zone. Rewrites
    `enforcement_cameras.paired_camera_id/section_length_m` and the matching `section_corridors` polyline.
    """
    with open(fixes_path, "r", encoding="utf-8") as f:
        doc = json.load(f)
    con = sqlite3.connect(gpkg_path)
    cams = {
        cid: (ctype, spd)
        for cid, ctype, spd in con.execute(
            "SELECT camera_id, camera_type, speed_limit_kmh FROM enforcement_cameras "
            "WHERE camera_type IN ('section_start','section_end')"
        )
    }

    def corridor_blob(coords: list) -> bytes:
        xs = [c[0] for c in coords]
        ys = [c[1] for c in coords]
        header = b"GP" + bytes([0, 0x03]) + struct.pack("<i", 4326)
        envelope = struct.pack("<dddd", min(xs), max(xs), min(ys), max(ys))
        wkb = struct.pack("<BII", 1, 2, len(coords)) + b"".join(struct.pack("<dd", x, y) for x, y in coords)
        return header + envelope + wkb

    applied, skipped, disabled = [], [], []
    for p in doc.get("pairs", []):
        s, e, length, coords = int(p["start"]), int(p["end"]), int(p["length_m"]), p["coords"]
        if cams.get(s, (None,))[0] != "section_start" or cams.get(e, (None,))[0] != "section_end" or len(coords) < 2:
            skipped.append((s, e))
            continue
        if not dry_run:
            con.execute(
                "UPDATE enforcement_cameras SET paired_camera_id = ?, section_length_m = ? WHERE camera_id = ?",
                (e, length, s),
            )
            con.execute(
                "INSERT OR REPLACE INTO section_corridors (start_camera_id, speed_limit_kmh, length_m, geom) VALUES (?,?,?,?)",
                (s, int(cams[s][1] or 0), length, corridor_blob(coords)),
            )
        applied.append((s, e, length))
    for d in doc.get("disable_starts", []):
        s = int(d["start"])
        if cams.get(s, (None,))[0] != "section_start":
            skipped.append((s, 0))
            continue
        if not dry_run:
            con.execute("UPDATE enforcement_cameras SET paired_camera_id = 0, section_length_m = 0 WHERE camera_id = ?", (s,))
            con.execute("DELETE FROM section_corridors WHERE start_camera_id = ?", (s,))
        disabled.append(s)
    if not dry_run:
        con.commit()
    con.close()
    res = {"section_pairs_applied": applied, "section_starts_disabled": disabled, "skipped": skipped, "dry_run": dry_run}
    print(json.dumps(res, ensure_ascii=False))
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
    parser.add_argument("--rebuild-lanes-only", action="store_true", help="Fast in-place legacy-primary lane_connections v29 rebuild on --out using --legacy (keeps existing speeds)")
    parser.add_argument("--fix-timed-restrictions-only", action="store_true", help="Fast in-place fix for timed turn restrictions (weekday shift, BigBike parity, OSM hour_on/hour_off)")
    parser.add_argument("--harden-legacy-primary", action="store_true", help="Comprehensive in-place Legacy-primary hardening pass (ghost snaps, access, oneway, TRs, signposts, tunnels, names, speed outliers)")
    parser.add_argument("--clean-rogue-buildings", action="store_true", help="Island-wide in-place purge of underground/skybridge/viaduct/median rogue 3D buildings from basemap_buildings")
    parser.add_argument("--apply-floating-heights", action="store_true", help="Compute min_height_m for skybridges, elevated MRT stations & floating structures (and restore from --overture if provided)")
    parser.add_argument("--fix-fast-lane-trs", action="store_true", help="Fix misclassified surface fast-lane ramps and backfill missing Legacy fast-lane turn restrictions")
    parser.add_argument("--fix-tr-shadow-and-uturns", action="store_true", help="Restore Legacy 24/7 TRs shadowed by stale OSM timed TRs and fix unpaired under-viaduct bidirectional U-turn cutouts")
    parser.add_argument("--harden-safety-audit-v23", action="store_true", help="Comprehensive island-wide safety hardening (ghost freeway nodes, speed outliers, car/scooter access, true oneway, node-anchored TR recovery)")
    parser.add_argument("--harden-v25", action="store_true", help="Island-wide v25 fix: un-flip 2-way scooter hook turns, recover routable TR leaks, fix speed outliers & verified missing oneways")
    parser.add_argument("--harden-v27", action="store_true", help="Island-wide v27 fix: BigBike non-fwy ramp restoration, bridge scooter parity & orphan moto stitching, promote moto lanes out of frc=9, seal trails/riverbank/track rat-run traps")
    parser.add_argument("--harden-c1", action="store_true", help="Cycle 1 hardening: expressway/scooter invariant, 3-point bridge/under_viaduct/surface scooter parity, public highway un-restrict (台20臨105), aligned unnamed lane demotion, extended non-exp orphan moto stitching")
    parser.add_argument("--harden-c2", action="store_true", help="Cycle 2 hardening: slow_lane allow_scooter=1, same-name scooter=0 chain sandwich repair, half-open bridge approach stitching, closed public road & BigBike sandwich repair")
    parser.add_argument("--harden-c3", action="store_true", help="Cycle 3 hardening: purge phantom & slip-lane-leaked migrated TRs, restore mis-demoted Reference-open public roads, reopen closed corridor bridges (台9線 新興橋), repair degree-2 one-way collision nodes")
    parser.add_argument("--harden-tpe", action="store_true", help="Taipei-exhaustive-audit island-wide v31 hardening: purge OSM TR duplicates/overrides/phantoms, enforce strict topology-safe missing one-ways, recover path-verified 1..4-link Reference TRs, restore non-freeway BigBike ramps")
    parser.add_argument("--harden-ntpc", action="store_true", help="New-Taipei-exhaustive-audit island-wide v32 hardening: heal Car bridge/underpass & non-freeway BigBike corridor sandwiches, purge legacy fast-lane-splashed/phantom migrated TRs, recover missing timed peak-hour TRs")
    parser.add_argument("--harden-v33", action="store_true", help="Greater-Taipei forensic island-wide v33 hardening: boulevard-adjacent narrow one-ways, full 0..142 deg 24/7 TR recovery (Car-only-oneway straight corridors, roundabout name waiver, accurate lane-specificity), phantom divided-median stub barriers")
    parser.add_argument("--harden-v34", action="store_true", help="South-Central & island-wide v34 hardening: slow-lane/moto-lane car dead-end healing (1A restore + 1B spur demote), legacy fast_lane/lane_connector/timed-shadow 24/7 TR purge, Reference freeway_ramp 24/7 TR recovery")
    parser.add_argument("--harden-v35", action="store_true", help="All-17-counties & island-wide v35 hardening: timed BigBike cbs=100 parity + exact timed TR recovery, interchange/system/freeway ramp 24/7 TR recovery, collector/under_viaduct missing one-ways, dead-end moto stub & cul-de-sac cleanup")
    parser.add_argument("--harden-v36", action="store_true", help="All-22-counties exhaustive island-wide v36 hardening: 24/7 cbs=100 BigBike parity, Taiwan Car-Only One-Way streets (both + cbs=100 guards), expressway ramp BigBike access, remaining dead/collision nodes, timed TR polish & diamond-interchange slip-lane phantom purge")
    parser.add_argument("--harden-v37", action="store_true", help="All-22-counties Plan-B exhaustive island-wide v37 hardening: Tarjan SCC multi-node one-way traps, deg-1 cul-de-sac stubs, local/lane/alley strict 3-pt one-ways, bypass-guarded missing 24/7 and timed TRs, over-migrated Y-junction phantom purge, and stale hook-turn cleanup")
    parser.add_argument("--harden-v38", action="store_true", help="All-22-counties v38 dynamic-sim audit hardening (Pillars 1-5): lane hygiene/gaps/inversions/hwy-splits, camera rebinding & section speed alignment, TR/hook/fast-lane/service-area access, verified missing roads, speed cliffs, deg-1 traps & viaduct/tunnel flickers")
    parser.add_argument("--dry-run", action="store_true", help="Run hardening pass in read-only dry-run mode (prints counts & samples without mutating GPKG)")
    parser.add_argument("--fix-section-pairs", action="store_true", help="Apply verified section-speed start/end pair corrections from section_pair_fixes.json to --out")
    parser.add_argument("--section-pair-fixes", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "section_pair_fixes.json"), help="Path to section_pair_fixes.json")
    args = parser.parse_args()

    if args.fix_section_pairs:
        if not os.path.exists(args.out):
            raise SystemExit("--fix-section-pairs requires existing --out (ShioriOsmMaster.gpkg)")
        res = fix_section_speed_pairs_in_gpkg(args.out, args.section_pair_fixes, dry_run=args.dry_run)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_v38:
        if not os.path.exists(args.out):
            raise SystemExit("--harden-v38 requires existing --out (ShioriOsmMaster.gpkg)")
        ov = args.overrides or os.path.join(os.path.dirname(os.path.abspath(__file__)), "custom_overrides.json")
        res = harden_v38_in_gpkg(args.out, args.legacy, overrides_path=ov, dry_run=args.dry_run)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_v37:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-v37 requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_v37_in_gpkg(args.out, args.legacy, dry_run=args.dry_run)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_v36:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-v36 requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_v36_in_gpkg(args.out, args.legacy, dry_run=args.dry_run)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_v35:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-v35 requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_v35_in_gpkg(args.out, args.legacy, dry_run=args.dry_run)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_v34:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-v34 requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_v34_in_gpkg(args.out, args.legacy, dry_run=args.dry_run)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_v33:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-v33 requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_residual_turns_v33_in_gpkg(args.out, args.legacy, dry_run=args.dry_run)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_ntpc:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-ntpc requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_newtaipei_v32_in_gpkg(args.out, args.legacy, dry_run=args.dry_run)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_tpe:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-tpe requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_taipei_turns_v31_in_gpkg(args.out, args.legacy, dry_run=args.dry_run)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_c3:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-c3 requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_cycle3_v30_in_gpkg(args.out, args.legacy)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_c2:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-c2 requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_cycle2_v29_in_gpkg(args.out, args.legacy)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_c1:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-c1 requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_cycle1_v28_in_gpkg(args.out, args.legacy)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

    if args.harden_v27:
        if not os.path.exists(args.out) or not args.legacy or not os.path.exists(args.legacy):
            raise SystemExit("--harden-v27 requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = harden_dynamic_audit_v27_in_gpkg(args.out, args.legacy)
        if args.stats_json:
            with open(args.stats_json, "w", encoding="utf-8") as f:
                json.dump(res, f, ensure_ascii=False, indent=2)
        return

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

    if args.rebuild_lanes_and_speeds or args.rebuild_lanes_only:
        if not args.legacy or not os.path.exists(args.legacy) or not os.path.exists(args.out):
            raise SystemExit("--rebuild-lanes-and-speeds/--rebuild-lanes-only requires existing --out (ShioriOsmMaster.gpkg) and --legacy (ShioriMaster.gpkg)")
        res = rebuild_existing_osm_gpkg_lanes_and_speeds(args.out, args.legacy, lanes_only=args.rebuild_lanes_only)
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
    # Pass 1A: Count node references, collect traffic signals, barriers & turn restrictions
    # -------------------------------------------------------------------------
    print(f"[Pass 1A] Scanning {args.osm} with C++ libosmium filters...", flush=True)
    split_nodes, signal_nodes, hard_barrier_nodes, soft_barrier_nodes, raw_restrictions, _, pass1a_qa_stats = run_pass_1a(args.osm)

    # -------------------------------------------------------------------------
    # Pass 1B: Extract road_nodes & split road_links with exact TWD97 geometry
    # -------------------------------------------------------------------------
    t1b = time.time()
    print(f"[Pass 1B] Extracting Taiwan OSM road graph with pyosmium flex_mem...", flush=True)
    h1b = Pass1BBuilder(split_nodes, signal_nodes, hard_barrier_nodes, soft_barrier_nodes)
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

    # Extract native OSM Taiwan admin_polygons (368) + detail basemap_polygons (~163K) + service_area + campus/hospital polygons
    osm_admin_polys, osm_basemap_detail, osm_service_area_polys, osm_campus_hospital_polys = extract_osm_areas(args.osm, args.legacy)
    service_area_osm = tag_osm_service_area_links(links, osm_service_area_polys)
    campus_hospital_stats = tag_osm_campus_and_hospital_links(links, osm_campus_hospital_polys)
    del osm_service_area_polys, osm_campus_hospital_polys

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
        args.overrides, links, sidx, mig["hooks"], mig["turn_restrictions"],
        nodes=nodes, time_windows=mig["time_windows"],
    )
    mig["cameras"], cam_ov_count = apply_camera_overrides(args.overrides, mig["cameras"])
    ov_count += cam_ov_count
    lanes_final, lc_ov_count = apply_lane_connection_overrides(args.overrides, links, sidx, mig["lanes"])
    ov_count += lc_ov_count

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
            if l.get("_removed_from_graph"):
                continue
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

    # Hard Build QA Gate (Gate 1 Condition #1 & #5): block output if ANY conditional restriction downgraded to 24/7!
    run_build_qa_gate(pass1a_qa_stats, campus_hospital_stats)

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
        "campus_hospital_tagging": campus_hospital_stats,
        "build_qa_gate": pass1a_qa_stats,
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
