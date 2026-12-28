"""Use both routed min reports to choose removable internal DOT delays."""
from hashlib import sha256
from pathlib import Path
import re
import sys

from check_chip_delay import collapse, statements
from group_chip_slacks import require

INPUTS = {f"dot_{side}_stream_i[{i}]" for side in ("act", "wt") for i in range(128)}
ROW = re.compile(r"(\S+)\s+\(input\)\s+(\S+/D)\s+\(DFF\S+\)\s+(-?\d+\.\d{4})")
# Do not remove the launch buffer or either end of a long wire.
# Advance in bounded steps. Re-run both corners on the resulting layout.
GUARDS = {"tt": (55.0, 28.0), "ss": (80.0, 40.0)}


def margins(path):
    lines = path.read_text().splitlines()
    require(lines[0].split() == ["Startpoint", "Endpoint", "Slack"] and set(lines[1]) == {"-"},
            "unexpected stream path header")
    slacks = {}
    count = 0
    for line in lines[2:]:
        if not line.strip():
            continue
        row = ROW.fullmatch(line.strip())
        require(row and row[1] in INPUTS, "invalid DOT launch " + line)
        v = float(row[3])
        slacks[row[1]] = min(slacks.get(row[1], v), v)
        count += 1
    require(0 < count < 40000, "empty or truncated stream report")
    return slacks


def plan(tt, ss):
    result = {}
    for name in tt.keys() & ss.keys():
        cuts = min(12, *(int((slack - guard) // stage) for slack, (guard, stage) in
                         ((tt[name], GUARDS["tt"]), (ss[name], GUARDS["ss"]))))
        if cuts > 0:
            result[name] = cuts
    return result


def emit(directory, dest, focus=False):
    tt, ss = [margins(directory / f"{c}_stream_min.rpt") for c in ("tt", "ss")]
    # Add a single-source report for the previously limiting stream bit.
    # It may be hidden by alternate paths to the same capture in the
    # grouped report. Keep the more conservative slack if both are present.
    for c, slacks in (("tt", tt), ("ss", ss)):
        for bit in (range(84, 88) if focus else (86,)):
            name = f"dot_wt_stream_i[{bit}]"
            single = margins(directory / f"{c}_wt{bit}_min.rpt")
            require(set(single) == {name}, "incorrect directed DOT launch")
            slacks[name] = min(slacks.get(name, single[name]), single[name])
    edits = plan(tt, ss)
    if focus:
        wanted = {f"dot_wt_stream_i[{i}]" for i in range(84, 88)}
        edits = {k: v for k, v in edits.items() if k in wanted}
    require(edits, "no removable delays")
    lines = [f"shorten_dot {{{name}}} {n}" for name, n in sorted(edits.items())]
    dest.write_text("\n".join(lines) + "\n")
    print("STREAM_OBSERVED", len(tt), len(ss), "CANDIDATES", len(edits))


def compare(before, after, prior, count):
    require(0 < count < prior, "expected a reduction in delay cells")
    ref = collapse(statements(before), prior)
    dut = collapse(statements(after), count)
    require(ref == dut, "logic changed after shortening")
    print("SHORTEN_STRUCTURAL_MATCH", count, len(dut), sha256(b";".join(dut)).hexdigest())


if __name__ == "__main__":
    if sys.argv[1] in ("emit", "focus"):
        emit(Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[1] == "focus")
    elif sys.argv[1] == "compare":
        compare(Path(sys.argv[2]), Path(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5]))
    else:
        raise SystemExit("expected emit, focus or compare")
