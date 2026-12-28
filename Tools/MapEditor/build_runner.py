"""
Low-thermal-load background runner for shiori_map_builder.exe so users can compile
ShioriOsmMaster.gpkg directly into routing.snet / basemap.pmtiles from the Web UI.
"""
from __future__ import annotations

import collections
import datetime
import os
import subprocess
import threading
import time


class MapBuildRunner:
    def __init__(self, builder_exe: str, gpkg_path: str, default_out_dir: str):
        self.builder_exe = builder_exe
        self.gpkg_path = gpkg_path
        self.default_out_dir = default_out_dir
        self._lock = threading.Lock()
        self._proc: subprocess.Popen | None = None
        self._running = False
        self._exit_code: int | None = None
        self._started_at: str | None = None
        self._finished_at: str | None = None
        self._version: str = ""
        self._out_dir: str = default_out_dir
        self._logs: collections.deque[str] = collections.deque(maxlen=400)

    def start(self, out_dir: str | None = None, version: str | None = None, only: str = "snet,pmtiles") -> dict:
        with self._lock:
            if self._running:
                return {"ok": False, "error": "編譯作業正在進行中，請稍候完成或中止。"}
            if not os.path.exists(self.builder_exe):
                return {"ok": False, "error": f"找不到編譯器：{self.builder_exe}"}
            if not os.path.exists(self.gpkg_path):
                return {"ok": False, "error": f"找不到主圖資：{self.gpkg_path}"}

            ts = datetime.datetime.now().strftime("%Y.%m.%d-osm-custom-%H%M")
            ver = (version or "").strip() or ts
            target_dir = (out_dir or "").strip() or os.path.join(self.default_out_dir, ver)
            os.makedirs(target_dir, exist_ok=True)

            cmd = [self.builder_exe, self.gpkg_path, target_dir, "--version", ver]
            only_clean = (only or "").strip().lower()
            if only_clean and only_clean != "all":
                cmd.extend(["--only", only_clean])

            self._running = True
            self._exit_code = None
            self._started_at = datetime.datetime.now().isoformat(timespec="seconds")
            self._finished_at = None
            self._version = ver
            self._out_dir = target_dir
            self._logs.clear()
            self._logs.append(f"[Builder] 啟動低負載建置：{' '.join(cmd)}")

            creationflags = 0
            if os.name == "nt":
                # BELOW_NORMAL_PRIORITY_CLASS (0x4000) to keep CPU temperatures low
                creationflags = 0x00004000

            self._proc = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                encoding="utf-8",
                errors="replace",
                creationflags=creationflags,
            )

            t = threading.Thread(target=self._reader_thread, daemon=True)
            t.start()
            return {"ok": True, "version": ver, "out_dir": target_dir}

    def _reader_thread(self):
        proc = self._proc
        if proc is None:
            return
        try:
            assert proc.stdout is not None
            for line in proc.stdout:
                txt = line.rstrip("\r\n")
                if txt:
                    with self._lock:
                        self._logs.append(txt)
            rc = proc.wait()
        except Exception as e:
            rc = -1
            with self._lock:
                self._logs.append(f"[Builder] 發生錯誤：{e}")
        with self._lock:
            self._exit_code = rc
            self._running = False
            self._finished_at = datetime.datetime.now().isoformat(timespec="seconds")
            self._logs.append(f"[Builder] 結束（exit code = {rc}）")
            self._proc = None

    def stop(self) -> dict:
        with self._lock:
            if not self._running or self._proc is None:
                return {"ok": False, "error": "目前沒有執行中的編譯作業"}
            try:
                self._proc.terminate()
                self._logs.append("[Builder] 使用者要求中止建置...")
                return {"ok": True}
            except Exception as e:
                return {"ok": False, "error": str(e)}

    def status(self) -> dict:
        with self._lock:
            return {
                "running": self._running,
                "exit_code": self._exit_code,
                "started_at": self._started_at,
                "finished_at": self._finished_at,
                "version": self._version,
                "out_dir": self._out_dir,
                "builder_exe": self.builder_exe,
                "gpkg_path": self.gpkg_path,
                "gpkg_name": os.path.basename(self.gpkg_path),
                "logs": list(self._logs),
            }
