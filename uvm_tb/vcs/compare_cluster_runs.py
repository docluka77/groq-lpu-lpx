"""Compare VCS evidence from two programmable-cluster builds."""
import argparse
import csv
from hashlib import sha256
import json
from pathlib import Path
import re
import shlex

HERE = Path(__file__).resolve().parent
DEFINE = "+define+GROQ_TEST_INT8_PRODUCT_REG"
GROUPS = {
    "attention": ("llm_longctx_bench", "llm_ultralong_32k"),
    "projection": ("llm_largemodel_vcs", "llm_largemodel_3b7b"),
}


def require(ok, what):
    if not ok:
        raise ValueError(what)


def measurements(root, suites, int8):
    root = root.resolve(strict=True)
    cases = []
    with (root / "results.tsv").open() as f:
        rows = list(csv.DictReader(f, delimiter="\t"))
    for suite in suites:
        build = root / suite
        cmd = shlex.split((build / "compile.log").read_text().splitlines()[0])
        require(cmd.count(DEFINE) == int(int8), f"{suite} incorrect MXM define")
        require(cmd[cmd.index("-top")+1] == "prog_cluster_top", "wrong testbench")
        require(cmd[cmd.index("-o")+1] == str(build / "simv"), "wrong executable")
        with (HERE / suite / "tests.tsv").open() as f:
            manifest = [r for r in csv.reader(f, delimiter="\t") if r and not r[0].startswith("#")]
        for n, (test, seed, flags) in enumerate(manifest, 1):
            log = build / f"{n:02d}_{test}_{seed}" / "sim.log"
            require(len(cases) < len(rows), f"{suite} missing row")
            row = rows[len(cases)]
            require(row == dict(suite=suite, test=test, seed=seed, verdict="PASS", log=str(log)),
                    f"{suite} seed {seed} results mismatch")
            mode = flags.replace("{work}", str(build))
            require(mode.startswith("+MODE_DIR="), "missing mode flag")
            path = Path(mode[len("+MODE_DIR="):])
            require(path.parent == build, "wrong program directory")
            text = log.read_text()
            command = shlex.split(text.splitlines()[0])
            require(command[0] == str(build / "simv") and mode in command
                    and f"+ntb_random_seed={seed}" in command and f"+UVM_TESTNAME={test}" in command,
                    f"{suite} seed {seed} replay command")
            for status in ("FATAL", "ERROR"):
                require(re.findall(rf"^UVM_{status}\s*:\s*(\d+)\s*$", text, re.M) == ["0"],
                        f"{suite} seed {seed} bad UVM summary")
            totals = re.findall(r"^UVM_INFO .*\[NEW_UVM_PASS\] imem=(\d+) sram=(\d+) cycles=(\d+) "
                                r"readbacks=(\d+) crc_recovered=0\s*$", text, re.M)
            require(len(totals) == 1, "missing or duplicate clean pass")
            imem, sram, cycles, count = map(int, totals[0])
            files = {k: (path / k).read_bytes() for k in
                     ("imem_load.txt", "sram_init.txt", "expected_readback.txt")}
            require(imem == len(files["imem_load.txt"].splitlines())
                    and sram == len(files["sram_init.txt"].splitlines()), "program load counts")
            require(cycles == json.loads((path / "compile_report.json").read_text())["stats"]["total_cycles"],
                    f"{suite} seed {seed} execution length")
            actual = []
            for line in text.splitlines():
                if line.startswith("READBACK"):
                    match = re.fullmatch(r"READBACK cyc=(\d+) chip=([0-7]) data=([0-9a-fA-F]{32})", line)
                    require(match, "malformed readback")
                    actual.append(" ".join(match.groups()).lower())
            require(count == len(actual) > 0 and actual == files["expected_readback.txt"].decode().lower().splitlines(),
                    f"{suite} seed {seed} ordering or data")
            cases.append(dict(suite=suite, seed=int(seed), cycles=cycles, readbacks=count,
                              sha256={k: sha256(v).hexdigest() for k, v in files.items()},
                              rtl_sha256=sha256("\n".join(actual).encode()).hexdigest()))
    require(len(rows) == len(cases) > 0, "unexpected or empty manifest")
    return cases


def compare(group, original, registered):
    a = measurements(original, GROUPS[group], False)
    b = measurements(registered, GROUPS[group], True)
    require(len(a) == len(b), "program count mismatch")
    for x, y in zip(a, b):
        require(x == y, f"first difference at {x['suite']} seed {x['seed']}")
    return dict(group=group, programs=len(a), readbacks=sum(c["readbacks"] for c in a), cases=a)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("group", choices=GROUPS)
    parser.add_argument("original", type=Path)
    parser.add_argument("registered", type=Path)
    args = parser.parse_args()
    print(json.dumps(compare(args.group, args.original, args.registered), indent=2))
