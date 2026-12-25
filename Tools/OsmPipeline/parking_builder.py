#!/usr/bin/env python3
"""
Shiori Three-Vehicle Offline Parking Builder (parking_builder.py)
=================================================================
Standalone, low-priority (BelowNormal, single-threaded) offline parking data pipeline
integrating THREE independent sources with ZERO TDX dependency and ZERO quota limits:

  1. Existing Taiwan Parking POIs from `ShioriOsmMaster.gpkg` (STRICT READ-ONLY mode)
     - Filters false-positive business/equipment POIs
     - Auto-pairs `入口` / `出口` / `出入口` records onto parent lots for entrance routing
     - Deduplicates overlapping nearby points
  2. OpenStreetMap Taiwan PBF (`taiwan-latest.osm.pbf`) via two-pass low-RAM pyosmium
     - `amenity=parking`, `amenity=motorcycle_parking`, `amenity=parking_entrance`
     - Extracts structure (`surface`/`underground`/`multi-storey`), capacity, fee,
       opening_hours, maxheight, mechanical/automated flags, and entrance coordinates
  3. Keyless, Zero-Quota Taiwan Municipal Open Data (cached in `Shiori_OpenData/parking/`)
     - Taipei (`TCMSV_alldesc.json`: car, scooter, `totallargemotor`, EV, `EntranceCoord`, fee, hours)
     - New Taipei (`data.ntpc.gov.tw` dataset `b1464ef0-...`: car, scooter, fee, hours, ID)
     - Taoyuan (`opendata.tycg.gov.tw` rid `0daad6e6-...`: car, EV, fee, live ID)
     - Taichung (`motoretag.taichung.gov.tw` `ParkingAPI` + `ParkingSpotListAPI`)
     - Tainan (`parkweb.tainan.gov.tw/api/parking.php`: car, scooter, fee, hours, live ID)

Public Wave-2 Integration API:
  - `collect_parking_records(master_gpkg_ro, osm_pbf, opendata_dir, refresh_opendata=False)`
  - `build_parking_tables(target_conn, records, include_gpkg_geom=True, include_rtree=True, include_fts=True)`

NEVER writes to `ShioriOsmMaster.gpkg` when run standalone; outputs an isolated preview
SQLite database (`parking_preview.sqlite`) with R-Tree + FTS5 trigram index and runs
automated three-vehicle verification checks.
"""
from __future__ import annotations

import argparse
import collections
import ctypes
import dataclasses
import gzip
import json
import math
import os
import re
import sqlite3
import ssl
import struct
import sys
import time
import urllib.request
from pathlib import Path
from typing import Any

import osmium


# =============================================================================
# Windows BelowNormal Priority Guard (Thermal & Multi-Agent Safety)
# =============================================================================
def set_below_normal_priority() -> None:
    if os.name == "nt":
        try:
            BELOW_NORMAL_PRIORITY_CLASS = 0x00004000
            handle = ctypes.windll.kernel32.GetCurrentProcess()
            ctypes.windll.kernel32.SetPriorityClass(handle, BELOW_NORMAL_PRIORITY_CLASS)
        except Exception:
            pass
    else:
        try:
            os.nice(10)
        except Exception:
            pass


# =============================================================================
# Coordinate Projection: Exact TWD97 TM2 (EPSG:3826) -> WGS84 (EPSG:4326)
# =============================================================================
_A = 6378137.0
_F = 1.0 / 298.257222101
_B = _A * (1.0 - _F)
_E2 = (_A * _A - _B * _B) / (_A * _A)
_EP2 = (_A * _A - _B * _B) / (_B * _B)
_K0 = 0.9999
_DX = 250000.0
_LON0_RAD = math.radians(121.0)


def twd97_to_wgs84(x: float, y: float) -> tuple[float, float] | None:
    """Convert TWD97 TM2 (meters, lon0=121E) to (lon_deg, lat_deg)."""
    if not (50_000.0 <= x <= 450_000.0 and 2_350_000.0 <= y <= 2_950_000.0):
        return None
    x_adj = x - _DX
    m = y / _K0
    e1 = (1.0 - math.sqrt(1.0 - _E2)) / (1.0 + math.sqrt(1.0 - _E2))
    mu = m / (_A * (1.0 - _E2 / 4.0 - 3.0 * _E2**2 / 64.0 - 5.0 * _E2**3 / 256.0))
    fp = (
        mu
        + (3.0 * e1 / 2.0 - 27.0 * e1**3 / 32.0) * math.sin(2.0 * mu)
        + (21.0 * e1**2 / 16.0 - 55.0 * e1**4 / 32.0) * math.sin(4.0 * mu)
        + (151.0 * e1**3 / 96.0) * math.sin(6.0 * mu)
        + (1097.0 * e1**4 / 512.0) * math.sin(8.0 * mu)
    )
    sin_fp = math.sin(fp)
    cos_fp = math.cos(fp)
    tan_fp = math.tan(fp)
    c1 = _EP2 * cos_fp * cos_fp
    t1 = tan_fp * tan_fp
    r1 = _A * (1.0 - _E2) / ((1.0 - _E2 * sin_fp * sin_fp) ** 1.5)
    n1 = _A / math.sqrt(1.0 - _E2 * sin_fp * sin_fp)
    d = x_adj / (n1 * _K0)

    q1 = n1 * tan_fp / r1
    q2 = d * d / 2.0
    q3 = (5.0 + 3.0 * t1 + 10.0 * c1 - 4.0 * c1 * c1 - 9.0 * _EP2) * (d**4) / 24.0
    q4 = (61.0 + 90.0 * t1 + 298.0 * c1 + 45.0 * t1 * t1 - 3.0 * c1 * c1 - 252.0 * _EP2) * (d**6) / 720.0
    lat = fp - q1 * (q2 - q3 + q4)

    q5 = d
    q6 = (1.0 + 2.0 * t1 + c1) * (d**3) / 6.0
    q7 = (5.0 - 2.0 * c1 + 28.0 * t1 - 3.0 * c1 * c1 + 8.0 * _EP2 + 24.0 * t1 * t1) * (d**5) / 120.0
    lon = _LON0_RAD + (q5 - q6 + q7) / cos_fp

    lon_deg = math.degrees(lon)
    lat_deg = math.degrees(lat)
    if not (118.0 <= lon_deg <= 123.5 and 21.5 <= lat_deg <= 26.6):
        return None
    return (lon_deg, lat_deg)


def valid_tw_coord(lon: float, lat: float) -> bool:
    return 118.0 <= lon <= 123.5 and 21.5 <= lat <= 26.6


def haversine_m(lon1: float, lat1: float, lon2: float, lat2: float) -> float:
    r = 6371000.0
    dlat = math.radians(lat2 - lat1)
    dlon = math.radians(lon2 - lon1)
    a = (
        math.sin(dlat * 0.5) ** 2
        + math.cos(math.radians(lat1)) * math.cos(math.radians(lat2)) * math.sin(dlon * 0.5) ** 2
    )
    return 2.0 * r * math.asin(min(1.0, math.sqrt(a)))


def encode_gpkg_point(lon: float, lat: float) -> bytes:
    """Encode GeoPackage Standard Binary Point (SRID=4326, little-endian)."""
    return struct.pack("<2sBBiBIdd", b"GP", 0, 1, 4326, 1, 1, lon, lat)


def decode_gpkg_point(blob: bytes | None) -> tuple[float, float] | None:
    if not blob:
        return None
    pos = 0
    if len(blob) >= 8 and blob[0] == 71 and blob[1] == 80:  # 'G', 'P'
        env = (blob[3] >> 1) & 7
        pos = 8 + (32 if env == 1 else (48 if env in (2, 3) else (64 if env == 4 else 0)))
    if pos + 21 > len(blob):
        return None
    wtype = struct.unpack_from("<I", blob, pos + 1)[0]
    if wtype != 1:
        return None
    return struct.unpack_from("<dd", blob, pos + 5)


# =============================================================================
# Text Normalization & Domain Classification Helpers
# =============================================================================
VEHICLE_CAR = 1 << 0
VEHICLE_BIG_BIKE = 1 << 1
VEHICLE_SCOOTER = 1 << 2

TIER_UNKNOWN = 0
TIER_DEDICATED = 1
TIER_FRIENDLY = 2
TIER_CAUTION_MECHANICAL = 3

SRC_POI = 1 << 0
SRC_OSM = 1 << 1
SRC_OPENDATA = 1 << 2

PARKING_BRANDS = (
    "嘟嘟房", "台灣聯通", "臺灣聯通", "城市車旅", "日月亭", "俥亭", "Times",
    "ViVi PARK", "ViViPARK", "普客二四", "應安", "永固", "大車河", "車麻吉",
    "USPACE", "台灣大車位", "宏國停車", "岳洋", "歐特儀", "國雲停車", "好停",
)

FALSE_POSITIVE_RE = re.compile(
    r"(停車設備|停車場設備|停車管理工程處|停車管理處|停車管理中心|停車系統|停車器材|停車科技|"
    r"停車事業|停車顧問|機車行|機車出租|租車行|洗車|修車|汽車維修|汽車百貨|汽車美容|"
    r"拖吊場|駕訓班|加油站|管理委員會|協會$)"
)

ENTRY_EXIT_SUFFIX_RE = re.compile(
    r"((?:汽車|機車|小客車|大客車|重機|貨車|B\d)?(?:出入口|入口|出口)[A-Z0-9一二三四五東西南北甲乙丙]?)$"
)

HEIGHT_RE = re.compile(r"(?:限高|高度限制|淨高|車高限|H\s*[=:])\s*([1-4](?:\.\d{1,2})?)\s*(?:[mM公尺米]|$)")
OSM_HEIGHT_RE = re.compile(r"([1-4](?:\.\d{1,2})?)")

MECHANICAL_RE = re.compile(
    r"(機械|停車塔|塔式|升降|倉儲|立體塔|自動倉|油壓機械|雙層機械|禁止重機|重機禁入|不收重機|限小型車機械)"
)
DEDICATED_HEAVY_MOTO_RE = re.compile(
    r"(大型重機|重機專用|重型機車|紅黃牌|黃紅牌|大型重型機車)"
)
SCOOTER_ONLY_RE = re.compile(
    r"(機車停車場|機車停車區|機車專用|機踏車停車|機車停放區|摩托車停車)"
)
CAR_MENTION_RE = re.compile(r"(汽車|小客車|小型車|轎車)")
FREE_RE = re.compile(r"(免費|免收費|不收費|0元)")


def norm_tw(s: str) -> str:
    if not s:
        return ""
    return re.sub(r"\s+", "", s.replace("臺", "台")).strip()


def norm_lot_key(name: str) -> str:
    """Strip common parking suffixes & punctuation for cross-source fuzzy deduplication."""
    s = norm_tw(name).lower()
    s = ENTRY_EXIT_SUFFIX_RE.sub("", s)
    s = re.sub(r"[（）()\[\]【】\-_－—·•\.\,，、/\\]", "", s)
    for tok in ("地下停車場", "立體停車場", "平面停車場", "公有停車場", "民營停車場", "收費停車場", "停車場", "停車區", "停車塔", "停管場", "停車"):
        s = s.replace(tok, "")
    return s


def names_match(a: str, b: str) -> bool:
    ka, kb = norm_lot_key(a), norm_lot_key(b)
    if not ka or not kb:
        return False
    if ka == kb:
        return True
    if len(ka) >= 3 and len(kb) >= 3 and (ka in kb or kb in ka):
        return True
    # Character bigram Jaccard for Taiwan Chinese names
    if len(ka) >= 2 and len(kb) >= 2:
        sa = {ka[i : i + 2] for i in range(len(ka) - 1)}
        sb = {kb[i : i + 2] for i in range(len(kb) - 1)}
        inter = len(sa & sb)
        union = len(sa | sb)
        if union > 0 and (inter / union) >= 0.45:
            return True
    return False


def extract_height_m(*texts: str) -> float:
    for t in texts:
        if not t:
            continue
        m = HEIGHT_RE.search(t)
        if m:
            val = float(m.group(1))
            if 1.2 <= val <= 4.5:
                return round(val, 2)
    return 0.0


def parse_osm_height(raw: str) -> float:
    if not raw:
        return 0.0
    m = OSM_HEIGHT_RE.search(raw.replace(",", "."))
    if not m:
        return 0.0
    val = float(m.group(1))
    return round(val, 2) if 1.2 <= val <= 4.8 else 0.0


def parse_int_safe(val: Any, default: int = -1) -> int:
    if val is None:
        return default
    if isinstance(val, int):
        return val
    s = str(val).strip()
    if not s:
        return default
    m = re.match(r"^-?\d+", s)
    return int(m.group(0)) if m else default


def detect_operator(name: str, existing: str = "") -> str:
    if existing:
        return existing.strip()
    for b in PARKING_BRANDS:
        if b.lower() in name.lower():
            return b.replace("臺灣", "台灣")
    return ""


def detect_structure(text: str, osm_parking: str = "", osm_layer: str = "") -> str:
    if MECHANICAL_RE.search(text):
        return "mechanical"
    if osm_parking == "underground" or "地下" in text or re.search(r"\bB[1-9]\b", text):
        return "underground"
    if osm_parking in ("multi-storey", "rooftop") or "立體" in text or "大樓" in text:
        return "multi_storey"
    if osm_parking in ("street_side", "lane", "on_kerb") or "路邊" in text or "路側" in text:
        return "roadside"
    if osm_parking in ("surface", "carports", "sheds", "layby") or "平面" in text or "空地" in text or "廣場" in text:
        return "surface"
    if osm_layer:
        try:
            if int(osm_layer.split(";")[0]) < 0:
                return "underground"
        except Exception:
            pass
    return "unknown"


# =============================================================================
# Core Consolidated Record
# =============================================================================
@dataclasses.dataclass
class ParkingRecord:
    name: str
    operator: str = ""
    county: str = ""
    town: str = ""
    address: str = ""
    phone: str = ""
    lon: float = 0.0
    lat: float = 0.0
    entry_lon: float | None = None
    entry_lat: float | None = None
    exit_lon: float | None = None
    exit_lat: float | None = None
    vehicle_mask: int = 0
    car_spaces: int = -1
    scooter_spaces: int = -1
    heavy_moto_spaces: int = -1
    ev_spaces: int = 0
    heavy_moto_tier: int = TIER_UNKNOWN
    structure_type: str = "unknown"
    is_mechanical: int = 0
    is_free: int = 0
    fee_summary: str = ""
    opening_hours: str = ""
    max_height_m: float = 0.0
    live_provider: str = ""
    live_station_id: str = ""
    source_mask: int = 0
    raw_hints: str = ""

    def finalize(self) -> None:
        self.name = self.name.strip()
        self.operator = detect_operator(self.name, self.operator)
        self.county = norm_tw(self.county)
        self.town = norm_tw(self.town)
        self.address = self.address.strip()
        self.phone = self.phone.strip()
        self.fee_summary = re.sub(r"\s+", " ", self.fee_summary).strip()[:280]
        self.opening_hours = re.sub(r"\s+", " ", self.opening_hours).strip()[:120]

        # Sanity-clamp municipal open-data typos (e.g. NTPC square-meter typo 45000 in TOTALCAR)
        if self.car_spaces > 6000:
            self.car_spaces = -1
        if self.scooter_spaces > 8000:
            self.scooter_spaces = -1
        if self.heavy_moto_spaces > 1000:
            self.heavy_moto_spaces = -1

        combined = f"{self.name} {self.address} {self.fee_summary} {self.raw_hints}"

        if self.max_height_m <= 0.0:
            self.max_height_m = extract_height_m(self.fee_summary, self.raw_hints, self.name)

        if self.structure_type == "unknown":
            self.structure_type = detect_structure(combined)

        if self.structure_type == "mechanical" or MECHANICAL_RE.search(combined):
            self.is_mechanical = 1
            if self.structure_type == "unknown":
                self.structure_type = "mechanical"

        if not self.is_free and FREE_RE.search(f"{self.name} {self.fee_summary}"):
            if "免收費" in self.fee_summary and ("分鐘內" in self.fee_summary or "消費" in self.fee_summary):
                pass  # 15-min grace period != free lot
            else:
                self.is_free = 1

        # Determine vehicle_mask cleanly across 3 Taiwan vehicle classes
        scooter_only = bool(SCOOTER_ONLY_RE.search(self.name)) and not bool(CAR_MENTION_RE.search(self.name))
        if self.car_spaces > 0:
            self.vehicle_mask |= VEHICLE_CAR
        if self.scooter_spaces > 0 or scooter_only or ("機車" in self.name and "重型機車" not in self.name and "大型重機" not in self.name):
            self.vehicle_mask |= VEHICLE_SCOOTER
        if self.heavy_moto_spaces > 0 or DEDICATED_HEAVY_MOTO_RE.search(combined):
            self.vehicle_mask |= VEHICLE_BIG_BIKE

        # Default vehicle assumption when spaces aren't explicitly enumerated
        if self.vehicle_mask == 0:
            self.vehicle_mask = VEHICLE_SCOOTER if scooter_only else (VEHICLE_CAR | VEHICLE_BIG_BIKE)
        elif (self.vehicle_mask & VEHICLE_CAR) and not scooter_only:
            # Per Taiwan Road Traffic Safety Rules §112, large motorcycles park in car bays
            # (we still include big_bike in mask so riders see mechanical warnings clearly!)
            self.vehicle_mask |= VEHICLE_BIG_BIKE

        # Heavy-Motorcycle 3-Tier Friendliness Classification
        if self.is_mechanical:
            self.heavy_moto_tier = TIER_CAUTION_MECHANICAL
        elif self.heavy_moto_spaces > 0 or DEDICATED_HEAVY_MOTO_RE.search(combined):
            self.heavy_moto_tier = TIER_DEDICATED
            self.vehicle_mask |= VEHICLE_BIG_BIKE
        elif (self.vehicle_mask & VEHICLE_CAR) and (
            self.structure_type in ("surface", "underground", "multi_storey")
            or (self.source_mask & SRC_OPENDATA)
            or self.car_spaces > 0
        ):
            # Non-mechanical surface/public/confirmed car lot -> BigBike friendly
            if self.structure_type == "surface" or (self.source_mask & SRC_OPENDATA):
                self.heavy_moto_tier = TIER_FRIENDLY
            elif self.heavy_moto_tier == TIER_UNKNOWN:
                self.heavy_moto_tier = TIER_UNKNOWN
        else:
            if self.heavy_moto_tier not in (TIER_DEDICATED, TIER_FRIENDLY, TIER_CAUTION_MECHANICAL):
                self.heavy_moto_tier = TIER_UNKNOWN


# =============================================================================
# Source 1: Keyless, Zero-Quota Taiwan Municipal Open Data (Cached Locally)
# =============================================================================
def _http_get_bytes(url: str, timeout: float = 20.0) -> bytes:
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": "ShioriParkingBuilder/3.2 (KeylessOpenData)",
            "Accept-Encoding": "gzip",
        },
    )
    with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
        raw = resp.read()
        if resp.headers.get("Content-Encoding") == "gzip" or raw[:2] == b"\x1f\x8b":
            raw = gzip.decompress(raw)
        return raw


def _fetch_or_load_json(cache_path: Path, url: str, refresh: bool) -> Any | None:
    if cache_path.exists() and not refresh and cache_path.stat().st_size > 10:
        try:
            return json.loads(cache_path.read_text(encoding="utf-8"))
        except Exception:
            pass
    try:
        raw = _http_get_bytes(url)
        data = json.loads(raw.decode("utf-8", errors="replace"))
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        cache_path.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
        return data
    except Exception as exc:
        print(f"  [WARN] OpenData fetch failed ({cache_path.name}): {exc}", file=sys.stderr)
        if cache_path.exists():
            try:
                return json.loads(cache_path.read_text(encoding="utf-8"))
            except Exception:
                return None
        return None


def _fetch_or_load_ntpc_all(cache_path: Path, refresh: bool) -> list[dict]:
    if cache_path.exists() and not refresh and cache_path.stat().st_size > 10:
        try:
            return json.loads(cache_path.read_text(encoding="utf-8"))
        except Exception:
            pass
    base = "https://data.ntpc.gov.tw/api/datasets/b1464ef0-9c7c-4a6f-abf7-6bdf32847e68/json"
    rows: list[dict] = []
    for page in range(0, 6):
        try:
            raw = _http_get_bytes(f"{base}?page={page}&size=1000")
            chunk = json.loads(raw.decode("utf-8", errors="replace"))
            if not isinstance(chunk, list) or not chunk:
                break
            rows.extend(chunk)
            if len(chunk) < 1000:
                break
        except Exception as exc:
            print(f"  [WARN] NTPC page {page} failed: {exc}", file=sys.stderr)
            break
    if rows:
        cache_path.parent.mkdir(parents=True, exist_ok=True)
        cache_path.write_text(json.dumps(rows, ensure_ascii=False), encoding="utf-8")
    elif cache_path.exists():
        try:
            return json.loads(cache_path.read_text(encoding="utf-8"))
        except Exception:
            return []
    return rows


def load_municipal_opendata(opendata_dir: Path, refresh: bool = False) -> tuple[list[ParkingRecord], dict[str, int]]:
    opendata_dir.mkdir(parents=True, exist_ok=True)
    records: list[ParkingRecord] = []
    counts: dict[str, int] = {}

    # 1. Taipei City (`TCMSV_alldesc.json`)
    tp_json = _fetch_or_load_json(
        opendata_dir / "taipei_TCMSV_alldesc.json",
        "https://tcgbusfs.blob.core.windows.net/blobtcmsv/TCMSV_alldesc.json",
        refresh,
    )
    tp_cnt = 0
    if isinstance(tp_json, dict):
        for p in tp_json.get("data", {}).get("park", []):
            try:
                tx = float(p.get("tw97x") or 0)
                ty = float(p.get("tw97y") or 0)
            except Exception:
                continue
            wgs = twd97_to_wgs84(tx, ty)
            if not wgs:
                continue
            lon, lat = wgs
            ent_lon, ent_lat = None, None
            ent_obj = p.get("EntranceCoord")
            if isinstance(ent_obj, dict):
                infos = ent_obj.get("EntrancecoordInfo")
                if isinstance(infos, list) and infos:
                    try:
                        # Taipei EntranceCoord uses Xcod=lat, Ycod=lon
                        elat = float(infos[0].get("Xcod") or 0)
                        elon = float(infos[0].get("Ycod") or 0)
                        if valid_tw_coord(elon, elat):
                            ent_lon, ent_lat = elon, elat
                    except Exception:
                        pass

            car_sp = parse_int_safe(p.get("totalcar"), -1)
            moto_sp = parse_int_safe(p.get("totalmotor"), -1)
            heavy_sp = parse_int_safe(p.get("totallargemotor"), -1)
            ev_sp = max(0, parse_int_safe(p.get("ChargingStation"), 0))
            name = str(p.get("name") or "").strip()
            if not name:
                continue
            summary = str(p.get("summary") or "")
            type2 = str(p.get("type2") or "")
            rec = ParkingRecord(
                name=name,
                operator=detect_operator(name, type2 if "民營" not in type2 else ""),
                county="台北市",
                town=str(p.get("area") or ""),
                address=str(p.get("address") or ""),
                phone=str(p.get("tel") or ""),
                lon=lon,
                lat=lat,
                entry_lon=ent_lon,
                entry_lat=ent_lat,
                car_spaces=car_sp,
                scooter_spaces=moto_sp,
                heavy_moto_spaces=heavy_sp,
                ev_spaces=ev_sp,
                fee_summary=str(p.get("payex") or ""),
                opening_hours=str(p.get("serviceTime") or ""),
                live_provider="taipei",
                live_station_id=str(p.get("id") or ""),
                source_mask=SRC_OPENDATA,
                raw_hints=f"{summary} {type2}",
            )
            records.append(rec)
            tp_cnt += 1
    counts["taipei"] = tp_cnt

    # 2. New Taipei City (`data.ntpc.gov.tw`)
    ntpc_rows = _fetch_or_load_ntpc_all(opendata_dir / "new_taipei_parking_desc.json", refresh)
    ntpc_cnt = 0
    for p in ntpc_rows:
        try:
            tx = float(p.get("TW97X") or 0)
            ty = float(p.get("TW97Y") or 0)
        except Exception:
            continue
        wgs = twd97_to_wgs84(tx, ty)
        if not wgs:
            continue
        lon, lat = wgs
        name = str(p.get("NAME") or "").strip()
        if not name:
            continue
        rec = ParkingRecord(
            name=name,
            county="新北市",
            town=str(p.get("AREA") or ""),
            address=str(p.get("ADDRESS") or ""),
            phone=str(p.get("TEL") or ""),
            lon=lon,
            lat=lat,
            car_spaces=parse_int_safe(p.get("TOTALCAR"), -1),
            scooter_spaces=parse_int_safe(p.get("TOTALMOTOR"), -1),
            fee_summary=str(p.get("PAYEX") or ""),
            opening_hours=str(p.get("SERVICETIME") or ""),
            live_provider="new_taipei",
            live_station_id=str(p.get("ID") or ""),
            source_mask=SRC_OPENDATA,
            raw_hints=str(p.get("SUMMARY") or ""),
        )
        records.append(rec)
        ntpc_cnt += 1
    counts["new_taipei"] = ntpc_cnt

    # 3. Taoyuan City (`opendata.tycg.gov.tw`)
    ty_rows = _fetch_or_load_json(
        opendata_dir / "taoyuan_parking.json",
        "https://opendata.tycg.gov.tw/api/v1/dataset.api_access?rid=0daad6e6-0632-44f5-bd25-5e1de1e9146f&format=json&limit=2000",
        refresh,
    )
    ty_cnt = 0
    if isinstance(ty_rows, list):
        for p in ty_rows:
            try:
                # Taoyuan dataset stores wgsx=lat (~24.9), wgsy=lon (~121.3)
                a = float(p.get("wgsx") or 0)
                b = float(p.get("wgsy") or 0)
                lon, lat = (b, a) if (118.0 <= b <= 123.5 and 21.5 <= a <= 26.6) else (a, b)
            except Exception:
                continue
            if not valid_tw_coord(lon, lat):
                continue
            name = str(p.get("parkname") or "").strip()
            if not name:
                continue
            rec = ParkingRecord(
                name=name,
                county="桃園市",
                town=str(p.get("areaname") or ""),
                address=str(p.get("address") or ""),
                lon=lon,
                lat=lat,
                car_spaces=parse_int_safe(p.get("totalspace"), -1),
                ev_spaces=max(0, parse_int_safe(p.get("chargingspaces"), 0)),
                fee_summary=str(p.get("payguide") or ""),
                live_provider="taoyuan",
                live_station_id=str(p.get("parkid") or ""),
                source_mask=SRC_OPENDATA,
                raw_hints=str(p.get("introduction") or ""),
            )
            records.append(rec)
            ty_cnt += 1
    counts["taoyuan"] = ty_cnt

    # 4. Taichung City (`motoretag.taichung.gov.tw` ParkingAPI + ParkingSpotListAPI)
    tc_rows = _fetch_or_load_json(
        opendata_dir / "taichung_parking_api.json",
        "https://motoretag.taichung.gov.tw/DataAPI/api/ParkingAPI",
        refresh,
    )
    tc_spots = _fetch_or_load_json(
        opendata_dir / "taichung_spotlist_api.json",
        "https://motoretag.taichung.gov.tw/DataAPI/api/ParkingSpotListAPI",
        refresh,
    )
    tc_extra_by_key: dict[str, dict] = {}
    if isinstance(tc_spots, list):
        for grp in tc_spots:
            for lot in grp.get("ParkingLots") or []:
                pos = str(lot.get("Position") or "").strip()
                if not pos:
                    continue
                lid = str(lot.get("ID") or "").strip()
                skey = f"{lid}|{pos}" if lid else pos
                tc_extra_by_key[skey] = lot

    tc_cnt = 0
    seen_tc_keys: set[str] = set()
    if isinstance(tc_rows, list):
        for p in tc_rows:
            try:
                lon = float(p.get("X") or 0)
                lat = float(p.get("Y") or 0)
            except Exception:
                continue
            if not valid_tw_coord(lon, lat):
                continue
            pos = str(p.get("Position") or "").strip()
            if not pos:
                continue
            lid = str(p.get("ID") or "").strip()
            skey = f"{lid}|{pos}" if lid else pos
            if skey in seen_tc_keys:
                continue
            seen_tc_keys.add(skey)
            extra = tc_extra_by_key.get(skey, {})
            # Parse Taichung naming pattern: "南屯區-民營-Times台中大川街P"
            parts = pos.split("-")
            town = parts[0] if len(parts) >= 2 and parts[0].endswith(("區", "鎮", "鄉", "市")) else ""
            clean_name = parts[-1] if len(parts) >= 3 else pos
            if clean_name.endswith("P") and len(clean_name) >= 3:
                clean_name = clean_name[:-1] + "停車場"
            rec = ParkingRecord(
                name=clean_name,
                county="台中市",
                town=town,
                lon=lon,
                lat=lat,
                car_spaces=parse_int_safe(extra.get("TotalCar"), -1),
                fee_summary=str(extra.get("Notes") or ""),
                live_provider="taichung",
                live_station_id=skey,
                source_mask=SRC_OPENDATA,
                raw_hints=pos,
            )
            records.append(rec)
            tc_cnt += 1
    counts["taichung"] = tc_cnt

    # 5. Tainan City (`parkweb.tainan.gov.tw/api/parking.php`)
    tn_rows = _fetch_or_load_json(
        opendata_dir / "tainan_parking.json",
        "https://parkweb.tainan.gov.tw/api/parking.php",
        refresh,
    )
    tn_cnt = 0
    if isinstance(tn_rows, list):
        for p in tn_rows:
            ll = str(p.get("lnglat") or "").strip()
            if "," not in ll:
                continue
            try:
                a_s, b_s = ll.split(",", 1)
                a, b = float(a_s), float(b_s)
                lon, lat = (b, a) if (118.0 <= b <= 123.5 and 21.5 <= a <= 26.6) else (a, b)
            except Exception:
                continue
            if not valid_tw_coord(lon, lat):
                continue
            name = str(p.get("name") or "").strip()
            if not name:
                continue
            sid = str(p.get("code") or p.get("id") or "").strip()
            rec = ParkingRecord(
                name=name,
                county="台南市",
                town=str(p.get("zone") or ""),
                address=str(p.get("address") or ""),
                lon=lon,
                lat=lat,
                car_spaces=parse_int_safe(p.get("car_total"), -1),
                scooter_spaces=parse_int_safe(p.get("moto_total"), -1),
                ev_spaces=max(0, parse_int_safe(p.get("carGreen_total"), 0)),
                fee_summary=str(p.get("chargeFee") or ""),
                opening_hours=str(p.get("chargeTime") or ""),
                live_provider="tainan",
                live_station_id=sid,
                source_mask=SRC_OPENDATA,
                raw_hints=str(p.get("typeName") or ""),
            )
            records.append(rec)
            tn_cnt += 1
    counts["tainan"] = tn_cnt

    return records, counts


# =============================================================================
# Source 2: Existing Parking POIs from `ShioriOsmMaster.gpkg` (STRICT READ-ONLY)
# =============================================================================
def _spatial_cell(lon: float, lat: float, step: float = 0.0012) -> tuple[int, int]:
    return (int(math.floor(lon / step)), int(math.floor(lat / step)))


def _iter_neighbor_cells(lon: float, lat: float, step: float = 0.0012, radius_cells: int = 1):
    cx, cy = _spatial_cell(lon, lat, step)
    for dx in range(-radius_cells, radius_cells + 1):
        for dy in range(-radius_cells, radius_cells + 1):
            yield (cx + dx, cy + dy)


def load_gpkg_parking_pois(master_gpkg_path: Path) -> tuple[list[ParkingRecord], dict[str, int]]:
    uri = f"file:{master_gpkg_path.as_posix()}?mode=ro"
    conn = sqlite3.connect(uri, uri=True)
    cur = conn.cursor()

    where_clauses = [
        "name LIKE '%停車%'",
        "branch_name LIKE '%停車%'",
        "name LIKE '%車位%'",
        "name LIKE '%停管%'",
    ]
    for brand in ("嘟嘟房", "台灣聯通", "臺灣聯通", "城市車旅", "日月亭", "俥亭", "Times", "ViVi", "普客二四", "應安", "永固", "大車河", "USPACE"):
        where_clauses.append(f"name LIKE '%{brand}%'")

    sql = f"SELECT poi_id, name, branch_name, full_address, phone, geom FROM pois WHERE {' OR '.join(where_clauses)};"
    rows = cur.execute(sql).fetchall()
    conn.close()

    main_lots: list[ParkingRecord] = []
    entrances: list[tuple[str, str, float, float, str]] = []  # (full_name, base_name, lon, lat, kind)
    exits: list[tuple[str, str, float, float]] = []
    filtered_fp = 0

    for _pid, raw_name, raw_branch, raw_addr, raw_phone, geom in rows:
        pt = decode_gpkg_point(geom)
        if not pt:
            continue
        lon, lat = pt
        if not valid_tw_coord(lon, lat):
            continue

        name = (raw_name or "").strip()
        branch = (raw_branch or "").strip()
        if branch and branch not in name:
            full_name = f"{name}{branch}" if any(name.endswith(b) for b in PARKING_BRANDS) else f"{name} {branch}"
        else:
            full_name = name

        # Exclude non-parking businesses (equipment vendors, bike shops, offices)
        if FALSE_POSITIVE_RE.search(full_name) and not full_name.endswith(("停車場", "停車場入口", "停車場出口", "停車場出入口", "停車區", "停車塔")):
            filtered_fp += 1
            continue

        m_io = ENTRY_EXIT_SUFFIX_RE.search(full_name)
        if m_io:
            tag = m_io.group(1)
            base = full_name[: m_io.start()].strip()
            if "出口" in tag and "入口" not in tag:
                exits.append((full_name, base, lon, lat))
            else:
                entrances.append((full_name, base, lon, lat, tag))
            continue

        rec = ParkingRecord(
            name=full_name,
            operator=detect_operator(full_name),
            address=(raw_addr or "").strip(),
            phone=(raw_phone or "").strip(),
            lon=lon,
            lat=lat,
            source_mask=SRC_POI,
        )
        main_lots.append(rec)

    # Deduplicate nearby main POI lots (within 70m + matching name)
    grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)
    deduped: list[ParkingRecord] = []
    merged_dups = 0
    for rec in main_lots:
        matched_idx = -1
        best_d = 75.0
        for cell in _iter_neighbor_cells(rec.lon, rec.lat):
            for idx in grid.get(cell, ()):
                cand = deduped[idx]
                d = haversine_m(rec.lon, rec.lat, cand.lon, cand.lat)
                if d < best_d and names_match(rec.name, cand.name):
                    best_d = d
                    matched_idx = idx
        if matched_idx >= 0:
            target = deduped[matched_idx]
            if not target.address and rec.address:
                target.address = rec.address
            if not target.phone and rec.phone:
                target.phone = rec.phone
            if len(rec.name) > len(target.name) and "停車場" in rec.name:
                target.name = rec.name
            merged_dups += 1
        else:
            idx = len(deduped)
            deduped.append(rec)
            grid[_spatial_cell(rec.lon, rec.lat)].append(idx)

    # Pair entrances (`入口` / `出入口`) onto parent lots within 180m
    paired_entries = 0
    orphan_entries = 0
    for full_name, base, elon, elat, tag in entrances:
        best_idx = -1
        best_score = 1e9
        for cell in _iter_neighbor_cells(elon, elat, radius_cells=2):
            for idx in grid.get(cell, ()):
                cand = deduped[idx]
                d = haversine_m(elon, elat, cand.lon, cand.lat)
                if d > 180.0:
                    continue
                if names_match(base, cand.name):
                    score = d
                elif d <= 45.0:
                    score = d + 120.0
                else:
                    continue
                if score < best_score:
                    best_score = score
                    best_idx = idx

        if best_idx >= 0:
            target = deduped[best_idx]
            if target.entry_lon is None:
                target.entry_lon = elon
                target.entry_lat = elat
            if "機車" in tag:
                target.vehicle_mask |= VEHICLE_SCOOTER
            elif "汽車" in tag or "小客車" in tag:
                target.vehicle_mask |= VEHICLE_CAR
            paired_entries += 1
        else:
            # Orphan entrance becomes a standalone parking lot with known entrance coord
            clean = base if len(base) >= 3 else full_name
            if not any(clean.endswith(s) for s in ("停車場", "停車區", "停車塔", "站", "場")):
                clean = f"{clean}停車場"
            rec = ParkingRecord(
                name=clean,
                operator=detect_operator(clean),
                lon=elon,
                lat=elat,
                entry_lon=elon,
                entry_lat=elat,
                source_mask=SRC_POI,
                raw_hints=tag,
            )
            idx = len(deduped)
            deduped.append(rec)
            grid[_spatial_cell(elon, elat)].append(idx)
            orphan_entries += 1

    # Pair exits (`出口`) onto parent lots within 180m
    paired_exits = 0
    for _full_name, base, xlon, xlat in exits:
        best_idx = -1
        best_d = 180.0
        for cell in _iter_neighbor_cells(xlon, xlat, radius_cells=2):
            for idx in grid.get(cell, ()):
                cand = deduped[idx]
                d = haversine_m(xlon, xlat, cand.lon, cand.lat)
                if d < best_d and (names_match(base, cand.name) or d <= 40.0):
                    best_d = d
                    best_idx = idx
        if best_idx >= 0 and deduped[best_idx].exit_lon is None:
            deduped[best_idx].exit_lon = xlon
            deduped[best_idx].exit_lat = xlat
            paired_exits += 1

    stats = {
        "raw_pois": len(rows),
        "filtered_false_positives": filtered_fp,
        "merged_duplicates": merged_dups,
        "paired_entries": paired_entries,
        "orphan_entries_promoted": orphan_entries,
        "paired_exits": paired_exits,
        "consolidated_poi_lots": len(deduped),
    }
    return deduped, stats


# =============================================================================
# Source 3: OpenStreetMap Taiwan PBF (`taiwan-latest.osm.pbf`, Low-RAM 2-Pass)
# =============================================================================
def _osm_tags_to_record(am: str, tags: dict[str, str], lon: float, lat: float) -> ParkingRecord | None:
    access = tags.get("access", "").lower()
    if access in ("private", "no", "military"):
        return None
    name = (tags.get("name:zh-Hant") or tags.get("name:zh") or tags.get("name") or "").strip()
    operator = (tags.get("operator") or "").strip()
    osm_parking = tags.get("parking", "").lower()
    layer = tags.get("layer", "") or tags.get("level", "")
    fee_tag = tags.get("fee", "").lower()
    charge = tags.get("charge", "").strip()
    hours = tags.get("opening_hours", "").strip()
    maxh = parse_osm_height(tags.get("maxheight", ""))
    automated = tags.get("automated", "").lower() in ("yes", "true", "1") or osm_parking in ("car_lift", "automated")

    cap_total = parse_int_safe(tags.get("capacity"), -1)
    cap_car = parse_int_safe(tags.get("capacity:car") or tags.get("capacity:motorcar"), -1)
    cap_moto = parse_int_safe(tags.get("capacity:motorcycle"), -1)
    cap_ev = max(0, parse_int_safe(tags.get("capacity:charging"), 0))

    vmask = 0
    if am == "motorcycle_parking":
        vmask |= VEHICLE_SCOOTER
        if cap_moto < 0 and cap_total > 0:
            cap_moto = cap_total
    else:
        if tags.get("motorcar", "").lower() != "no":
            vmask |= VEHICLE_CAR | VEHICLE_BIG_BIKE
        if tags.get("motorcycle", "").lower() in ("yes", "designated", "permissive") or cap_moto > 0:
            vmask |= VEHICLE_SCOOTER
        if cap_car < 0 and cap_total > 0:
            cap_car = cap_total

    is_free = 1 if fee_tag == "no" else 0
    fee_summary = charge if charge else ("免費停車" if is_free else ("收費停車場" if fee_tag == "yes" else ""))

    addr_parts = [tags.get("addr:city", ""), tags.get("addr:district", ""), tags.get("addr:street", ""), tags.get("addr:housenumber", "")]
    addr = "".join(p for p in addr_parts if p).strip() or tags.get("addr:full", "").strip()

    struct_type = "mechanical" if automated else detect_structure(f"{name} {operator}", osm_parking=osm_parking, osm_layer=layer)
    return ParkingRecord(
        name=name,
        operator=operator,
        county=tags.get("addr:city", ""),
        town=tags.get("addr:district", ""),
        address=addr,
        phone=tags.get("phone", "") or tags.get("contact:phone", ""),
        lon=lon,
        lat=lat,
        vehicle_mask=vmask,
        car_spaces=cap_car,
        scooter_spaces=cap_moto,
        ev_spaces=cap_ev,
        structure_type=struct_type,
        is_mechanical=1 if automated else 0,
        is_free=is_free,
        fee_summary=fee_summary,
        opening_hours=hours,
        max_height_m=maxh,
        source_mask=SRC_OSM,
        raw_hints=f"osm:{am} parking={osm_parking} access={access}",
    )


def load_osm_parking(osm_pbf_path: Path) -> tuple[list[ParkingRecord], list[tuple[str, float, float, float]], dict[str, int]]:
    """
    Two-pass low-RAM OSM parking extractor:
      Pass 1 (ways only): collect node IDs of `amenity=parking` & `amenity=motorcycle_parking` ways
      Pass 2 (nodes only): resolve needed way-node coordinates + extract parking & parking_entrance nodes
    """
    needed_node_ids: set[int] = set()
    parking_ways: list[tuple[str, dict[str, str], list[int]]] = []

    class WayPass(osmium.SimpleHandler):
        def way(self, w):
            am = w.tags.get("amenity")
            if am in ("parking", "motorcycle_parking"):
                nids = [n.ref for n in w.nodes]
                if len(nids) >= 2:
                    parking_ways.append((am, dict(w.tags), nids))
                    needed_node_ids.update(nids)

    WayPass().apply_file(str(osm_pbf_path), filters=[osmium.filter.EntityFilter(osmium.osm.WAY)])

    node_coords: dict[int, tuple[float, float]] = {}
    osm_records: list[ParkingRecord] = []
    osm_entrances: list[tuple[str, float, float, float]] = []

    class NodePass(osmium.SimpleHandler):
        def node(self, n):
            if not n.location.valid():
                return
            nid = n.id
            lon, lat = n.location.lon, n.location.lat
            if nid in needed_node_ids:
                node_coords[nid] = (lon, lat)
            am = n.tags.get("amenity")
            if am == "parking_entrance":
                if valid_tw_coord(lon, lat):
                    ename = (n.tags.get("name:zh-Hant") or n.tags.get("name:zh") or n.tags.get("name") or "").strip()
                    emaxh = parse_osm_height(n.tags.get("maxheight", ""))
                    osm_entrances.append((ename, lon, lat, emaxh))
            elif am in ("parking", "motorcycle_parking"):
                if valid_tw_coord(lon, lat):
                    rec = _osm_tags_to_record(am, dict(n.tags), lon, lat)
                    if rec is not None:
                        osm_records.append(rec)

    NodePass().apply_file(str(osm_pbf_path), filters=[osmium.filter.EntityFilter(osmium.osm.NODE)])

    way_records_cnt = 0
    for am, tags, nids in parking_ways:
        pts = [node_coords[nid] for nid in nids if nid in node_coords]
        if not pts:
            continue
        # Exclude closing duplicate vertex for accurate polygon centroid
        if len(pts) >= 4 and pts[0] == pts[-1]:
            pts = pts[:-1]
        lon = sum(p[0] for p in pts) / len(pts)
        lat = sum(p[1] for p in pts) / len(pts)
        if not valid_tw_coord(lon, lat):
            continue
        rec = _osm_tags_to_record(am, tags, lon, lat)
        if rec is not None:
            osm_records.append(rec)
            way_records_cnt += 1

    stats = {
        "osm_ways_scanned": len(parking_ways),
        "osm_way_records": way_records_cnt,
        "osm_total_records": len(osm_records),
        "osm_entrances": len(osm_entrances),
    }
    return osm_records, osm_entrances, stats


# =============================================================================
# Cross-Source Spatial Fusion & Admin District Enrichment
# =============================================================================
def _merge_into(target: ParkingRecord, src: ParkingRecord, prefer_src_name: bool = False) -> None:
    target.source_mask |= src.source_mask
    if prefer_src_name and src.name:
        target.name = src.name
    elif not target.name and src.name:
        target.name = src.name
    if not target.operator and src.operator:
        target.operator = src.operator
    if not target.county and src.county:
        target.county = src.county
    if not target.town and src.town:
        target.town = src.town
    if not target.address and src.address:
        target.address = src.address
    if not target.phone and src.phone:
        target.phone = src.phone
    if target.entry_lon is None and src.entry_lon is not None:
        target.entry_lon, target.entry_lat = src.entry_lon, src.entry_lat
    if target.exit_lon is None and src.exit_lon is not None:
        target.exit_lon, target.exit_lat = src.exit_lon, src.exit_lat

    target.vehicle_mask |= src.vehicle_mask
    if src.car_spaces > target.car_spaces:
        target.car_spaces = src.car_spaces
    if src.scooter_spaces > target.scooter_spaces:
        target.scooter_spaces = src.scooter_spaces
    if src.heavy_moto_spaces > target.heavy_moto_spaces:
        target.heavy_moto_spaces = src.heavy_moto_spaces
    if src.ev_spaces > target.ev_spaces:
        target.ev_spaces = src.ev_spaces

    if target.structure_type == "unknown" and src.structure_type != "unknown":
        target.structure_type = src.structure_type
    if src.is_mechanical:
        target.is_mechanical = 1
    if src.is_free and not target.fee_summary:
        target.is_free = 1
    if len(src.fee_summary) > len(target.fee_summary):
        target.fee_summary = src.fee_summary
    if len(src.opening_hours) > len(target.opening_hours):
        target.opening_hours = src.opening_hours
    if target.max_height_m <= 0.0 and src.max_height_m > 0.0:
        target.max_height_m = src.max_height_m
    if not target.live_provider and src.live_provider:
        target.live_provider = src.live_provider
        target.live_station_id = src.live_station_id
    if src.raw_hints:
        target.raw_hints = (target.raw_hints + " " + src.raw_hints).strip()


def _decode_wkb_outer_rings(blob: bytes) -> list[list[tuple[float, float]]]:
    if not blob or len(blob) < 13:
        return []
    pos = 0
    if blob[0] == 71 and blob[1] == 80:  # 'G','P'
        env = (blob[3] >> 1) & 7
        pos = 8 + (32 if env == 1 else (48 if env in (2, 3) else (64 if env == 4 else 0)))
    if pos + 5 > len(blob):
        return []

    rings: list[list[tuple[float, float]]] = []

    def read_poly(p: int) -> int:
        if p + 9 > len(blob):
            return len(blob)
        wtype, nrings = struct.unpack_from("<II", blob, p + 1)
        p += 9
        if wtype != 3:
            return len(blob)
        for ri in range(nrings):
            if p + 4 > len(blob):
                return len(blob)
            npts = struct.unpack_from("<I", blob, p)[0]
            p += 4
            if p + npts * 16 > len(blob):
                return len(blob)
            if ri == 0 and npts >= 3:
                pts = [struct.unpack_from("<dd", blob, p + k * 16) for k in range(npts)]
                rings.append(pts)
            p += npts * 16
        return p

    root_type = struct.unpack_from("<I", blob, pos + 1)[0]
    if root_type == 3:
        read_poly(pos)
    elif root_type == 6 and pos + 9 <= len(blob):
        npolys = struct.unpack_from("<I", blob, pos + 5)[0]
        p = pos + 9
        for _ in range(npolys):
            p = read_poly(p)
    return rings


def _point_in_ring(lon: float, lat: float, ring: list[tuple[float, float]]) -> bool:
    inside = False
    n = len(ring)
    xj, yj = ring[-1]
    for xi, yi in ring:
        if ((yi > lat) != (yj > lat)) and (lon < (xj - xi) * (lat - yi) / ((yj - yi) or 1e-15) + xi):
            inside = not inside
        xj, yj = xi, yi
    return inside


def enrich_admin_districts(records: list[ParkingRecord], master_gpkg_path: Path) -> int:
    """Populate missing (county, town) using read-only `admin_polygons` from `ShioriOsmMaster.gpkg`."""
    uri = f"file:{master_gpkg_path.as_posix()}?mode=ro"
    conn = sqlite3.connect(uri, uri=True)
    rows = conn.execute("SELECT district_name, geom FROM admin_polygons;").fetchall()
    conn.close()

    # Build lightweight bbox-indexed polygon list (368 Taiwan townships)
    polys: list[tuple[str, str, float, float, float, float, list[list[tuple[float, float]]]]] = []
    for dname, geom in rows:
        dname = norm_tw(dname or "")
        if len(dname) < 4:
            continue
        county = dname[:3]
        town = dname[3:]
        rings = _decode_wkb_outer_rings(geom)
        if not rings:
            continue
        minx = min(p[0] for r in rings for p in r)
        maxx = max(p[0] for r in rings for p in r)
        miny = min(p[1] for r in rings for p in r)
        maxy = max(p[1] for r in rings for p in r)
        if (maxx - minx) > 1.5 or (maxy - miny) > 1.5:
            continue
        polys.append((county, town, minx, maxx, miny, maxy, rings))

    enriched = 0
    for rec in records:
        if rec.county and rec.town:
            continue
        lon, lat = rec.lon, rec.lat
        for county, town, minx, maxx, miny, maxy, rings in polys:
            if not (minx <= lon <= maxx and miny <= lat <= maxy):
                continue
            if any(_point_in_ring(lon, lat, r) for r in rings):
                if not rec.county:
                    rec.county = county
                if not rec.town:
                    rec.town = town
                enriched += 1
                break
    return enriched


def collect_parking_records(
    master_gpkg_ro: str | Path,
    osm_pbf: str | Path,
    opendata_dir: str | Path,
    refresh_opendata: bool = False,
) -> tuple[list[ParkingRecord], dict[str, Any]]:
    """
    Collects, pairs, fuses, classifies, and enriches all Taiwan three-vehicle parking records.
    Reads `master_gpkg_ro` strictly in SQLite READ-ONLY mode.
    """
    t0 = time.time()
    master_path = Path(master_gpkg_ro)
    pbf_path = Path(osm_pbf)
    od_dir = Path(opendata_dir)

    print("[1/5] Loading keyless Taiwan municipal open data...", flush=True)
    od_records, od_counts = load_municipal_opendata(od_dir, refresh=refresh_opendata)
    print(f"      OpenData loaded: {len(od_records)} lots {od_counts} [{time.time() - t0:.1f}s]", flush=True)

    print("[2/5] Reading & pairing existing parking POIs (read-only GPKG)...", flush=True)
    poi_records, poi_stats = load_gpkg_parking_pois(master_path)
    print(f"      POI consolidated: {len(poi_records)} lots (paired_entries={poi_stats['paired_entries']}, paired_exits={poi_stats['paired_exits']}, deduped={poi_stats['merged_duplicates']}) [{time.time() - t0:.1f}s]", flush=True)

    print("[3/5] Extracting OSM parking & motorcycle_parking (low-RAM 2-pass PBF)...", flush=True)
    osm_records, osm_entrances, osm_stats = load_osm_parking(pbf_path)
    print(f"      OSM extracted: {len(osm_records)} lots, {len(osm_entrances)} entrances [{time.time() - t0:.1f}s]", flush=True)

    print("[4/5] Fusing OpenData + POI + OSM spatially...", flush=True)
    fused: list[ParkingRecord] = []
    grid: dict[tuple[int, int], list[int]] = collections.defaultdict(list)

    # Start with OpenData (highest authority for official live station ID, capacities, fee, hours)
    for rec in od_records:
        idx = len(fused)
        fused.append(rec)
        grid[_spatial_cell(rec.lon, rec.lat)].append(idx)

    # Merge POIs into OpenData lots or append as new lots
    poi_merged_into_od = 0
    for rec in poi_records:
        best_idx = -1
        best_score = 1e9
        for cell in _iter_neighbor_cells(rec.lon, rec.lat, radius_cells=2):
            for idx in grid.get(cell, ()):
                cand = fused[idx]
                d = haversine_m(rec.lon, rec.lat, cand.lon, cand.lat)
                if d > 130.0:
                    continue
                if names_match(rec.name, cand.name):
                    score = d
                elif d <= 38.0 and (cand.source_mask & SRC_OPENDATA):
                    score = d + 65.0
                else:
                    continue
                if score < best_score:
                    best_score = score
                    best_idx = idx
        if best_idx >= 0:
            _merge_into(fused[best_idx], rec, prefer_src_name=False)
            poi_merged_into_od += 1
        else:
            idx = len(fused)
            fused.append(rec)
            grid[_spatial_cell(rec.lon, rec.lat)].append(idx)

    # Merge OSM lots into fused lots or add valuable standalone OSM lots
    osm_merged = 0
    osm_added_named = 0
    osm_added_moto = 0
    osm_added_unnamed_useful = 0
    osm_skipped_unnamed_noise = 0
    for rec in osm_records:
        is_moto_osm = "osm:motorcycle_parking" in rec.raw_hints
        best_idx = -1
        best_score = 1e9
        for cell in _iter_neighbor_cells(rec.lon, rec.lat, radius_cells=2):
            for idx in grid.get(cell, ()):
                cand = fused[idx]
                d = haversine_m(rec.lon, rec.lat, cand.lon, cand.lat)
                if rec.name and names_match(rec.name, cand.name) and d <= 220.0:
                    score = d
                elif not rec.name and is_moto_osm and ("osm:motorcycle_parking" in cand.raw_hints) and d <= 60.0:
                    # Cluster adjacent unnamed OSM motorcycle_parking strips into one clean lot
                    score = d + 10.0
                elif d <= 45.0:
                    # Avoid merging a dedicated motorcycle_parking into a car-only lot unless super close (<18m)
                    if is_moto_osm and cand.scooter_spaces == 0 and d > 18.0:
                        continue
                    score = d + 50.0
                else:
                    continue
                if score < best_score:
                    best_score = score
                    best_idx = idx
        if best_idx >= 0:
            _merge_into(fused[best_idx], rec, prefer_src_name=False)
            osm_merged += 1
        else:
            # Keep: (a) all named OSM lots, (b) all motorcycle_parking lots,
            # (c) unnamed car lots only if they carry useful attributes (capacity>=5, fee, maxheight, underground/multi-storey)
            if rec.name:
                osm_added_named += 1
            elif is_moto_osm:
                osm_added_moto += 1
            elif rec.car_spaces >= 5 or rec.fee_summary or rec.max_height_m > 0.0 or rec.structure_type in ("underground", "multi_storey", "mechanical"):
                osm_added_unnamed_useful += 1
            else:
                osm_skipped_unnamed_noise += 1
                continue
            idx = len(fused)
            fused.append(rec)
            grid[_spatial_cell(rec.lon, rec.lat)].append(idx)

    # Attach OSM `amenity=parking_entrance` nodes (including maxheight!) to nearest lots
    osm_ent_attached = 0
    osm_ent_height_attached = 0
    for ename, elon, elat, emaxh in osm_entrances:
        best_idx = -1
        best_d = 120.0
        for cell in _iter_neighbor_cells(elon, elat, radius_cells=1):
            for idx in grid.get(cell, ()):
                cand = fused[idx]
                d = haversine_m(elon, elat, cand.lon, cand.lat)
                if d < best_d and (d <= 60.0 or (ename and names_match(ename, cand.name))):
                    best_d = d
                    best_idx = idx
        if best_idx >= 0:
            target = fused[best_idx]
            if target.entry_lon is None:
                target.entry_lon = elon
                target.entry_lat = elat
                osm_ent_attached += 1
            if target.max_height_m <= 0.0 and emaxh > 0.0:
                target.max_height_m = emaxh
                osm_ent_height_attached += 1

    print("[5/5] Enriching admin districts & finalizing 3-vehicle classification...", flush=True)
    admin_enriched = enrich_admin_districts(fused, master_path)

    # Give unnamed OSM lots clear localized names using enriched district + structure
    struct_zh = {
        "surface": "平面",
        "underground": "地下",
        "multi_storey": "立體",
        "mechanical": "機械",
        "roadside": "路邊",
        "unknown": "",
    }
    for rec in fused:
        if not rec.name:
            prefix = rec.town or rec.county or "台灣"
            if "osm:motorcycle_parking" in rec.raw_hints:
                rec.name = f"{prefix}機車停車區"
            else:
                st = struct_zh.get(rec.structure_type, "")
                rec.name = f"{prefix}{st}停車場"
        rec.finalize()

    summary: dict[str, Any] = {
        "elapsed_sec": round(time.time() - t0, 2),
        "opendata_counts": od_counts,
        "poi_stats": poi_stats,
        "osm_stats": osm_stats,
        "fusion": {
            "poi_merged_into_opendata": poi_merged_into_od,
            "osm_merged": osm_merged,
            "osm_added_named": osm_added_named,
            "osm_added_moto": osm_added_moto,
            "osm_added_unnamed_useful": osm_added_unnamed_useful,
            "osm_skipped_unnamed_noise": osm_skipped_unnamed_noise,
            "osm_entrances_attached": osm_ent_attached,
            "osm_entrance_heights_attached": osm_ent_height_attached,
            "admin_enriched": admin_enriched,
            "total_parking_lots": len(fused),
        },
    }
    return fused, summary


# =============================================================================
# Wave-2 Reusable Schema Writer: `build_parking_tables(...)`
# =============================================================================
def build_parking_tables(
    target_conn: sqlite3.Connection,
    records: list[ParkingRecord],
    *,
    include_gpkg_geom: bool = True,
    include_rtree: bool = True,
    include_fts: bool = True,
) -> dict[str, int]:
    """
    Creates & populates `parking_lots` (plus optional `parking_rtree` & `parking_fts` trigram index)
    on any SQLite/GeoPackage connection. Designed for 1-step Wave-2 integration into both
    `ShioriOsmMaster.gpkg` and `search.sqlite`.
    """
    cur = target_conn.cursor()
    cur.executescript(
        """
        DROP TABLE IF EXISTS parking_fts;
        DROP TABLE IF EXISTS parking_rtree;
        DROP TABLE IF EXISTS parking_lots;
        """
    )

    geom_col = ",\n            geom BLOB" if include_gpkg_geom else ""
    cur.execute(
        f"""
        CREATE TABLE parking_lots (
            parking_id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            name_norm TEXT NOT NULL,
            operator TEXT NOT NULL,
            county TEXT NOT NULL,
            town TEXT NOT NULL,
            address TEXT NOT NULL,
            phone TEXT NOT NULL,
            lon REAL NOT NULL,
            lat REAL NOT NULL,
            entry_lon REAL,
            entry_lat REAL,
            exit_lon REAL,
            exit_lat REAL,
            vehicle_mask INTEGER NOT NULL,
            car_spaces INTEGER NOT NULL,
            scooter_spaces INTEGER NOT NULL,
            heavy_moto_spaces INTEGER NOT NULL,
            ev_spaces INTEGER NOT NULL,
            heavy_moto_tier INTEGER NOT NULL,
            structure_type TEXT NOT NULL,
            is_mechanical INTEGER NOT NULL,
            is_free INTEGER NOT NULL,
            fee_summary TEXT NOT NULL,
            opening_hours TEXT NOT NULL,
            max_height_m REAL NOT NULL,
            live_provider TEXT NOT NULL,
            live_station_id TEXT NOT NULL,
            source_mask INTEGER NOT NULL{geom_col}
        );
        """
    )

    if include_rtree:
        cur.execute("CREATE VIRTUAL TABLE parking_rtree USING rtree(id, min_x, max_x, min_y, max_y);")

    if include_fts:
        cur.execute(
            """
            CREATE VIRTUAL TABLE parking_fts USING fts5(
                name_norm, address, town, operator,
                content='parking_lots', content_rowid='parking_id',
                tokenize='trigram'
            );
            """
        )

    base_cols = 29
    placeholders = ",".join(["?"] * (base_cols + (1 if include_gpkg_geom else 0)))
    ins_sql = f"INSERT INTO parking_lots VALUES ({placeholders});"

    batch_lots = []
    batch_rtree = []
    for pid, r in enumerate(records, start=1):
        row: list[Any] = [
            pid,
            r.name,
            norm_tw(r.name),
            r.operator,
            r.county,
            r.town,
            r.address,
            r.phone,
            round(r.lon, 6),
            round(r.lat, 6),
            round(r.entry_lon, 6) if r.entry_lon is not None else None,
            round(r.entry_lat, 6) if r.entry_lat is not None else None,
            round(r.exit_lon, 6) if r.exit_lon is not None else None,
            round(r.exit_lat, 6) if r.exit_lat is not None else None,
            r.vehicle_mask,
            r.car_spaces,
            r.scooter_spaces,
            r.heavy_moto_spaces,
            r.ev_spaces,
            r.heavy_moto_tier,
            r.structure_type,
            r.is_mechanical,
            r.is_free,
            r.fee_summary,
            r.opening_hours,
            r.max_height_m,
            r.live_provider,
            r.live_station_id,
            r.source_mask,
        ]
        if include_gpkg_geom:
            row.append(encode_gpkg_point(r.lon, r.lat))
        batch_lots.append(tuple(row))
        if include_rtree:
            batch_rtree.append((pid, r.lon, r.lon, r.lat, r.lat))

    cur.executemany(ins_sql, batch_lots)
    if include_rtree:
        cur.executemany("INSERT INTO parking_rtree(id, min_x, max_x, min_y, max_y) VALUES (?,?,?,?,?);", batch_rtree)
    if include_fts:
        cur.execute("INSERT INTO parking_fts(parking_fts) VALUES('rebuild');")
        cur.execute("INSERT INTO parking_fts(parking_fts) VALUES('optimize');")

    cur.execute("CREATE INDEX idx_parking_live ON parking_lots(live_provider, live_station_id);")
    cur.execute("CREATE INDEX idx_parking_county_town ON parking_lots(county, town);")
    cur.execute("CREATE INDEX idx_parking_vmask ON parking_lots(vehicle_mask, heavy_moto_tier);")

    # Update meta_stats if table exists
    has_meta = cur.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='meta_stats';").fetchone()
    if has_meta:
        cur.execute("INSERT OR REPLACE INTO meta_stats(key, value) VALUES ('parking_lots', ?);", (len(records),))

    target_conn.commit()
    return {
        "parking_lots": len(records),
        "parking_rtree": len(batch_rtree),
        "parking_fts": len(records) if include_fts else 0,
    }


# =============================================================================
# Standalone Verification Suite
# =============================================================================
def verify_preview_sqlite(sqlite_path: Path) -> dict[str, Any]:
    conn = sqlite3.connect(f"file:{sqlite_path.as_posix()}?mode=ro", uri=True)
    cur = conn.cursor()

    total = cur.execute("SELECT COUNT(*) FROM parking_lots;").fetchone()[0]
    car_cnt = cur.execute("SELECT COUNT(*) FROM parking_lots WHERE (vehicle_mask & 1) != 0;").fetchone()[0]
    bigbike_cnt = cur.execute("SELECT COUNT(*) FROM parking_lots WHERE (vehicle_mask & 2) != 0;").fetchone()[0]
    scooter_cnt = cur.execute("SELECT COUNT(*) FROM parking_lots WHERE (vehicle_mask & 4) != 0;").fetchone()[0]
    with_entry = cur.execute("SELECT COUNT(*) FROM parking_lots WHERE entry_lon IS NOT NULL;").fetchone()[0]
    with_exit = cur.execute("SELECT COUNT(*) FROM parking_lots WHERE exit_lon IS NOT NULL;").fetchone()[0]
    with_live = cur.execute("SELECT COUNT(*) FROM parking_lots WHERE live_provider != '';").fetchone()[0]
    with_fee = cur.execute("SELECT COUNT(*) FROM parking_lots WHERE fee_summary != '';").fetchone()[0]
    with_height = cur.execute("SELECT COUNT(*) FROM parking_lots WHERE max_height_m > 0;").fetchone()[0]
    with_ev = cur.execute("SELECT COUNT(*) FROM parking_lots WHERE ev_spaces > 0;").fetchone()[0]
    tier_dist = dict(cur.execute("SELECT heavy_moto_tier, COUNT(*) FROM parking_lots GROUP BY heavy_moto_tier ORDER BY 1;").fetchall())
    provider_dist = dict(cur.execute("SELECT live_provider, COUNT(*) FROM parking_lots WHERE live_provider != '' GROUP BY live_provider ORDER BY 2 DESC;").fetchall())
    struct_dist = dict(cur.execute("SELECT structure_type, COUNT(*) FROM parking_lots GROUP BY structure_type ORDER BY 2 DESC;").fetchall())
    top_counties = cur.execute("SELECT county, COUNT(*) FROM parking_lots GROUP BY county ORDER BY 2 DESC LIMIT 10;").fetchall()

    # Spatial R-Tree 3-vehicle query tests across major Taiwan hubs
    hubs = [
        ("台北101", 121.564468, 25.033964),
        ("板橋車站", 121.463800, 25.014200),
        ("桃園車站", 121.313500, 24.989200),
        ("台中車站", 120.686900, 24.136900),
        ("台南海安路", 120.195600, 22.991500),
        ("高雄巨蛋", 120.302500, 22.666500),
    ]
    hub_checks = []
    for label, lon, lat in hubs:
        dlat = 1000.0 / 111000.0
        dlon = 1000.0 / (111000.0 * math.cos(math.radians(lat)))
        row_car = cur.execute(
            "SELECT COUNT(*) FROM parking_rtree r JOIN parking_lots p ON p.parking_id=r.id "
            "WHERE r.min_x>=? AND r.max_x<=? AND r.min_y>=? AND r.max_y<=? AND (p.vehicle_mask & 1)!=0;",
            (lon - dlon, lon + dlon, lat - dlat, lat + dlat),
        ).fetchone()[0]
        row_big_ok = cur.execute(
            "SELECT COUNT(*) FROM parking_rtree r JOIN parking_lots p ON p.parking_id=r.id "
            "WHERE r.min_x>=? AND r.max_x<=? AND r.min_y>=? AND r.max_y<=? AND p.heavy_moto_tier IN (1, 2);",
            (lon - dlon, lon + dlon, lat - dlat, lat + dlat),
        ).fetchone()[0]
        row_scooter = cur.execute(
            "SELECT COUNT(*) FROM parking_rtree r JOIN parking_lots p ON p.parking_id=r.id "
            "WHERE r.min_x>=? AND r.max_x<=? AND r.min_y>=? AND r.max_y<=? AND (p.vehicle_mask & 4)!=0;",
            (lon - dlon, lon + dlon, lat - dlat, lat + dlat),
        ).fetchone()[0]
        top3 = cur.execute(
            "SELECT p.name, p.car_spaces, p.scooter_spaces, p.heavy_moto_spaces, p.heavy_moto_tier, p.live_provider, p.entry_lon IS NOT NULL "
            "FROM parking_rtree r JOIN parking_lots p ON p.parking_id=r.id "
            "WHERE r.min_x>=? AND r.max_x<=? AND r.min_y>=? AND r.max_y<=? "
            "ORDER BY ((p.lon-?)*(p.lon-?) + (p.lat-?)*(p.lat-?)) ASC LIMIT 3;",
            (lon - dlon, lon + dlon, lat - dlat, lat + dlat, lon, lon, lat, lat),
        ).fetchall()
        hub_checks.append({
            "hub": label,
            "car_1km": row_car,
            "bigbike_ok_1km": row_big_ok,
            "scooter_1km": row_scooter,
            "nearest_3": top3,
        })

    # FTS5 trigram query check
    fts_hits = cur.execute(
        "SELECT p.name, p.county, p.town, p.car_spaces, p.heavy_moto_spaces, p.live_provider "
        "FROM parking_fts f JOIN parking_lots p ON p.parking_id = f.rowid "
        "WHERE parking_fts MATCH '\"府前廣場\"' LIMIT 5;"
    ).fetchall()

    # Dedicated heavy-moto samples & mechanical caution samples
    dedicated_samples = cur.execute(
        "SELECT name, county, town, heavy_moto_spaces, car_spaces, live_provider "
        "FROM parking_lots WHERE heavy_moto_tier = 1 ORDER BY heavy_moto_spaces DESC LIMIT 8;"
    ).fetchall()
    mechanical_samples = cur.execute(
        "SELECT name, county, town, max_height_m, structure_type "
        "FROM parking_lots WHERE heavy_moto_tier = 3 LIMIT 8;"
    ).fetchall()

    conn.close()
    return {
        "file_size_mb": round(sqlite_path.stat().st_size / (1024 * 1024), 2),
        "total": total,
        "car_supported": car_cnt,
        "bigbike_supported": bigbike_cnt,
        "scooter_supported": scooter_cnt,
        "with_paired_entry": with_entry,
        "with_paired_exit": with_exit,
        "with_live_feed": with_live,
        "with_fee_info": with_fee,
        "with_height_limit": with_height,
        "with_ev_charging": with_ev,
        "heavy_moto_tier_dist": tier_dist,
        "live_provider_dist": provider_dist,
        "structure_dist": struct_dist,
        "top_counties": top_counties,
        "hub_1km_checks": hub_checks,
        "fts_sample_fuqian": fts_hits,
        "dedicated_bigbike_samples": dedicated_samples,
        "mechanical_caution_samples": mechanical_samples,
    }


def main() -> int:
    set_below_normal_priority()

    parser = argparse.ArgumentParser(description="Shiori Three-Vehicle Offline Parking Builder (Read-Only GPKG)")
    parser.add_argument(
        "--master-gpkg",
        default=r"C:\Users\server\.gemini\antigravity\scratch\Shiori_OsmData\ShioriOsmMaster.gpkg",
        help="Path to ShioriOsmMaster.gpkg (opened strictly READ-ONLY)",
    )
    parser.add_argument(
        "--osm-pbf",
        default=r"C:\Users\server\.gemini\antigravity\scratch\Shiori_OsmData\taiwan-latest.osm.pbf",
        help="Path to taiwan-latest.osm.pbf",
    )
    parser.add_argument(
        "--opendata-dir",
        default=r"C:\Users\server\.gemini\antigravity\scratch\Shiori_OpenData\parking",
        help="Cache directory for keyless municipal parking open-data JSONs",
    )
    parser.add_argument(
        "--output-sqlite",
        default="",
        help="Output standalone preview SQLite path (e.g. parking_preview.sqlite)",
    )
    parser.add_argument(
        "--inject-master",
        action="store_true",
        help="Wave 2 mode: write parking_lots table (with GPKG geom, without R-Tree/FTS) directly into --master-gpkg",
    )
    parser.add_argument(
        "--refresh-opendata",
        action="store_true",
        help="Force re-download of keyless municipal open-data JSONs",
    )
    parser.add_argument(
        "--report-json",
        default="",
        help="Optional path to save verification summary JSON",
    )
    args = parser.parse_args()

    if not args.inject_master and not args.output_sqlite:
        parser.error("Either --output-sqlite or --inject-master is required.")

    if not args.inject_master and Path(args.output_sqlite).resolve() == Path(args.master_gpkg).resolve():
        print("[ERROR] Refusing to overwrite ShioriOsmMaster.gpkg without --inject-master!", file=sys.stderr)
        return 2

    records, collect_summary = collect_parking_records(
        master_gpkg_ro=args.master_gpkg,
        osm_pbf=args.osm_pbf,
        opendata_dir=args.opendata_dir,
        refresh_opendata=args.refresh_opendata,
    )

    if args.inject_master:
        master_path = Path(args.master_gpkg)
        conn = sqlite3.connect(str(master_path))
        conn.execute("PRAGMA journal_mode = WAL;")
        conn.execute("PRAGMA synchronous = NORMAL;")
        table_counts = build_parking_tables(conn, records, include_gpkg_geom=True, include_rtree=False, include_fts=False)
        conn.close()
        full_report = {
            "mode": "inject_master",
            "master_gpkg": str(master_path),
            "collect": collect_summary,
            "tables": table_counts,
        }
        print("\n=== PARKING MASTER INJECTION SUMMARY ===")
        print(json.dumps(full_report, ensure_ascii=False, indent=2))
        if args.report_json:
            Path(args.report_json).write_text(json.dumps(full_report, ensure_ascii=False, indent=2), encoding="utf-8")
        return 0

    out_path = Path(args.output_sqlite)

    out_path.parent.mkdir(parents=True, exist_ok=True)
    if out_path.exists():
        out_path.unlink()

    conn = sqlite3.connect(str(out_path))
    conn.executescript(
        """
        PRAGMA page_size = 4096;
        PRAGMA journal_mode = OFF;
        PRAGMA synchronous = OFF;
        CREATE TABLE meta_stats (key TEXT PRIMARY KEY, value INTEGER NOT NULL);
        """
    )
    table_counts = build_parking_tables(conn, records, include_gpkg_geom=True, include_rtree=True, include_fts=True)
    conn.execute("VACUUM;")
    conn.close()

    verify_summary = verify_preview_sqlite(out_path)
    full_report = {
        "collect": collect_summary,
        "tables": table_counts,
        "verify": verify_summary,
    }

    print("\n=== PARKING PREVIEW VERIFICATION SUMMARY ===")
    print(json.dumps(full_report, ensure_ascii=False, indent=2))
    if args.report_json:
        Path(args.report_json).write_text(json.dumps(full_report, ensure_ascii=False, indent=2), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
