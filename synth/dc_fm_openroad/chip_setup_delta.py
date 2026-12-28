"""Compare all setup endpoints on two buffered versions of one raw map."""
import argparse
import json
from pathlib import Path

from check_chip_groups import check, read_points
from check_chip_trees import check as collapse
from chip_imem_compare import compare, verify
from group_chip_slacks import registers, require, resolve


def read_run(root, original):
    groups = root / "groups"
    verify(groups)
    report = check(groups)
    require(report == json.loads((groups / "groups.json").read_text()), "Stale group report")
    path = root / "trees/groq_lpu_chip_top_mapped.v"
    tree = collapse(original, path.read_bytes())
    require(tree["sha256_after"] == report["mapped_sha256"], "Stale map")
    return report, path


def delta(raw, before, after):
    original = raw.read_bytes()
    a, _ = read_run(before, original)
    b, path = read_run(after, original)
    require(a["inputs"] == b["inputs"], "Different STA inputs")
    names = registers(path, b["mapped_sha256"])
    result = dict(before=a["mapped_sha256"], after=b["mapped_sha256"])
    for corner in ("tt", "ss"):
        table = corner + "_core_max_endpoints.rpt"
        with (before / "groups" / table).open() as f, (after / "groups" / table).open() as g:
            old, new = read_points(f), read_points(g)
        row = compare(old, new)
        row["new"] = [dict(pin=p, label=resolve(p, names, "D"), before_ps=old[p][1], after_ps=new[p][1])
                      for p in sorted(new) if new[p][1] < 0 <= old[p][1]]
        require(a[corner]["core_max"]["violating"] - row["fixed"] + len(row["new"]) ==
                b[corner]["core_max"]["violating"], "Counts do not reconcile")
        result[corner] = row
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("raw", "before", "after"):
        parser.add_argument(key, type=Path)
    args = parser.parse_args()
    print(json.dumps(delta(args.raw, args.before, args.after), indent=2))
