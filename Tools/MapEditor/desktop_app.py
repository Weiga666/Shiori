#!/usr/bin/env python3
"""
Shiori 視覺化路網編輯器 — Windows 原生獨立桌面 App (Edge WebView2 + pywebview)
免開瀏覽器，獨立原生深色標題列視窗，內建檔案總管選擇器、QGIS 匯出對話框與自動清理生命週期。
"""
from __future__ import annotations

import argparse
import ctypes
import os
import subprocess
import sys
import threading
import time
from http.server import ThreadingHTTPServer

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

import webview

from build_runner import MapBuildRunner
from editor_backend import ShioriMapEditorEngine
from export_qgis_gpkg import export_qgis
from publish_runner import R2PublishRunner
from reports_store import DEFAULT_REPORTS_DIR, ReportsStore, resolve_default_env_r2
from server import (
    DEFAULT_BUILDER,
    DEFAULT_GPKG,
    DEFAULT_OVERRIDES,
    DEFAULT_RELEASES,
    FastThreadingHTTPServer,
    make_handler,
)

APP_TITLE = "Shiori 視覺化路網編輯器"
APP_USER_MODEL_ID = "Shiori.OSM.MapEditor.Desktop"
ICON_PATH = os.path.join(SCRIPT_DIR, "assets", "shiori_editor.ico")


def _apply_windows_app_id() -> None:
    if os.name != "nt":
        return
    try:
        ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID(APP_USER_MODEL_ID)
    except Exception:
        pass


def _style_windows_window(title: str, ico_path: str) -> None:
    """Apply Windows 11 native dark titlebar (DWMWA_USE_IMMERSIVE_DARK_MODE) & custom .ico."""
    if os.name != "nt":
        return
    try:
        user32 = ctypes.windll.user32
        dwmapi = ctypes.windll.dwmapi
        hwnd = 0
        for _ in range(30):
            hwnd = user32.FindWindowW(None, title)
            if hwnd:
                break
            time.sleep(0.08)
        if not hwnd:
            return

        # Dark title bar (attribute 20 on Win10 20H1+/Win11, fallback 19)
        dark = ctypes.c_int(1)
        dwmapi.DwmSetWindowAttribute(hwnd, 20, ctypes.byref(dark), ctypes.sizeof(dark))
        dwmapi.DwmSetWindowAttribute(hwnd, 19, ctypes.byref(dark), ctypes.sizeof(dark))

        # Apply native window + taskbar icon from .ico
        if os.path.exists(ico_path):
            IMAGE_ICON = 1
            LR_LOADFROMFILE = 0x0010
            WM_SETICON = 0x0080
            hicon_big = user32.LoadImageW(None, ico_path, IMAGE_ICON, 48, 48, LR_LOADFROMFILE)
            hicon_small = user32.LoadImageW(None, ico_path, IMAGE_ICON, 16, 16, LR_LOADFROMFILE)
            if hicon_big:
                user32.SendMessageW(hwnd, WM_SETICON, 1, hicon_big)
            if hicon_small:
                user32.SendMessageW(hwnd, WM_SETICON, 0, hicon_small)
    except Exception:
        pass


class DesktopBridge:
    """Native Windows desktop API exposed to the WebView2 UI via window.pywebview.api.*"""

    def __init__(self, engine_holder: dict, builder_holder: dict):
        self._engine_holder = engine_holder
        self._builder_holder = builder_holder
        self._window: webview.Window | None = None

    def is_desktop(self) -> bool:
        return True

    def get_paths(self) -> dict:
        eng: ShioriMapEditorEngine = self._engine_holder["engine"]
        bld: MapBuildRunner = self._builder_holder["builder"]
        return {
            "gpkg_path": eng.gpkg_path,
            "overrides_path": eng.overrides_path,
            "build_out_dir": bld.status().get("out_dir") or bld.default_out_dir,
        }

    def reveal_path(self, kind: str) -> dict:
        eng: ShioriMapEditorEngine = self._engine_holder["engine"]
        bld: MapBuildRunner = self._builder_holder["builder"]
        target = None
        if kind == "gpkg":
            target = eng.gpkg_path
        elif kind == "overrides":
            target = eng.overrides_path
        elif kind == "build_out":
            target = bld.status().get("out_dir") or bld.default_out_dir
        elif os.path.exists(kind):
            target = kind

        if not target or not os.path.exists(target):
            return {"ok": False, "error": f"路徑不存在：{target}"}
        try:
            if os.path.isdir(target):
                os.startfile(target)
            else:
                subprocess.Popen(["explorer", f"/select,{os.path.abspath(target)}"])
            return {"ok": True}
        except Exception as e:
            return {"ok": False, "error": str(e)}

    def export_viewport_qgis(self, min_lon: float, min_lat: float, max_lon: float, max_lat: float) -> dict:
        if not self._window:
            return {"ok": False, "error": "視窗尚未就緒"}
        eng: ShioriMapEditorEngine = self._engine_holder["engine"]
        default_dir = os.path.dirname(eng.gpkg_path)
        save_res = self._window.create_file_dialog(
            webview.FileDialog.SAVE,
            directory=default_dir,
            save_filename="shiori_viewport_qgis.gpkg",
            file_types=("QGIS GeoPackage (*.gpkg)",),
        )
        if not save_res:
            return {"ok": False, "cancelled": True}
        out_path = save_res if isinstance(save_res, str) else save_res[0]
        if not out_path.lower().endswith(".gpkg"):
            out_path += ".gpkg"
        try:
            export_qgis(eng.gpkg_path, out_path, bbox=(float(min_lon), float(min_lat), float(max_lon), float(max_lat)))
            return {"ok": True, "path": out_path}
        except Exception as e:
            return {"ok": False, "error": str(e)}

    def pick_gpkg_file(self) -> dict:
        if not self._window:
            return {"ok": False, "error": "視窗尚未就緒"}
        eng: ShioriMapEditorEngine = self._engine_holder["engine"]
        res = self._window.create_file_dialog(
            webview.FileDialog.OPEN,
            directory=os.path.dirname(eng.gpkg_path),
            allow_multiple=False,
            file_types=("Shiori 主圖資 (*.gpkg;*.sqlite)", "所有檔案 (*.*)"),
        )
        if not res:
            return {"ok": False, "cancelled": True}
        chosen = res[0] if isinstance(res, (list, tuple)) else str(res)
        if not os.path.isfile(chosen):
            return {"ok": False, "error": "選擇的檔案無效"}
        new_eng = ShioriMapEditorEngine(chosen, eng.overrides_path)
        new_eng.ensure_index_async()
        self._engine_holder["engine"] = new_eng
        bld: MapBuildRunner = self._builder_holder["builder"]
        bld.gpkg_path = os.path.abspath(chosen)
        return {"ok": True, "gpkg_path": os.path.abspath(chosen)}

    def toggle_fullscreen(self) -> dict:
        if self._window:
            self._window.toggle_fullscreen()
        return {"ok": True}


class _ProxyEngine:
    """Forwards attribute lookups dynamically so switching .gpkg takes effect immediately."""

    def __init__(self, holder: dict):
        object.__setattr__(self, "_holder", holder)

    def __getattr__(self, name: str):
        return getattr(object.__getattribute__(self, "_holder")["engine"], name)


def main():
    _apply_windows_app_id()
    parser = argparse.ArgumentParser(description="Shiori Desktop Visual Road Network Editor")
    parser.add_argument("--gpkg", default=DEFAULT_GPKG)
    parser.add_argument("--overrides", default=DEFAULT_OVERRIDES)
    parser.add_argument("--builder", default=DEFAULT_BUILDER)
    parser.add_argument("--releases", default=DEFAULT_RELEASES)
    parser.add_argument("--smoke-test", action="store_true", help="Auto-close shortly after load for automated verification")
    args = parser.parse_args()

    if not os.path.exists(args.gpkg):
        if os.name == "nt":
            ctypes.windll.user32.MessageBoxW(
                0, f"找不到主圖資檔案：\n{args.gpkg}\n\n請先建立 ShioriOsmMaster.gpkg。", APP_TITLE, 0x10
            )
        sys.exit(1)

    engine = ShioriMapEditorEngine(args.gpkg, args.overrides)
    engine.ensure_index_async()
    builder = MapBuildRunner(args.builder, args.gpkg, args.releases)
    reports = ReportsStore(reports_dir=DEFAULT_REPORTS_DIR, env_file=resolve_default_env_r2(), r2_prefix="osm")
    publisher = R2PublishRunner(releases_root=args.releases, env_file=resolve_default_env_r2(), default_prefix="osm")

    engine_holder = {"engine": engine}
    builder_holder = {"builder": builder}
    proxy_engine = _ProxyEngine(engine_holder)

    srv = FastThreadingHTTPServer(
        ("127.0.0.1", 0),
        make_handler(proxy_engine, builder, reports=reports, publisher=publisher),
    )
    port = srv.server_address[1]
    srv_thread = threading.Thread(target=srv.serve_forever, daemon=True)
    srv_thread.start()

    url = f"http://127.0.0.1:{port}/?desktop=1"
    bridge = DesktopBridge(engine_holder, builder_holder)

    window = webview.create_window(
        title=APP_TITLE,
        url=url,
        js_api=bridge,
        width=1480,
        height=920,
        min_size=(1120, 700),
        background_color="#0f172a",
        text_select=True,
    )
    bridge._window = window

    def _on_started(win: webview.Window):
        _style_windows_window(APP_TITLE, ICON_PATH)
        if args.smoke_test:
            time.sleep(2.5)
            try:
                info = win.evaluate_js(
                    "JSON.stringify({title: document.title, maplibre: typeof maplibregl, api: !!(window.pywebview && window.pywebview.api && window.pywebview.api.export_viewport_qgis), desktopVisible: !document.getElementById('desktopActions').classList.contains('hidden')})"
                )
                print(f"SMOKE_OK port={port} info={info}", flush=True)
            except Exception as e:
                print(f"SMOKE_JS_ERR={e}", flush=True)
            win.destroy()

    try:
        # Use native Edge WebView2 on Windows with persistent cache folder inside user LocalAppData
        cache_dir = os.path.join(os.environ.get("LOCALAPPDATA", SCRIPT_DIR), "ShioriMapEditor", "WebView2Cache")
        os.makedirs(cache_dir, exist_ok=True)
        webview.start(_on_started, window, gui="edgechromium", storage_path=cache_dir, private_mode=False, debug=False)
    finally:
        srv.shutdown()
        srv.server_close()


if __name__ == "__main__":
    main()
