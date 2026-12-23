"""Keeps a desk reachable: tunnel ways that need no account, side by side; a dead one is replaced by a new one.

The addresses that work right now are in urls.json (best first); the control server passes them on with every answer. When all known
ones changed at once, the caller finds the new ones in a message box: topic DESK_BOX on ntfy.sh, signed with DESK_SIGN, both derived
from the lab token. Usage: python tunnel.py WORKDIR [PORT]
"""
import hashlib
import hmac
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
       "-o", "ServerAliveInterval=20", "-o", "ServerAliveCountMax=3", "-o", "ExitOnForwardFailure=yes"]
WAYS = {  # in order of preference: command, address pattern, first and longest pause between attempts
    "srv.us": ([*SSH, "-i", str(WORK / "key"), "-o", "IdentitiesOnly=yes", "-R", f"1:127.0.0.1:{PORT}", "srv.us"], r"https://[a-z0-9]+\.srv\.us", 4, 240),   # address follows from the key: it stays
    "cloudflare": ([str(WORK / ("cloudflared.exe" if WINDOWS else "cloudflared")), "tunnel", "--no-autoupdate", "--protocol", "http2", "--url", f"http://127.0.0.1:{PORT}"],
                   r"https://[a-z0-9-]+\.trycloudflare\.com", 120, 3600),   # often without a DNS record, and too many attempts are refused
    "serveo": ([*SSH, "-R", f"80:127.0.0.1:{PORT}", "serveo.net"], r"https://[a-z0-9.-]+\.serveousercontent\.com", 4, 240),   # a new address every quarter of an hour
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
        before = [ALIVE[w] for w in WAYS if w in ALIVE]
        ALIVE.pop(way, None)
        if url:
            ALIVE[way] = url
        now = [ALIVE[w] for w in WAYS if w in ALIVE]
        draft = WORK / "urls.new"
        draft.write_text(json.dumps(now))
        draft.replace(WORK / "urls.json")
        if now and now != before and os.environ.get("DESK_BOX"):
            text = json.dumps(now)
            sign = hmac.new(os.environ["DESK_SIGN"].encode(), text.encode(), hashlib.sha256).hexdigest()
            subprocess.run(["curl", "-s", "-o", os.devnull, "-m", "10", "-d", f"{sign} {text}", "https://ntfy.sh/" + os.environ["DESK_BOX"]], stdin=subprocess.DEVNULL, **QUIET)


def make_key():
    if (WORK / "key").exists():
        return
    subprocess.run([str(Path(SSH[0]).with_name("ssh-keygen" + (".exe" if WINDOWS else ""))), "-q", "-t", "ed25519", "-N", "", "-C", "desk", "-f", str(WORK / "key")], stdin=subprocess.DEVNULL, **QUIET)
    if WINDOWS:   # ssh refuses a key others may read
        subprocess.run(["icacls", str(WORK / "key"), "/inheritance:r", "/grant:r", os.environ.get("USERNAME", "runneradmin") + ":F"], capture_output=True, **QUIET)


def keep(way):
    command, pattern, first, longest = WAYS[way]
    pause = first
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
                misses, pause = 0, first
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
        pause = min(pause * 2, longest)


if __name__ == "__main__":
    publish("", None)
    make_key()
    for name in WAYS:
        threading.Thread(target=keep, args=(name,), daemon=True).start()
    while True:
        time.sleep(3600)
