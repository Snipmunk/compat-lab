"""Android desk: one emulator on a Linux runner. Looking and reading go through adb and the on-device helper
(droidhelper/), which never unbinds accessibility services; typing uses the on-screen keyboard."""
import io
import json
import os
import socket
import subprocess
import time
from pathlib import Path

from PIL import Image

WORK = Path(os.environ.get("RUNNER_TEMP", "/tmp")) / "desk" / "droid"
os.environ["PATH"] = os.pathsep.join([f"{os.environ['ANDROID_HOME']}/platform-tools", os.environ["PATH"]])
PORT = 8766


def adb(*args, binary=False, input=None, timeout=60):
    done = subprocess.run(["adb", *args], capture_output=True, input=input, timeout=timeout)
    if done.returncode:
        raise OSError(f"adb {args[:3]}: {done.stderr.decode(errors='replace')[:300]}")
    return done.stdout if binary else done.stdout.decode(errors="replace")


def sh(command, timeout=60):
    return adb("shell", command, timeout=timeout)


def _ask(request, timeout=30):
    with socket.create_connection(("127.0.0.1", PORT), timeout) as link:
        link.sendall((json.dumps(request) + "\n").encode())
        data = b""
        while not data.endswith(b"\n"):
            part = link.recv(1 << 16)
            if not part:
                raise OSError("helper closed")
            data += part
    return json.loads(data)


def start_helper():
    adb("forward", f"tcp:{PORT}", "localabstract:labdesk")
    subprocess.Popen("adb shell am instrument -w lab.desk/.Helper", shell=True, start_new_session=True,
                     stdin=subprocess.DEVNULL, stdout=open(WORK / "helper.log", "ab"), stderr=subprocess.STDOUT)
    for _ in range(100):
        time.sleep(0.1)
        try:
            return _ask({"do": "ping"}, 3)
        except (OSError, ValueError):
            pass
    raise OSError("helper does not answer")


def helper(do, **request):
    try:
        answer = _ask({"do": do, **request})
    except (OSError, ValueError):
        start_helper()
        answer = _ask({"do": do, **request})
    if "error" in answer:
        raise OSError(answer["error"])
    return answer


def state():
    path = WORK / "state"
    return path.read_text().strip() if path.exists() else "unknown"


def shot():
    return Image.open(io.BytesIO(adb("exec-out", "screencap", "-p", binary=True))).convert("RGB")


def info():
    result = {"state": state()}
    if result["state"] == "ready":
        size = sh("wm size").split(":")[-1].strip()
        result.update(screen=[int(n) for n in size.split("x")], api=int(sh("getprop ro.build.version.sdk")),
                      ime=sh("settings get secure default_input_method").strip(),
                      accessibility=sh("settings get secure enabled_accessibility_services").strip())
    return result


def do_nodes():
    """Every visible window with its nodes, including the keyboard and accessibility overlays."""
    return helper("nodes")


def do_focus(text=True):
    return helper("focus")


def do_windows(all=False):
    rows = [{"exe": w["pkg"], "title": w["title"], "rect": w["bounds"], "front": w["focused"],
             "type": {1: "app", 2: "keyboard", 3: "system", 4: "overlay", 5: "divider"}.get(w["type"], w["type"])}
            for w in helper("windows")["windows"]]
    top = sh("dumpsys activity activities | grep -m1 -E 'topResumedActivity|mResumedActivity' || true").strip()
    return {"windows": rows, "activity": top.split(" u0 ")[-1].split()[0] if " u0 " in top else top}


def do_clip(set=None):
    return helper("clip", **({} if set is None else {"set": set}))
