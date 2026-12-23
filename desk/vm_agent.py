"""Helper inside the guest's graphical session: reads one JSON command per line, answers one JSON line."""
import json
import os
import re
import subprocess
import sys

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi  # noqa: E402

Atspi.set_timeout(800, 2000)
X11 = os.environ.get("XDG_SESSION_TYPE") == "x11" or not os.environ.get("WAYLAND_DISPLAY")
SKIP = {"gnome-shell", "ibus-x11", "ibus-extension-gtk3", "gsd-media-keys", "mutter-x11-frames", "xdg-desktop-portal-gtk"}
TOPS = {"frame", "dialog", "window", "file chooser", "alert"}


def safe(call, default=None):
    try:
        return call()
    except Exception:
        return default


def children(node):
    for i in range(min(safe(node.get_child_count, 0), 300)):
        child = safe(lambda: node.get_child_at_index(i))
        if child is not None:
            yield child


def has(node, state):
    return safe(lambda: node.get_state_set().contains(state), False)


def apps():
    desktop = Atspi.get_desktop(0)
    safe(desktop.clear_cache)
    for app in children(desktop):
        safe(app.clear_cache)
        name = safe(app.get_name, "") or ""
        if name not in SKIP:
            yield name, app


def tops():
    for name, app in apps():
        for top in children(app):
            if safe(top.get_role_name) in TOPS:
                yield name, top


def find_focused(node, budget):
    budget[0] -= 1
    if budget[0] < 0:
        return None
    safe(node.clear_cache_single)
    if has(node, Atspi.StateType.FOCUSED) and safe(node.get_role_name) not in TOPS:
        return node
    if safe(node.get_role_name) != "application" and not has(node, Atspi.StateType.SHOWING) and safe(node.get_role_name) not in TOPS:
        return None
    for child in children(node):
        found = find_focused(child, budget)
        if found is not None:
            return found
    return None


def text_of(node):
    if safe(node.get_text_iface) is None:
        return None
    count = safe(lambda: Atspi.Text.get_character_count(node), 0)
    value = safe(lambda: Atspi.Text.get_text(node, 0, min(count, 20000)), None)
    if value and "￼" in value:  # rich editors keep paragraphs as embedded objects
        parts = iter([text_of(child) or "" for child in children(node)])
        value = re.sub("￼", lambda _: next(parts, ""), value)
    return value


def focus(text=True):
    ordered = sorted(tops(), key=lambda row: not has(row[1], Atspi.StateType.ACTIVE))
    for app, top in ordered:
        node = find_focused(top, [4000])
        if node is None:
            continue
        result = {"role": safe(node.get_role_name), "name": (safe(node.get_name) or "")[:200], "app": app,
                  "window": safe(top.get_name), "active": has(top, Atspi.StateType.ACTIVE),
                  "password": safe(node.get_role_name) == "password text"}
        if text:
            result["text"] = text_of(node)
        return result
    return {"role": None, "hint": "no element with focus over AT-SPI (program without accessibility?)"}


def windows(all=False):
    rows = []
    for app, top in tops():
        if not all and not has(top, Atspi.StateType.SHOWING):
            continue
        box = safe(lambda: top.get_component_iface() and Atspi.Component.get_extents(top, Atspi.CoordType.SCREEN))
        rows.append({"exe": app, "title": safe(top.get_name) or "", "front": has(top, Atspi.StateType.ACTIVE),
                     "rect": [box.x, box.y, box.x + box.width, box.y + box.height] if box else None})
    if X11:
        listed = subprocess.run(["wmctrl", "-lpGx"], capture_output=True, text=True).stdout.splitlines()
        rows = [{"exe": f[7], "title": " ".join(f[9:]), "front": False,
                 "rect": [int(f[3]), int(f[4]), int(f[3]) + int(f[5]), int(f[4]) + int(f[6])]}
                for f in (line.split() for line in listed) if len(f) > 8]
    return {"windows": rows, "note": None if X11 else "Wayland: list and rect come from AT-SPI and may be incomplete"}


def activate(pattern):
    if X11:
        for row in windows()["windows"]:
            if re.search(pattern, row["title"], re.I) or re.search(pattern, row["exe"], re.I):
                done = subprocess.run(["wmctrl", "-a", row["title"]]).returncode == 0
                return {"front": done, **row}
        raise LookupError(f"no window matches {pattern}")
    if "KDE" in os.environ.get("XDG_CURRENT_DESKTOP", ""):
        script = f"""const re = new RegExp({json.dumps(pattern)}, "i");
for (const w of workspace.windowList()) if (re.test(w.caption) || re.test(w.resourceClass)) {{ workspace.activeWindow = w; break; }}"""
        path = f"{os.environ['XDG_RUNTIME_DIR']}/desk-activate.js"
        with open(path, "w") as handle:
            handle.write(script)

        def call(*arguments):
            return subprocess.run(["gdbus", "call", "--session", "--dest", "org.kde.KWin", "--object-path", *arguments],
                                  capture_output=True, text=True, timeout=10).stdout

        number = re.search(r"-?\d+", call("/Scripting", "--method", "org.kde.kwin.Scripting.loadScript", path, "desk-activate")).group()
        call(f"/Scripting/Script{number}", "--method", "org.kde.kwin.Script.run")
        call("/Scripting", "--method", "org.kde.kwin.Scripting.unloadScript", "desk-activate")
        return {"asked": pattern}
    raise RuntimeError("this Wayland desktop lets no program raise windows; click on it or use the dock")


def clip(set=None):
    if set is not None:
        command = ["xclip", "-selection", "clipboard"] if X11 else ["wl-copy"]
        subprocess.run(command, input=set.encode(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=8, check=True)
        return {"set": len(set)}
    command = ["xclip", "-o", "-selection", "clipboard"] if X11 else ["wl-paste", "-n", "-t", "text"]
    done = subprocess.run(command, capture_output=True, timeout=8)
    return {"text": done.stdout.decode("utf-8", "replace") if done.returncode == 0 else None}


for line in sys.stdin:
    try:
        request = json.loads(line)
        answer = {"result": {"focus": focus, "windows": windows, "activate": activate, "clip": clip}[request["cmd"]](**request["args"])}
    except Exception as error:
        answer = {"error": f"{type(error).__name__}: {error}"}
    print(json.dumps(answer, ensure_ascii=False), flush=True)
