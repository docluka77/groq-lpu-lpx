"""Check three STA reports and every functional macro input edge."""
from pathlib import Path
import re
import sys


def audit(path):
    for corner, (low, high) in {"ss": (.008, .5952), "tt": (.0056, .476), "ff": (.004, .38)}.items():
        log = (path/f"store.{corner}.log").read_text()
        slack = list(map(float, re.findall(r"^worst slack +([-0-9.]+)$", log, re.M)))
        if "STA_DONE" not in log or "Error:" in log or len(slack)!=2 or min(slack)<0:
            raise ValueError(f"incomplete timing {corner}: {slack}")
        seen = set()
        data = []
        for line in (path/f"store.{corner}.pins").read_text().splitlines():
            pin, edge, bound, raw = line.split()
            if not low <= float(raw) <= high:
                raise ValueError(f"{corner} {pin} {raw} outside [{low},{high}]")
            seen.add((pin, edge, bound))
            data.append(float(raw))
        if len(seen)!=len(data) or len(seen)!=18*(64+11+4)*4:
            raise ValueError("missing pin, duplicate or missing edge")
        print(corner, "observations", len(seen), "range_ns", min(data), max(data), "slack_ns", slack)


if __name__ == "__main__":
    audit(Path(sys.argv[1]))
