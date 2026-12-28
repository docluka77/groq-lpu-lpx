"""Negative controls for SRAM ties, coverage and ECC drivers on a routed export."""
from pathlib import Path
import re
import sys

from native_matrix_receipt import pin_check, require


def test(root):
    data = (root/"routed_netlist.v").read_text()
    lines = (root/"setup_coverage.rpt").read_text().splitlines()
    part = root.name[len("native_"):]
    pin_check(data, lines, part)
    cases = [(data, lines[:-1]), (data, lines+[lines[1]]), (data, lines[:1]+["other"]+lines[2:])]
    instance = re.search(r"^\s*fakeram7_2048x39\s+\\\S+\s+\((.*?)\);", data, re.M|re.S)
    cases.append((data.replace(instance[0], "", 1), lines))
    root_pin = lines[1].strip().split("/addr_in")[0].split("/wd_in")[0]
    ram = next(body for name, body in re.findall(
        r"^\s*fakeram7_2048x39\s+\\(\S+)\s+\((.*?)\);", data, re.M|re.S) if name == root_pin)
    pin = "wd_in" if part == "kernel" else "addr_in"
    net = re.search(r"\."+pin+r"\(\{(\w+),", ram)[1]
    tie = re.search(r"^\s*TIELOx1_ASAP7_75t_R\s+\S+\s+\(\.L\("+net+r"\)\);", data, re.M)
    cases.append((data.replace(tie[0], "", 1), lines))
    if part != "kernel":
        for bit in (7, 15):
            cases.append((data.replace(f".Y(ecc_syndrome[{bit}])", ".Y(wrong)"), lines))
    for text, report in cases:
        try:
            pin_check(text, report, part)
        except ValueError:
            continue
        raise ValueError("damaged probe passed")
    print("REJECTED", part, len(cases))


if __name__ == "__main__":
    test(Path(sys.argv[1]))
