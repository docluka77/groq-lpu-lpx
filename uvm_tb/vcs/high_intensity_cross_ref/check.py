"""Require exactly the intended SXM fault in the negative lockstep run."""
import json
from pathlib import Path
import sys


def check(root):
    modules = ("sxm", "vxm", "nim", "dot", "kvq", "spec")
    for case in (1, 2):
        folder = root / f"{case:02d}_high_intensity_cross_ref_test_3291"
        row = json.loads((folder / "high_intensity_cross_ref_summary.json").read_text())
        injected = case == 2
        expected = dict.fromkeys(("driven_cycles", "observed_cycles", "checked_cycles",
                                  "dpi_tx_calls"), 50000)
        expected.update(dpi_lockstep_module_comparisons=300000, functional_coverage_pct=100.0)
        expected.update({k + "_mismatches": 0 for k in modules})
        expected["sxm_mismatches"] = expected["mismatches"] = 50000 if injected else 0
        expected["pass"] = int(not injected)
        bad = {key: (row.get(key), target) for key, target in expected.items()
               if row.get(key) != target}
        if bad:
            raise ValueError(f"{folder.name} mismatched (observed, expected) fields {bad}")
    print("LOCKSTEP_SUMMARIES_PASS positive=300000 injected_sxm=50000 unrelated_errors=0")


if __name__ == "__main__":
    check(Path(sys.argv[1]))
