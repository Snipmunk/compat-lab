"""Linux desktop in a QEMU/KVM machine: keyboard, mouse and screen through QMP (like real hardware), everything that
needs the graphical session (focused field, clipboard, windows, commands, files) through SSH into the guest."""
import json
import os
import select
import shlex
import subprocess
import tempfile
import threading
import time
from pathlib import Path

from PIL import Image

from vm_qmp import Qmp

WORK = Path(os.environ.get("DESK_WORK") or Path(os.environ.get("RUNNER_TEMP", tempfile.gettempdir())) / "desk")
VM = WORK / "vm"
WIDTH, HEIGHT = 1600, 900
SSH = ["ssh", "-q", "-i", str(VM / "key"), "-p", "2222", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
       "-o", "ConnectTimeout=5", "-o", "ControlMaster=auto", "-o", f"ControlPath={VM}/ssh-%C", "-o", "ControlPersist=60",
       "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=4", "tester@127.0.0.1"]
MONITOR = threading.Lock()  # QEMU takes one monitor client at a time

# German layout: character -> (QEMU key code, modifiers). Key codes name the physical key by its US label.
CHARS = {}


def _row(keys, plain, shifted, altgr=""):
    for i, key in enumerate(keys):
        for chars, mods in ((plain, ()), (shifted, ("shift",)), (altgr, ("alt_r",))):
            if i < len(chars) and chars[i] != "\0":
                CHARS.setdefault(chars[i], (key, mods))


_row(["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"], "1234567890", "!\"§$%&/()=", "\0²³\0\0\0{[]}")
_row("q w e r t y u i o p".split(), "qwertzuiop", "QWERTZUIOP", "@\0€")
_row("a s d f g h j k l".split(), "asdfghjkl", "ASDFGHJKL")
_row("z x c v b n m".split(), "yxcvbnm", "YXCVBNM", "\0\0\0\0\0\0µ")
_row(["minus", "bracket_left", "bracket_right", "semicolon", "apostrophe", "backslash", "less", "comma", "dot", "slash"],
     "ßü+öä#<,.-", "?Ü*ÖÄ'>;:_", "\\\0~\0\0\0|")
_row(["grave_accent"], "\0", "°")
CHARS.update({" ": ("spc", ()), "\n": ("ret", ()), "\t": ("tab", ())})
# Dead keys: the accent alone needs a space after it, on a letter it composes.
DEAD = {"^": ("grave_accent", ()), "´": ("equal", ()), "`": ("equal", ("shift",))}
for accent, mapping in (("^", "âaêeîiôoûuÂAÊEÎIÔOÛU"), ("´", "áaéeíióoúuýyÁAÉEÍIÓOÚUÝY"), ("`", "àaèeìiòoùuÀAÈEÌIÒOÙU")):
    for composed, base in zip(mapping[::2], mapping[1::2]):
        CHARS.setdefault(composed, (accent, base))

NAMED = {"ctrl": "ctrl", "shift": "shift", "alt": "alt", "altgr": "alt_r", "win": "meta_l", "super": "meta_l", "meta": "meta_l",
         "cmd": "meta_l", "enter": "ret", "tab": "tab", "esc": "esc", "backspace": "backspace", "delete": "delete",
         "insert": "insert", "home": "home", "end": "end", "pgup": "pgup", "pgdn": "pgdn", "left": "left", "up": "up",
         "right": "right", "down": "down", "space": "spc", "capslock": "caps_lock", "apps": "compose", "menu": "compose",
         "print": "print", "plus": "bracket_right", "minus": "slash"}
NAMED.update({f"f{i}": f"f{i}" for i in range(1, 13)})


def _qmp(commands):
    with MONITOR, Qmp(VM / "qmp.sock") as qmp:
        return [qmp.command(name, **arguments) for name, arguments in commands]


def _key(qmp, code, down):
    qmp.command("input-send-event", events=[{"type": "key", "data": {"down": down, "key": {"type": "qcode", "data": code}}}])


def _tap(qmp, code, mods, hold):
    for mod in mods:
        _key(qmp, mod, True)
        time.sleep(0.004)
    _key(qmp, code, True)
    time.sleep(hold / 1000)
    _key(qmp, code, False)
    for mod in reversed(mods):
        time.sleep(0.004)
        _key(qmp, mod, False)


def do_type(text, delay=60, hold=8):
    """Types on the German layout. Characters without a key on it are left out and reported in `packets`."""
    packets = ""
    with MONITOR, Qmp(VM / "qmp.sock") as qmp:
        for char in text:
            found = CHARS.get(char)
            if char in DEAD:
                _tap(qmp, *DEAD[char], hold)
                time.sleep(0.01)
                _tap(qmp, "spc", (), hold)
            elif found is None:
                packets += char
                continue
            elif found[0] in DEAD:
                _tap(qmp, *DEAD[found[0]], hold)
                time.sleep(0.01)
                _tap(qmp, *CHARS[found[1]], hold)
            else:
                _tap(qmp, found[0], found[1], hold)
            time.sleep(max(0, delay - hold) / 1000)
    return {"typed": len(text) - len(packets), "packets": packets}


def do_key(combo, times=1, delay=60):
    codes = []
    for name in combo.split("+"):
        low = name.lower()
        if low in NAMED:
            codes.append(NAMED[low])
        elif low in CHARS:
            codes.append(CHARS[low][0])
        else:
            raise ValueError(f"unknown key {name}")
    with MONITOR, Qmp(VM / "qmp.sock") as qmp:
        for _ in range(times):
            for code in codes:
                _key(qmp, code, True)
                time.sleep(0.01)
            for code in reversed(codes):
                _key(qmp, code, False)
                time.sleep(0.01)
            time.sleep(delay / 1000)
    return {"key": combo, "times": times}


def do_mouse(action="click", x=None, y=None, button="left", count=1, x2=None, y2=None, amount=0):
    with MONITOR, Qmp(VM / "qmp.sock") as qmp:
        def send(*events):
            qmp.command("input-send-event", events=list(events))

        def move(px, py):
            send(*({"type": "abs", "data": {"axis": axis, "value": min(32767, max(0, int(value * 32767 / (size - 1))))}}
                   for axis, value, size in (("x", px, WIDTH), ("y", py, HEIGHT))))

        def press(name, down):
            send({"type": "btn", "data": {"down": down, "button": name}})

        if x is not None:
            move(x, y)
            time.sleep(0.05)
        if action == "click":
            for _ in range(count):
                press(button, True)
                time.sleep(0.03)
                press(button, False)
                time.sleep(0.06)
        elif action == "drag":
            press(button, True)
            for step in range(1, 11):
                move(x + (x2 - x) * step / 10, y + (y2 - y) * step / 10)
                time.sleep(0.03)
            press(button, False)
        elif action == "scroll":
            wheel = "wheel-up" if amount > 0 else "wheel-down"
            for _ in range(abs(int(amount))):
                press(wheel, True)
                press(wheel, False)
                time.sleep(0.03)
    return {}


def shot():
    path = VM / "screen.png"
    _qmp([("screendump", {"filename": str(path), "format": "png"})])
    image = Image.open(path)
    image.load()
    return image


# --- inside the guest ---------------------------------------------------------------------------------------------

AGENT = None
AGENT_LOCK = threading.Lock()


def _agent(command, timeout=20, **arguments):
    """One long-running helper in the graphical session, so reading the focused field takes milliseconds."""
    global AGENT
    with AGENT_LOCK:
        if AGENT is None or AGENT.poll() is not None:
            AGENT = subprocess.Popen(SSH + ["desk-session python3 -u /usr/local/lib/desk/agent.py"], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)
        AGENT.stdin.write(json.dumps({"cmd": command, "args": arguments}).encode() + b"\n")
        line, until = b"", time.time() + timeout
        while not line.endswith(b"\n"):
            if not select.select([AGENT.stdout], [], [], max(0, until - time.time()))[0]:
                AGENT.kill()
                raise TimeoutError(f"guest helper did not answer {command}")
            part = AGENT.stdout.read(65536)
            if not part:
                AGENT = None
                raise OSError("guest helper ended (machine not ready or rebooting?)")
            line += part
    answer = json.loads(line)
    if "error" in answer:
        raise RuntimeError(answer["error"])
    return answer["result"]


def do_focus(text=True):
    return _agent("focus", text=text)


def do_clip(set=None):
    return _agent("clip", set=set)


def do_windows(all=False):
    return _agent("windows", all=all)


def do_activate(pattern):
    return _agent("activate", pattern=pattern)


def command(path, shell, cwd, env):
    """The command line that runs an uploaded script inside the guest, as the person logged in at the screen."""
    name = f"/tmp/desk-{path.name}"
    run = "python3" if shell == "py" else "bash"
    exports = "".join(f"export {key}={shlex.quote(str(value))}; " for key, value in env.items())
    change = f"cd {shlex.quote(cwd)} && " if cwd else ""
    remote = f"cat > {name} && {exports}{change}desk-session {run} {name} </dev/null"
    return ["bash", "-c", f"{shlex.join(SSH + [remote])} < {shlex.quote(str(path))}"]


def _guest(remote, data=None):
    done = subprocess.run(SSH + [remote], input=data, capture_output=True, timeout=90)
    if done.returncode:
        raise OSError(done.stderr.decode("utf-8", "replace")[-300:] or f"guest command failed ({done.returncode})")
    return done.stdout


def _path(path):
    return shlex.quote("/home/tester/" + path[2:] if path.startswith("~/") else path)


def put(path, data):
    target = _path(path)
    _guest(f'mkdir -p "$(dirname {target})" && cat > {target}', data)
    return {"path": path, "bytes": len(data)}


def get(path):
    return _guest(f"cat {_path(path)}")


def info():
    def read(name):
        try:
            return (VM / name).read_text().strip()
        except OSError:
            return ""

    return {"screen": [WIDTH, HEIGHT], "vm": read("state"), "what": read("what")}
