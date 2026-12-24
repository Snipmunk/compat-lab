"""Sets up the installed app on the desk's emulator: droid_setup.py [PACK.yml]
Switches the accessibility service on (allowed on these throw-away emulators), walks through the introduction without
an account and without consent to measurement, and imports the templates of the pack file."""
import os
import re
import sys
import time

import backend_droid as b

APP = os.environ.get("DESK_APP", "com.pixelbaum.snipmunk")
SERVICE = f"{APP}/dev.expander.app.expansion.ExpansionAccessibilityService"


def find(pattern):
    for window in b.do_nodes()["windows"]:
        if window["type"] != 3:
            for node in window["nodes"]:
                if re.search(pattern, node.get("text") or node.get("desc") or ""):
                    return node


def tap(pattern, wait=20, optional=False):
    end = time.time() + wait
    while time.time() < end:
        node = find(pattern)
        if node:
            left, top, right, bottom = node["bounds"]
            b.do_mouse("click", (left + right) // 2, (top + bottom) // 2)
            time.sleep(1.5)
            return True
        time.sleep(0.5)
    if optional:
        return False
    raise LookupError(f"not on screen: {pattern}")


def main(pack):
    b.sh("settings put global hide_error_dialogs 1")
    b.sh(f"pm clear {APP}")
    b.sh(f"appops set {APP} ACCESS_RESTRICTED_SETTINGS allow")
    b.sh(f"settings put secure enabled_accessibility_services {SERVICE}")
    b.sh("settings put secure accessibility_enabled 1")
    if pack:
        b.adb("push", pack, "/sdcard/Download/templates.yml")
        b.sh("content call --uri content://media --method scan_volume --arg external_primary")
    b.sh(f"monkey -p {APP} -c android.intent.category.LAUNCHER 1")
    tap(r"^Skip$", 40)
    tap(r"^(Decline|No thanks)", 10, optional=True)
    tap(r"^(Automatic shortcuts paused|Shortcuts are off)$")       # opens the page about insertion
    tap(r"^Turn on$")                           # first one: automatic shortcuts
    tap(r"^Agree and turn on$")                 # consent to the accessibility disclosure
    b.do_key("back")
    time.sleep(1.5)
    tap(r"^Back$", 5, optional=True)
    if pack:
        tap(r"^Menu$")
        tap(r"^Settings$")
        tap(r"^Data and backups$")
        tap(r"^Import$")
        time.sleep(2)  # the file picker swallows a tap while its list is still settling
        tap(r"^templates\.yml$")
        tap(r"^Import \d+ snippets?$")
        done = find(r"snippets? imported$")
        print((done or {}).get("text", "import not confirmed"))
    print("accessibility:", b.sh("settings get secure enabled_accessibility_services").strip())


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else None)
