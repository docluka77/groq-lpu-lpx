"""Check dual-corner standalone replay against a native mapped-chip STA run."""
import argparse
from hashlib import sha256
import json
from pathlib import Path

from compare_chip_map_sta import read_run
from compare_chip_trees import products, resets, rows


def check(native, replay):
    orig, a = read_run(native)
    current, b = read_run(replay)
    if "openroad" not in orig or "opensta" not in current:
        raise ValueError("Need native OpenROAD and standalone OpenSTA runs in that order")
    for k in ("flow_and_libs", "sdc_sha256_no_comments"):
        if orig[k] != current[k]:
            raise ValueError(f"Different {k}")
    for k in ("mapped_sha256", "paths"):
        if a[k] != b[k]:
            raise ValueError(f"Different {k}")
    if a.get("fetch") != b.get("fetch"):
        raise ValueError("Different registered fetch timing")
    if (native / "map.sdc").read_bytes() != (replay / "map.sdc").read_bytes():
        raise ValueError("Replay needs the actual archived SDC")
    for name in ("targets.json", "targets.tcl"):
        if (native / name).read_bytes() != (replay / name).read_bytes():
            raise ValueError(f"Different {name}")
    products(replay)
    pins = rows(native / "tt_max_reset.rpt").keys()
    if not pins or len(pins) >= 65536:
        raise ValueError("Empty or truncated recovery checks")
    resets(replay, pins)
    files = {p.name for p in native.glob("*.rpt")}
    if files != {p.name for p in replay.glob("*.rpt")} or len(files) < 38:
        raise ValueError("Mismatched report inventory")
    h = sha256()
    for name in sorted(files):
        data = (replay / name).read_bytes()
        if not data or (native / name).read_bytes() != data:
            raise ValueError(f"Different or empty report {name}")
        h.update(name.encode() + b"\0" + sha256(data).digest())
    return dict(openroad=orig["openroad"], opensta=current["opensta"],
                mapped_sha256=b["mapped_sha256"], identical_reports=len(files),
                report_manifest_sha256=h.hexdigest(), reset_pins=len(pins),
                sdc_sha256=sha256((native / "map.sdc").read_bytes()).hexdigest())


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("native", type=Path)
    ap.add_argument("replay", type=Path)
    args = ap.parse_args()
    print(json.dumps(check(args.native, args.replay), indent=2))
