"""Record aggregate machine load while the synthetic workloads are running."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

dest = Path(sys.argv[1])
parent = os.getppid()
start = time.monotonic()
with (dest / "load.jsonl").open("w") as log:
    while True:
        data = dict(unix_time=time.time(), elapsed_s=time.monotonic() - start,
                    load_1_5_15=os.getloadavg(),
                    swap=subprocess.check_output(["sysctl", "-n", "vm.swapusage"], text=True).strip())
        print(json.dumps(data), file=log, flush=True)
        if (dest / "complete").exists() or os.getppid() != parent:
            break
        time.sleep(5)
