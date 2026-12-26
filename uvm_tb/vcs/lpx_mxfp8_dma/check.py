"""Check both LPX runs, including mask recovery and each injected fault."""
import json
from pathlib import Path
import re
import sys


def check(root):
    for case in (1, 2):
        folder = root / f"{case:02d}_lpx_mxfp8_dma_test_3611"
        row = json.loads((folder / "lpx_mxfp8_dma_summary.json").read_text())
        log = (folder / "sim.log").read_text(errors="replace")
        injected = case == 2
        expected = dict.fromkeys(("driven_cycles", "observed_cycles", "checked_cycles",
                                  "dpi_calls", "dot_engine_checks", "serdes_pcs_checks",
                                  "pcie_dma_checks"), 3600)
        # The deterministic stimulus consumes a mask even on all 147 CRC faults.
        expected.update(functional_coverage_pct=100.0, pcs_crc_err_events=147,
                        pcs_rx_valid_events=3166, pcs_replay_events=145)
        expected["pass"] = int(not injected)
        expected["mismatches"] = 0
        for module, count in (("dot", 3505), ("pcs", 3548), ("dma", 2036)):
            errors = count if injected else 0
            expected[module + "_mismatches"] = errors
            expected["mismatches"] += errors
            tag = module.upper() + "_MISMATCH"
            if len(re.findall(rf"^UVM_ERROR [^\n]*\[{tag}\]", log, re.M)) != errors:
                raise ValueError(f"{folder.name} unexpected {tag} count")
        for severity, target in (("ERROR", expected["mismatches"]), ("FATAL", int(injected))):
            counts = re.findall(rf"^UVM_{severity}\s*:\s*(\d+)\s*$", log, re.M)
            if counts != [str(target)]:
                raise ValueError(f"{folder.name} unexpected UVM_{severity} summary {counts}")
        if injected and not re.search(r"^UVM_FATAL [^\n]*\[UVM_LPX_MXFP8_DMA_FAIL\]", log, re.M):
            raise ValueError("Missing scoreboard failure for injected faults")
        bad = {k: (row.get(k), v) for k, v in expected.items() if row.get(k) != v}
        if bad:
            raise ValueError(f"{folder.name} mismatched (observed, expected) fields {bad}")
    print("LPX_SUMMARIES_PASS clean=10800 crc_errors=147 rx_valid=3166 injected=9089")


if __name__ == "__main__":
    check(Path(sys.argv[1]))
