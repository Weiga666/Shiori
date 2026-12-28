"""
Tester feedback / enforcement camera report store with two-way Cloudflare R2 sync.

Conforms to Cross-Conversation Contract B:
  - Unified JSON schema for camera_exists | camera_gone | camera_missing |
    camera_wrong_limit | parking_error | tag_error | lane_error |
    turn_restriction_error | road_error | other
  - Local mirror stored OUTSIDE Git repo (Shiori_OsmData/editor_reports/)
  - Two-way sync with private R2 bucket under `<prefix>/reports/pending/` & `<prefix>/reports/resolved/`
    using .env.r2 credentials (zero external dependencies).
"""
from __future__ import annotations

import datetime
import json
import os
import re
import sys
import threading
import uuid

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.abspath(os.path.join(SCRIPT_DIR, "..", ".."))
SCRATCH_ROOT = os.path.abspath(os.path.join(REPO_ROOT, ".."))
MAP_TOOLS_DIR = os.path.join(REPO_ROOT, "Tools", "ShioriMapTools")
if MAP_TOOLS_DIR not in sys.path:
    sys.path.insert(0, MAP_TOOLS_DIR)

from publish_map_update import R2S3Client, load_dotenv_file

DEFAULT_REPORTS_DIR = os.path.join(SCRATCH_ROOT, "Shiori_OsmData", "editor_reports")
DEFAULT_ENV_R2_CANDIDATES = (
    os.path.join(SCRATCH_ROOT, "Shiori", "Tools", "CloudflareMapHost", ".env.r2"),
    os.path.join(REPO_ROOT, "Tools", "CloudflareMapHost", ".env.r2"),
)

ALLOWED_CATEGORIES = {
    "camera_exists",
    "camera_gone",
    "camera_missing",
    "camera_wrong_limit",
    "parking_error",
    "tag_error",
    "lane_error",
    "turn_restriction_error",
    "road_error",
    "other",
}
ALLOWED_CAMERA_TYPES = {
    "fixed",
    "fixed_speed",
    "mobile",
    "mobile_speed",
    "tech",
    "ai_enforcement",
    "red_light",
    "red_light_speed",
    "section_start",
    "section_end",
    "unknown",
    "",
}
ALLOWED_VEHICLE_MODES = {"car", "heavy_moto", "bigbike", "scooter", ""}
REPORT_ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,64}$")


def resolve_default_env_r2() -> str:
    for cand in DEFAULT_ENV_R2_CANDIDATES:
        if os.path.isfile(cand):
            return os.path.abspath(cand)
    return os.path.abspath(DEFAULT_ENV_R2_CANDIDATES[0])


def _utc_now_iso() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _utc_date_stamp() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%d")


def _opt_int(val):
    if val is None or val == "":
        return None
    try:
        return int(float(val))
    except (ValueError, TypeError):
        return None


def _opt_float(val):
    if val is None or val == "":
        return None
    try:
        v = float(val)
        return v if v == v else None
    except (ValueError, TypeError):
        return None


class ReportsStore:
    def __init__(
        self,
        reports_dir: str = DEFAULT_REPORTS_DIR,
        env_file: str | None = None,
        r2_prefix: str = "osm",
    ):
        self.reports_dir = os.path.abspath(reports_dir)
        self.pending_dir = os.path.join(self.reports_dir, "pending")
        self.resolved_dir = os.path.join(self.reports_dir, "resolved")
        self.env_file = resolve_default_env_r2() if env_file is None else env_file
        self.r2_prefix = (r2_prefix or "osm").strip("/")
        self._lock = threading.RLock()
        os.makedirs(self.pending_dir, exist_ok=True)
        os.makedirs(self.resolved_dir, exist_ok=True)

    def _r2_key(self, rel: str) -> str:
        rel_clean = rel.lstrip("/")
        return f"{self.r2_prefix}/{rel_clean}" if self.r2_prefix else rel_clean

    def _build_r2_client(self) -> R2S3Client | None:
        if not self.env_file or not os.path.isfile(self.env_file):
            return None
        env = load_dotenv_file(self.env_file)
        account_id = (env.get("R2_ACCOUNT_ID") or "").strip()
        bucket = (env.get("R2_BUCKET") or "shiori-maps").strip()
        access_key = (env.get("R2_ACCESS_KEY_ID") or "").strip()
        secret_key = (env.get("R2_SECRET_ACCESS_KEY") or "").strip()
        if not (account_id and access_key and secret_key):
            return None
        return R2S3Client(account_id, bucket, access_key, secret_key)

    def is_r2_configured(self) -> bool:
        return self._build_r2_client() is not None

    def validate_and_normalize(self, body: dict) -> tuple[dict | None, str | None]:
        if not isinstance(body, dict):
            return None, "回報內容必須為 JSON 物件"

        rid = str(body.get("report_id") or "").strip()
        if not rid:
            rid = str(uuid.uuid4())
        elif not REPORT_ID_RE.match(rid):
            return None, "report_id 格式無效"

        category = str(body.get("category") or "").strip()
        if category not in ALLOWED_CATEGORIES:
            return None, f"不支援的回報分類：{category}"

        lat = _opt_float(body.get("lat"))
        lon = _opt_float(body.get("lon"))
        if lat is None or lon is None or not (-90.0 <= lat <= 90.0 and -180.0 <= lon <= 180.0):
            return None, "座標 lat/lon 無效"

        camera_type = str(body.get("camera_type") or "").strip()
        if camera_type not in ALLOWED_CAMERA_TYPES:
            return None, f"不支援的測速類型：{camera_type}"

        vehicle_mode = str(body.get("vehicle_mode") or "").strip()
        if vehicle_mode not in ALLOWED_VEHICLE_MODES:
            return None, f"不支援的車種模式：{vehicle_mode}"

        now_iso = _utc_now_iso()
        created_at = str(body.get("created_at") or "").strip()[:40] or now_iso

        rec = {
            "report_id": rid,
            "created_at": created_at,
            "received_at": now_iso,
            "status": "pending",
            "category": category,
            "camera_id": _opt_int(body.get("camera_id")),
            "camera_type": camera_type or "unknown",
            "reported_speed_limit_kmh": _opt_int(body.get("reported_speed_limit_kmh")),
            "lat": round(lat, 7),
            "lon": round(lon, 7),
            "heading_deg": _opt_float(body.get("heading_deg")),
            "link_id": _opt_int(body.get("link_id")),
            "road_name": str(body.get("road_name") or "").strip()[:128],
            "vehicle_mode": vehicle_mode or "car",
            "app_version": str(body.get("app_version") or "").strip()[:32],
            "app_build": _opt_int(body.get("app_build")),
            "map_version": str(body.get("map_version") or "").strip()[:64],
            "reporter_key_id": str(body.get("reporter_key_id") or "").strip()[:64],
            "note": str(body.get("note") or "").strip()[:500],
            "source": str(body.get("source") or "editor_public_api")[:32],
        }
        return rec, None

    def _write_json(self, path: str, data: dict) -> None:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
        os.replace(tmp, path)

    def _find_local_file(self, report_id: str) -> tuple[str | None, str | None]:
        """Returns (status, full_path) if found locally."""
        suffix = f"-{report_id}.json"
        exact = f"{report_id}.json"
        for st, folder in (("pending", self.pending_dir), ("resolved", self.resolved_dir)):
            if not os.path.isdir(folder):
                continue
            for fn in os.listdir(folder):
                if fn == exact or fn.endswith(suffix):
                    return st, os.path.join(folder, fn)
        return None, None

    def submit_public_report(self, body: dict) -> dict:
        rec, err = self.validate_and_normalize(body)
        if err or rec is None:
            return {"ok": False, "error": err or "invalid_report"}

        rid = rec["report_id"]
        filename = f"{_utc_date_stamp()}-{rid}.json"
        local_path = os.path.join(self.pending_dir, filename)

        with self._lock:
            existing_st, existing_fp = self._find_local_file(rid)
            if existing_fp:
                local_path = existing_fp
                filename = os.path.basename(existing_fp)
                if existing_st == "resolved":
                    return {"ok": True, "report_id": rid, "duplicate": True, "status": "resolved", "r2_synced": False}

            self._write_json(local_path, rec)

        r2_synced = False
        r2_error = None
        r2 = self._build_r2_client()
        if r2 is not None:
            try:
                r2_key = self._r2_key(f"reports/pending/{filename}")
                raw = json.dumps(rec, ensure_ascii=False, indent=2).encode("utf-8")
                r2.put_bytes(r2_key, raw, content_type="application/json; charset=utf-8")
                r2_synced = True
            except Exception as e:
                r2_error = str(e)

        out = {"ok": True, "report_id": rid, "filename": filename, "r2_synced": r2_synced}
        if r2_error:
            out["r2_sync_warning"] = r2_error
        return out

    def sync_with_r2(self) -> dict:
        r2 = self._build_r2_client()
        if r2 is None:
            return {"ok": False, "r2_configured": False, "error": "找不到 .env.r2 憑證，僅使用本機收件匣"}

        pulled = 0
        pushed = 0
        resolved_synced = 0
        pending_pfx = self._r2_key("reports/pending/")
        resolved_pfx = self._r2_key("reports/resolved/")

        with self._lock:
            remote_pending = {
                os.path.basename(k): k
                for k, _ in r2.list_objects(prefix=pending_pfx)
                if k.endswith(".json")
            }
            remote_resolved = {
                os.path.basename(k): k
                for k, _ in r2.list_objects(prefix=resolved_pfx)
                if k.endswith(".json")
            }

            local_pending = {fn for fn in os.listdir(self.pending_dir) if fn.endswith(".json")}
            local_resolved = {fn for fn in os.listdir(self.resolved_dir) if fn.endswith(".json")}

            # 1. Pull remote resolved first (resolved wins over pending)
            for fn, rkey in remote_resolved.items():
                if fn not in local_resolved:
                    raw = r2.get_object(rkey)
                    if raw:
                        try:
                            data = json.loads(raw.decode("utf-8"))
                            data["status"] = "resolved"
                            self._write_json(os.path.join(self.resolved_dir, fn), data)
                            pulled += 1
                        except Exception:
                            pass
                if fn in local_pending:
                    try:
                        os.remove(os.path.join(self.pending_dir, fn))
                    except OSError:
                        pass
                    local_pending.discard(fn)
                local_resolved.add(fn)

            # 2. Pull remote pending that aren't locally resolved or pending
            for fn, rkey in remote_pending.items():
                if fn in local_resolved:
                    # Local was resolved -> promote remote pending to remote resolved
                    try:
                        with open(os.path.join(self.resolved_dir, fn), "rb") as f:
                            r2.put_bytes(self._r2_key(f"reports/resolved/{fn}"), f.read(), "application/json; charset=utf-8")
                        r2.delete_object(rkey)
                        resolved_synced += 1
                    except Exception:
                        pass
                    continue
                if fn not in local_pending:
                    raw = r2.get_object(rkey)
                    if raw:
                        try:
                            data = json.loads(raw.decode("utf-8"))
                            data["status"] = "pending"
                            self._write_json(os.path.join(self.pending_dir, fn), data)
                            local_pending.add(fn)
                            pulled += 1
                        except Exception:
                            pass

            # 3. Push local-only pending to R2
            for fn in local_pending:
                if fn not in remote_pending and fn not in remote_resolved:
                    try:
                        with open(os.path.join(self.pending_dir, fn), "rb") as f:
                            r2.put_bytes(self._r2_key(f"reports/pending/{fn}"), f.read(), "application/json; charset=utf-8")
                        pushed += 1
                    except Exception:
                        pass

            # 4. Push local-only resolved to R2
            for fn in local_resolved:
                if fn not in remote_resolved:
                    try:
                        with open(os.path.join(self.resolved_dir, fn), "rb") as f:
                            r2.put_bytes(self._r2_key(f"reports/resolved/{fn}"), f.read(), "application/json; charset=utf-8")
                        pushed += 1
                    except Exception:
                        pass

        return {
            "ok": True,
            "r2_configured": True,
            "pulled": pulled,
            "pushed": pushed,
            "resolved_synced": resolved_synced,
        }

    def list_reports(self, status: str = "pending", sync: bool = False) -> dict:
        sync_info = None
        if sync:
            try:
                sync_info = self.sync_with_r2()
            except Exception as e:
                sync_info = {"ok": False, "error": str(e)}

        status_clean = (status or "pending").strip().lower()
        if status_clean not in ("pending", "resolved", "all"):
            status_clean = "pending"

        def _load_dir(folder: str, st: str) -> list[dict]:
            items = []
            if not os.path.isdir(folder):
                return items
            for fn in os.listdir(folder):
                if not fn.endswith(".json"):
                    continue
                fp = os.path.join(folder, fn)
                try:
                    with open(fp, "r", encoding="utf-8") as f:
                        d = json.load(f)
                    d["status"] = st
                    d["_filename"] = fn
                    items.append(d)
                except Exception:
                    pass
            return items

        with self._lock:
            pending_items = _load_dir(self.pending_dir, "pending")
            resolved_items = _load_dir(self.resolved_dir, "resolved")

        if status_clean == "pending":
            out_items = pending_items
        elif status_clean == "resolved":
            out_items = resolved_items
        else:
            out_items = pending_items + resolved_items

        out_items.sort(key=lambda r: str(r.get("created_at") or r.get("received_at") or ""), reverse=True)
        return {
            "ok": True,
            "status_filter": status_clean,
            "count": len(out_items),
            "pending_count": len(pending_items),
            "resolved_count": len(resolved_items),
            "r2_configured": self.is_r2_configured(),
            "sync": sync_info,
            "reports": out_items,
        }

    def resolve_report(self, report_id: str, resolution_note: str = "", action: str = "resolved") -> dict:
        rid = (report_id or "").strip()
        act = (action or "resolved").strip().lower()
        if act not in ("resolved", "pending", "reopen", "delete"):
            return {"ok": False, "error": f"不支援的操作：{act}"}

        with self._lock:
            cur_status, cur_path = self._find_local_file(rid)
            if not cur_path or not cur_status:
                return {"ok": False, "error": f"找不到回報 #{rid}"}

            fn = os.path.basename(cur_path)
            if act == "delete":
                os.remove(cur_path)
                r2 = self._build_r2_client()
                if r2 is not None:
                    try:
                        r2.delete_object(self._r2_key(f"reports/{cur_status}/{fn}"))
                    except Exception:
                        pass
                return {"ok": True, "report_id": rid, "deleted": True}

            with open(cur_path, "r", encoding="utf-8") as f:
                data = json.load(f)

            next_status = "pending" if act in ("pending", "reopen") else "resolved"
            dest_dir = self.pending_dir if next_status == "pending" else self.resolved_dir
            dest_path = os.path.join(dest_dir, fn)

            data["status"] = next_status
            if next_status == "resolved":
                data["resolved_at"] = _utc_now_iso()
                if resolution_note:
                    data["resolution_note"] = resolution_note.strip()[:500]
            else:
                data["reopened_at"] = _utc_now_iso()

            self._write_json(dest_path, data)
            if os.path.abspath(dest_path) != os.path.abspath(cur_path) and os.path.exists(cur_path):
                os.remove(cur_path)

        r2_synced = False
        r2 = self._build_r2_client()
        if r2 is not None:
            try:
                raw = json.dumps(data, ensure_ascii=False, indent=2).encode("utf-8")
                r2.put_bytes(self._r2_key(f"reports/{next_status}/{fn}"), raw, "application/json; charset=utf-8")
                if next_status != cur_status:
                    r2.delete_object(self._r2_key(f"reports/{cur_status}/{fn}"))
                r2_synced = True
            except Exception:
                pass

        return {
            "ok": True,
            "report_id": rid,
            "status": next_status,
            "r2_synced": r2_synced,
            "report": data,
        }
