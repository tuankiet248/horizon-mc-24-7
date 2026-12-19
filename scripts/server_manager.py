#!/usr/bin/env python3
"""Python 3.10+, local Vietnamese management panel for this GitHub-hosted server."""
from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
from pathlib import Path
import re
import secrets
import socket
import struct
import subprocess
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = "horizon-24-7.yml"


def local_settings() -> dict[str, str]:
    path = ROOT / ".local-secrets.txt"
    if not path.exists():
        return {}
    return dict(line.split("=", 1) for line in path.read_text(encoding="utf-8-sig").splitlines() if "=" in line)


class Manager:
    def __init__(self):
        settings = local_settings()
        remote = settings.get("REPO") or subprocess.check_output(
            ["git", "config", "--get", "remote.origin.url"], cwd=ROOT, text=True
        ).strip()
        match = re.fullmatch(r"https://github\.com/([\w.-]+/[\w.-]+?)(?:\.git)?/?", remote)
        if not match:
            raise ValueError("Khong tim thay dia chi GitHub hop le trong du an.")
        self.repo = match[1]
        self.base = f"https://api.github.com/repos/{self.repo}"
        self.token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
        if not self.token:
            result = subprocess.run(
                ["git", "credential", "fill"], input="protocol=https\nhost=github.com\n\n",
                capture_output=True, text=True, timeout=20, cwd=ROOT,
                env={**os.environ, "GIT_TERMINAL_PROMPT": "0", "GCM_INTERACTIVE": "Never"},
            )
            credential = dict(line.split("=", 1) for line in result.stdout.splitlines() if "=" in line)
            self.token = credential.get("password")
        if not self.token:
            raise RuntimeError("Can dang nhap GitHub bang Git Credential Manager tren may nay.")
        self.playit_key = settings.get("PLAYIT_SECRET", "").removeprefix("SECRET_KEY=").strip()
        self.csrf = secrets.token_urlsafe(32)
        self.operation = {"running": False, "message": "", "error": ""}
        self.lock = threading.Lock()
        self.cache = None
        self.cached_at = 0.0

    def api(self, path: str, method="GET", data=None):
        payload = json.dumps(data).encode() if data is not None else None
        request = urllib.request.Request(self.base + path, data=payload, method=method, headers={
            "Authorization": "Bearer " + self.token,
            "Accept": "application/vnd.github+json", "Content-Type": "application/json",
            "X-GitHub-Api-Version": "2022-11-28", "User-Agent": "binbeo-server-manager",
        })
        try:
            with urllib.request.urlopen(request, timeout=25) as response:
                body = response.read()
                return json.loads(body) if body else None
        except urllib.error.HTTPError as exc:
            raise RuntimeError(f"GitHub tra loi HTTP {exc.code} khi {method} {path.split('?')[0]}.") from None

    def variables(self):
        return {v["name"]: v["value"] for v in self.api("/actions/variables?per_page=100")["variables"]}

    def set_variable(self, name, value):
        existing = self.variables()
        if name in existing:
            self.api("/actions/variables/" + name, "PATCH", {"name": name, "value": value})
        else:
            self.api("/actions/variables", "POST", {"name": name, "value": value})
        self.cached_at = 0

    def runs(self):
        return self.api(f"/actions/workflows/{WORKFLOW}/runs?per_page=20")["workflow_runs"]

    def active(self):
        return [run for run in self.runs() if run["status"] != "completed"]

    def tunnel(self):
        if not self.playit_key:
            return {"address": "", "error": "Chua co PLAYIT_SECRET tren may nay."}
        request = urllib.request.Request("https://api.playit.gg/v1/agents/rundata", data=b"{}", headers={
            "Authorization": "Agent-Key " + self.playit_key, "Content-Type": "application/json",
        })
        try:
            with urllib.request.urlopen(request, timeout=12) as response:
                data = json.load(response)
            for tunnel in data.get("data", {}).get("tunnels", []):
                if tunnel.get("tunnel_type") == "minecraft-java" and not tunnel.get("disabled_reason"):
                    return {"address": tunnel.get("display_address", ""), "error": ""}
            return {"address": "", "error": "Chua co tunnel Minecraft Java dang bat."}
        except (OSError, ValueError):
            return {"address": "", "error": "Tam thoi khong doc duoc dia chi playit."}

    def snapshot(self):
        with self.lock:
            if self.cache is None or time.monotonic() - self.cached_at >= 15:
                with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
                    vars_future = pool.submit(self.variables)
                    runs_future = pool.submit(self.runs)
                    tunnel_future = pool.submit(self.tunnel)
                    variables, runs, tunnel = vars_future.result(), runs_future.result(), tunnel_future.result()
                try:
                    release = self.api("/releases/tags/state-cache")
                    backup = next((a["updated_at"] for a in release["assets"] if a["name"] == "world-latest.tar.zst.enc"), "")
                except RuntimeError:
                    backup = ""
                address = tunnel["address"]
                ping = minecraft_status(address) if address else {"online": False}
                self.cache = {
                    "repo": self.repo, "url": f"https://github.com/{self.repo}",
                    "variables": variables, "address": address, "tunnel_error": tunnel["error"],
                    "minecraft": ping, "backup_at": backup,
                    "runs": [{key: run.get(key) for key in ("id", "status", "conclusion", "html_url", "run_number", "created_at")} for run in runs[:8]],
                    "checked_at": time.time(),
                }
                self.cached_at = time.monotonic()
            return {**self.cache, "operation": dict(self.operation)}

    def perform(self, action, values):
        with self.lock:
            if self.operation["running"]:
                raise ValueError("Dang xu ly thao tac truoc. Hay doi hoan tat.")
            self.operation = {"running": True, "message": "Dang xu ly...", "error": ""}

        def work():
            try:
                if action == "settings":
                    validated = validate_settings(values)
                    for name, value in validated.items():
                        self.set_variable(name, value)
                    message = "Đã lưu. Bấm Khởi động lại để áp dụng vào máy chủ."
                else:
                    if action in ("stop", "restart"):
                        self.operation["message"] = "Đang lưu world và dừng máy chủ…"
                        self.set_variable("SERVER_ENABLED", "false")
                        deadline = time.monotonic() + 240
                        while self.active():
                            if time.monotonic() > deadline:
                                raise RuntimeError("Máy chủ chưa dừng sau 4 phút. Kiểm tra tab GitHub Actions trước khi thử lại.")
                            time.sleep(5)
                    if action in ("start", "restart"):
                        self.operation["message"] = "Đang khởi động máy chủ…"
                        self.set_variable("SERVER_ENABLED", "true")
                        if not self.active():
                            self.api(f"/actions/workflows/{WORKFLOW}/dispatches", "POST", {
                                "ref": "main", "inputs": {"action": "start", "cycle_minutes": "350"},
                            })
                        message = "Đã gửi lệnh bật. Trạng thái sẽ cập nhật khi Minecraft sẵn sàng."
                    else:
                        message = "Đã dừng máy chủ và tắt tự động bật lại."
                self.operation = {"running": False, "message": message, "error": ""}
            except Exception as exc:
                # Never return credentials or HTTP request headers to the browser.
                detail = str(exc) if isinstance(exc, (RuntimeError, ValueError)) else "Khong ket noi duoc dich vu. Hay thu lai."
                self.operation = {"running": False, "message": "", "error": detail}
            finally:
                self.cached_at = 0

        threading.Thread(target=work, daemon=True).start()


def validate_settings(values):
    allowed = {"MC_OP_PLAYERS", "MC_PLAYERS", "MC_MOTD", "MC_MAX_PLAYERS", "MC_DIFFICULTY", "MC_GAMEMODE", "MC_WHITELIST"}
    if not isinstance(values, dict) or not values or set(values) - allowed:
        raise ValueError("Cau hinh gui len khong hop le.")
    output = {}
    for name, value in values.items():
        if not isinstance(value, str):
            raise ValueError("Gia tri cau hinh phai la chuoi.")
        value = value.strip()
        if name in ("MC_OP_PLAYERS", "MC_PLAYERS"):
            players = [p.strip() for p in value.split(",") if p.strip()]
            if len(players) > 100 or any(not re.fullmatch(r"[A-Za-z0-9_]{1,16}", p) for p in players):
                raise ValueError("Ten Minecraft gom 1-16 chu cai, chu so hoac dau gach duoi.")
            value = ",".join(dict.fromkeys(players))
        elif name == "MC_MAX_PLAYERS":
            if not value.isdigit() or not 1 <= int(value) <= 100:
                raise ValueError("So nguoi choi toi da phai tu 1 den 100.")
        elif name == "MC_DIFFICULTY" and value not in ("peaceful", "easy", "normal", "hard"):
            raise ValueError("Do kho khong hop le.")
        elif name == "MC_GAMEMODE" and value not in ("survival", "creative", "adventure", "spectator"):
            raise ValueError("Che do choi khong hop le.")
        elif name == "MC_WHITELIST" and value not in ("true", "false", "auto"):
            raise ValueError("Trang thai whitelist khong hop le.")
        elif name == "MC_MOTD" and (not value or len(value) > 120 or any(ord(c) < 32 for c in value)):
            raise ValueError("Ten may chu can tu 1 den 120 ky tu tren mot dong.")
        output[name] = value
    return output


def varint(value):
    value &= 0xFFFFFFFF
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        out.append(byte | (0x80 if value else 0))
        if not value:
            return bytes(out)


def minecraft_status(address):
    host, separator, raw_port = address.partition(":")
    port = int(raw_port) if separator else 25565
    try:
        with socket.create_connection((host, port), timeout=5) as connection:
            connection.settimeout(5)
            host_bytes = host.encode()
            handshake = b"\x00" + varint(-1) + varint(len(host_bytes)) + host_bytes + struct.pack(">H", port) + b"\x01"
            connection.sendall(varint(len(handshake)) + handshake + b"\x01\x00")

            def read_number():
                result = 0
                for shift in range(0, 35, 7):
                    raw = connection.recv(1)
                    if not raw:
                        raise ValueError("Minecraft dong ket noi.")
                    result |= (raw[0] & 127) << shift
                    if not raw[0] & 128:
                        return result
                raise ValueError("Goi tin Minecraft khong hop le.")

            if not 0 < read_number() <= 1_048_576 or read_number() != 0:
                raise ValueError("Goi tin Minecraft khong hop le.")
            size = read_number()
            if not 0 < size <= 1_048_576:
                raise ValueError("Goi tin Minecraft qua lon.")
            data = bytearray()
            while len(data) < size:
                chunk = connection.recv(size - len(data))
                if not chunk:
                    raise ValueError("Goi tin Minecraft chua du.")
                data.extend(chunk)
            response = json.loads(data)
            return {"online": True, "version": response.get("version", {}).get("name", ""),
                    "players": response.get("players", {}).get("online", 0),
                    "max_players": response.get("players", {}).get("max", 20)}
    except (OSError, ValueError, KeyError, TypeError):
        return {"online": False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()
    manager = Manager()
    hosts = {f"127.0.0.1:{args.port}", f"localhost:{args.port}"}

    class Handler(BaseHTTPRequestHandler):
        def respond(self, status, body, content_type="application/json; charset=utf-8"):
            raw = body.encode("utf-8") if isinstance(body, str) else json.dumps(body, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("X-Frame-Options", "DENY")
            self.send_header("Content-Security-Policy", "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self):
            if self.headers.get("Host") not in hosts:
                return self.respond(403, {"error": "Host khong hop le."})
            if self.path == "/":
                html = (ROOT / "manager" / "index.html").read_text(encoding="utf-8")
                return self.respond(200, html.replace("__CSRF_TOKEN__", manager.csrf), "text/html; charset=utf-8")
            if self.path == "/api/state":
                try:
                    return self.respond(200, manager.snapshot())
                except Exception as exc:
                    message = str(exc) if isinstance(exc, RuntimeError) else "Khong doc duoc trang thai may chu."
                    return self.respond(502, {"error": message})
            return self.respond(404, {"error": "Khong tim thay."})

        def do_POST(self):
            origin = self.headers.get("Origin", "")
            if (self.headers.get("Host") not in hosts
                    or (origin and origin not in {"http://" + host for host in hosts})
                    or not secrets.compare_digest(self.headers.get("X-Manager-Token", ""), manager.csrf)
                    or self.headers.get_content_type() != "application/json"):
                return self.respond(403, {"error": "Phien quan ly khong hop le. Hay tai lai trang."})
            action = self.path.removeprefix("/api/")
            if action not in ("start", "stop", "restart", "settings"):
                return self.respond(404, {"error": "Lenh khong hop le."})
            try:
                size = int(self.headers.get("Content-Length", "0"))
                if not 0 < size <= 16384:
                    raise ValueError("Du lieu gui len khong hop le.")
                values = json.loads(self.rfile.read(size))
                if action == "settings":
                    validate_settings(values)
                manager.perform(action, values)
                return self.respond(202, {"accepted": True})
            except (ValueError, TypeError):
                return self.respond(400, {"error": "Du lieu khong hop le hoac dang co thao tac chua hoan tat."})

        def log_message(self, *_args):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"Server manager: http://127.0.0.1:{args.port} (Ctrl+C to close)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
