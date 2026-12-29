#!/usr/bin/env python3
"""
Shiori Visual Road Network Editor — HTTP API + Web UI Server.
Zero external dependencies (Python 3.11+ stdlib only).

Usage:
  # Local mode (default: 127.0.0.1, no login required)
  python Tools/MapEditor/server.py

  # Public network mode (binds 0.0.0.0, enforces PBKDF2 login + signed HttpOnly cookie + rate limit)
  python Tools/MapEditor/auth_manager.py init --username admin
  python Tools/MapEditor/server.py --public --port 8765

  # Password CLI shortcuts
  python Tools/MapEditor/server.py --init-auth
  python Tools/MapEditor/server.py --change-password
"""
from __future__ import annotations

import argparse
import getpass
import json
import mimetypes
import os
import re
import sys
import traceback
import urllib.parse
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

from auth_manager import DEFAULT_AUTH_FILE, EditorAuthManager
from build_runner import MapBuildRunner
from editor_backend import ShioriMapEditorEngine
from legacy_diff_store import LegacyDiffStore
from live_router import route_three_vehicles
from publish_runner import R2PublishRunner
from reports_store import DEFAULT_REPORTS_DIR, ReportsStore, resolve_default_env_r2

REPO_ROOT = os.path.abspath(os.path.join(SCRIPT_DIR, "..", ".."))
SCRATCH_ROOT = os.path.abspath(os.path.join(REPO_ROOT, ".."))

DEFAULT_DATA_DIR = os.path.join(SCRATCH_ROOT, "Shiori_OsmData")


def resolve_latest_gpkg(data_dir: str = DEFAULT_DATA_DIR) -> str:
    """Always pick the newest ShioriOsmMaster_v<N>.gpkg (or ShioriOsmMaster.gpkg if strictly newer)."""
    base_path = os.path.join(data_dir, "ShioriOsmMaster.gpkg")
    best_ver = -1
    best_ver_path: str | None = None
    try:
        for fname in os.listdir(data_dir):
            m = re.match(r"^ShioriOsmMaster_v(\d+)\.gpkg$", fname, re.IGNORECASE)
            if not m:
                continue
            ver = int(m.group(1))
            full = os.path.join(data_dir, fname)
            if os.path.isfile(full) and ver > best_ver:
                best_ver = ver
                best_ver_path = full
    except OSError:
        return base_path

    if best_ver_path:
        if os.path.isfile(base_path):
            try:
                if os.path.getmtime(base_path) > os.path.getmtime(best_ver_path) + 60.0:
                    return base_path
            except OSError:
                pass
        return best_ver_path
    return base_path


DEFAULT_GPKG = resolve_latest_gpkg()
DEFAULT_OVERRIDES = os.path.join(REPO_ROOT, "Tools", "OsmPipeline", "custom_overrides.json")
DEFAULT_BUILDER = os.path.join(SCRATCH_ROOT, "Shiori_BuildCache", "builder_osm_build", "shiori_map_builder.exe")
DEFAULT_RELEASES = os.path.join(SCRATCH_ROOT, "Shiori_OsmReleases")
STATIC_DIR = os.path.join(SCRIPT_DIR, "static")

LOCAL_HOSTS = {"127.0.0.1", "localhost", "::1"}
MAX_JSON_BODY_BYTES = 2 * 1024 * 1024
MAX_PUBLIC_REPORT_BYTES = 16 * 1024


class FastThreadingHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def make_handler(
    engine: ShioriMapEditorEngine,
    builder: MapBuildRunner,
    auth: EditorAuthManager | None = None,
    reports: ReportsStore | None = None,
    publisher: R2PublishRunner | None = None,
    diff_store: LegacyDiffStore | None = None,
):
    auth_mgr = auth or EditorAuthManager(auth_required=False)
    reports_store = reports or ReportsStore(reports_dir=DEFAULT_REPORTS_DIR)
    pub_runner = publisher or R2PublishRunner(releases_root=builder.default_out_dir)
    diffs = diff_store or LegacyDiffStore(gpkg_path=engine.gpkg_path)

    class EditorHTTPHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):
            pass

        def _client_ip(self) -> str:
            xff = (self.headers.get("X-Forwarded-For") or "").strip()
            if xff:
                return xff.split(",")[0].strip()
            return self.client_address[0] if self.client_address else "unknown"

        def _is_https(self) -> bool:
            proto = (self.headers.get("X-Forwarded-Proto") or "").strip().lower()
            return proto == "https"

        def _current_session(self) -> dict | None:
            token = auth_mgr.extract_cookie_token(self.headers.get("Cookie"))
            return auth_mgr.verify_session_token(token)

        def _is_authenticated(self) -> bool:
            if not auth_mgr.auth_required:
                return True
            return self._current_session() is not None

        def _send_json(self, obj: dict | list, status: int = 200, extra_headers: dict[str, str] | None = None):
            raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            if extra_headers:
                for k, v in extra_headers.items():
                    self.send_header(k, v)
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(raw)

        def _send_redirect(self, location: str):
            self.send_response(302)
            self.send_header("Location", location)
            self.send_header("Content-Length", "0")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            self.end_headers()

        def _read_json(self, max_bytes: int = MAX_JSON_BODY_BYTES) -> tuple[dict | None, str | None]:
            try:
                n = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                return None, "invalid_content_length"
            if n < 0 or n > max_bytes:
                return None, "payload_too_large"
            if n == 0:
                return {}, None
            raw = self.rfile.read(n).decode("utf-8", errors="replace")
            try:
                parsed = json.loads(raw)
                if not isinstance(parsed, dict):
                    return None, "invalid_json"
                return parsed, None
            except json.JSONDecodeError:
                return None, "invalid_json"

        def _serve_static(self, rel_path: str):
            if rel_path in ("", "/"):
                rel_path = "index.html"
            rel_path = rel_path.lstrip("/")
            full = os.path.abspath(os.path.join(STATIC_DIR, rel_path))
            if not full.startswith(os.path.abspath(STATIC_DIR)) or not os.path.isfile(full):
                self.send_error(404, "Not Found")
                return
            ctype, _ = mimetypes.guess_type(full)
            if full.endswith(".js"):
                ctype = "application/javascript; charset=utf-8"
            elif full.endswith(".css"):
                ctype = "text/css; charset=utf-8"
            elif full.endswith(".html"):
                ctype = "text/html; charset=utf-8"
            with open(full, "rb") as f:
                data = f.read()
            self.send_response(200)
            self.send_header("Content-Type", ctype or "application/octet-stream")
            self.send_header("Content-Length", str(len(data)))
            if full.endswith((".js", ".css", ".html")):
                self.send_header("Cache-Control", "no-cache, no-store, must-revalidate")
            else:
                self.send_header("Cache-Control", "no-cache")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            try:
                parsed = urllib.parse.urlparse(self.path)
                path = parsed.path
                qs = urllib.parse.parse_qs(parsed.query)

                # Auth status & login page (always accessible)
                if path == "/api/auth/me":
                    sess = self._current_session() if auth_mgr.auth_required else None
                    return self._send_json(
                        {
                            "auth_required": auth_mgr.auth_required,
                            "authenticated": (not auth_mgr.auth_required) or (sess is not None),
                            "username": (sess.get("u") if sess else ("local" if not auth_mgr.auth_required else None)),
                        }
                    )

                if path == "/login":
                    if not auth_mgr.auth_required or self._is_authenticated():
                        return self._send_redirect("/")
                    return self._serve_static("login.html")

                # Enforce authentication when public / require-auth mode is enabled
                if auth_mgr.auth_required and not self._is_authenticated():
                    if path.startswith("/api/"):
                        return self._send_json({"ok": False, "error": "unauthorized", "login_required": True}, 401)
                    if path in ("/", "/index.html"):
                        return self._send_redirect("/login")
                    if path in ("/styles.css",):
                        return self._serve_static(path)
                    return self._send_redirect("/login")

                if path == "/api/status":
                    st = engine.get_status()
                    st["build"] = builder.status()
                    st["publish"] = pub_runner.status()
                    st["auth_required"] = auth_mgr.auth_required
                    sess = self._current_session() if auth_mgr.auth_required else None
                    st["username"] = sess.get("u") if sess else "local"
                    rep = reports_store.list_reports(status="pending", sync=False)
                    st["pending_reports"] = rep.get("pending_count", 0)
                    st["r2_configured"] = rep.get("r2_configured", False)
                    return self._send_json(st)

                if path == "/api/viewport":
                    min_lon = float(qs["min_lon"][0])
                    min_lat = float(qs["min_lat"][0])
                    max_lon = float(qs["max_lon"][0])
                    max_lat = float(qs["max_lat"][0])
                    zoom = float(qs.get("zoom", ["16"])[0])
                    inc_nodes = qs.get("nodes", ["0"])[0] in ("1", "true", "yes")
                    inc_tr = qs.get("tr", ["1"])[0] in ("1", "true", "yes")
                    inc_cam = qs.get("cameras", ["1"])[0] in ("1", "true", "yes")
                    inc_sig = qs.get("signals", ["1"])[0] in ("1", "true", "yes")
                    inc_jg = qs.get("jg", ["1"])[0] in ("1", "true", "yes")
                    res = engine.query_viewport(
                        min_lon, min_lat, max_lon, max_lat, zoom, inc_nodes, inc_tr, inc_cam, inc_sig, inc_jg
                    )
                    return self._send_json(res)

                if path.startswith("/api/junction_group/"):
                    jid_s = path[len("/api/junction_group/") :].strip("/")
                    if not jid_s.isdigit():
                        return self._send_json({"error": "invalid junction_id"}, 400)
                    detail = engine.get_junction_group_detail(int(jid_s))
                    if not detail:
                        return self._send_json({"error": "not found"}, 404)
                    return self._send_json(detail)

                if path.startswith("/api/link/"):
                    lid_s = path[len("/api/link/") :].strip("/")
                    if not lid_s.isdigit():
                        return self._send_json({"error": "invalid link_id"}, 400)
                    detail = engine.get_link_detail(int(lid_s))
                    if not detail:
                        return self._send_json({"error": "not found"}, 404)
                    return self._send_json(detail)

                if path.startswith("/api/camera/"):
                    cid_s = path[len("/api/camera/") :].strip("/")
                    if not cid_s.isdigit():
                        return self._send_json({"error": "invalid camera_id"}, 400)
                    detail = engine.get_camera_detail(int(cid_s))
                    if not detail:
                        return self._send_json({"error": "not found"}, 404)
                    return self._send_json(detail)

                if path == "/api/search":
                    q = qs.get("q", [""])[0]
                    return self._send_json({"results": engine.search(q)})

                if path == "/api/overrides":
                    return self._send_json(engine.list_overrides())

                if path == "/api/build/status":
                    return self._send_json(builder.status())

                if path == "/api/reports":
                    status_q = qs.get("status", ["pending"])[0]
                    do_sync = qs.get("sync", ["0"])[0] in ("1", "true", "yes")
                    return self._send_json(reports_store.list_reports(status=status_q, sync=do_sync))

                if path == "/api/publish/releases":
                    check_remote = qs.get("check_remote", ["0"])[0] in ("1", "true", "yes")
                    return self._send_json(pub_runner.list_releases(check_remote=check_remote))

                if path == "/api/publish/status":
                    return self._send_json(pub_runner.status())

                if path == "/api/diff/summary":
                    return self._send_json(diffs.get_summary())

                if path == "/api/diff/viewport":
                    min_lon = float(qs["min_lon"][0])
                    min_lat = float(qs["min_lat"][0])
                    max_lon = float(qs["max_lon"][0])
                    max_lat = float(qs["max_lat"][0])
                    zoom = float(qs.get("zoom", ["16"])[0])
                    want_ghost = qs.get("ghost", ["1"])[0] in ("1", "true", "yes")
                    want_diffs = qs.get("diffs", ["1"])[0] in ("1", "true", "yes")
                    hide_rev = qs.get("hide_reviewed", ["0"])[0] in ("1", "true", "yes")
                    cats_arg = None
                    if "categories" in qs:
                        raw_cats = qs["categories"][0].strip()
                        if not raw_cats or raw_cats == "__none__":
                            cats_arg = []
                        else:
                            cats_arg = [c.strip() for c in raw_cats.split(",") if c.strip()]
                    return self._send_json(
                        diffs.query_viewport(
                            min_lon, min_lat, max_lon, max_lat, zoom,
                            ghost=want_ghost,
                            diffs=want_diffs,
                            categories=cats_arg,
                            hide_reviewed=hide_rev,
                        )
                    )

                if path == "/api/diff/list":
                    cat_q = qs.get("category", [""])[0]
                    sev_q = qs.get("severity", [""])[0]
                    status_q = qs.get("status", ["pending"])[0]
                    q_str = qs.get("q", [""])[0]
                    in_bbox = qs.get("in_bbox", ["0"])[0] in ("1", "true", "yes")
                    bbox_tuple = None
                    if in_bbox and all(k in qs for k in ("min_lon", "min_lat", "max_lon", "max_lat")):
                        bbox_tuple = (
                            float(qs["min_lon"][0]),
                            float(qs["min_lat"][0]),
                            float(qs["max_lon"][0]),
                            float(qs["max_lat"][0]),
                        )
                    lim = int(qs.get("limit", ["80"])[0])
                    off = int(qs.get("offset", ["0"])[0])
                    return self._send_json(
                        diffs.list_items(
                            category=cat_q,
                            severity=sev_q,
                            status=status_q,
                            q=q_str,
                            in_bbox=in_bbox,
                            bbox=bbox_tuple,
                            limit=lim,
                            offset=off,
                        )
                    )

                if path.startswith("/api/diff/item/"):
                    did_s = path[len("/api/diff/item/") :].strip("/")
                    if not did_s.isdigit():
                        return self._send_json({"ok": False, "error": "invalid diff_id"}, 400)
                    res = diffs.get_item_detail(int(did_s))
                    return self._send_json(res, 404 if res.get("ok") is False else 200)

                return self._serve_static(path)
            except Exception as e:
                traceback.print_exc()
                return self._send_json({"ok": False, "error": str(e)}, 500)

        def do_POST(self):
            try:
                parsed = urllib.parse.urlparse(self.path)
                path = parsed.path

                # Public report submission endpoint (Contract B: rate-limited, no admin cookie required)
                if path == "/api/public/reports":
                    allowed, retry_after = auth_mgr.public_report_limiter.record_hit(self._client_ip())
                    if not allowed:
                        return self._send_json(
                            {"ok": False, "error": "rate_limited", "retry_after_sec": retry_after},
                            429,
                            {"Retry-After": str(retry_after)},
                        )
                    body, berr = self._read_json(max_bytes=MAX_PUBLIC_REPORT_BYTES)
                    if berr or body is None:
                        code = 413 if berr == "payload_too_large" else 400
                        return self._send_json({"ok": False, "error": berr or "invalid_json"}, code)
                    res = reports_store.submit_public_report(body)
                    return self._send_json(res, 201 if res.get("ok") else 400)

                # Login / Logout endpoints (always accessible)
                if path == "/api/auth/login":
                    body, berr = self._read_json(max_bytes=4096)
                    if berr or body is None:
                        return self._send_json({"ok": False, "error": berr or "invalid_json"}, 400)
                    res = auth_mgr.authenticate(
                        str(body.get("username", "")),
                        str(body.get("password", "")),
                        self._client_ip(),
                    )
                    if not res.get("ok"):
                        hdrs = {}
                        if res.get("retry_after_sec"):
                            hdrs["Retry-After"] = str(res["retry_after_sec"])
                        return self._send_json(res, int(res.get("status", 401)), hdrs)
                    cookie_hdr = auth_mgr.make_set_cookie_header(res["token"], is_https=self._is_https())
                    return self._send_json(
                        {"ok": True, "username": res["username"]},
                        200,
                        {"Set-Cookie": cookie_hdr},
                    )

                if path == "/api/auth/logout":
                    clear_hdr = auth_mgr.make_clear_cookie_header(is_https=self._is_https())
                    return self._send_json({"ok": True}, 200, {"Set-Cookie": clear_hdr})

                # Enforce authentication on all remaining POST routes
                if auth_mgr.auth_required and not self._is_authenticated():
                    return self._send_json({"ok": False, "error": "unauthorized", "login_required": True}, 401)

                body, berr = self._read_json()
                if berr or body is None:
                    code = 413 if berr == "payload_too_large" else 400
                    return self._send_json({"ok": False, "error": berr or "invalid_json"}, code)

                if path == "/api/auth/password":
                    cur_pw = str(body.get("current_password", ""))
                    new_pw = str(body.get("new_password", ""))
                    sess = self._current_session()
                    uname = sess.get("u") if sess else None
                    if auth_mgr.is_initialized():
                        chk = auth_mgr.authenticate(uname or (auth_mgr.reload() or {}).get("username", "admin"), cur_pw, self._client_ip())
                        if not chk.get("ok"):
                            return self._send_json({"ok": False, "error": "目前密碼錯誤"}, 401)
                        res = auth_mgr.change_password(new_pw, rotate_session_secret=True)
                        # Issue a fresh cookie so current admin stays signed in
                        re_auth = auth_mgr.authenticate(res["username"], new_pw, self._client_ip())
                        hdrs = {}
                        if re_auth.get("ok"):
                            hdrs["Set-Cookie"] = auth_mgr.make_set_cookie_header(re_auth["token"], is_https=self._is_https())
                        return self._send_json(res, 200, hdrs)
                    return self._send_json({"ok": False, "error": "本機模式尚未初始化密碼檔"}, 400)

                if path == "/api/link/update":
                    res = engine.update_link(int(body["link_id"]), body.get("updates", {}), str(body.get("note", "")))
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/link/flip_oneway":
                    res = engine.flip_oneway(int(body["link_id"]), str(body.get("mode", "cycle")), str(body.get("note", "")))
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/link/geometry":
                    res = engine.update_link_geometry(
                        int(body["link_id"]),
                        body.get("coords", []),
                        body.get("snap_start_node"),
                        body.get("snap_end_node"),
                        str(body.get("note", "")),
                        str(body.get("endpoint_move_mode", "move_node")),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/link/split":
                    res = engine.split_link(
                        int(body["link_id"]),
                        float(body["lon"]),
                        float(body["lat"]),
                        str(body.get("note", "")),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/link/add":
                    res = engine.add_link(
                        body.get("coords", []),
                        body.get("props", {}),
                        float(body.get("snap_radius_m", 12.0)),
                        bool(body.get("auto_split_on_snap", True)),
                        str(body.get("note", "")),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/link/delete":
                    res = engine.delete_link(
                        int(body["link_id"]),
                        bool(body.get("hard_delete", False)),
                        str(body.get("note", "")),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/link/lanes":
                    res = engine.set_link_lanes(
                        int(body["link_id"]),
                        body.get("lanes", []),
                        str(body.get("note", "")),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/camera/add":
                    res = engine.add_camera(body, str(body.get("note", "")))
                    return self._send_json(res, 201 if res.get("ok") else 400)

                if path == "/api/camera/update":
                    res = engine.update_camera(int(body["camera_id"]), body.get("updates", {}), str(body.get("note", "")))
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/camera/delete":
                    res = engine.delete_camera(int(body["camera_id"]), str(body.get("note", "")))
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/two_stage/set":
                    res = engine.set_two_stage_turn(
                        int(body["link_id"]),
                        str(body["direction"]),
                        bool(body["enabled"]),
                        str(body.get("note", "")),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/tr/resolve_path":
                    res = engine.resolve_tr_path(
                        int(body["from_link_id"]),
                        int(body["to_link_id"]),
                        max_bridge_m=body.get("max_bridge_m"),
                        max_links=body.get("max_links"),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/turn_restriction/add":
                    raw_signed = body.get("signed_path")
                    raw_lids = body.get("link_ids", [])
                    res = engine.add_turn_restriction(
                        [int(x) for x in raw_lids] if isinstance(raw_lids, list) else [],
                        str(body.get("rule_type", "no_turn")),
                        int(body.get("applies_car", 1)),
                        int(body.get("applies_bigbike", 1)),
                        int(body.get("applies_scooter", 1)),
                        str(body.get("days", "all")),
                        body.get("time_windows", []),
                        str(body.get("note", "")),
                        signed_path=[str(x) for x in raw_signed] if isinstance(raw_signed, list) else None,
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/junction_group/create":
                    raw_nids = body.get("node_ids", [])
                    if not isinstance(raw_nids, list):
                        return self._send_json({"ok": False, "error": "node_ids 必須為陣列"}, 400)
                    res = engine.create_junction_group(
                        [int(x) for x in raw_nids],
                        name=str(body.get("name", "") or ""),
                        center_lon=body.get("center_lon"),
                        center_lat=body.get("center_lat"),
                        has_signal=body.get("has_signal"),
                        note=str(body.get("note", "") or ""),
                        replace_existing=bool(body.get("replace_existing", False)),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/junction_group/update":
                    res = engine.update_junction_group(
                        int(body["junction_id"]),
                        name=body.get("name"),
                        center_lon=body.get("center_lon"),
                        center_lat=body.get("center_lat"),
                        has_signal=body.get("has_signal"),
                        note=str(body.get("note", "") or ""),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/junction_group/ungroup":
                    res = engine.ungroup_junction_group(
                        int(body["junction_id"]),
                        note=str(body.get("note", "") or ""),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/turn_restriction/delete":
                    res = engine.delete_turn_restriction(int(body["restriction_id"]), str(body.get("note", "")))
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/nodes/merge":
                    raw_nids = body.get("node_ids", [])
                    if not isinstance(raw_nids, list):
                        return self._send_json({"ok": False, "error": "node_ids 必須為陣列"}, 400)
                    res = engine.merge_nodes(
                        [int(x) for x in raw_nids],
                        str(body.get("target_mode", "first")),
                        str(body.get("note", "")),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/undo":
                    res = engine.undo_last()
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/overrides/mutate":
                    res = engine.mutate_override_entry(str(body["section"]), str(body["id"]), str(body["action"]))
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/route":
                    if not engine.index_ready:
                        return self._send_json({"error": "空間索引建立中，請稍候再測試尋路"}, 503)
                    res = route_three_vehicles(
                        engine.gpkg_path,
                        engine.index_path,
                        float(body["start_lon"]),
                        float(body["start_lat"]),
                        float(body["end_lon"]),
                        float(body["end_lat"]),
                        str(body.get("day", "mon")),
                        str(body.get("time", "12:00")),
                    )
                    return self._send_json(res)

                if path == "/api/build/start":
                    res = builder.start(
                        body.get("out_dir"),
                        body.get("version"),
                        str(body.get("only", "snet,pmtiles")),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/build/stop":
                    res = builder.stop()
                    return self._send_json(res, 200 if res.get("ok") else 400)

                # Admin Reports Inbox routes (Contract B)
                if path == "/api/reports/sync":
                    res = reports_store.sync_with_r2()
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path.startswith("/api/reports/") and path.endswith("/resolve"):
                    rid = urllib.parse.unquote(path[len("/api/reports/") : -len("/resolve")]).strip("/")
                    res = reports_store.resolve_report(
                        rid,
                        resolution_note=str(body.get("resolution_note", "")),
                        action=str(body.get("action", "resolved")),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                # R2 Publish routes (Dry-run preview + confirmed publish)
                if path == "/api/publish/dry_run":
                    res = pub_runner.dry_run(body)
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/publish/start":
                    res = pub_runner.start_publish(body)
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/publish/stop":
                    res = pub_runner.stop()
                    return self._send_json(res, 200 if res.get("ok") else 400)

                if path == "/api/diff/review":
                    res = diffs.save_review(
                        str(body.get("diff_key", "")),
                        str(body.get("status", "pending")),
                        str(body.get("note", "")),
                    )
                    return self._send_json(res, 200 if res.get("ok") else 400)

                return self._send_json({"error": f"Unknown API endpoint: {path}"}, 404)
            except Exception as e:
                traceback.print_exc()
                return self._send_json({"ok": False, "error": str(e)}, 500)

    return EditorHTTPHandler


def main():
    parser = argparse.ArgumentParser(description="Shiori Visual Road Network Editor")
    parser.add_argument("--host", default="127.0.0.1", help="監聽位址（預設 127.0.0.1；使用 --public 會設為 0.0.0.0）")
    parser.add_argument("--public", action="store_true", help="公網模式：監聽 0.0.0.0 並強制開啟密碼登入驗證與限流")
    parser.add_argument("--require-auth", action="store_true", help="即使在本機監聽亦強制要求密碼登入")
    parser.add_argument("--secure-cookie", action="store_true", help="強制為 Session Cookie 加上 Secure 旗標")
    parser.add_argument("--auth-file", default=DEFAULT_AUTH_FILE, help="管理員認證檔路徑（存於 repo 外）")
    parser.add_argument("--init-auth", action="store_true", help="互動式初始化公網登入帳號密碼後結束")
    parser.add_argument("--change-password", action="store_true", help="互動式變更登入密碼後結束")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--gpkg", default=DEFAULT_GPKG)
    parser.add_argument("--overrides", default=DEFAULT_OVERRIDES)
    parser.add_argument("--builder", default=DEFAULT_BUILDER)
    parser.add_argument("--releases", default=DEFAULT_RELEASES)
    parser.add_argument("--reports-dir", default=DEFAULT_REPORTS_DIR)
    parser.add_argument("--env-file", default=resolve_default_env_r2(), help="Cloudflare R2 .env.r2 憑證路徑")
    parser.add_argument("--no-browser", action="store_true")
    args = parser.parse_args()

    if args.init_auth or args.change_password:
        mgr = EditorAuthManager(auth_file=args.auth_file)
        if args.init_auth:
            uname = input("請輸入管理員帳號（預設 admin）：").strip() or "admin"
            p1 = getpass.getpass("請輸入密碼（至少 8 碼）：")
            p2 = getpass.getpass("請再次確認密碼：")
            if p1 != p2:
                print("[Error] 兩次密碼不一致", file=sys.stderr)
                sys.exit(1)
            res = mgr.init_credentials(uname, p1, overwrite=False)
            print(f"[Auth] 已初始化憑證：{res['auth_file']}（帳號：{res['username']}）")
        else:
            p1 = getpass.getpass("請輸入新密碼（至少 8 碼）：")
            p2 = getpass.getpass("請再次確認新密碼：")
            if p1 != p2:
                print("[Error] 兩次密碼不一致", file=sys.stderr)
                sys.exit(1)
            res = mgr.change_password(p1, rotate_session_secret=True)
            print(f"[Auth] 已更新密碼並作廢舊 Session：{res['auth_file']}")
        return

    host = "0.0.0.0" if args.public else args.host
    auth_required = bool(args.public or args.require_auth or (host not in LOCAL_HOSTS))
    auth = EditorAuthManager(
        auth_file=args.auth_file,
        auth_required=auth_required,
        secure_cookie=args.secure_cookie,
    )
    if auth_required and not auth.is_initialized():
        print(f"[Security Error] 公網／驗證模式已啟用，但找不到登入憑證檔：{auth.auth_file}", file=sys.stderr)
        print("請先執行以下指令建立管理員密碼（PBKDF2-HMAC-SHA256，不會進入 Git Repo）：", file=sys.stderr)
        print(f"  python Tools/MapEditor/auth_manager.py init --username admin", file=sys.stderr)
        sys.exit(2)

    if not os.path.exists(args.gpkg):
        print(f"[Error] 找不到主圖資檔案：{args.gpkg}", file=sys.stderr)
        sys.exit(1)

    engine = ShioriMapEditorEngine(args.gpkg, args.overrides)
    engine.ensure_index_async()
    builder = MapBuildRunner(args.builder, args.gpkg, args.releases)
    reports = ReportsStore(reports_dir=args.reports_dir, env_file=args.env_file, r2_prefix="osm")
    publisher = R2PublishRunner(releases_root=args.releases, env_file=args.env_file, default_prefix="osm")
    diff_store = LegacyDiffStore(gpkg_path=args.gpkg)

    srv = FastThreadingHTTPServer(
        (host, args.port),
        make_handler(engine, builder, auth=auth, reports=reports, publisher=publisher, diff_store=diff_store),
    )
    display_host = "127.0.0.1" if host == "0.0.0.0" else host
    url = f"http://{display_host}:{args.port}/"
    print("=======================================================", flush=True)
    print(f"  Shiori 視覺化路網編輯器已啟動：http://{host}:{args.port}/", flush=True)
    print(f"  安全驗證：{'已啟用 (PBKDF2 + HttpOnly Cookie + 防暴力限流)' if auth_required else '本機免登入模式 (僅監聽 loopback)'}", flush=True)
    print(f"  主圖資：{args.gpkg}", flush=True)
    print(f"  永久覆寫：{args.overrides}", flush=True)
    print(f"  回報收件匣：{args.reports_dir}（R2 同步：{'已連線設定' if reports.is_r2_configured() else '僅本機'}）", flush=True)
    print("  按 Ctrl+C 停止伺服器", flush=True)
    print("=======================================================", flush=True)
    if not args.no_browser and not args.public:
        webbrowser.open(url)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\n[Editor] 已安全關閉伺服器。", flush=True)
        srv.server_close()


if __name__ == "__main__":
    main()
