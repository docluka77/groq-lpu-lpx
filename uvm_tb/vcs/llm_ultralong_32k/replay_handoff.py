#!/usr/bin/env python3
"""Use observed pass-zero state to run a fresh 32K pass-one simulation."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from run import invoke


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def observations(log, expected):
    text = log.read_text()
    if (len(re.findall(r"^UVM_INFO .*\[NEW_UVM_PASS\]", text, re.M)) != 1
            or re.findall(r"^UVM_(?:ERROR|FATAL)\s*:\s*(\d+)\s*$", text, re.M) != ["0", "0"]
            or re.search(r"^(?:Error-|Fatal-|Assertion .*?\bfailed\b)", text, re.M | re.I)):
        raise ValueError(f"Unclean simulation {log}")
    rows = []
    for line in text.splitlines():
        if line.startswith("READBACK"):
            m = re.fullmatch(r"READBACK cyc=(\d+) chip=(\d+) data=([0-9a-fA-F]{32})", line)
            if not m:
                raise ValueError(f"Malformed readback {line}")
            rows.append((int(m[1]), int(m[2]), m[3].lower()))
    oracle = [(int(c), int(dst), value.lower()) for c, dst, value in
              (line.split() for line in expected.read_text().splitlines())]
    if [dst for _, dst, _ in rows] != [1, 2] or rows != oracle:
        raise ValueError(f"Incomplete or incorrect readbacks in {log}")
    return rows


def replace_state(text, values):
    # West MEM on chip 0, bank 2. Never fall back to the software carry.
    remaining = {(0, 0, 2, 18): values[0], (0, 0, 2, 19): values[1]}
    lines = []
    for line in text.splitlines():
        chip, side, bank, row, _ = line.split()
        key = tuple(map(int, (chip, side, bank, row)))
        if key in ((0, 0, 2, 18), (0, 0, 2, 19)):
            if key not in remaining:
                raise ValueError(f"Duplicate carry slot {key}")
            line = " ".join((chip, side, bank, row, remaining.pop(key)))
        lines.append(line)
    if remaining:
        raise ValueError(f"Missing carry slots {list(remaining)}")
    return "\n".join(lines) + "\n"


def replay(build, out):
    out.mkdir()
    for k in ("TMPDIR", "TMP", "TEMP"):
        os.environ[k] = str(out)
    p0 = build / "flash_32k_pass0"
    p1 = build / "flash_32k_pass1_merge"
    first = build / "03_prog_test_9953/sim.log"
    second = build / "04_prog_test_9954/sim.log"
    sim = build / "simv"
    sram = p1 / "sram_init.txt"
    oracle = p1 / "expected_readback.txt"
    imem = p1 / "imem_load.txt"
    expected0 = p0 / "expected_readback.txt"
    hashes = {str(p): digest(p) for p in (first, second, sim, sram, imem, expected0, oracle, Path(__file__))}
    start = observations(first, expected0)
    goal = observations(second, oracle)
    actual = [data for _, _, data in start]
    source = sram.read_text()
    report = dict(inputs=hashes, pass0_readbacks=start, pass1_readbacks=goal, replays={})
    # Use another valid signed-byte maximum for the corruption test.
    poison = "7f" * 16
    if poison in (actual[0], goal[0][2]):
        raise ValueError("The injected maximum must differ from both checkpoints")
    timeout = int(Path(__file__).with_name("timeout.txt").read_text())
    for name, carry in (("observed", actual), ("corrupt_max", [poison, actual[1]])):
        case = out / name
        case.mkdir()
        for file in (oracle, imem):
            shutil.copyfile(file, case / file.name)
        staged = case / "sram_init.txt"
        staged.write_text(replace_state(source, carry))
        rc = invoke([str(sim), "+UVM_TESTNAME=prog_test", "+ntb_random_seed=9954",
                     "+UVM_VERBOSITY=UVM_LOW", f"+MODE_DIR={case}"], case, "sim.log", timeout)
        log = case / "sim.log"
        if name == "observed":
            if rc or observations(log, oracle) != goal:
                raise ValueError("Observed-state replay differs from the reference run")
        else:
            text = log.read_text()
            mismatch = f"[PROG_DATA] mismatch cyc={goal[0][0]} chip=1 got={poison} want={goal[0][2]}"
            if (rc not in (0, 1) or text.count(mismatch) != 1 or "[NEW_UVM_PASS]" in text
                    or re.findall(r"^UVM_(?:ERROR|FATAL)\s*:\s*(\d+)\s*$", text, re.M) != ["0", "1"]):
                raise ValueError("The corrupted maximum did not cause exactly the expected error")
        report["replays"][name] = dict(sram_sha256=digest(staged), sim_log_sha256=digest(log))
    if any(digest(Path(p)) != h for p, h in hashes.items()):
        raise ValueError("Replay input changed")
    (out / "receipt.json").write_text(json.dumps(report, indent=2) + "\n")
    print("RTL_HANDOFF_PASS observed_words=2 checked_words=2 corrupt_max=PROG_DATA")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path, help="completed llm_ultralong_32k suite build")
    parser.add_argument("out", type=Path, help="new replay directory")
    args = parser.parse_args()
    replay(args.build.resolve(strict=True), args.out.resolve())
