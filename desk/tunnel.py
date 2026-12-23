"""Keeps a desk reachable: three tunnel ways that need no account, side by side; a dead one is replaced by a new one.

The addresses that work right now are in urls.json (best first); the control server passes them on with every answer.
Usage: python tunnel.py WORKDIR [PORT]
"""
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

WORK = Path(sys.argv[1])
PORT = sys.argv[2] if len(sys.argv) > 2 else "8765"
WINDOWS = os.name == "nt"
QUIET = {"creationflags": 0x08000000} if WINDOWS else {"start_new_session": True}
SSH = [shutil.which("ssh") or r"C:\Program Files\Git\usr\bin\ssh.exe", "-T", "-o", "StrictHostKeyChecking=accept-new", "-o", f"UserKnownHostsFile={WORK / 'known_hosts'}",
       "-o", "ServerAliveInterval=20", "-o", "ServerAliveCountMax=3", "-o", "ExitOnForwardFailure=yes", "-R", f"80:127.0.0.1:{PORT}"]
WAYS = {  # in order of preference
    "cloudflare": ([str(WORK / ("cloudflared.exe" if WINDOWS else "cloudflared")), "tunnel", "--no-autoupdate", "--protocol", "http2", "--url", f"http://127.0.0.1:{PORT}"],
                   r"https://[a-z0-9-]+\.trycloudflare\.com"),
    "serveo": ([*SSH, "serveo.net"], r"https://[a-z0-9.-]+\.serveousercontent\.com"),
    "localhost.run": ([*SSH, "nokey@localhost.run"], r"https://[a-z0-9-]+(?:\.app)?\.lhr\.life"),
}
ALIVE, LOCK = {}, threading.Lock()


def reach(url):
    """401 = our own server answered through the public address: the whole way works. Every Cloudflare quick tunnel sits on the
    same two addresses, so no resolver is asked there: resolvers remember "no such name" for minutes. 530 = no DNS record."""
    host = url.split("//")[1]
    code = "000"
    for edge in ("104.16.230.132", "104.16.231.132") if "trycloudflare" in host else (None,):
        done = subprocess.run(["curl", "-s", "-o", os.devnull, "-m", "15", "-w", "%{http_code}", *(["--resolve", f"{host}:443:{edge}"] if edge else []), url + "/ping"],
                              capture_output=True, text=True, stdin=subprocess.DEVNULL, **QUIET)
        code = done.stdout.strip() or "000"
        if code != "000":
            break
    return code


def publish(way, url):
    with LOCK:
        ALIVE.pop(way, None)
        if url:
            ALIVE[way] = url
        draft = WORK / "urls.new"
        draft.write_text(json.dumps([ALIVE[w] for w in WAYS if w in ALIVE]))
        draft.replace(WORK / "urls.json")


def keep(way):
    command, pattern = WAYS[way]
    pause = 4
    for number in range(1, 10_000):
        path = WORK / f"tunnel-{way}.log"
        with open(path, "wb") as log:
            process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=log, stderr=subprocess.STDOUT, **QUIET)
        began, url, misses, code = time.time(), None, 0, "no address"
        while process.poll() is None:
            found = re.findall(pattern, path.read_text("utf-8", "replace"))   # the last one counts: one provider changes names on the way
            if not found:
                if time.time() - began > 40:
                    break
                time.sleep(1)
                continue
            code = reach(found[-1])
            if code == "401":
                misses, pause = 0, 4
                if url != found[-1]:
                    url = found[-1]
                    publish(way, url)
                    print(f"{way}: works after {time.time() - began:.0f} s (attempt {number})", flush=True)
                time.sleep(25)
                continue
            misses += 1
            if misses >= (4 if url else 7):   # a tunnel without a name does not get one later (measured: none in four minutes)
                break
            time.sleep(3)
        publish(way, None)
        print(f"{way}: attempt {number} over (last code {code}, process {process.poll()})", flush=True)
        process.kill()
        time.sleep(pause)
        pause = min(pause * 2, 240)


if __name__ == "__main__":
    publish("", None)
    for name in WAYS:
        threading.Thread(target=keep, args=(name,), daemon=True).start()
    while True:
        time.sleep(3600)
