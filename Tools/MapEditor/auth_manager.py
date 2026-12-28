#!/usr/bin/env python3
"""
Public-network authentication, signed HttpOnly session cookies, and brute-force
rate limiting for Shiori MapEditor.

Zero external dependencies (Python 3.11+ stdlib only).
Credentials are stored OUTSIDE the Git repository by default:
  C:\\Users\\server\\.gemini\\antigravity\\scratch\\Shiori_OsmData\\.editor_auth.json

CLI Usage:
  python Tools/MapEditor/auth_manager.py init --username admin
  python Tools/MapEditor/auth_manager.py passwd
  python Tools/MapEditor/auth_manager.py status
"""
from __future__ import annotations

import argparse
import base64
import collections
import datetime
import getpass
import hashlib
import hmac
import json
import os
import secrets
import sys
import threading
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.abspath(os.path.join(SCRIPT_DIR, "..", ".."))
SCRATCH_ROOT = os.path.abspath(os.path.join(REPO_ROOT, ".."))
DEFAULT_AUTH_FILE = os.path.join(SCRATCH_ROOT, "Shiori_OsmData", ".editor_auth.json")

COOKIE_NAME = "shiori_editor_session"
PBKDF2_ITERATIONS = 310_000
SESSION_TTL_SEC = 7 * 24 * 3600


def _b64url_encode(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def _b64url_decode(s: str) -> bytes:
    pad = "=" * ((4 - len(s) % 4) % 4)
    return base64.urlsafe_b64decode((s + pad).encode("ascii"))


def hash_password(password: str, iterations: int = PBKDF2_ITERATIONS) -> dict:
    salt = secrets.token_bytes(16)
    dk = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, iterations)
    return {
        "algorithm": "pbkdf2_hmac_sha256",
        "iterations": int(iterations),
        "salt_hex": salt.hex(),
        "hash_hex": dk.hex(),
    }


def verify_password(password: str, hash_obj: dict) -> bool:
    if not isinstance(hash_obj, dict):
        return False
    if hash_obj.get("algorithm") != "pbkdf2_hmac_sha256":
        return False
    try:
        iterations = int(hash_obj["iterations"])
        salt = bytes.fromhex(str(hash_obj["salt_hex"]))
        expected = bytes.fromhex(str(hash_obj["hash_hex"]))
    except Exception:
        return False
    if iterations < 10_000 or len(salt) < 8 or len(expected) != 32:
        return False
    actual = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, iterations)
    return hmac.compare_digest(actual, expected)


class RateLimiter:
    """Thread-safe per-IP sliding window + exponential lockout rate limiter."""

    def __init__(
        self,
        max_attempts: int = 5,
        window_sec: int = 300,
        lockout_sec: int = 300,
        max_lockout_sec: int = 1800,
    ):
        self.max_attempts = max_attempts
        self.window_sec = window_sec
        self.lockout_sec = lockout_sec
        self.max_lockout_sec = max_lockout_sec
        self._lock = threading.Lock()
        self._failures: dict[str, collections.deque[float]] = collections.defaultdict(collections.deque)
        self._locked_until: dict[str, float] = {}
        self._strike_count: dict[str, int] = collections.defaultdict(int)

    def check(self, key: str) -> tuple[bool, int]:
        """Returns (allowed, retry_after_sec)."""
        now = time.monotonic()
        with self._lock:
            until = self._locked_until.get(key, 0.0)
            if until > now:
                return False, max(1, int(until - now + 0.999))
            dq = self._failures.get(key)
            if dq:
                cutoff = now - self.window_sec
                while dq and dq[0] < cutoff:
                    dq.popleft()
                if len(dq) >= self.max_attempts:
                    return False, max(1, int(dq[0] + self.window_sec - now + 0.999))
            return True, 0

    def record_failure(self, key: str) -> tuple[bool, int]:
        """Records a failed attempt. Returns (now_locked, retry_after_sec)."""
        now = time.monotonic()
        with self._lock:
            dq = self._failures[key]
            cutoff = now - self.window_sec
            while dq and dq[0] < cutoff:
                dq.popleft()
            dq.append(now)
            if len(dq) >= self.max_attempts:
                self._strike_count[key] += 1
                mult = min(6, 2 ** (self._strike_count[key] - 1))
                dur = min(self.max_lockout_sec, self.lockout_sec * mult)
                self._locked_until[key] = now + dur
                dq.clear()
                return True, int(dur)
            return False, 0

    def record_success(self, key: str) -> None:
        with self._lock:
            self._failures.pop(key, None)
            self._locked_until.pop(key, None)
            self._strike_count.pop(key, None)

    def record_hit(self, key: str) -> tuple[bool, int]:
        """Fixed-window hit counter for public API endpoints (e.g. public report submission)."""
        now = time.monotonic()
        with self._lock:
            dq = self._failures[key]
            cutoff = now - self.window_sec
            while dq and dq[0] < cutoff:
                dq.popleft()
            if len(dq) >= self.max_attempts:
                retry = max(1, int(dq[0] + self.window_sec - now + 0.999))
                return False, retry
            dq.append(now)
            return True, 0


class EditorAuthManager:
    def __init__(
        self,
        auth_file: str = DEFAULT_AUTH_FILE,
        auth_required: bool = False,
        session_ttl_sec: int = SESSION_TTL_SEC,
        secure_cookie: bool = False,
        max_login_attempts: int = 5,
        login_window_sec: int = 300,
        lockout_sec: int = 300,
    ):
        self.auth_file = os.path.abspath(auth_file)
        self.auth_required = bool(auth_required)
        self.session_ttl_sec = int(session_ttl_sec)
        self.secure_cookie = bool(secure_cookie)
        self._lock = threading.RLock()
        self._data: dict | None = None
        self.login_limiter = RateLimiter(
            max_attempts=max_login_attempts,
            window_sec=login_window_sec,
            lockout_sec=lockout_sec,
        )
        self.public_report_limiter = RateLimiter(
            max_attempts=20,
            window_sec=600,
            lockout_sec=600,
        )
        if os.path.exists(self.auth_file):
            self.reload()

    def is_initialized(self) -> bool:
        return os.path.isfile(self.auth_file) and self._data is not None

    def reload(self) -> dict | None:
        with self._lock:
            if not os.path.isfile(self.auth_file):
                self._data = None
                return None
            with open(self.auth_file, "r", encoding="utf-8") as f:
                self._data = json.load(f)
            return self._data

    def init_credentials(self, username: str, password: str, overwrite: bool = False) -> dict:
        username = (username or "").strip()
        if not username or len(username) < 2 or len(username) > 64:
            raise ValueError("使用者名稱長度必須為 2–64 字元")
        if not password or len(password) < 8:
            raise ValueError("密碼長度至少需 8 個字元")

        with self._lock:
            if os.path.exists(self.auth_file) and not overwrite:
                raise FileExistsError(f"認證檔已存在：{self.auth_file}（請使用 passwd 或 --force 覆蓋）")
            os.makedirs(os.path.dirname(self.auth_file), exist_ok=True)
            data = {
                "schema_version": 1,
                "username": username,
                "password_hash": hash_password(password),
                "session_secret_hex": secrets.token_hex(32),
                "updated_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            }
            tmp = self.auth_file + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(data, f, ensure_ascii=False, indent=2)
            os.replace(tmp, self.auth_file)
            try:
                os.chmod(self.auth_file, 0o600)
            except OSError:
                pass
            self._data = data
            return {"ok": True, "username": username, "auth_file": self.auth_file}

    def change_password(self, new_password: str, username: str | None = None, rotate_session_secret: bool = True) -> dict:
        if not new_password or len(new_password) < 8:
            raise ValueError("新密碼長度至少需 8 個字元")
        with self._lock:
            if not self._data:
                if os.path.isfile(self.auth_file):
                    self.reload()
                else:
                    raise FileNotFoundError(f"尚未初始化認證檔：{self.auth_file}")
            assert self._data is not None
            if username:
                self._data["username"] = username.strip()
            self._data["password_hash"] = hash_password(new_password)
            if rotate_session_secret:
                self._data["session_secret_hex"] = secrets.token_hex(32)
            self._data["updated_at"] = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
            tmp = self.auth_file + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(self._data, f, ensure_ascii=False, indent=2)
            os.replace(tmp, self.auth_file)
            return {"ok": True, "username": self._data["username"], "auth_file": self.auth_file}

    def authenticate(self, username: str, password: str, client_ip: str) -> dict:
        allowed, retry_after = self.login_limiter.check(client_ip)
        if not allowed:
            return {
                "ok": False,
                "status": 429,
                "error": "rate_limited",
                "message": f"登入失敗次數過多，請於 {retry_after} 秒後再試",
                "retry_after_sec": retry_after,
            }

        with self._lock:
            data = self._data or self.reload()
            if not data:
                return {"ok": False, "status": 500, "error": "auth_not_initialized", "message": "伺服器尚未初始化登入密碼"}

            user_ok = hmac.compare_digest(str(username or "").strip(), str(data.get("username", "")))
            pass_ok = verify_password(str(password or ""), data.get("password_hash") or {})
            if not (user_ok and pass_ok):
                locked, lock_sec = self.login_limiter.record_failure(client_ip)
                if locked:
                    return {
                        "ok": False,
                        "status": 429,
                        "error": "rate_limited",
                        "message": f"連續登入失敗，IP 已暫時鎖定 {lock_sec} 秒",
                        "retry_after_sec": lock_sec,
                    }
                return {"ok": False, "status": 401, "error": "invalid_credentials", "message": "帳號或密碼錯誤"}

            self.login_limiter.record_success(client_ip)
            token = self._issue_session_token(str(data["username"]), str(data["session_secret_hex"]))
            return {"ok": True, "status": 200, "username": data["username"], "token": token}

    def _issue_session_token(self, username: str, secret_hex: str) -> str:
        now = int(time.time())
        payload = {
            "u": username,
            "iat": now,
            "exp": now + self.session_ttl_sec,
            "jti": secrets.token_hex(8),
        }
        body_b64 = _b64url_encode(json.dumps(payload, separators=(",", ":")).encode("utf-8"))
        sig = hmac.new(bytes.fromhex(secret_hex), body_b64.encode("ascii"), hashlib.sha256).hexdigest()
        return f"{body_b64}.{sig}"

    def verify_session_token(self, token: str | None) -> dict | None:
        if not token or "." not in token:
            return None
        with self._lock:
            data = self._data or self.reload()
            if not data:
                return None
            secret_hex = str(data.get("session_secret_hex") or "")
            if not secret_hex:
                return None
            try:
                body_b64, sig_hex = token.rsplit(".", 1)
                expected_sig = hmac.new(
                    bytes.fromhex(secret_hex), body_b64.encode("ascii"), hashlib.sha256
                ).hexdigest()
                if not hmac.compare_digest(sig_hex, expected_sig):
                    return None
                payload = json.loads(_b64url_decode(body_b64).decode("utf-8"))
                if int(payload.get("exp", 0)) < int(time.time()):
                    return None
                if not hmac.compare_digest(str(payload.get("u", "")), str(data.get("username", ""))):
                    return None
                return payload
            except Exception:
                return None

    @staticmethod
    def extract_cookie_token(cookie_header: str | None) -> str | None:
        if not cookie_header:
            return None
        for part in cookie_header.split(";"):
            seg = part.strip()
            if seg.startswith(COOKIE_NAME + "="):
                return seg[len(COOKIE_NAME) + 1 :].strip()
        return None

    def make_set_cookie_header(self, token: str, is_https: bool = False) -> str:
        attrs = [
            f"{COOKIE_NAME}={token}",
            "HttpOnly",
            "Path=/",
            "SameSite=Lax",
            f"Max-Age={self.session_ttl_sec}",
        ]
        if self.secure_cookie or is_https:
            attrs.append("Secure")
        return "; ".join(attrs)

    def make_clear_cookie_header(self, is_https: bool = False) -> str:
        attrs = [
            f"{COOKIE_NAME}=",
            "HttpOnly",
            "Path=/",
            "SameSite=Lax",
            "Max-Age=0",
        ]
        if self.secure_cookie or is_https:
            attrs.append("Secure")
        return "; ".join(attrs)


def _prompt_password(confirm: bool = True) -> str:
    p1 = getpass.getpass("請輸入密碼（至少 8 碼）：")
    if len(p1) < 8:
        raise SystemExit("錯誤：密碼長度至少需 8 個字元。")
    if confirm:
        p2 = getpass.getpass("請再次確認密碼：")
        if p1 != p2:
            raise SystemExit("錯誤：兩次輸入的密碼不一致。")
    return p1


def main() -> None:
    ap = argparse.ArgumentParser(description="Shiori MapEditor 認證與密碼管理工具")
    ap.add_argument("--auth-file", default=DEFAULT_AUTH_FILE, help=f"憑證檔路徑（預設：{DEFAULT_AUTH_FILE}）")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_init = sub.add_parser("init", help="初始化管理員帳號與密碼")
    p_init.add_argument("--username", default="admin", help="管理員帳號（預設：admin）")
    p_init.add_argument("--password", default="", help="管理員密碼（省略則互動式輸入）")
    p_init.add_argument("--force", action="store_true", help="覆蓋既有憑證檔")

    p_pw = sub.add_parser("passwd", help="變更管理員密碼（同時作廢舊 Session）")
    p_pw.add_argument("--username", default="", help="可選：同時修改使用者名稱")
    p_pw.add_argument("--password", default="", help="新密碼（省略則互動式輸入）")

    sub.add_parser("status", help="檢視認證檔狀態")

    args = ap.parse_args()
    mgr = EditorAuthManager(auth_file=args.auth_file)

    if args.cmd == "status":
        if not mgr.is_initialized():
            print(f"[Auth] 尚未初始化：{mgr.auth_file}")
            print("  執行以下指令建立管理員密碼：")
            print(f"  python Tools/MapEditor/auth_manager.py init --username admin")
            sys.exit(0)
        d = mgr.reload() or {}
        print(f"[Auth] 已初始化：{mgr.auth_file}")
        print(f"  帳號：{d.get('username')}")
        print(f"  演算法：{(d.get('password_hash') or {}).get('algorithm')} (iter={(d.get('password_hash') or {}).get('iterations')})")
        print(f"  更新時間：{d.get('updated_at')}")
        return

    if args.cmd == "init":
        pw = args.password or _prompt_password(confirm=True)
        res = mgr.init_credentials(args.username, pw, overwrite=args.force)
        print(f"[Auth] 已建立憑證檔：{res['auth_file']}（帳號：{res['username']}）")
        return

    if args.cmd == "passwd":
        pw = args.password or _prompt_password(confirm=True)
        res = mgr.change_password(pw, username=(args.username or None), rotate_session_secret=True)
        print(f"[Auth] 已更新密碼並作廢舊 Session：{res['auth_file']}（帳號：{res['username']}）")


if __name__ == "__main__":
    main()
