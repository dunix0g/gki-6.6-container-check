"""Check both program reports. A successful process exit alone is inconclusive."""
import json
from pathlib import Path
import re
import sys


def verify(variant, raw):
    if variant not in ("baseline", "containers"):
        raise ValueError("invalid variant")
    needed = {"PID namespace", "IPC namespace"} if variant == "baseline" else set()
    text = re.sub(r"\x1b\[[0-9;]*m", "", raw)
    older, newer = text.split("SMOKE CHECK v6.5.0\n")[1].split("SMOKE CHECK v7.6.0\n")
    must = older.split("[MUST HAVE]")[1].split("[RECOMMENDED]")[0]
    rows = re.findall(r"\[([✓✗])\] ([^\n]+)", must)
    failed = {label.strip() for result, label in rows if result == "✗"}
    if len(rows) != 10 or failed != needed:
        raise ValueError(f"Unexpected v6.5.0 checks: {rows}")
    section = newer.split("SMOKE CHECK end")[0]
    obj = json.loads(section[section.index("{"):section.rindex("}")+1])
    required = "root kernel_version pid_ns mnt_ns uts_ns ipc_ns pivot_root procfs sysfs seccomp"
    missing = {k for k in required.split() if obj[k] != 1}
    if missing != ({"pid_ns", "ipc_ns"} if needed else set()):
        raise ValueError(f"Unexpected v7.6.0 checks: {missing}")
    if obj["requirements_met"] != int(not needed):
        raise ValueError("Unexpected v7.6.0 aggregate")
    print(f"Verified both Droidspaces reports for {variant}: {10-len(needed)}/10 mandatory")


if __name__ == "__main__":
    verify(sys.argv[1], Path(sys.argv[2]).read_text())
