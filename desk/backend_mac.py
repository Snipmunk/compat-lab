"""macOS desk: everything visible or typed goes through the compiled helper macdesk (macdesk.swift)."""
import json
import os
import subprocess
import tempfile

from PIL import Image

HELPER = os.environ["DESK_HELPER"]


def _call(*args):
    done = subprocess.run([HELPER, *[str(a) for a in args]], capture_output=True, text=True, timeout=240)
    try:
        value = json.loads(done.stdout.strip().splitlines()[-1])
    except Exception:
        raise RuntimeError(f"macdesk {args[0]}: {done.returncode} {done.stdout[-300:]} {done.stderr[-300:]}")
    if "error" in value:
        raise RuntimeError(value["error"])
    return value


def do_type(text, delay=60, hold=8):
    return _call("type", text, delay)


def do_key(combo, times=1, delay=60):
    return _call("key", combo, times)


def do_mouse(action="click", x=None, y=None, button="left", count=1, x2=None, y2=None, amount=0):
    if action == "drag":
        return _call("mouse", "drag", x, y, x2, y2)
    if action == "scroll":
        if x is not None:
            _call("mouse", "move", x, y)
        return _call("mouse", "scroll", amount)
    if action == "move":
        return _call("mouse", "move", x, y)
    return _call("mouse", "click", x, y, count, *(["right"] if button == "right" else []))


def do_focus(text=True):
    return _call("focus")


def do_windows(all=False):
    rows = _call("windows")["windows"]
    return {"windows": rows if all else [r for r in rows if r["layer"] == 0 or "nip" in str(r["exe"])]}


def do_fields(pid):
    return _call("fields", pid)


def do_activate(pattern):
    return _call("activate", pattern)


def do_clip(set=None):
    return _call("clip", "set", set) if set is not None else _call("clip")


def do_layout(klid="German"):
    return _call("layout", klid)


def shot():
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, "shot.png")
        subprocess.run(["screencapture", "-x", "-m", path], check=True, timeout=30)
        image = Image.open(path)
        image.load()
        width, height = _call("screen")["screen"]  # points, the unit of clicks
        return image if image.width == width else image.resize((width, height))


def info():
    return {**_call("screen"), "os": subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True).stdout.strip()}
