"""A minimal QMP client: one connection per use."""
import json
import socket


class Qmp:
    def __init__(self, path):
        self.path = str(path)

    def __enter__(self):
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.settimeout(20)
        self.socket.connect(self.path)
        self.file = self.socket.makefile("rwb")
        self._read()
        self.command("qmp_capabilities")
        return self

    def __exit__(self, *error):
        self.socket.close()

    def _read(self):
        line = self.file.readline()
        if not line:
            raise OSError("QEMU closed the monitor")
        return json.loads(line)

    def command(self, name, **arguments):
        self.file.write(json.dumps({"execute": name, "arguments": arguments}).encode() + b"\n")
        self.file.flush()
        while True:
            answer = self._read()
            if "return" in answer:
                return answer["return"]
            if "error" in answer:
                raise OSError(f"QMP {name}: {answer['error'].get('desc')}")
