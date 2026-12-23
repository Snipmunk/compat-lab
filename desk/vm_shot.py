"""vm_shot.py VM_DIR OUT.png: one screenshot through QMP, for the build log."""
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from vm_qmp import Qmp

vm, out = Path(sys.argv[1]), sys.argv[2]
with Qmp(vm / "qmp.sock") as qmp:
    qmp.command("screendump", filename=str(vm / "build.png"), format="png")
shutil.copy(vm / "build.png", out)
