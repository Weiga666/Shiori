"""
Safe Cloudflare R2 map publishing runner for Shiori MapEditor.
Wraps Tools/ShioriMapTools/publish_map_update.py with:
  - Built release folder discovery
  - Non-destructive Dry-Run preview (read-only R2 check + storage cap projection)
  - Explicitly confirmed background R2 publishing (--publish-r2 --prefix osm)
    running at BelowNormal priority with live log streaming.
"""
from __future__ import annotations

import collections
import datetime
import json
import os
import subprocess
import sys
import tempfile
import threading

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.abspath(os.path.join(SCRIPT_DIR, "..", ".."))
MAP_TOOLS_DIR = os.path.join(REPO_ROOT, "Tools", "ShioriMapTools")
if MAP_TOOLS_DIR not in sys.path:
    sys.path.insert(0, MAP_TOOLS_DIR)

from publish_map_update import R2S3Client, load_dotenv_file
from reports_store import resolve_default_env_r2

DEFAULT_PUBLISHER_SCRIPT = os.path.join(MAP_TOOLS_DIR, "publish_map_update.py")


class R2PublishRunner:
    def __init__(
        self,
        releases_root: str,
        env_file: str | None = None,
        publisher_script: str = DEFAULT_PUBLISHER_SCRIPT,
        default_prefix: str = "osm",
    ):
        self.releases_root = os.path.abspath(releases_root)
        self.env_file = resolve_default_env_r2() if env_file is None else env_file
        self.publisher_script = os.path.abspath(publisher_script)
        self.default_prefix = (default_prefix or "osm").strip("/")

        self._lock = threading.Lock()
        self._proc: subprocess.Popen | None = None
        self._running = False
        self._exit_code: int | None = None
        self._started_at: str | None = None
        self._finished_at: str | None = None
        self._release_dir: str = ""
        self._prefix: str = self.default_prefix
        self._logs: collections.deque[str] = collections.deque(maxlen=400)

    def _r2_client_and_cfg(self) -> tuple[R2S3Client | None, dict]:
        if not self.env_file or not os.path.isfile(self.env_file):
            return None, {}
        env = load_dotenv_file(self.env_file)
        acc = (env.get("R2_ACCOUNT_ID") or "").strip()
        bkt = (env.get("R2_BUCKET") or "shiori-maps").strip()
        ak = (env.get("R2_ACCESS_KEY_ID") or "").strip()
        sk = (env.get("R2_SECRET_ACCESS_KEY") or "").strip()
        if not (acc and ak and sk):
            return None, env
        return R2S3Client(acc, bkt, ak, sk), env

    def list_releases(self, check_remote: bool = False) -> dict:
        releases = []
        if os.path.isdir(self.releases_root):
            for name in os.listdir(self.releases_root):
                full = os.path.join(self.releases_root, name)
                if not os.path.isdir(full):
                    continue
                mf_path = os.path.join(full, "manifest.json")
                if not os.path.isfile(mf_path):
                    continue
                try:
                    with open(mf_path, "r", encoding="utf-8") as f:
                        mf = json.load(f)
                    files = mf.get("files") or {}
                    total_bytes = sum(int(v.get("size", 0)) for v in files.values())
                    releases.append(
                        {
                            "name": name,
                            "dir": full,
                            "pack_version": mf.get("pack_version") or name,
                            "built_at": mf.get("built_at") or "",
                            "file_count": len(files),
                            "files": list(files.keys()),
                            "total_mb": round(total_bytes / 1_048_576, 1),
                            "mtime": os.path.getmtime(mf_path),
                        }
                    )
                except Exception:
                    pass
        releases.sort(key=lambda r: (r["built_at"], r["mtime"]), reverse=True)
        for r in releases:
            r.pop("mtime", None)

        r2_client, env = self._r2_client_and_cfg()
        remote_info = {
            "configured": r2_client is not None,
            "env_file_exists": bool(self.env_file and os.path.isfile(self.env_file)),
            "bucket": (env.get("R2_BUCKET") or "shiori-maps") if env else "",
            "prefix": self.default_prefix,
            "live_version": None,
            "live_latest_app": None,
            "live_reports": None,
        }
        if check_remote and r2_client is not None:
            try:
                key = f"{self.default_prefix}/manifest.json" if self.default_prefix else "manifest.json"
                raw = r2_client.get_object(key)
                if raw:
                    rmf = json.loads(raw.decode("utf-8"))
                    remote_info["live_version"] = rmf.get("pack_version")
                    remote_info["live_built_at"] = rmf.get("built_at")
                    remote_info["live_latest_app"] = rmf.get("latest_app")
                    remote_info["live_reports"] = rmf.get("reports")
            except Exception as e:
                remote_info["error"] = str(e)

        return {"ok": True, "releases_root": self.releases_root, "releases": releases, "r2": remote_info}

    def _validate_release_dir(self, release_dir: str) -> tuple[str | None, str | None]:
        if not release_dir:
            return None, "請選擇要發布的圖資版本資料夾"
        cand = os.path.abspath(release_dir)
        # Allow either direct path inside releases_root or bare folder name
        if not os.path.isdir(cand):
            cand2 = os.path.abspath(os.path.join(self.releases_root, release_dir))
            if os.path.isdir(cand2):
                cand = cand2
        if not cand.startswith(self.releases_root):
            return None, "圖資資料夾必須位於允許的釋出根目錄內"
        if not os.path.isfile(os.path.join(cand, "manifest.json")):
            return None, f"資料夾內缺少 manifest.json：{cand}"
        return cand, None

    def _build_cmd(self, params: dict, dry_run: bool, dry_run_json: str = "") -> tuple[list[str] | None, str | None]:
        rel_dir, err = self._validate_release_dir(str(params.get("release_dir") or ""))
        if err or not rel_dir:
            return None, err or "無效的 release_dir"
        if not os.path.isfile(self.publisher_script):
            return None, f"找不到發布腳本：{self.publisher_script}"
        if not self.env_file or not os.path.isfile(self.env_file):
            return None, f"找不到 Cloudflare R2 憑證檔：{self.env_file}"

        prefix = str(params.get("prefix") or self.default_prefix).strip("/") or "osm"
        cmd = [
            sys.executable,
            self.publisher_script,
            "--release-dir",
            rel_dir,
            "--publish-r2",
            "--prefix",
            prefix,
            "--env-file",
            self.env_file,
        ]

        prev_raw = str(params.get("prev_release_dir") or "").strip()
        if prev_raw:
            prev_dir, perr = self._validate_release_dir(prev_raw)
            if perr:
                return None, f"上一版資料夾無效：{perr}"
            if prev_dir and os.path.abspath(prev_dir) != os.path.abspath(rel_dir):
                cmd.extend(["--prev-release-dir", prev_dir])

        notes = str(params.get("notes") or "").strip()
        if notes:
            cmd.extend(["--notes", notes])

        app_ver = str(params.get("app_version") or "").strip()
        app_build = int(params.get("app_build") or 0)
        app_notes = str(params.get("app_notes") or "").strip()
        app_url = str(params.get("app_download_url") or "").strip()
        if app_ver:
            cmd.extend(["--app-version", app_ver])
        if app_build > 0:
            cmd.extend(["--app-build", str(app_build)])
        if app_notes:
            cmd.extend(["--app-notes", app_notes])
        if app_url:
            cmd.extend(["--app-download-url", app_url])

        rep_url = str(params.get("report_endpoint_url") or "").strip()
        fb_url = str(params.get("fallback_editor_url") or "").strip()
        if rep_url:
            cmd.extend(["--report-endpoint-url", rep_url])
        if fb_url:
            cmd.extend(["--fallback-editor-url", fb_url])

        if dry_run:
            cmd.append("--dry-run")
            if dry_run_json:
                cmd.extend(["--dry-run-json", dry_run_json])

        return cmd, None

    def dry_run(self, params: dict) -> dict:
        fd, tmp_json = tempfile.mkstemp(prefix="shiori_r2_dryrun_", suffix=".json")
        os.close(fd)
        try:
            cmd, err = self._build_cmd(params, dry_run=True, dry_run_json=tmp_json)
            if err or not cmd:
                return {"ok": False, "error": err or "參數錯誤"}

            creationflags = 0x00004000 if os.name == "nt" else 0
            proc = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=300,
                creationflags=creationflags,
            )
            logs = (proc.stdout or "") + ("\n" + proc.stderr if proc.stderr else "")
            if proc.returncode != 0:
                return {"ok": False, "error": f"Dry-run 失敗 (exit={proc.returncode})", "logs": logs.strip()}
            summary = {}
            if os.path.isfile(tmp_json) and os.path.getsize(tmp_json) > 0:
                with open(tmp_json, "r", encoding="utf-8") as f:
                    summary = json.load(f)
            return {"ok": True, "summary": summary, "logs": logs.strip()}
        except subprocess.TimeoutExpired:
            return {"ok": False, "error": "Dry-run 逾時"}
        except Exception as e:
            return {"ok": False, "error": str(e)}
        finally:
            if os.path.exists(tmp_json):
                try:
                    os.remove(tmp_json)
                except OSError:
                    pass

    def start_publish(self, params: dict) -> dict:
        if not params.get("confirm"):
            return {"ok": False, "error": "發布至正式 Cloudflare R2 前必須勾選並送出確認 (confirm=true)"}

        with self._lock:
            if self._running:
                return {"ok": False, "error": "已有發布作業進行中，請稍候完成或中止。"}

            cmd, err = self._build_cmd(params, dry_run=False)
            if err or not cmd:
                return {"ok": False, "error": err or "參數錯誤"}

            self._running = True
            self._exit_code = None
            self._started_at = datetime.datetime.now().isoformat(timespec="seconds")
            self._finished_at = None
            self._release_dir = str(params.get("release_dir") or "")
            self._prefix = str(params.get("prefix") or self.default_prefix).strip("/") or "osm"
            self._logs.clear()
            self._logs.append(f"[R2 Publisher] 開始發布至 Cloudflare R2 (prefix={self._prefix})...")

            creationflags = 0x00004000 if os.name == "nt" else 0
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
            return {"ok": True, "prefix": self._prefix, "release_dir": self._release_dir}

    def _reader_thread(self) -> None:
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
                self._logs.append(f"[R2 Publisher] 發生錯誤：{e}")
        with self._lock:
            self._exit_code = rc
            self._running = False
            self._finished_at = datetime.datetime.now().isoformat(timespec="seconds")
            self._logs.append(f"[R2 Publisher] 結束（exit code = {rc}）")
            self._proc = None

    def stop(self) -> dict:
        with self._lock:
            if not self._running or self._proc is None:
                return {"ok": False, "error": "目前沒有執行中的發布作業"}
            try:
                self._proc.terminate()
                self._logs.append("[R2 Publisher] 使用者要求中止發布...")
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
                "release_dir": self._release_dir,
                "prefix": self._prefix,
                "logs": list(self._logs),
            }
