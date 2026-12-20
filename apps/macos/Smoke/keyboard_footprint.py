"""Sample physical bytes only from the processes identified by this disposable run."""
import ctypes
import json
import os
from pathlib import Path
import sys

phase, backend, directory, ui_pid, host_pid = sys.argv[1:]
root = Path(directory)
lib = ctypes.CDLL(str(Path(os.environ["EVIDENCE"]) / "screen.dylib"))
lib.footprint.argtypes = [ctypes.c_int]
lib.footprint.restype = ctypes.c_uint64


def sample(pid):
    value = lib.footprint(int(pid))
    if not value:
        raise RuntimeError("fixture physical footprint unavailable")
    return value


def collect():
    sizes = {"ui": sample(ui_pid), "host": sample(host_pid), "keeper": [], "external": [], "children": []}
    if phase != "baseline":
        for name in ("north", "south"):
            session = root / name
            shell, server = (session / "identities").read_text().split()
            sizes["children"].append(sample(shell))
            sizes["keeper" if backend == "keeper" else "external"].append(sample(server))
            if backend == "zmx":
                sizes["external"].append(sample((session / "attach-pid").read_text()))
            witness = session / "sample"
            if witness.exists():
                sizes["children"].append(sample(witness.read_text().split()[0]))
    owned = sizes["ui"] + sizes["host"] + sum(sizes["keeper"])
    results = Path(os.environ["TAMOK_KEYBOARD_RESULTS"])
    if phase != "baseline":
        baseline = json.loads((results / (backend + "-baseline.json")).read_text())
        sizes["mean_delta_per_session"] = (owned - baseline["owned"]) / 2
    sizes.update(owned=owned, backend=backend, phase=phase, units="bytes", seconds=300)
    (results / (backend + "-" + phase + ".json")).write_text(json.dumps(sizes) + "\n")


collect()
