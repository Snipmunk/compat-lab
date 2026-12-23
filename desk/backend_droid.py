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


KEYS = {"enter": 66, "backspace": 67, "delete": 112, "tab": 61, "esc": 111, "space": 62, "home": 122, "end": 123,
        "left": 21, "up": 19, "right": 22, "down": 20, "pgup": 92, "pgdn": 93, "back": 4, "launcher": 3,
        "recents": 187, "menu": 82, "insert": 124, "search": 84}
META = {"shift": 0x41, "alt": 0x12, "ctrl": 0x3000, "meta": 0x30000, "win": 0x30000}


def do_key(combo, times=1, delay=60):
    """ctrl+a, shift+left, enter, back, launcher, recents …"""
    *mods, name = combo.lower().split("+")
    meta = 0
    for mod in mods:
        meta |= META[mod]
    if name in KEYS:
        code = KEYS[name]
    elif len(name) == 1 and name.isalpha():
        code = 29 + ord(name) - ord("a")
    elif len(name) == 1 and name.isdigit():
        code = 7 + int(name)
    else:
        raise ValueError(f"unknown key {name}")
    for _ in range(times):
        helper("key", code=code, meta=meta)
        time.sleep(delay / 1000)
    return {"key": combo, "times": times}


def do_hardtype(text, delay=60):
    """Like an attached keyboard: key events that the soft keyboard only sees as hardware input (US layout)."""
    result = helper("text", text=text, delay=delay)
    return {"typed": len(text) - len(result["missing"]), "missing": result["missing"]}


def tap(x, y, ms=40):
    helper("touch", points=[[x, y]], ms=ms)


def swipe(x, y, x2, y2, ms=400):
    helper("touch", points=[[x, y], [x2, y2]], ms=ms)


# Mouse actions go through "input": the system file picker ignores the helper's injected touches. The helper stays for
# the screen keyboard, where it is quicker.
def do_mouse(action="click", x=None, y=None, button="left", count=1, x2=None, y2=None, amount=0, ms=None):
    """click = tap, button right = long press, drag = swipe, scroll = swipe (amount > 0 shows what is above)."""
    if action == "click":
        for _ in range(count):
            sh(f"input swipe {int(x)} {int(y)} {int(x)} {int(y)} {ms or 800}" if button == "right" or ms
               else f"input tap {int(x)} {int(y)}")
            time.sleep(0.06)
    elif action == "drag":
        sh(f"input swipe {int(x)} {int(y)} {int(x2)} {int(y2)} {ms or 500}")
    elif action == "scroll":
        width, height = info()["screen"]
        x, y = x if x is not None else width // 2, y if y is not None else height // 2
        move = max(-height // 2, min(height // 2, int(amount) * height // 10))
        sh(f"input swipe {x} {y - move // 2} {x} {y + move // 2} {ms or 300}")
    return {}


def do_activate(pattern):
    """Starts an installed app by (part of) its package name."""
    names = [line.split(":", 1)[1] for line in sh("pm list packages").split()]
    hits = [n for n in names if n == pattern] or [n for n in names if pattern in n]
    if not hits:
        raise LookupError(f"no package matches {pattern}")
    sh(f"monkey -p {hits[0]} -c android.intent.category.LAUNCHER 1")
    return {"started": hits[0], "other": hits[1:6]}


# Typing on the screen keyboard. Gboard and HeliBoard describe their keys as accessibility nodes of the keyboard
# window, so the positions are read from the keyboard itself, on every layer.
SPOKEN = {"underline": "_", "Dash": "-", "Plus": "+", "Left parenthesis": "(", "Right parenthesis": ")",
          "slash": "/", "Apostrophe": "'", "Colon": ":", "Semicolon": ";", "Exclamation": "!", "Question mark": "?",
          "Space": " ", "Comma": ",", "Period": ".", "At": "@"}
SWITCHES = {"Shift": "shift", "Symbol keyboard": "symbols", "Symbols": "symbols", "Letter keyboard": "letters",
            "Letters": "letters", "More symbols": "more", "Delete": "backspace"}


def _key_of(name):
    if name.startswith("Capital ") and len(name) == 9:
        return name[-1].upper()
    return SWITCHES.get(name) or SPOKEN.get(name) or (name if len(name) == 1 else None)


def _layer():
    """{key: (x, y)} of what the keyboard shows right now; chars as typed, switches by name."""
    for _ in range(8):  # a keyboard that was just called up or switched needs a moment
        if any(w["type"] == 2 for w in helper("windows")["windows"]):
            break
        time.sleep(0.5)
    for window in helper("nodes")["windows"]:
        if window["type"] != 2:
            continue
        top = window["bounds"][1]
        nodes = [(n.get("desc") or n.get("text"), n.get("id", ""), n["bounds"]) for n in window["nodes"]
                 if (n.get("desc") or n.get("text")) and "input_method_nav" not in n.get("id", "")]
        gboard = [n for n in nodes if "key_pos" in n[1]]
        offset = 0
        if not gboard:  # HeliBoard: key bounds are relative to the key view, which starts below the suggestion strip
            below = [n for n in nodes if n[2][1] < top]
            if below:
                offset = max([n[2][3] for n in nodes if n[2][1] >= top] or [top])
                gboard = below
        keys = {}
        for name, _, (left, upper, right, lower) in gboard:
            if _key_of(name):
                keys[_key_of(name)] = ((left + right) // 2, (upper + lower) // 2 + offset)
        if keys:
            return keys
        raise LookupError("this keyboard does not describe its keys (only Gboard and HeliBoard are supported)")
    raise LookupError("no screen keyboard is shown; tap into a text field first")


def do_type(text, delay=60):
    """Taps the text on the screen keyboard, so composing, autocorrection and suggestions happen as for a person."""
    ime = sh("settings get secure default_input_method").strip()
    keys, missing = None, []
    for char in text:
        for _ in range(4):
            keys = keys or _layer()
            if char in keys:
                tap(*keys[char])
                # capitals, punctuation and space may change the layer (auto shift, back to letters)
                if not char.islower() or any(k.isupper() for k in keys if len(k) == 1):
                    keys = None
                break
            if char == "\n":
                do_key("enter")
                keys = None
                break
            if char.isalpha() and char.swapcase() in keys:
                switch = "shift"
            elif char.isalpha() and "letters" in keys:
                switch = "letters"
            elif "symbols" in keys:
                switch = "symbols"
            else:
                switch = "more" if "more" in keys else "letters"
            if switch not in keys:
                missing.append(char)
                break
            tap(*keys[switch])
            keys = None
            time.sleep(0.25)
        else:
            missing.append(char)
            keys = None
        time.sleep(delay / 1000)
    return {"typed": len(text) - len(missing), "missing": missing, "keyboard": ime.split("/")[0]}
