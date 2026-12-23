#!/usr/bin/env python3
"""Control server of a test desk: look, type, click, run commands, read files.

Runs on a GitHub-hosted runner, listens on 127.0.0.1 only and is reached through a tunnel. Every request needs the
bearer token from the repository secret LAB_TOKEN. Standard library only; Pillow is used for screenshots.
"""
import hmac
import importlib
import io
import json
import os
import platform
import subprocess
import sys
import tempfile
import threading
import time
import traceback
import urllib.parse
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
TOKEN = os.environ.pop("LAB_TOKEN")
LOCAL_TOKEN = uuid.uuid4().hex  # for scripts this server starts itself: they may use its own interface
SYSTEM = platform.system()
WORK = Path(os.environ.get("DESK_WORK") or Path(os.environ.get("RUNNER_TEMP", tempfile.gettempdir())) / "desk")
WORK.mkdir(parents=True, exist_ok=True)
KIND = os.environ.get("DESK_KIND", "auto")
if KIND in ("", "auto"):
    KIND = {"Windows": "win", "Darwin": "mac"}.get(SYSTEM, "host")
START = time.time()
JOBS = {}
INPUT = threading.Lock()  # one hand on the keyboard at a time
BACKEND = importlib.import_module(f"backend_{KIND}")


def touch():
    (WORK / "last").write_text(str(int(time.time())))


def start_job(script, shell, cwd=None, timeout=1800, env=None):
    job = uuid.uuid4().hex[:8]
    log = WORK / f"job-{job}.log"
    flags = 0
    if shell in ("ps", "pwsh"):
        path = WORK / f"job-{job}.ps1"
        head = ("[Console]::OutputEncoding=[Text.Encoding]::UTF8\n$OutputEncoding=[Text.Encoding]::UTF8\n"
                "$ProgressPreference='SilentlyContinue'\n")
        path.write_text(head + script, encoding="utf-8-sig")
        exe = "powershell.exe" if shell == "ps" else "pwsh"
        command = [exe, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(path)]
    elif shell == "py":
        path = WORK / f"job-{job}.py"
        path.write_text(script, encoding="utf-8")
        command = [sys.executable, "-X", "utf8", str(path)]
    else:
        path = WORK / f"job-{job}.sh"
        path.write_text(script, encoding="utf-8", newline="\n")
        command = ["bash", str(path)]
    if shell != "host" and hasattr(BACKEND, "command"):  # a desk inside a virtual machine runs commands in there
        command = BACKEND.command(path, shell, cwd, env or {})
        cwd = env = None
    environment = {**os.environ, "PYTHONUTF8": "1", "DESK_TOKEN": LOCAL_TOKEN, **(env or {})}
    if SYSTEM == "Windows":
        flags = 0x08000000 | 0x00000200  # no console window (it would steal the focus), own process group
        if shell == "ps":
            environment = {key: value for key, value in environment.items() if key.upper() != "PSMODULEPATH"}
    handle = open(log, "wb")
    process = subprocess.Popen(command, stdout=handle, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                               cwd=cwd or str(WORK), env=environment, creationflags=flags) if SYSTEM == "Windows" else \
        subprocess.Popen(command, stdout=handle, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                         cwd=cwd or str(WORK), env=environment, start_new_session=True)
    JOBS[job] = {"process": process, "log": log, "start": time.time(), "deadline": time.time() + timeout}
    return job


def job_state(job, offset=0, wait=0.0):
    entry = JOBS[job]
    until = time.time() + min(wait, 45)
    while entry["process"].poll() is None and time.time() < until:
        if time.time() > entry["deadline"]:
            entry["process"].kill()
            break
        time.sleep(0.1)
    code = entry["process"].poll()
    data = entry["log"].read_bytes()
    part = data[offset:offset + 200_000]
    return {"job": job, "code": code, "running": code is None, "seconds": round(time.time() - entry["start"], 1),
            "out": part.decode("utf-8", "replace"), "offset": offset + len(part), "size": len(data)}


def shot(query):
    image = BACKEND.shot()
    full = image.size
    if "w" in query:
        x, y, w, h = (int(float(query[k])) for k in ("x", "y", "w", "h"))
        image = image.crop((x, y, min(x + w, full[0]), min(y + h, full[1])))
    scale = float(query.get("scale", 1))
    if scale != 1:
        image = image.resize((max(1, int(image.width * scale)), max(1, int(image.height * scale))))
    out = io.BytesIO()
    if query.get("format", "jpg") == "png":
        image.save(out, "PNG")
        return out.getvalue(), "image/png"
    image.convert("RGB").save(out, "JPEG", quality=int(query.get("quality", 82)))
    return out.getvalue(), "image/jpeg"


def matches(text, want, mode):
    text, want = (text or "").replace("\r\n", "\n").replace("\r", "\n"), want or ""
    return {"contains": want in text, "gone": want not in text, "equals": text.strip() == want.strip()}[mode]


def sequence(steps, folder="seq"):
    """Runs keyboard, mouse, clipboard and reading steps back to back, so timing does not depend on the tunnel."""
    target = WORK / folder
    target.mkdir(parents=True, exist_ok=True)
    began, rows = time.perf_counter(), []
    for step in steps:
        name, args = step[0], (step[1] if len(step) > 1 else {})
        at, result = time.perf_counter(), None
        try:
            if name == "wait":
                time.sleep(args["ms"] / 1000)
            elif name == "until":  # waits for a text in the focused element; hit=None means it never came
                limit, hit, text = at + args.get("timeout", 3000) / 1000, None, None
                while time.perf_counter() < limit:
                    text = (BACKEND.do_focus() or {}).get("text")
                    if matches(text, args["text"], args.get("mode", "contains")):
                        hit = round((time.perf_counter() - at) * 1000)
                        break
                    time.sleep(0.015)
                result = {"hit": hit, "text": text}
            elif name == "shot":
                path = target / f"{args['name']}.jpg"
                BACKEND.shot().convert("RGB").save(path, "JPEG", quality=80)
                result = {"path": str(path)}
            else:
                result = getattr(BACKEND, f"do_{name}")(**args)
        except Exception as error:
            result = {"error": f"{type(error).__name__}: {error}"}
        rows.append({"do": name, "at": round((at - began) * 1000), "ms": round((time.perf_counter() - at) * 1000), "result": result})
    return {"steps": rows}


def restart():
    time.sleep(0.4)
    SERVER.server_close()
    environment = {**os.environ, "LAB_TOKEN": TOKEN}
    os.execve(sys.executable, [sys.executable, "-X", "utf8", str(Path(__file__).resolve())], environment)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def send(self, code, body, kind="application/json"):
        if not isinstance(body, (bytes, bytearray)):
            body = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        try:   # every way that works right now; the caller switches when one breaks
            self.send_header("X-Desk-Urls", " ".join(json.loads((WORK / "urls.json").read_text())))
        except (OSError, ValueError):
            pass
        self.end_headers()
        self.wfile.write(body)

    def handle_request(self, method):
        global BACKEND
        given = self.headers.get("Authorization", "").encode()
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        if not any(hmac.compare_digest(given, f"Bearer {token}".encode()) for token in (TOKEN, LOCAL_TOKEN)):
            return self.send(401, {"error": "token"})
        touch()
        url = urllib.parse.urlparse(self.path)
        query = dict(urllib.parse.parse_qsl(url.query))
        route = url.path.strip("/")
        try:
            if route in ("put", "get") and hasattr(BACKEND, route) and not query.get("host"):
                answer = getattr(BACKEND, route)(query["path"], *([body] if route == "put" else []))
                return self.send(200, answer, "application/octet-stream") if route == "get" else self.send(200, answer)
            if route == "put":
                path = Path(os.path.expandvars(os.path.expanduser(query["path"])))
                path = path if path.is_absolute() else WORK / path
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(body)
                return self.send(200, {"path": str(path), "bytes": len(body)})
            if route == "get":
                path = Path(os.path.expandvars(os.path.expanduser(query["path"])))
                path = path if path.is_absolute() else WORK / path
                return self.send(200, path.read_bytes(), "application/octet-stream")
            data = json.loads(body) if body else {}
            if route == "ping":
                extra = BACKEND.info() if hasattr(BACKEND, "info") else {}
                return self.send(200, {"kind": KIND, "system": SYSTEM, "release": platform.version(),
                                       "machine": platform.machine(), "up": int(time.time() - START),
                                       "work": str(WORK), "desk": str(Path(__file__).resolve().parent), "seq": True, **extra})
            if route == "shot":
                image, kind = shot(query)
                return self.send(200, image, kind)
            if route == "run":
                default = "ps" if SYSTEM == "Windows" else "bash"
                job = start_job(data["script"], data.get("shell") or default, data.get("cwd"),
                                data.get("timeout", 1800), data.get("env"))
                return self.send(200, job_state(job, 0, float(data.get("wait", 20))))
            if route == "job":
                return self.send(200, job_state(query["id"], int(query.get("offset", 0)), float(query.get("wait", 20))))
            if route == "stop":
                (WORK / "stop").write_text("1")
                return self.send(200, {"stopping": True})
            if route == "restart":  # the same process again with the files that are there now
                self.send(200, {"restarting": True})
                threading.Thread(target=restart, daemon=True).start()
                return None
            if route == "reload":  # takes over a changed backend without a new runner
                BACKEND = importlib.reload(BACKEND)
                return self.send(200, {"reloaded": BACKEND.__file__})
            if route == "seq":
                with INPUT:
                    return self.send(200, sequence(**data))
            action = getattr(BACKEND, f"do_{route}", None)
            if not action:
                return self.send(404, {"error": f"{KIND} has no {route}"})
            with INPUT:
                return self.send(200, action(**data) or {})
        except Exception as error:  # the caller sees what went wrong, the public log does not
            return self.send(500, {"error": f"{type(error).__name__}: {error}", "trace": traceback.format_exc()[-1500:]})

    def do_GET(self):
        self.handle_request("GET")

    def do_POST(self):
        self.handle_request("POST")


if __name__ == "__main__":
    touch()
    SERVER = ThreadingHTTPServer(("127.0.0.1", int(os.environ.get("DESK_PORT", "8765"))), Handler)
    SERVER.serve_forever()
