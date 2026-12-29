"""
Read-only overlay store for Legacy-vs-OSM road network diff inspection & review tracking.

Design invariants (Windows zero-lock):
  - Opens legacy_osm_diff.sqlite ONLY via short-lived per-request read-only URI connections
    (`mode=ro`) closed in `try ... finally: con.close()`. Never holds a persistent connection,
    so Worker 4 can atomically replace the SQLite file via `os.replace()` without WinError 32.
  - Missing or temporarily locked legacy_osm_diff.sqlite degrades gracefully to
    `{"ok": True, "available": False, ...}` without raising HTTP 500.
  - Manual review flags (`pending` | `resolved` | `ignored`) live in a separate JSON file
    (`legacy_diff_reviews.json`) updated atomically via lock + `.tmp` + `os.replace()`,
    so rebuilding legacy_osm_diff.sqlite never loses reviewer progress.
"""
from __future__ import annotations

import datetime
import json
import os
import sqlite3
import threading
from pathlib import Path

from geo_utils import decode_linestring

DIFF_CATEGORIES: tuple[dict, ...] = (
    {"key": "missing_major_or_ramp", "label": "重要路/匝道缺漏", "color": "#ef4444", "icon": "🔴", "default_on": True},
    {"key": "missing_turnbay_or_median", "label": "槽化右轉/分隔島缺口", "color": "#f97316", "icon": "🟠", "default_on": True},
    {"key": "oneway_direction_conflict", "label": "單雙向/方向衝突", "color": "#eab308", "icon": "🟡", "default_on": True},
    {"key": "vehicle_access_mismatch", "label": "汽/重機/白牌權限差異", "color": "#a855f7", "icon": "🟣", "default_on": True},
    {"key": "structure_or_speed_mismatch", "label": "高架/隧道/速限差異", "color": "#3b82f6", "icon": "🔵", "default_on": True},
    {"key": "missing_minor_named_road", "label": "一般具名道路缺漏", "color": "#ec4899", "icon": "🩷", "default_on": True},
    {"key": "new_major_in_osm", "label": "OSM 新闢重要路", "color": "#22c55e", "icon": "🟢", "default_on": False},
)

DIFF_CATEGORY_MAP = {c["key"]: c for c in DIFF_CATEGORIES}
DEFAULT_ACTIVE_CATEGORIES = tuple(c["key"] for c in DIFF_CATEGORIES if c["default_on"])
ALLOWED_REVIEW_STATUSES = ("pending", "resolved", "ignored")
ALLOWED_SEVERITIES = ("high", "medium", "low")


def _utc_now_iso() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _safe_json_loads(raw: str | None, default):
    if not raw:
        return default
    try:
        return json.loads(raw)
    except (json.JSONDecodeError, TypeError):
        return default


def _oneway_dir(oneway: str | None) -> int:
    ow = str(oneway or "both").strip().lower()
    if ow == "forward":
        return 1
    if ow == "backward":
        return -1
    return 0


def _empty_fc() -> dict:
    return {"type": "FeatureCollection", "features": []}


def _parse_csv_list(raw: str | None) -> list[str]:
    if not raw:
        return []
    return [tok.strip() for tok in str(raw).split(",") if tok.strip()]


class LegacyDiffStore:
    def __init__(
        self,
        gpkg_path: str,
        db_path: str | None = None,
        reviews_path: str | None = None,
    ):
        self.gpkg_path = os.path.abspath(gpkg_path)
        data_dir = os.path.dirname(self.gpkg_path)
        self.db_path = os.path.abspath(db_path or os.path.join(data_dir, "legacy_osm_diff.sqlite"))
        self.reviews_path = os.path.abspath(reviews_path or os.path.join(data_dir, "legacy_diff_reviews.json"))
        self._review_lock = threading.Lock()

    def _open_ro_sqlite(self, path: str, timeout: float = 0.5) -> sqlite3.Connection:
        uri = Path(path).resolve().as_uri() + "?mode=ro"
        return sqlite3.connect(uri, uri=True, timeout=timeout)

    def _load_reviews_unlocked(self) -> dict[str, dict]:
        if not os.path.isfile(self.reviews_path):
            return {}
        try:
            with open(self.reviews_path, "r", encoding="utf-8") as f:
                data = json.load(f)
            reviews = data.get("reviews") if isinstance(data, dict) else None
            return dict(reviews) if isinstance(reviews, dict) else {}
        except (OSError, json.JSONDecodeError, TypeError):
            return {}

    def _load_reviews(self) -> dict[str, dict]:
        with self._review_lock:
            return self._load_reviews_unlocked()

    def _save_reviews_unlocked(self, reviews: dict[str, dict]) -> None:
        os.makedirs(os.path.dirname(self.reviews_path) or ".", exist_ok=True)
        tmp = self.reviews_path + ".tmp"
        payload = {"schema_version": 1, "updated_at": _utc_now_iso(), "reviews": reviews}
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(payload, f, ensure_ascii=False, indent=2)
            f.flush()
        os.replace(tmp, self.reviews_path)

    def _review_status(self, reviews: dict[str, dict], diff_key: str) -> tuple[str, str, str]:
        entry = reviews.get(diff_key)
        if not isinstance(entry, dict):
            return "pending", "", ""
        st = str(entry.get("status") or "pending").strip().lower()
        if st not in ALLOWED_REVIEW_STATUSES:
            st = "pending"
        return st, str(entry.get("note") or ""), str(entry.get("updated_at") or "")

    def _compute_review_counts(self, con: sqlite3.Connection | None, reviews: dict[str, dict]) -> dict:
        counts = {
            "total": 0,
            "pending": 0,
            "pending_high": 0,
            "pending_default": 0,
            "resolved": 0,
            "ignored": 0,
        }
        if con is None:
            for entry in reviews.values():
                if not isinstance(entry, dict):
                    continue
                st = str(entry.get("status") or "pending").strip().lower()
                if st == "resolved":
                    counts["resolved"] += 1
                elif st == "ignored":
                    counts["ignored"] += 1
                else:
                    counts["pending"] += 1
            counts["total"] = counts["pending"] + counts["resolved"] + counts["ignored"]
            return counts

        default_set = set(DEFAULT_ACTIVE_CATEGORIES)
        for dkey, cat, sev in con.execute("SELECT diff_key, category, severity FROM diff_items"):
            counts["total"] += 1
            st, _, _ = self._review_status(reviews, str(dkey))
            if st == "resolved":
                counts["resolved"] += 1
            elif st == "ignored":
                counts["ignored"] += 1
            else:
                counts["pending"] += 1
                if str(sev or "").lower() == "high":
                    counts["pending_high"] += 1
                if str(cat or "") in default_set:
                    counts["pending_default"] += 1
        return counts

    def _unavailable_summary(self, reviews: dict[str, dict], reason: str = "missing") -> dict:
        return {
            "ok": True,
            "available": False,
            "reason": reason,
            "db_path": self.db_path,
            "reviews_path": self.reviews_path,
            "built_at": None,
            "summary": {},
            "category_counts": {c["key"]: 0 for c in DIFF_CATEGORIES},
            "categories": list(DIFF_CATEGORIES),
            "review_counts": self._compute_review_counts(None, reviews),
        }

    def get_summary(self) -> dict:
        reviews = self._load_reviews()
        if not os.path.isfile(self.db_path):
            return self._unavailable_summary(reviews, reason="missing")
        con = None
        try:
            con = self._open_ro_sqlite(self.db_path)
            meta = dict(con.execute("SELECT key, value FROM diff_meta").fetchall())
            cat_counts = {c["key"]: 0 for c in DIFF_CATEGORIES}
            for cat, cnt in con.execute("SELECT category, COUNT(*) FROM diff_items GROUP BY category"):
                cat_counts[str(cat)] = int(cnt)
            review_counts = self._compute_review_counts(con, reviews)
            return {
                "ok": True,
                "available": True,
                "db_path": self.db_path,
                "reviews_path": self.reviews_path,
                "built_at": meta.get("built_at"),
                "summary": _safe_json_loads(meta.get("summary_json"), {}),
                "category_counts": cat_counts,
                "categories": list(DIFF_CATEGORIES),
                "review_counts": review_counts,
            }
        except (sqlite3.Error, OSError) as exc:
            return self._unavailable_summary(reviews, reason=str(exc))
        finally:
            if con is not None:
                try:
                    con.close()
                except sqlite3.Error:
                    pass

    def _unavailable_viewport(self, reason: str = "missing") -> dict:
        return {
            "ok": True,
            "available": False,
            "reason": reason,
            "mode": "none",
            "ghost": _empty_fc(),
            "diffs": _empty_fc(),
            "diff_points": _empty_fc(),
            "ghost_count": 0,
            "diff_count": 0,
            "truncated": False,
        }

    def query_viewport(
        self,
        min_lon: float,
        min_lat: float,
        max_lon: float,
        max_lat: float,
        zoom: float,
        ghost: bool = True,
        diffs: bool = True,
        categories: list[str] | None = None,
        hide_reviewed: bool = False,
    ) -> dict:
        if not ghost and not diffs:
            return {
                "ok": True,
                "available": os.path.isfile(self.db_path),
                "mode": "none",
                "ghost": _empty_fc(),
                "diffs": _empty_fc(),
                "diff_points": _empty_fc(),
                "ghost_count": 0,
                "diff_count": 0,
                "truncated": False,
            }
        if not os.path.isfile(self.db_path):
            return self._unavailable_viewport(reason="missing")

        reviews = self._load_reviews() if (diffs and (hide_reviewed or zoom >= 14.0)) else {}
        ghost_features: list[dict] = []
        diff_features: list[dict] = []
        diff_point_features: list[dict] = []
        mode = "none"
        truncated = False

        con = None
        try:
            con = self._open_ro_sqlite(self.db_path)

            # 1. Legacy ghost road overlay (zoom >= 14)
            if ghost and zoom >= 14.0:
                if zoom < 15.3:
                    max_tier = 1
                elif zoom < 16.3:
                    max_tier = 2
                else:
                    max_tier = 3

                rows = con.execute(
                    "SELECT l.link_id, l.tier, l.name, l.route_ref, l.road_class, l.road_form, l.oneway, "
                    "l.length_m, l.speed_fwd_kmh, l.speed_bwd_kmh, l.allow_car, l.allow_bigbike, l.allow_scooter, "
                    "l.is_elevated, l.is_tunnel, l.is_ramp, l.signal_fwd, l.signal_bwd, "
                    "l.matched_osm_id, l.coverage_ratio, l.geom "
                    "FROM legacy_links_rtree r JOIN legacy_links l ON l.link_id = r.id "
                    "WHERE r.maxX >= ? AND r.minX <= ? AND r.maxY >= ? AND r.minY <= ? AND l.tier <= ? "
                    "ORDER BY (l.matched_osm_id IS NOT NULL AND l.matched_osm_id > 0) ASC, l.tier ASC, l.length_m DESC "
                    "LIMIT 2001",
                    (min_lon, max_lon, min_lat, max_lat, max_tier),
                ).fetchall()
                if len(rows) > 2000:
                    truncated = True
                    rows = rows[:2000]
                for row in rows:
                    coords = decode_linestring(row[20])
                    if len(coords) < 2:
                        continue
                    matched_osm_id = row[18]
                    matched = matched_osm_id is not None and int(matched_osm_id) > 0
                    ghost_features.append(
                        {
                            "type": "Feature",
                            "id": int(row[0]),
                            "geometry": {"type": "LineString", "coordinates": coords},
                            "properties": {
                                "link_id": int(row[0]),
                                "tier": int(row[1] or 0),
                                "name": str(row[2] or ""),
                                "route_ref": str(row[3] or ""),
                                "road_class": str(row[4] or ""),
                                "road_form": str(row[5] or ""),
                                "oneway": str(row[6] or "both"),
                                "ow_dir": _oneway_dir(row[6]),
                                "length_m": int(row[7] or 0),
                                "speed_fwd_kmh": int(row[8] or 0),
                                "speed_bwd_kmh": int(row[9] or 0),
                                "allow_car": int(row[10] if row[10] is not None else 1),
                                "allow_bigbike": int(row[11] if row[11] is not None else 1),
                                "allow_scooter": int(row[12] if row[12] is not None else 1),
                                "is_elevated": int(row[13] or 0),
                                "is_tunnel": int(row[14] or 0),
                                "is_ramp": int(row[15] or 0),
                                "signal_fwd": int(row[16] or 0),
                                "signal_bwd": int(row[17] or 0),
                                "matched_osm_id": int(matched_osm_id) if matched else None,
                                "coverage_ratio": round(float(row[19] or 0.0), 3),
                                "matched": matched,
                            },
                        }
                    )

            # 2. Diff hotspots (clusters for z < 14, detailed items for z >= 14)
            if diffs:
                if categories is not None and len(categories) == 0:
                    mode = "clusters" if zoom < 14.0 else "items"
                elif zoom < 14.0:
                    mode = "clusters"
                    zoom_band = "coarse" if zoom < 11.0 else "medium"
                    cat_set = set(categories) if categories is not None else None
                    c_rows = con.execute(
                        "SELECT cell_key, center_lon, center_lat, total_count, high_count, by_category_json, "
                        "min_lon, min_lat, max_lon, max_lat "
                        "FROM diff_clusters "
                        "WHERE zoom_band = ? AND max_lon >= ? AND min_lon <= ? AND max_lat >= ? AND min_lat <= ?",
                        (zoom_band, min_lon, max_lon, min_lat, max_lat),
                    ).fetchall()
                    for crow in c_rows:
                        by_cat = _safe_json_loads(crow[5], {})
                        if not isinstance(by_cat, dict):
                            by_cat = {}
                        if cat_set is not None:
                            count = sum(int(by_cat.get(ck, 0)) for ck in cat_set)
                            high_cnt = min(int(crow[4] or 0), count)
                        else:
                            count = int(crow[3] or 0)
                            high_cnt = int(crow[4] or 0)
                        if count <= 0:
                            continue
                        diff_features.append(
                            {
                                "type": "Feature",
                                "geometry": {"type": "Point", "coordinates": [float(crow[1]), float(crow[2])]},
                                "properties": {
                                    "cell_key": str(crow[0]),
                                    "zoom_band": zoom_band,
                                    "count": count,
                                    "high_count": high_cnt,
                                    "by_category": by_cat,
                                    "min_lon": float(crow[6]),
                                    "min_lat": float(crow[7]),
                                    "max_lon": float(crow[8]),
                                    "max_lat": float(crow[9]),
                                },
                            }
                        )
                else:
                    mode = "items"
                    params: list = [min_lon, max_lon, min_lat, max_lat]
                    cat_sql = ""
                    if categories is not None:
                        ph = ",".join("?" for _ in categories)
                        cat_sql = f" AND d.category IN ({ph})"
                        params.extend(categories)

                    # Over-fetch only when hide_reviewed is enabled so we still fill up to 1,500 visible items
                    fetch_limit = 5000 if hide_reviewed else 1501
                    i_rows = con.execute(
                        "SELECT d.diff_id, d.diff_key, d.category, d.severity, d.priority_score, "
                        "d.title, d.detail, d.road_name, d.legacy_link_id, d.osm_link_id, "
                        "d.center_lon, d.center_lat, d.length_m, d.has_override, "
                        "d.suggested_updates_json, d.geom "
                        "FROM diff_rtree r JOIN diff_items d ON d.diff_id = r.id "
                        f"WHERE r.maxX >= ? AND r.minX <= ? AND r.maxY >= ? AND r.minY <= ?{cat_sql} "
                        "ORDER BY d.priority_score DESC, d.diff_id ASC "
                        f"LIMIT {fetch_limit}",
                        params,
                    ).fetchall()

                    kept = 0
                    for row in i_rows:
                        diff_key = str(row[1])
                        rev_status, _, _ = self._review_status(reviews, diff_key)
                        if hide_reviewed and rev_status in ("resolved", "ignored"):
                            continue
                        if kept >= 1500:
                            truncated = True
                            break
                        kept += 1
                        sugg = _safe_json_loads(row[14], None)
                        props = {
                            "diff_id": int(row[0]),
                            "diff_key": diff_key,
                            "category": str(row[2] or ""),
                            "severity": str(row[3] or "medium"),
                            "priority_score": float(row[4] or 0.0),
                            "title": str(row[5] or ""),
                            "detail": str(row[6] or ""),
                            "road_name": str(row[7] or ""),
                            "legacy_link_id": int(row[8]) if row[8] is not None else None,
                            "osm_link_id": int(row[9]) if row[9] is not None else None,
                            "center_lon": float(row[10]),
                            "center_lat": float(row[11]),
                            "length_m": int(row[12] or 0),
                            "has_override": int(row[13] or 0),
                            "review_status": rev_status,
                            "has_suggested_updates": bool(isinstance(sugg, dict) and sugg),
                        }
                        coords = decode_linestring(row[15])
                        if len(coords) >= 2:
                            diff_features.append(
                                {
                                    "type": "Feature",
                                    "id": int(row[0]),
                                    "geometry": {"type": "LineString", "coordinates": coords},
                                    "properties": props,
                                }
                            )
                        diff_point_features.append(
                            {
                                "type": "Feature",
                                "id": int(row[0]),
                                "geometry": {"type": "Point", "coordinates": [float(row[10]), float(row[11])]},
                                "properties": props,
                            }
                        )

            return {
                "ok": True,
                "available": True,
                "mode": mode,
                "ghost": {"type": "FeatureCollection", "features": ghost_features},
                "diffs": {"type": "FeatureCollection", "features": diff_features},
                "diff_points": {"type": "FeatureCollection", "features": diff_point_features},
                "ghost_count": len(ghost_features),
                "diff_count": len(diff_point_features) if mode == "items" else len(diff_features),
                "truncated": truncated,
            }
        except (sqlite3.Error, OSError) as exc:
            return self._unavailable_viewport(reason=str(exc))
        finally:
            if con is not None:
                try:
                    con.close()
                except sqlite3.Error:
                    pass

    def list_items(
        self,
        category: str = "",
        severity: str = "",
        status: str = "pending",
        q: str = "",
        in_bbox: bool = False,
        bbox: tuple[float, float, float, float] | None = None,
        limit: int = 80,
        offset: int = 0,
    ) -> dict:
        reviews = self._load_reviews()
        limit = max(1, min(200, int(limit or 80)))
        offset = max(0, int(offset or 0))
        if not os.path.isfile(self.db_path):
            return {
                "ok": True,
                "available": False,
                "reason": "missing",
                "total": 0,
                "items": [],
                "limit": limit,
                "offset": offset,
                "review_counts": self._compute_review_counts(None, reviews),
            }

        cats = _parse_csv_list(category)
        sevs = [s.lower() for s in _parse_csv_list(severity) if s.lower() in ALLOWED_SEVERITIES]
        status_clean = str(status or "pending").strip().lower()
        if status_clean not in (*ALLOWED_REVIEW_STATUSES, "all"):
            status_clean = "pending"
        q_clean = str(q or "").strip()

        con = None
        try:
            con = self._open_ro_sqlite(self.db_path)
            where: list[str] = []
            params: list = []

            if in_bbox and bbox is not None:
                min_lon, min_lat, max_lon, max_lat = bbox
                from_sql = "diff_rtree r JOIN diff_items d ON d.diff_id = r.id"
                where.append("r.maxX >= ? AND r.minX <= ? AND r.maxY >= ? AND r.minY <= ?")
                params.extend([min_lon, max_lon, min_lat, max_lat])
            else:
                from_sql = "diff_items d"

            # Explicit "__none__" sentinel lets UI ask for zero categories cleanly
            if category == "__none__":
                review_counts = self._compute_review_counts(con, reviews)
                return {
                    "ok": True,
                    "available": True,
                    "total": 0,
                    "items": [],
                    "limit": limit,
                    "offset": offset,
                    "review_counts": review_counts,
                }
            if cats:
                ph = ",".join("?" for _ in cats)
                where.append(f"d.category IN ({ph})")
                params.extend(cats)
            if sevs:
                ph = ",".join("?" for _ in sevs)
                where.append(f"LOWER(d.severity) IN ({ph})")
                params.extend(sevs)
            if q_clean:
                like = f"%{q_clean}%"
                where.append(
                    "(d.title LIKE ? OR d.detail LIKE ? OR d.road_name LIKE ? OR d.diff_key LIKE ? "
                    "OR CAST(COALESCE(d.legacy_link_id, '') AS TEXT) = ? "
                    "OR CAST(COALESCE(d.osm_link_id, '') AS TEXT) = ?)"
                )
                params.extend([like, like, like, like, q_clean.lstrip("#"), q_clean.lstrip("#")])

            where_sql = (" WHERE " + " AND ".join(where)) if where else ""
            rows = con.execute(
                "SELECT d.diff_id, d.diff_key, d.category, d.severity, d.priority_score, "
                "d.title, d.detail, d.road_name, d.legacy_link_id, d.osm_link_id, "
                "d.center_lon, d.center_lat, d.length_m, d.has_override, d.suggested_updates_json "
                f"FROM {from_sql}{where_sql} "
                "ORDER BY d.priority_score DESC, d.diff_id ASC",
                params,
            ).fetchall()

            matched: list[dict] = []
            for row in rows:
                diff_key = str(row[1])
                rev_st, rev_note, rev_at = self._review_status(reviews, diff_key)
                if status_clean != "all" and rev_st != status_clean:
                    continue
                matched.append((row, rev_st, rev_note, rev_at))

            total = len(matched)
            page = matched[offset : offset + limit]
            items = []
            for row, rev_st, rev_note, rev_at in page:
                sugg = _safe_json_loads(row[14], None)
                items.append(
                    {
                        "diff_id": int(row[0]),
                        "diff_key": str(row[1]),
                        "category": str(row[2] or ""),
                        "severity": str(row[3] or "medium"),
                        "priority_score": float(row[4] or 0.0),
                        "title": str(row[5] or ""),
                        "detail": str(row[6] or ""),
                        "road_name": str(row[7] or ""),
                        "legacy_link_id": int(row[8]) if row[8] is not None else None,
                        "osm_link_id": int(row[9]) if row[9] is not None else None,
                        "center_lon": float(row[10]),
                        "center_lat": float(row[11]),
                        "length_m": int(row[12] or 0),
                        "has_override": int(row[13] or 0),
                        "has_suggested_updates": bool(isinstance(sugg, dict) and sugg),
                        "review_status": rev_st,
                        "review_note": rev_note,
                        "review_updated_at": rev_at,
                    }
                )

            review_counts = self._compute_review_counts(con, reviews)
            return {
                "ok": True,
                "available": True,
                "total": total,
                "items": items,
                "limit": limit,
                "offset": offset,
                "review_counts": review_counts,
            }
        except (sqlite3.Error, OSError) as exc:
            return {
                "ok": True,
                "available": False,
                "reason": str(exc),
                "total": 0,
                "items": [],
                "limit": limit,
                "offset": offset,
                "review_counts": self._compute_review_counts(None, reviews),
            }
        finally:
            if con is not None:
                try:
                    con.close()
                except sqlite3.Error:
                    pass

    def _fetch_live_osm_link(self, osm_link_id: int) -> dict | None:
        if not os.path.isfile(self.gpkg_path):
            return None
        gcon = None
        try:
            gcon = self._open_ro_sqlite(self.gpkg_path)
            r = gcon.execute(
                "SELECT link_id, from_node, to_node, name, route_ref, road_class, road_form, oneway, "
                "length_m, speed_fwd_kmh, speed_bwd_kmh, allow_car, allow_bigbike, allow_scooter, "
                "is_elevated, is_tunnel, is_ramp, signal_fwd, signal_bwd, source, updated_at "
                "FROM road_links WHERE link_id = ?",
                (int(osm_link_id),),
            ).fetchone()
            if not r:
                return None
            return {
                "link_id": int(r[0]),
                "from_node": int(r[1]),
                "to_node": int(r[2]),
                "name": str(r[3] or ""),
                "route_ref": str(r[4] or ""),
                "road_class": str(r[5] or ""),
                "road_form": str(r[6] or ""),
                "oneway": str(r[7] or "both"),
                "length_m": int(r[8] or 0),
                "speed_fwd_kmh": int(r[9] or 0),
                "speed_bwd_kmh": int(r[10] or 0),
                "allow_car": int(r[11] if r[11] is not None else 1),
                "allow_bigbike": int(r[12] if r[12] is not None else 1),
                "allow_scooter": int(r[13] if r[13] is not None else 1),
                "is_elevated": int(r[14] or 0),
                "is_tunnel": int(r[15] or 0),
                "is_ramp": int(r[16] or 0),
                "signal_fwd": int(r[17] or 0),
                "signal_bwd": int(r[18] or 0),
                "source": str(r[19] or ""),
                "updated_at": str(r[20] or ""),
            }
        except (sqlite3.Error, OSError):
            return None
        finally:
            if gcon is not None:
                try:
                    gcon.close()
                except sqlite3.Error:
                    pass

    def get_item_detail(self, diff_id: int) -> dict:
        if not os.path.isfile(self.db_path):
            return {"ok": True, "available": False, "reason": "missing", "item": None}
        reviews = self._load_reviews()
        con = None
        try:
            con = self._open_ro_sqlite(self.db_path)
            row = con.execute(
                "SELECT diff_id, diff_key, category, severity, priority_score, "
                "title, detail, road_name, legacy_link_id, osm_link_id, "
                "center_lon, center_lat, length_m, has_override, "
                "legacy_props_json, osm_props_json, suggested_updates_json, geom "
                "FROM diff_items WHERE diff_id = ?",
                (int(diff_id),),
            ).fetchone()
            if not row:
                return {"ok": False, "available": True, "error": f"找不到差異項目 #{diff_id}"}
        except (sqlite3.Error, OSError) as exc:
            return {"ok": True, "available": False, "reason": str(exc), "item": None}
        finally:
            if con is not None:
                try:
                    con.close()
                except sqlite3.Error:
                    pass

        diff_key = str(row[1])
        rev_st, rev_note, rev_at = self._review_status(reviews, diff_key)
        osm_link_id = int(row[9]) if row[9] is not None else None
        snapshot_osm = _safe_json_loads(row[15], None)
        live_osm = self._fetch_live_osm_link(osm_link_id) if osm_link_id is not None else None
        legacy_props = _safe_json_loads(row[14], {}) or {}
        suggested_updates = _safe_json_loads(row[16], {}) or {}
        coords = decode_linestring(row[17])

        item = {
            "diff_id": int(row[0]),
            "diff_key": diff_key,
            "category": str(row[2] or ""),
            "severity": str(row[3] or "medium"),
            "priority_score": float(row[4] or 0.0),
            "title": str(row[5] or ""),
            "detail": str(row[6] or ""),
            "road_name": str(row[7] or ""),
            "legacy_link_id": int(row[8]) if row[8] is not None else None,
            "osm_link_id": osm_link_id,
            "center_lon": float(row[10]),
            "center_lat": float(row[11]),
            "length_m": int(row[12] or 0),
            "has_override": int(row[13] or 0),
            "legacy_props": legacy_props if isinstance(legacy_props, dict) else {},
            "osm_props": snapshot_osm if isinstance(snapshot_osm, dict) else None,
            "live_osm_props": live_osm,
            "osm_props_source": "live_gpkg" if live_osm is not None else ("snapshot" if isinstance(snapshot_osm, dict) else "none"),
            "suggested_updates": suggested_updates if isinstance(suggested_updates, dict) else {},
            "coords": coords,
            "review_status": rev_st,
            "review_note": rev_note,
            "review_updated_at": rev_at,
        }
        return {"ok": True, "available": True, "item": item}

    def save_review(self, diff_key: str, status: str, note: str = "") -> dict:
        key = str(diff_key or "").strip()
        if not key:
            return {"ok": False, "error": "缺少 diff_key"}
        st = str(status or "").strip().lower()
        if st not in ALLOWED_REVIEW_STATUSES:
            return {"ok": False, "error": f"無效的審閱狀態：{st}"}
        clean_note = str(note or "").strip()[:500]
        now_iso = _utc_now_iso()

        with self._review_lock:
            reviews = self._load_reviews_unlocked()
            if st == "pending" and not clean_note:
                reviews.pop(key, None)
            else:
                reviews[key] = {"status": st, "note": clean_note, "updated_at": now_iso}
            self._save_reviews_unlocked(reviews)
            reviews_snapshot = dict(reviews)

        con = None
        try:
            if os.path.isfile(self.db_path):
                con = self._open_ro_sqlite(self.db_path)
            review_counts = self._compute_review_counts(con, reviews_snapshot)
        except (sqlite3.Error, OSError):
            review_counts = self._compute_review_counts(None, reviews_snapshot)
        finally:
            if con is not None:
                try:
                    con.close()
                except sqlite3.Error:
                    pass

        return {
            "ok": True,
            "diff_key": key,
            "review": {"status": st, "note": clean_note, "updated_at": now_iso},
            "review_counts": review_counts,
        }
