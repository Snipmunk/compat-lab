"""Windows desk: keyboard and mouse through SendInput with real virtual keys of the active layout, screen through GDI."""
import ctypes
import re
import time
from ctypes import wintypes as w

from PIL import ImageGrab

user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
try:
    user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))
except Exception:
    pass

PTR = ctypes.c_size_t


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [("wVk", w.WORD), ("wScan", w.WORD), ("dwFlags", w.DWORD), ("time", w.DWORD), ("dwExtraInfo", PTR)]


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [("dx", w.LONG), ("dy", w.LONG), ("mouseData", w.DWORD), ("dwFlags", w.DWORD), ("time", w.DWORD),
                ("dwExtraInfo", PTR)]


class UNION(ctypes.Union):
    _fields_ = [("ki", KEYBDINPUT), ("mi", MOUSEINPUT)]


class INPUT(ctypes.Structure):
    _fields_ = [("type", w.DWORD), ("u", UNION)]


user32.SendInput.argtypes = [w.UINT, ctypes.POINTER(INPUT), ctypes.c_int]
user32.GetKeyboardLayout.restype = ctypes.c_void_p
user32.VkKeyScanExW.argtypes = [w.WCHAR, ctypes.c_void_p]
user32.VkKeyScanExW.restype = ctypes.c_short
user32.MapVirtualKeyExW.argtypes = [w.UINT, w.UINT, ctypes.c_void_p]
user32.GetForegroundWindow.restype = w.HWND
user32.LoadKeyboardLayoutW.restype = ctypes.c_void_p
user32.PostMessageW.argtypes = [w.HWND, w.UINT, w.WPARAM, ctypes.c_void_p]

VK = {"ctrl": 0xA2, "shift": 0xA0, "alt": 0xA4, "altgr": 0xA5, "win": 0x5B, "enter": 0x0D, "tab": 0x09, "esc": 0x1B,
      "backspace": 0x08, "delete": 0x2E, "insert": 0x2D, "home": 0x24, "end": 0x23, "pgup": 0x21, "pgdn": 0x22,
      "left": 0x25, "up": 0x26, "right": 0x27, "down": 0x28, "space": 0x20, "capslock": 0x14, "apps": 0x5D}
VK.update({f"f{i}": 0x6F + i for i in range(1, 13)})
EXTENDED = {0x2D, 0x2E, 0x24, 0x23, 0x21, 0x22, 0x25, 0x26, 0x27, 0x28, 0x5B, 0x5D, 0xA5}


def _layout():
    thread = user32.GetWindowThreadProcessId(user32.GetForegroundWindow(), None)
    return user32.GetKeyboardLayout(thread)


def _send(event):
    if user32.SendInput(1, ctypes.byref(event), ctypes.sizeof(INPUT)) != 1:
        raise ctypes.WinError(ctypes.get_last_error())


def _key(vk, down):
    scan = user32.MapVirtualKeyExW(vk, 0, _layout())
    flags = (0 if down else 2) | (1 if vk in EXTENDED else 0)
    _send(INPUT(1, UNION(ki=KEYBDINPUT(vk, scan, flags, 0, 0))))


def _packet(unit, down):
    _send(INPUT(1, UNION(ki=KEYBDINPUT(0, unit, 4 | (0 if down else 2), 0, 0))))


def do_type(text, delay=60, hold=8):
    """Types like a hand on the active layout. Characters without a key on it go as Unicode packets and are reported."""
    packets = ""
    for char in text:
        if char in "\n\t":
            code = 0x0D if char == "\n" else 0x09
            mods = []
        else:
            found = user32.VkKeyScanExW(char, _layout()) if ord(char) < 0x10000 else -1
            if found == -1:
                packets += char
                raw = char.encode("utf-16-le")
                for i in range(0, len(raw), 2):
                    unit = int.from_bytes(raw[i:i + 2], "little")
                    _packet(unit, True)
                    _packet(unit, False)
                time.sleep(delay / 1000)
                continue
            code, state = found & 0xFF, (found >> 8) & 0xFF
            mods = [0xA2, 0xA5] if state & 6 == 6 else ([0xA0] if state & 1 else []) + ([0xA2] if state & 2 else [])
            if state & 6 == 6 and state & 1:
                mods = [0xA0] + mods
        for mod in mods:
            _key(mod, True)
        _key(code, True)
        time.sleep(hold / 1000)
        _key(code, False)
        for mod in reversed(mods):
            _key(mod, False)
        time.sleep(max(0, delay - hold) / 1000)
    return {"typed": len(text), "packets": packets}


def do_key(combo, times=1, delay=60):
    codes = []
    for name in combo.lower().split("+"):
        if name in VK:
            codes.append(VK[name])
        else:
            found = user32.VkKeyScanExW(name, _layout())
            if found == -1:
                raise ValueError(f"unknown key {name}")
            codes.append(found & 0xFF)
    for _ in range(times):
        for code in codes:
            _key(code, True)
            time.sleep(0.01)
        for code in reversed(codes):
            _key(code, False)
            time.sleep(0.01)
        time.sleep(delay / 1000)
    return {"key": combo, "times": times}


def _mouse(flags, x=None, y=None, data=0):
    dx = dy = 0
    if x is not None:
        width, height = user32.GetSystemMetrics(0), user32.GetSystemMetrics(1)
        dx, dy = int(x * 65535 / (width - 1)), int(y * 65535 / (height - 1))
        flags |= 0x8000 | 0x0001
    _send(INPUT(0, UNION(mi=MOUSEINPUT(dx, dy, data & 0xFFFFFFFF, flags, 0, 0))))


def do_mouse(action="click", x=None, y=None, button="left", count=1, x2=None, y2=None, amount=0):
    down, up = {"left": (2, 4), "right": (8, 16), "middle": (32, 64)}[button]
    if x is not None:
        _mouse(0, x, y)
        time.sleep(0.05)
    if action == "click":
        for _ in range(count):
            _mouse(down)
            time.sleep(0.03)
            _mouse(up)
            time.sleep(0.06)
    elif action == "drag":
        _mouse(down)
        for step in range(1, 11):
            _mouse(0, x + (x2 - x) * step / 10, y + (y2 - y) * step / 10)
            time.sleep(0.03)
        _mouse(up)
    elif action == "scroll":
        _mouse(0x0800, data=int(amount) * 120)
    return {}


def shot():
    return ImageGrab.grab(include_layered_windows=True)


def _windows():
    found = []
    proto = ctypes.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)

    def each(hwnd, _):
        if user32.IsWindowVisible(hwnd):
            length = user32.GetWindowTextLengthW(hwnd)
            title = ctypes.create_unicode_buffer(length + 1)
            user32.GetWindowTextW(hwnd, title, length + 1)
            name = ctypes.create_unicode_buffer(256)
            user32.GetClassNameW(hwnd, name, 256)
            pid = w.DWORD()
            user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
            rect = w.RECT()
            user32.GetWindowRect(hwnd, ctypes.byref(rect))
            found.append({"hwnd": hwnd, "title": title.value, "class": name.value, "pid": pid.value,
                          "exe": _exe(pid.value), "rect": [rect.left, rect.top, rect.right, rect.bottom]})
        return True

    user32.EnumWindows(proto(each), 0)
    return found


def _exe(pid):
    handle = kernel32.OpenProcess(0x1000, False, pid)
    if not handle:
        return ""
    buffer, size = ctypes.create_unicode_buffer(1024), w.DWORD(1024)
    kernel32.QueryFullProcessImageNameW(handle, 0, buffer, ctypes.byref(size))
    kernel32.CloseHandle(handle)
    return buffer.value.rsplit("\\", 1)[-1]


def do_windows(all=False):
    front = user32.GetForegroundWindow()
    rows = [r for r in _windows() if all or (r["title"] and r["class"] not in ("Progman", "Shell_TrayWnd"))]
    for row in rows:
        row["front"] = row["hwnd"] == front
    return {"windows": rows}


def do_activate(pattern):
    """Brings a window to the front the way a click would (Alt tap first; the foreground lock itself stays as on a user's PC)."""
    for row in _windows():
        if row["title"] and (re.search(pattern, row["title"], re.I) or re.search(pattern, row["exe"], re.I)):
            hwnd = row["hwnd"]
            if user32.IsIconic(hwnd):
                user32.ShowWindow(hwnd, 9)
            for _ in range(5):
                if user32.GetForegroundWindow() == hwnd:
                    break
                _key(0xA4, True)
                user32.SetForegroundWindow(hwnd)
                _key(0xA4, False)
                time.sleep(0.2)
            return {"front": user32.GetForegroundWindow() == hwnd, **row}
    raise LookupError(f"no window matches {pattern}")


def do_focus(text=True):
    """The focused element as UI Automation sees it."""
    import uiautomation as auto
    with auto.UIAutomationInitializerInThread():
        control = auto.GetFocusedControl()
        if not control:
            return {"role": None}
        rect = control.BoundingRectangle
        result = {"role": control.ControlTypeName, "name": control.Name[:200], "class": control.ClassName,
                  "id": control.AutomationId, "pid": control.ProcessId, "exe": _exe(control.ProcessId),
                  "password": control.Element.CurrentIsPassword == 1,
                  "rect": [rect.left, rect.top, rect.right, rect.bottom]}
        if text:
            value = None
            try:
                value = control.GetPattern(auto.PatternId.ValuePattern).Value
            except Exception:
                pass
            if not value:
                try:
                    value = control.GetPattern(auto.PatternId.TextPattern).DocumentRange.GetText(-1)
                except Exception:
                    pass
            result["text"] = value[:20000] if value else value
        return result


def do_clip(set=None):
    """Reads or sets the clipboard text."""
    user32.GetClipboardData.restype = ctypes.c_void_p
    user32.SetClipboardData.argtypes = [w.UINT, ctypes.c_void_p]
    kernel32.GlobalLock.restype = ctypes.c_void_p
    kernel32.GlobalLock.argtypes = [ctypes.c_void_p]
    kernel32.GlobalUnlock.argtypes = [ctypes.c_void_p]
    kernel32.GlobalAlloc.restype = ctypes.c_void_p
    kernel32.GlobalAlloc.argtypes = [w.UINT, ctypes.c_size_t]
    for _ in range(40):
        if user32.OpenClipboard(None):
            break
        time.sleep(0.05)
    else:
        raise OSError("clipboard busy")
    try:
        if set is not None:
            user32.EmptyClipboard()
            raw = set.encode("utf-16-le") + b"\0\0"
            memory = kernel32.GlobalAlloc(2, len(raw))
            ctypes.memmove(kernel32.GlobalLock(memory), raw, len(raw))
            kernel32.GlobalUnlock(memory)
            user32.SetClipboardData(13, memory)
            return {"set": len(set)}
        memory = user32.GetClipboardData(13)
        if not memory:
            return {"text": None}
        text = ctypes.wstring_at(kernel32.GlobalLock(memory))
        kernel32.GlobalUnlock(memory)
        return {"text": text}
    finally:
        user32.CloseClipboard()


def do_layout(klid="00000407"):
    """Switches the keyboard layout for new and running programs (00000407 German, 00000409 US, 0000040c French)."""
    hkl = user32.LoadKeyboardLayoutW(klid, 1)
    value = ctypes.c_void_p(hkl)
    user32.SystemParametersInfoW(0x005A, 0, ctypes.byref(value), 0)
    user32.PostMessageW(0xFFFF, 0x0050, 0, value)
    front = user32.GetForegroundWindow()
    if front:
        user32.PostMessageW(front, 0x0050, 0, value)
    time.sleep(0.3)
    return {"asked": klid, "front": hex((_layout() or 0) & 0xFFFFFFFF)}


class DEVMODE(ctypes.Structure):
    _fields_ = [("dmDeviceName", w.WCHAR * 32), ("dmSpecVersion", w.WORD), ("dmDriverVersion", w.WORD),
                ("dmSize", w.WORD), ("dmDriverExtra", w.WORD), ("dmFields", w.DWORD), ("dmPosition", w.POINT),
                ("dmDisplayOrientation", w.DWORD), ("dmDisplayFixedOutput", w.DWORD), ("dmColor", ctypes.c_short),
                ("dmDuplex", ctypes.c_short), ("dmYResolution", ctypes.c_short), ("dmTTOption", ctypes.c_short),
                ("dmCollate", ctypes.c_short), ("dmFormName", w.WCHAR * 32), ("dmLogPixels", w.WORD),
                ("dmBitsPerPel", w.DWORD), ("dmPelsWidth", w.DWORD), ("dmPelsHeight", w.DWORD),
                ("dmDisplayFlags", w.DWORD), ("dmDisplayFrequency", w.DWORD), ("dmICMMethod", w.DWORD),
                ("dmICMIntent", w.DWORD), ("dmMediaType", w.DWORD), ("dmDitherType", w.DWORD),
                ("dmReserved1", w.DWORD), ("dmReserved2", w.DWORD), ("dmPanningWidth", w.DWORD),
                ("dmPanningHeight", w.DWORD)]


def do_screen(width=1600, height=900):
    mode = DEVMODE()
    mode.dmSize = ctypes.sizeof(DEVMODE)
    modes, index = set(), 0
    while user32.EnumDisplaySettingsW(None, index, ctypes.byref(mode)):
        modes.add((mode.dmPelsWidth, mode.dmPelsHeight))
        index += 1
    if (width, height) not in modes and modes:
        fitting = [m for m in modes if m[0] <= 1920] or list(modes)
        width, height = min(fitting, key=lambda m: abs(m[0] - width) + abs(m[1] - height))
    mode.dmPelsWidth, mode.dmPelsHeight, mode.dmFields = width, height, 0x80000 | 0x100000
    code = user32.ChangeDisplaySettingsW(ctypes.byref(mode), 0)
    return {"code": code, "width": user32.GetSystemMetrics(0), "height": user32.GetSystemMetrics(1),
            "modes": sorted(modes)}


def info():
    return {"screen": [user32.GetSystemMetrics(0), user32.GetSystemMetrics(1)]}
