#!/usr/bin/env python3
"""
Shiori Taiwan Upcoming Traffic Rule Change Radar (台灣道路新規批量監測與圖資對齊工具)

Batch-searches official Taiwan government traffic/police feeds and targeted gov.tw/news RSS
for upcoming or recently announced road-rule changes across all 22 counties/cities +
Highway Bureau (公路局) + Freeway Bureau (高公局):
  - 新增/取消 禁止左轉 / 禁止右轉 / 禁止迴轉
  - 新增/取消 機車兩段式左轉（取消待轉）
  - 新增/取消 禁行機車（開放內側車道 / 蘇花改 / 高架快速）
  - 單行道變更 / 調撥車道 / 尖峰時段管制
  - 速限調整 / 科技執法啟用 / 區間測速啟用
  - 道路通車 / 交流道改道 / 槽化改善

Automatically extracts effective dates (ROC & Gregorian), county, road/intersection names,
time windows, and cross-matches them against a ShioriOsmMaster_*.gpkg database to inspect
current Shiori rules, locate candidate link_ids + coordinates, and export:
  1. Markdown triage report (sorted with UPCOMING changes first + NLSC/Google Maps links)
  2. Structured JSON feed (with optional incremental seen-state deduplication)
  3. Safe draft custom_overrides JSON (ALL entries default enabled=false for Gate 1 review)

Pure Python 3 stdlib (no third-party packages required).
"""

from __future__ import annotations

import argparse
import datetime
import email.utils
import hashlib
import html
import json
import re
import sqlite3
import ssl
import struct
import sys
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any


# ---------------------------------------------------------------------------
# 1. Taiwan Traffic Rule Taxonomy & Official / Targeted RSS Sources
# ---------------------------------------------------------------------------

TW_COUNTIES = [
    "台北市", "臺北市", "新北市", "基隆市", "桃園市", "新竹市", "新竹縣",
    "苗栗縣", "台中市", "臺中市", "彰化縣", "南投縣", "雲林縣",
    "嘉義市", "嘉義縣", "台南市", "臺南市", "高雄市", "屏東縣",
    "宜蘭縣", "花蓮縣", "台東縣", "臺東縣", "澎湖縣", "金門縣", "連江縣",
]

COUNTY_NORMALIZE = {
    "臺北市": "台北市", "臺中市": "台中市", "臺南市": "台南市", "臺東縣": "台東縣",
    "台北": "台北市", "臺北": "台北市", "北市": "台北市",
    "新北": "新北市", "汐止": "新北市", "板橋": "新北市", "中和": "新北市", "永和": "新北市", "新莊": "新北市", "三重": "新北市", "淡水": "新北市", "新店": "新北市",
    "基隆": "基隆市", "桃園": "桃園市", "桃市": "桃園市", "桃警": "桃園市", "中壢": "桃園市",
    "新竹市": "新竹市", "竹市": "新竹市", "新竹縣": "新竹縣", "竹北": "新竹縣", "新埔": "新竹縣",
    "苗栗": "苗栗縣", "台中": "台中市", "臺中": "台中市", "中市": "台中市",
    "彰化": "彰化縣", "南投": "南投縣", "雲林": "雲林縣",
    "嘉義市": "嘉義市", "嘉義縣": "嘉義縣",
    "台南": "台南市", "臺南": "台南市", "南市": "台南市", "南警": "台南市", "麻豆": "台南市", "永康": "台南市",
    "高雄": "高雄市", "高市": "高雄市", "鳳山": "高雄市", "左營": "高雄市",
    "屏東": "屏東縣", "宜蘭": "宜蘭縣", "花蓮": "花蓮縣", "台東": "台東縣", "臺東": "台東縣",
    "澎湖": "澎湖縣", "金門": "金門縣", "連江": "連江縣", "馬祖": "連江縣",
}

NOISE_TITLE_RE = re.compile(
    r"\(採購\)|採購公告|招標|決標|德州|美國|日本|韓國|排行榜|取締王|市民卡|通知服務|首頁$|噪音陳情|排除\d+件|禮讓救護車|過濾\d+件"
)

RULE_CATEGORIES: dict[str, dict[str, Any]] = {
    "no_left_turn": {
        "label": "禁止左轉／尖峰禁左",
        "priority": 1,
        "override_section": "turn_restrictions",
        "keywords": [
            "禁止左轉", "禁左", "取消左轉", "尖峰禁止左轉", "時段性禁止左轉",
            "禁止汽車左轉", "開放左轉", "解除禁止左轉", "恢復左轉",
        ],
    },
    "no_right_turn": {
        "label": "禁止右轉／專用道調整",
        "priority": 1,
        "override_section": "turn_restrictions",
        "keywords": [
            "禁止右轉", "禁右", "取消右轉", "右轉專用道", "紅燈禁止右轉",
            "開放右轉", "解除禁止右轉",
        ],
    },
    "no_u_turn": {
        "label": "禁止迴轉／缺口封閉",
        "priority": 2,
        "override_section": "turn_restrictions",
        "keywords": [
            "禁止迴轉", "封閉缺口", "取消迴轉", "禁止掉頭", "中央分隔島缺口",
        ],
    },
    "two_stage_left": {
        "label": "機車兩段式左轉（新增／取消待轉）",
        "priority": 1,
        "override_section": "two_stage_left_turns",
        "keywords": [
            "取消兩段式左轉", "取消待轉", "開放直接左轉", "機車直接左轉",
            "兩段式左轉", "待轉區", "免兩段式", "開放機車左轉",
        ],
    },
    "scooter_access": {
        "label": "機車路權（禁行機車／開放內側／試辦通行）",
        "priority": 1,
        "override_section": "link_overrides",
        "keywords": [
            "取消禁行機車", "開放白牌機車", "禁行機車", "試辦機車",
            "開放普通重型機車", "塗銷禁行機車", "機車通行", "開放重機",
            "大型重機", "蘇花改機車",
        ],
    },
    "oneway_change": {
        "label": "單行道／雙向調整／調撥車道",
        "priority": 1,
        "override_section": "link_overrides",
        "keywords": [
            "改為單行道", "調整為單行道", "取消單行道", "恢復雙向",
            "單行道管制", "調撥車道", "配對單行", "單向通行",
        ],
    },
    "speed_limit": {
        "label": "速限調整／降速提速",
        "priority": 2,
        "override_section": "link_overrides",
        "keywords": [
            "調整速限", "速限調整", "速限降為", "速限提高", "速限調降",
            "速限調高", "限速調整", "速限變更",
        ],
    },
    "tech_enforcement": {
        "label": "科技執法／測速照相啟用",
        "priority": 1,
        "override_section": "camera_overrides",
        "keywords": [
            "科技執法", "新增科技執法", "啟用科技執法", "測速照相啟用",
            "固定式測速", "未依標誌標線", "闖紅燈科技執法",
        ],
    },
    "section_speed": {
        "label": "區間測速啟用／調整",
        "priority": 1,
        "override_section": "camera_overrides",
        "keywords": [
            "區間測速", "區間平均速率", "區間執法",
        ],
    },
    "road_open_close": {
        "label": "新路通車／交流道啟用／長期封閉改道",
        "priority": 2,
        "override_section": "added_links",
        "keywords": [
            "正式通車", "通車啟用", "匝道通車", "交流道通車",
            "改道措施", "封閉改道", "拆除陸橋", "地下道填平",
        ],
    },
}

# Targeted official-first + Taiwan-wide search queries via Google News RSS (zh-TW)
# Covers all 22 counties/cities + Highway Bureau + Freeway Bureau without fragile per-city HTML scraping.
DEFAULT_SEARCH_FEEDS: list[tuple[str, str, str]] = [
    # (feed_id, label, query)
    ("gov_turn_bans", "政府公告｜禁止左轉/右轉/迴轉", '(site:gov.tw) ("禁止左轉" OR "禁止右轉" OR "禁止迴轉" OR "尖峰禁左") (實施 OR 起 OR 調整 OR 新增)'),
    ("gov_two_stage", "政府公告｜取消/新增兩段式左轉", '(site:gov.tw) ("取消兩段式左轉" OR "兩段式左轉" OR "取消待轉" OR "直接左轉") (實施 OR 開放 OR 試辦)'),
    ("gov_scooter", "政府公告｜禁行機車/白牌/重機路權", '(site:gov.tw) ("取消禁行機車" OR "塗銷禁行機車" OR "開放白牌" OR "試辦機車" OR "禁行機車") (道路 OR 路段 OR 隧道)'),
    ("gov_oneway_speed", "政府公告｜單行道/調撥車道/速限調整", '(site:gov.tw) ("單行道" OR "調撥車道" OR "調整速限" OR "速限降為" OR "速限調降") (實施 OR 調整 OR 變更)'),
    ("gov_tech_cam", "政府公告｜科技執法/區間測速啟用", '(site:gov.tw) ("科技執法" OR "區間測速") (啟用 OR 正式執法 OR 新增 OR 上路)'),
    ("gov_highway", "公路局/高公局｜通車/匝道/開放路肩", '(site:thb.gov.tw OR site:freeway.gov.tw) (通車 OR 匝道 OR 開放路肩 OR 速限 OR 機車 OR 改道)'),
    ("news_turn_scooter", "全台新聞｜即將實施禁轉/待轉/禁行機車", '("禁止左轉" OR "禁止右轉" OR "取消兩段式左轉" OR "取消禁行機車" OR "改為單行道") (台灣 OR 台北 OR 新北 OR 桃園 OR 台中 OR 台南 OR 高雄) (起實施 OR 上路 OR 試辦)'),
    ("news_tech_section", "全台新聞｜即將啟用科技執法/區間測速/速限", '("科技執法" OR "區間測速" OR "調整速限") (啟用 OR 上路 OR 正式執法) (路口 OR 路段 OR 台61 OR 國道)'),
]

# Optional direct official RSS feeds (can be extended with active city OpenData RSS endpoints)
DIRECT_OFFICIAL_RSS: list[tuple[str, str, str]] = []


# ---------------------------------------------------------------------------
# 2. Data Structures
# ---------------------------------------------------------------------------

@dataclass
class ShioriMatch:
    match_type: str  # "intersection" | "road_links"
    county: str
    road_a: str
    road_b: str
    lat: float
    lon: float
    candidate_link_ids: list[int] = field(default_factory=list)
    current_state: dict[str, Any] = field(default_factory=dict)
    google_maps_url: str = ""
    nlsc_hint: str = ""


@dataclass
class RuleChangeEvent:
    event_id: str
    title: str
    source_feed: str
    publisher: str
    published_at: str
    url: str
    summary: str
    categories: list[str]
    primary_category: str
    priority: int
    county: str
    effective_date: str | None  # YYYY-MM-DD if extracted
    status: str  # "UPCOMING" | "RECENT" | "UNDATED"
    time_windows: list[str]
    roads: list[str]
    intersections: list[tuple[str, str]]
    matches: list[ShioriMatch] = field(default_factory=list)
    action_status: str = "NEEDS_REVIEW"  # "NEEDS_REVIEW" | "POTENTIAL_GAP" | "NO_ROAD_MATCH"


# ---------------------------------------------------------------------------
# 3. Extraction & Classification Helpers (Taiwan Chinese Traffic Parsing)
# ---------------------------------------------------------------------------

def _clean_html(text: str) -> str:
    if not text:
        return ""
    s = html.unescape(text)
    s = re.sub(r"<[^>]+>", " ", s)
    s = re.sub(r"\s+", " ", s).strip()
    return s


def extract_county(text: str) -> str:
    for c in TW_COUNTIES:
        if c in text:
            return COUNTY_NORMALIZE.get(c, c)
    for short, norm in COUNTY_NORMALIZE.items():
        if short in text:
            return norm
    if re.search(r"國道[1-9一二三四五六七八九十]|高公局|高速公路", text):
        return "國道/高公局"
    if re.search(r"台\d+[甲乙丙丁]?線|蘇花改|公路局|省道", text):
        return "省道/公路局"
    return "未分類"


def extract_effective_date(text: str, ref_date: datetime.date) -> tuple[str | None, str]:
    """Extracts ROC (民國114/115/116年) or Gregorian (2025/2026/2027年) or month/day effective dates."""
    candidates: list[datetime.date] = []

    # 1. Explicit ROC year: 115年1月1日 or 115/01/15 or 115.1.15
    for m in re.finditer(r"(?:民國\s*)?(1[12]\d)\s*[年/\.-]\s*(\d{1,2})\s*[月/\.-]\s*(\d{1,2})\s*日?", text):
        y = int(m.group(1)) + 1911
        mo, d = int(m.group(2)), int(m.group(3))
        try:
            candidates.append(datetime.date(y, mo, d))
        except ValueError:
            pass

    # 2. Explicit Gregorian year: 2026年12月30日 or 2027/1/1
    for m in re.finditer(r"(202[5-9])\s*[年/\.-]\s*(\d{1,2})\s*[月/\.-]\s*(\d{1,2})\s*日?", text):
        y, mo, d = int(m.group(1)), int(m.group(2)), int(m.group(3))
        try:
            candidates.append(datetime.date(y, mo, d))
        except ValueError:
            pass

    # 3. Month/day with enforcement cue: "1月1日起" / "12/1啟用" / "明年3/18啟用" / "12／1上路"
    if not candidates:
        for m in re.finditer(
            r"(明年|今年|下月|自|於|預計|將於|訂於)?\s*(\d{1,2})\s*(?:月|/|／)\s*(\d{1,2})\s*日?\s*(?:起|零時起|0時起|起實施|正式|啟用|啟動|實施|上路|試辦|開放|取消|調整|開抓|取締)",
            text,
        ):
            cue_prefix = m.group(1) or ""
            mo, d = int(m.group(2)), int(m.group(3))
            if not (1 <= mo <= 12 and 1 <= d <= 31):
                continue
            years = [ref_date.year + 1] if cue_prefix == "明年" else [ref_date.year - 1, ref_date.year, ref_date.year + 1]
            for y in years:
                try:
                    dt = datetime.date(y, mo, d)
                except ValueError:
                    continue
                delta = (dt - ref_date).days
                if -60 <= delta <= 365:
                    candidates.append(dt)
                    break

    if not candidates:
        return None, "UNDATED"

    # Prefer earliest upcoming date if any; else latest past date
    upcoming = sorted(dt for dt in candidates if dt >= ref_date)
    if upcoming:
        return upcoming[0].isoformat(), "UPCOMING"
    past = sorted(candidates, reverse=True)
    return past[0].isoformat(), "RECENT"


def extract_time_windows(text: str) -> list[str]:
    found: list[str] = []
    patterns = [
        r"(?:平日|假日|每日|週[一二三四五六日]至週[一二三四五六日]|星期[一二三四五六日]至星期[一二三四五六日])?\s*\d{1,2}[:：時]\d{0,2}\s*(?:至|到|-|~|～)\s*\d{1,2}[:：時]\d{0,2}",
        r"(?:上午|下午|晨昏|早晚)?尖峰時段",
    ]
    for pat in patterns:
        for m in re.finditer(pat, text):
            s = m.group(0).strip()
            if s and s not in found:
                found.append(s)
    return found[:5]


ROAD_TOKEN_RE = re.compile(
    r"(?:台\d+[甲乙丙丁]?線?|國道[1-9一二三四五六七八九十]+號?[甲乙]?|市道\d+[甲乙]?線?|縣道\d+[甲乙]?線?|"
    r"[\u4e00-\u9fff]{2,7}(?:大道|快速道路|快速公路|高架橋|陸橋|大橋|隧道|路|街)(?:[一二三四五六七八九十]+段)?)"
)

ROAD_STOPWORDS = {
    "一般道路", "平面道路", "高架道路", "快速道路", "快速公路", "主要道路",
    "市區道路", "雙向道路", "聯外道路", "替代道路", "周邊道路", "重要道路",
    "雙線道路", "既成道路", "計畫道路", "道路交通", "道路安全", "交通安全",
    "單行道", "快車道", "慢車道", "專用道", "調撥車道", "人行道",
    "通知上路", "市民用路", "好市多旁路", "科技執法路", "封閉改道路", "禁行路",
    "國小路", "變炸街", "守護道路", "交通部公路",
}


def _normalize_road_name(raw: str) -> str:
    r = raw.strip()
    # Strip leading verb/action/admin prefixes
    r = re.sub(
        r"^(?:自|於|沿|行經|針對|新增|取消|開放|封閉|調整|實施|位於|包括|包含|以及|其中|往|由|經|消|左轉|右轉|轉進|進入|改為|擴大|試辦)+",
        "",
        r,
    )
    # Strip leading county/district/town names (e.g. 新北汐止區中正路 -> 中正路, 竹北市文興路 -> 文興路)
    r = re.sub(
        r"^(?:[臺台]?[北中南東][市縣]|新北[市]?|桃園[市]?|新竹[市縣]?|高雄[市]?|基隆[市]?|嘉義[市縣]?|苗栗[縣]?|彰化[縣]?|南投[縣]?|雲林[縣]?|屏東[縣]?|宜蘭[縣]?|花蓮[縣]?|澎湖[縣]?|金門[縣]?)",
        "",
        r,
    )
    r = re.sub(r"^[\u4e00-\u9fff]{1,3}[區鎮鄉市](?=[\u4e00-\u9fff]{2,})", "", r)
    r = re.sub(r"^(?:汐止|板橋|中和|永和|新莊|三重|淡水|新店|竹北|新埔|中壢|永康|鳳山|左營)(?=[\u4e00-\u9fff]{2,})", "", r)
    return r.strip()


def _is_valid_road_name(r: str) -> bool:
    if len(r) < 3 or r in ROAD_STOPWORDS:
        return False
    if any(bad in r for bad in ("執法", "改道", "禁行", "上路", "用路", "守護", "施工", "炸街", "好市多", "國小", "交通部", "車闖")):
        return False
    return True


def extract_roads_and_intersections(text: str) -> tuple[list[str], list[tuple[str, str]]]:
    roads: list[str] = []
    intersections: list[tuple[str, str]] = []

    # 1. Explicit intersections: "A路與B路口" / "A路、B路口" / "A路左轉B路" / "A路×B路"
    ix_re = re.compile(
        rf"({ROAD_TOKEN_RE.pattern})\s*(?:與|及|和|、|×|X|左轉|右轉)\s*({ROAD_TOKEN_RE.pattern})\s*(?:口|路口|交叉口|交岔口|交會口)?"
    )
    for m in ix_re.finditer(text):
        a, b = _normalize_road_name(m.group(1)), _normalize_road_name(m.group(2))
        if a != b and _is_valid_road_name(a) and _is_valid_road_name(b):
            pair = (a, b)
            if pair not in intersections:
                intersections.append(pair)

    # 2. Individual roads
    for m in ROAD_TOKEN_RE.finditer(text):
        r = _normalize_road_name(m.group(0))
        if not _is_valid_road_name(r):
            continue
        if r not in roads:
            roads.append(r)

    return roads[:8], intersections[:5]


def classify_rules(text: str) -> tuple[list[str], str, int]:
    scored: list[tuple[int, int, str]] = []
    for cat_id, meta in RULE_CATEGORIES.items():
        hits = sum(1 for kw in meta["keywords"] if kw in text)
        if hits > 0:
            scored.append((hits, -meta["priority"], cat_id))
    if not scored:
        return [], "other", 3
    scored.sort(reverse=True)
    cats = [c for _, _, c in scored]
    primary = cats[0]
    return cats, primary, RULE_CATEGORIES[primary]["priority"]


# ---------------------------------------------------------------------------
# 4. Feed Fetcher (Google News RSS + Direct Official RSS)
# ---------------------------------------------------------------------------

def _build_ssl_context() -> ssl.SSLContext:
    ctx = ssl.create_default_context()
    # Python 3.13+ enables VERIFY_X509_STRICT by default, which rejects some valid Taiwan *.gov.tw certs lacking SKI.
    if hasattr(ssl, "VERIFY_X509_STRICT"):
        ctx.verify_flags &= ~ssl.VERIFY_X509_STRICT
    return ctx


def _google_news_rss_url(query: str, days_back: int) -> str:
    q = f"{query} when:{days_back}d" if days_back > 0 else query
    params = urllib.parse.urlencode({"q": q, "hl": "zh-TW", "gl": "TW", "ceid": "TW:zh-Hant"})
    return f"https://news.google.com/rss/search?{params}"


def fetch_rss_items(feed_id: str, feed_label: str, url: str, timeout: int = 18) -> list[dict[str, str]]:
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) ShioriTrafficRadar/1.0",
            "Accept": "application/rss+xml, application/xml, text/xml;q=0.9, */*;q=0.8",
        },
    )
    items: list[dict[str, str]] = []
    try:
        with urllib.request.urlopen(req, context=_build_ssl_context(), timeout=timeout) as resp:
            raw = resp.read()
    except Exception as exc:
        print(f"  [WARN] feed={feed_id} fetch failed: {exc}", file=sys.stderr)
        return items

    try:
        root = ET.fromstring(raw)
    except ET.ParseError as exc:
        print(f"  [WARN] feed={feed_id} XML parse failed: {exc}", file=sys.stderr)
        return items

    for item in root.findall(".//item"):
        title = _clean_html(item.findtext("title") or "")
        link = (item.findtext("link") or "").strip()
        pub_date = (item.findtext("pubDate") or "").strip()
        desc = _clean_html(item.findtext("description") or "")
        source_el = item.find("source")
        publisher = _clean_html(source_el.text) if source_el is not None and source_el.text else feed_label
        pub_iso = pub_date
        if pub_date:
            try:
                dt = email.utils.parsedate_to_datetime(pub_date)
                pub_iso = dt.astimezone(datetime.timezone(datetime.timedelta(hours=8))).strftime("%Y-%m-%d %H:%M")
            except Exception:
                pass
        if title and link:
            items.append({
                "feed_id": feed_id,
                "feed_label": feed_label,
                "title": title,
                "link": link,
                "published_at": pub_iso,
                "publisher": publisher,
                "summary": desc[:400],
            })
    return items


# ---------------------------------------------------------------------------
# 5. ShioriOsmMaster GPKG Cross-Matcher (Read-Only)
# ---------------------------------------------------------------------------

def _parse_gpkg_point_or_line_mid(blob: bytes | None) -> tuple[float, float] | None:
    if not blob or len(blob) < 8:
        return None
    off = 8 + {0: 0, 1: 32, 2: 48, 3: 48, 4: 64}.get((blob[3] >> 1) & 0x07, 0) if blob[:2] == b"GP" else 0
    if off + 5 > len(blob):
        return None
    bo = "<" if blob[off] == 1 else ">"
    gt = struct.unpack_from(bo + "I", blob, off + 1)[0]
    pos = off + 5
    if gt & 0x20000000:
        pos += 4
    hz = bool(gt & 0x80000000) or (1000 <= (gt & 0xFFFF) < 2000) or (3000 <= (gt & 0xFFFF) < 4000)
    hm = bool(gt & 0x40000000) or (2000 <= (gt & 0xFFFF) < 3000) or (3000 <= (gt & 0xFFFF) < 4000)
    base = (gt & 0xFFFF) % 1000
    stride = 16 + (8 if hz else 0) + (8 if hm else 0)
    if base == 1 and pos + 16 <= len(blob):  # Point
        x, y = struct.unpack_from(bo + "dd", blob, pos)
        return (y, x)  # (lat, lon)
    if base == 2 and pos + 4 <= len(blob):  # LineString
        n = struct.unpack_from(bo + "I", blob, pos)[0]
        pos += 4
        if n > 0 and pos + n * stride <= len(blob):
            mid = n // 2
            x, y = struct.unpack_from(bo + "dd", blob, pos + mid * stride)
            return (y, x)
    return None


class ShioriMapMatcher:
    def __init__(self, gpkg_path: Path):
        self.gpkg_path = gpkg_path
        self.conn = sqlite3.connect(f"file:{gpkg_path}?mode=ro", uri=True)
        self.cur = self.conn.cursor()

    def close(self):
        self.conn.close()

    def _county_variants(self, county: str) -> list[str]:
        if not county or county in ("未分類", "國道/高公局", "省道/公路局"):
            return []
        alts = {county}
        alts.add(county.replace("台", "臺"))
        alts.add(county.replace("臺", "台"))
        return list(alts)

    def _inspect_links_state(self, link_ids: list[int]) -> dict[str, Any]:
        if not link_ids:
            return {}
        ph = ",".join("?" for _ in link_ids)
        rows = self.cur.execute(
            f"SELECT link_id, oneway, allow_car, allow_bigbike, allow_scooter, speed_fwd_kmh, road_class, road_form "
            f"FROM road_links WHERE link_id IN ({ph})",
            link_ids,
        ).fetchall()
        tr_cnt = 0
        for lid in link_ids:
            tr_cnt += self.cur.execute(
                "SELECT COUNT(*) FROM turn_restrictions WHERE link_path LIKE ? OR link_path LIKE ?",
                (f"+{lid},%", f"-{lid},%"),
            ).fetchone()[0]
        two_stage_cnt = self.cur.execute(
            f"SELECT COUNT(*) FROM scooter_two_stage_turns WHERE link_id IN ({ph})",
            link_ids,
        ).fetchone()[0]
        cam_cnt = self.cur.execute(
            f"SELECT COUNT(*) FROM enforcement_cameras WHERE link_id IN ({ph})",
            link_ids,
        ).fetchone()[0]
        return {
            "sample_links": len(rows),
            "oneways": sorted({r[1] for r in rows}),
            "allow_scooter_values": sorted({r[4] for r in rows}),
            "speeds_kmh": sorted({r[5] for r in rows if r[5]}),
            "road_classes": sorted({r[6] for r in rows}),
            "turn_restrictions_from_links": tr_cnt,
            "two_stage_left_rows": two_stage_cnt,
            "cameras_on_links": cam_cnt,
        }

    def match_event(self, ev: RuleChangeEvent) -> list[ShioriMatch]:
        matches: list[ShioriMatch] = []
        county_vars = self._county_variants(ev.county)

        # 1. Try exact intersection matches first (highest value!)
        for road_a, road_b in ev.intersections[:3]:
            sql = (
                "SELECT county, road_a, road_b, geom FROM intersections "
                "WHERE ((road_a LIKE ? AND road_b LIKE ?) OR (road_a LIKE ? AND road_b LIKE ?))"
            )
            params: list[Any] = [f"%{road_a}%", f"%{road_b}%", f"%{road_b}%", f"%{road_a}%"]
            if county_vars:
                sql += f" AND county IN ({','.join('?' for _ in county_vars)})"
                params.extend(county_vars)
            sql += " LIMIT 3"
            rows = self.cur.execute(sql, params).fetchall()
            for r_county, ra, rb, blob in rows:
                pt = _parse_gpkg_point_or_line_mid(blob)
                if not pt:
                    continue
                lat, lon = pt
                # Find nearby road_links matching road_a or road_b within ~120m of intersection point
                dlat, dlon = 0.0011, 0.0012
                lids = []
                for lid, lblob in self.cur.execute(
                    "SELECT link_id, geom FROM road_links WHERE name LIKE ? OR name LIKE ? LIMIT 400",
                    (f"%{road_a}%", f"%{road_b}%"),
                ).fetchall():
                    lpt = _parse_gpkg_point_or_line_mid(lblob)
                    if lpt and abs(lpt[0] - lat) <= dlat and abs(lpt[1] - lon) <= dlon:
                        lids.append(lid)
                        if len(lids) >= 12:
                            break
                state = self._inspect_links_state(lids)
                matches.append(
                    ShioriMatch(
                        match_type="intersection",
                        county=r_county or ev.county,
                        road_a=ra or road_a,
                        road_b=rb or road_b,
                        lat=round(lat, 6),
                        lon=round(lon, 6),
                        candidate_link_ids=lids,
                        current_state=state,
                        google_maps_url=f"https://www.google.com/maps?q={lat:.6f},{lon:.6f}",
                        nlsc_hint=f"lat={lat:.6f}, lon={lon:.6f}",
                    )
                )

        # 2. Fallback: road-level match if no intersection hit
        if not matches and ev.roads:
            for road in ev.roads[:2]:
                if len(road) < 3:
                    continue
                rows = self.cur.execute(
                    "SELECT link_id, name, geom FROM road_links WHERE name = ? LIMIT 8",
                    (road,),
                ).fetchall()
                if not rows:
                    continue
                lids = [r[0] for r in rows]
                pt = _parse_gpkg_point_or_line_mid(rows[0][2])
                if not pt:
                    continue
                lat, lon = pt
                state = self._inspect_links_state(lids)
                matches.append(
                    ShioriMatch(
                        match_type="road_links",
                        county=ev.county,
                        road_a=road,
                        road_b="",
                        lat=round(lat, 6),
                        lon=round(lon, 6),
                        candidate_link_ids=lids,
                        current_state=state,
                        google_maps_url=f"https://www.google.com/maps?q={lat:.6f},{lon:.6f}",
                        nlsc_hint=f"lat={lat:.6f}, lon={lon:.6f}",
                    )
                )
        return matches


# ---------------------------------------------------------------------------
# 6. Draft Override Generator (ALWAYS enabled=false for Gate 1 Safety!)
# ---------------------------------------------------------------------------

def build_override_drafts(events: list[RuleChangeEvent]) -> dict[str, Any]:
    draft: dict[str, Any] = {
        "_notice": "AUTO-GENERATED CANDIDATES ONLY (ALL enabled=false). Must verify via NLSC aerial / official notice + Worker 5 Gate 1 before copying into custom_overrides.json!",
        "generated_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "turn_restrictions": [],
        "two_stage_left_turns": [],
        "link_overrides": [],
        "camera_overrides": [],
    }
    for ev in events:
        if not ev.matches:
            continue
        m = ev.matches[0]
        base_note = f"[{ev.status} {ev.effective_date or '待查'}] {ev.county} {ev.title} | 出處: {ev.url}"
        if ev.primary_category in ("no_left_turn", "no_right_turn", "no_u_turn"):
            draft["turn_restrictions"].append({
                "id": f"radar_{ev.event_id}",
                "enabled": False,
                "note": base_note,
                "from_lat": m.lat,
                "from_lon": m.lon,
                "from_heading_deg": 0,
                "to_lat": m.lat,
                "to_lon": m.lon,
                "to_heading_deg": 0,
                "candidate_link_ids": m.candidate_link_ids,
                "time_windows_detected": ev.time_windows,
                "applies_car": 1,
                "applies_bigbike": 1,
                "applies_scooter": 1,
                "days": "all",
            })
        elif ev.primary_category == "two_stage_left":
            action = "remove" if any(k in ev.title + ev.summary for k in ("取消", "免兩段", "開放直接左轉")) else "add"
            draft["two_stage_left_turns"].append({
                "id": f"radar_{ev.event_id}",
                "enabled": False,
                "note": base_note,
                "action": action,
                "lat": m.lat,
                "lon": m.lon,
                "heading_deg": 0,
                "radius_m": 35,
                "candidate_link_ids": m.candidate_link_ids,
            })
        elif ev.primary_category in ("scooter_access", "oneway_change", "speed_limit"):
            draft["link_overrides"].append({
                "id": f"radar_{ev.event_id}",
                "enabled": False,
                "note": base_note,
                "lat": m.lat,
                "lon": m.lon,
                "heading_deg": 0,
                "radius_m": 20,
                "candidate_link_ids": m.candidate_link_ids,
                "set": {},
            })
        elif ev.primary_category in ("tech_enforcement", "section_speed"):
            draft["camera_overrides"].append({
                "id": f"radar_{ev.event_id}",
                "enabled": False,
                "note": base_note,
                "action": "review_new_camera",
                "lat": m.lat,
                "lon": m.lon,
                "candidate_link_ids": m.candidate_link_ids,
            })
    return draft


# ---------------------------------------------------------------------------
# 7. Markdown Report Renderer
# ---------------------------------------------------------------------------

def render_markdown_report(events: list[RuleChangeEvent], days_back: int, gpkg_path: Path | None) -> str:
    now_tw = datetime.datetime.now(datetime.timezone(datetime.timedelta(hours=8))).strftime("%Y-%m-%d %H:%M +08:00")
    upcoming = [e for e in events if e.status == "UPCOMING"]
    recent = [e for e in events if e.status == "RECENT"]
    undated = [e for e in events if e.status == "UNDATED"]
    matched = [e for e in events if e.matches]

    lines = [
        "# 全台灣道路交通新規批量監測雷達報告（Shiori OSM）",
        "",
        f"- **掃描時間**：`{now_tw}`（回溯窗口：近 `{days_back}` 天官方公告與新聞）",
        f"- **對照圖資庫**：`{gpkg_path.name if gpkg_path else '未掛載（純蒐集模式）'}`",
        f"- **掃描結果統計**：共檢出 **`{len(events)}`** 筆去重道路規則變動（**即將實施 UPCOMING：`{len(upcoming)}`**｜近期實施 RECENT：`{len(recent)}`**｜待查日期：`{len(undated)}`｜成功對齊 Shiori 路口／路段：**`{len(matched)}`** 筆）",
        "",
        "> [!IMPORTANT]",
        "> 所有偵測結果與草稿覆寫檔皆預設 **`enabled = false`**，須經人工確認原文、NLSC 航照與 Worker 5 Gate 1 審查後方可納入正式圖資。",
        "",
    ]

    def emit_section(sec_title: str, bucket: list[RuleChangeEvent]):
        lines.append(f"## {sec_title}（共 {len(bucket)} 筆）")
        lines.append("")
        if not bucket:
            lines.append("_無符合項目。_")
            lines.append("")
            return
        lines.append("| 實施日 | 縣市 | 規則類別 | 標題與來源 | 偵測路段／路口 | Shiori 現況與定位 |")
        lines.append("| :--- | :---: | :--- | :--- | :--- | :--- |")
        for ev in bucket:
            cat_lbl = RULE_CATEGORIES.get(ev.primary_category, {}).get("label", ev.primary_category)
            eff = ev.effective_date or "待查"
            roads_txt = "；".join(f"{a}×{b}" for a, b in ev.intersections) or "、".join(ev.roads[:3]) or "—"
            if ev.time_windows:
                roads_txt += f"<br>時段: {' / '.join(ev.time_windows[:2])}"
            if ev.matches:
                m = ev.matches[0]
                st = m.current_state
                shiori_txt = (
                    f"[地圖]({m.google_maps_url}) `{m.match_type}` "
                    f"links={m.candidate_link_ids[:3]}<br>"
                    f"ow={st.get('oneways')} sc={st.get('allow_scooter_values')} "
                    f"TR={st.get('turn_restrictions_from_links', 0)} "
                    f"2S={st.get('two_stage_left_rows', 0)} "
                    f"cam={st.get('cameras_on_links', 0)}"
                )
            else:
                shiori_txt = "待人工定位"
            safe_title = ev.title.replace("|", "｜")
            lines.append(
                f"| `{eff}` | {ev.county} | {cat_lbl} | [{safe_title}]({ev.url})<br>_{ev.publisher} ({ev.published_at})_ | {roads_txt} | {shiori_txt} |"
            )
        lines.append("")

    emit_section("一、即將實施新規（UPCOMING — 最優先預先佈署）", upcoming)
    emit_section("二、近期已實施新規（RECENT — 立即核對是否漏補）", recent)
    emit_section("三、未明寫生效日之規則變動公告（UNDATED — 人工檢視）", undated[:40])

    return "\n".join(lines)


# ---------------------------------------------------------------------------
# 8. CLI Entrypoint
# ---------------------------------------------------------------------------

def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Shiori Taiwan Upcoming Traffic Rule Change Radar")
    ap.add_argument("--days", type=int, default=30, help="Lookback window in days for RSS search (default: 30)")
    ap.add_argument("--gpkg", type=str, default="", help="Optional path to ShioriOsmMaster_*.gpkg for auto-matching")
    ap.add_argument("--county", type=str, default="", help="Optional filter by county (e.g. 台南市, 台北市)")
    ap.add_argument("--categories", type=str, default="", help="Optional comma-separated categories filter")
    ap.add_argument("--out-md", type=str, required=True, help="Output Markdown report path")
    ap.add_argument("--out-json", type=str, default="", help="Optional structured JSON output path")
    ap.add_argument("--out-draft", type=str, default="", help="Optional draft custom_overrides JSON output path")
    ap.add_argument("--seen-db", type=str, default="", help="Optional JSON file to track already-seen event IDs")
    ap.add_argument("--max-per-feed", type=int, default=25, help="Max items kept per feed (default: 25)")
    args = ap.parse_args(argv)

    today_tw = datetime.datetime.now(datetime.timezone(datetime.timedelta(hours=8))).date()
    cat_filter = {c.strip() for c in args.categories.split(",") if c.strip()}
    county_filter = COUNTY_NORMALIZE.get(args.county.strip(), args.county.strip()) if args.county.strip() else ""

    seen_ids: set[str] = set()
    seen_path = Path(args.seen_db) if args.seen_db else None
    if seen_path and seen_path.exists():
        try:
            seen_ids = set(json.loads(seen_path.read_text(encoding="utf-8")))
        except Exception:
            seen_ids = set()

    # Build fetch job list
    jobs: list[tuple[str, str, str]] = []
    for fid, flabel, query in DEFAULT_SEARCH_FEEDS:
        q = f"{query} {county_filter}" if county_filter else query
        jobs.append((fid, flabel, _google_news_rss_url(q, args.days)))
    for fid, flabel, url in DIRECT_OFFICIAL_RSS:
        jobs.append((fid, flabel, url))

    raw_items: list[dict[str, str]] = []
    with ThreadPoolExecutor(max_workers=6) as ex:
        futs = {ex.submit(fetch_rss_items, fid, flabel, url): fid for fid, flabel, url in jobs}
        for fut in as_completed(futs):
            res = fut.result()
            raw_items.extend(res[: args.max_per_feed])

    # Deduplicate by normalized title stem + classify
    dedup: dict[str, RuleChangeEvent] = {}
    for item in raw_items:
        # Strip trailing " - Publisher" from Google News titles for clean dedup
        clean_title = re.sub(r"\s*[-–—|]\s*[^-–—|]{2,25}$", "", item["title"]).strip()
        if NOISE_TITLE_RE.search(clean_title):
            continue
        norm_key = re.sub(r"[\W_]+", "", clean_title.lower())
        if not norm_key:
            continue
        eid = hashlib.sha1(norm_key.encode("utf-8")).hexdigest()[:12]
        if eid in seen_ids or eid in dedup:
            continue

        full_text = f"{clean_title} {item['summary']}"
        cats, primary, prio = classify_rules(full_text)
        if not cats:
            continue
        if cat_filter and not (set(cats) & cat_filter):
            continue

        county = extract_county(full_text)
        if county_filter and county != county_filter:
            continue

        eff_date, status = extract_effective_date(full_text, today_tw)
        tws = extract_time_windows(full_text)
        roads, ixs = extract_roads_and_intersections(full_text)

        dedup[eid] = RuleChangeEvent(
            event_id=eid,
            title=clean_title,
            source_feed=item["feed_label"],
            publisher=item["publisher"],
            published_at=item["published_at"],
            url=item["link"],
            summary=item["summary"],
            categories=cats,
            primary_category=primary,
            priority=prio,
            county=county,
            effective_date=eff_date,
            status=status,
            time_windows=tws,
            roads=roads,
            intersections=ixs,
        )

    events = list(dedup.values())

    # Optional cross-match against ShioriOsmMaster GPKG
    gpkg_path = Path(args.gpkg) if args.gpkg else None
    if gpkg_path and gpkg_path.exists():
        matcher = ShioriMapMatcher(gpkg_path)
        try:
            for ev in events:
                ev.matches = matcher.match_event(ev)
                if ev.matches:
                    ev.action_status = "POTENTIAL_GAP"
                elif ev.roads or ev.intersections:
                    ev.action_status = "NO_ROAD_MATCH"
        finally:
            matcher.close()

    # Sort: UPCOMING (nearest date first) -> RECENT (newest first) -> UNDATED, then priority, then matched first
    status_rank = {"UPCOMING": 0, "RECENT": 1, "UNDATED": 2}
    events.sort(
        key=lambda e: (
            status_rank.get(e.status, 9),
            e.effective_date if e.status == "UPCOMING" and e.effective_date else "9999-99-99",
            e.priority,
            0 if e.matches else 1,
            e.county,
        )
    )

    out_md = Path(args.out_md)
    out_md.parent.mkdir(parents=True, exist_ok=True)
    out_md.write_text(render_markdown_report(events, args.days, gpkg_path), encoding="utf-8")

    if args.out_json:
        p = Path(args.out_json)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(json.dumps([asdict(e) for e in events], ensure_ascii=False, indent=2), encoding="utf-8")

    if args.out_draft:
        p = Path(args.out_draft)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(json.dumps(build_override_drafts(events), ensure_ascii=False, indent=2), encoding="utf-8")

    if seen_path:
        seen_ids.update(e.event_id for e in events)
        seen_path.parent.mkdir(parents=True, exist_ok=True)
        seen_path.write_text(json.dumps(sorted(seen_ids), ensure_ascii=False, indent=2), encoding="utf-8")

    up_cnt = sum(1 for e in events if e.status == "UPCOMING")
    m_cnt = sum(1 for e in events if e.matches)
    print(f"RADAR_OK: total={len(events)} upcoming={up_cnt} matched_in_gpkg={m_cnt} report={out_md}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
