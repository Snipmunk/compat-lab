"""Plain Linux host desk: commands and files only (Playwright, Docker). Screenshots come from the programs themselves."""
import os


def info():
    return {"cpus": os.cpu_count(), "kvm": os.path.exists("/dev/kvm")}
