"""Compile and run the selected repository UVM suites with Synopsys VCS."""
import argparse
import csv
import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shlex
import subprocess
import sys

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
METRICS = "line+cond+branch+tgl+fsm+assert"


def invoke(command, directory, logfile, timeout):
    with (directory / logfile).open("w") as out:
        out.write(" ".join(shlex.quote(str(arg)) for arg in command) + "\n")
        out.flush()
        return subprocess.run(command, cwd=directory, stdout=out,
                              stderr=subprocess.STDOUT, timeout=timeout).returncode


SG13_SUITES = (
    "decode_pool", "decode_steady", "decode_residency", "decode_rolling",
    "scheduled_pool", "tail_pool", "tail_long", "base_pool",
    "turbo_pool", "turbo_pool64", "turbo_replay", "lowlat_pool",
    "sg13_sram_macro",
)


def sources(manifest):
    # SG13 functional models are supplied by the external PDK.
    if manifest.parent.name in SG13_SUITES:
        views = Path(os.environ["VIEWS"]).resolve(strict=True)
        names = ["core_behavioral_bm_bist", "2048x64_c2_bm_bist"]
        if manifest.parent.name == "sg13_sram_macro":
            names.append("4096x8_c3_bm_bist")
        models = [views / f"RM_IHPSG13_1P_{s}.v" for s in names]
        if any(not x.is_file() or x.resolve().parent != views for x in models):
            raise ValueError("missing SG13 SRAM models")
    args = []
    if manifest.parent.name in SG13_SUITES:
        args.extend(["+define+FUNCTIONAL", *map(str, models)])
    for line in manifest.read_text().splitlines():
        if not line or line.startswith("#"):
            continue
        if line.startswith("+define+"):
            args.append(line)
            continue
        prefix = "+incdir+" if line.startswith("+incdir+") else ""
        path = (REPO / line[len(prefix):]).resolve(strict=True)
        args.append(prefix + str(path))
    return args


def simulate(entry):
    number, row, build, coverage, pass_tag, runtime = entry
    test, seed = row[:2]
    flags = shlex.split(row[2]) if len(row) >= 3 else []
    flags = [arg.replace("{work}", str(build)) for arg in flags]
    case = build / ("%02d_%s_%s" % (number, test, seed))
    case.mkdir()
    command = [str(build / "simv"), "+UVM_TESTNAME=" + test, "+ntb_random_seed=" + seed,
               "+UVM_VERBOSITY=UVM_LOW"] + flags + runtime
    if coverage:
        command.extend(["-cm", METRICS, "-cm_dir", str(case / "case.vdb"), "-cm_name", case.name])
    limit = HERE / build.name / "timeout.txt"
    timeout = int(limit.read_text()) if limit.is_file() else 300
    if timeout <= 0:
        raise ValueError("Simulation timeout must be positive")
    status = invoke(command, case, "sim.log", timeout)
    log = (case / "sim.log").read_text(errors="replace")
    counts = [re.findall(r"^UVM_" + key + r"\s*:\s*(\d+)\s*$", log, re.M)
              for key in ("ERROR", "FATAL")]
    verdict = "FAIL"
    if all(counts):
        errors = sum(int(items[-1]) for items in counts)
        if len(row) >= 5 and row[3] == "EXPECTED_FAIL":
            if status in (0, 1) and errors and re.search(
                    r"^UVM_(?:ERROR|FATAL) [^\n]*\[" + re.escape(row[4]) + r"\]", log, re.M):
                verdict = "EXPECTED_FAIL"
        elif status == 0 and errors == 0 and re.search(
                r"^UVM_INFO [^\n]*\[" + re.escape(pass_tag) + r"\]", log, re.M) and not re.search(
                r"^(?:Error-|Fatal-|Assertion .*?\bfailed\b)", log, re.M | re.I):
            verdict = "PASS"
    return test, seed, verdict, str(case / "sim.log")


def main():
    choices = sorted(p.parent.name for p in HERE.glob("*/tests.tsv"))
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suites", nargs="+", choices=choices)
    parser.add_argument("--out", type=Path, required=True, help="new directory for this run")
    parser.add_argument("--jobs", type=int, choices=(1, 2), default=1)
    parser.add_argument("--coverage", action="store_true")
    parser.add_argument("--mxm-int8-only", action="store_true",
                        help="exercise registered INT8 products on programmable-cluster workloads")
    parser.add_argument("--asap7-sram", type=Path, metavar="MODEL",
                        help="use an external fakeram7_2048x39.v for chip and cluster SRAM")
    parser.add_argument("--native-ihp", type=Path, metavar="MODEL",
                        help="use IHP 2048x64 1P model for native CFG and both IMEMs")
    parser.add_argument("--native-ihp-ecc", type=Path, metavar="MODEL",
                        help="also bind native KV and LPU data/ECC pairs with IHP 4096x8")
    parser.add_argument("--fwht-vectors", type=Path, metavar="DIR",
                        help="stage checksummed FWHT inputs prepared on a model host")
    parser.add_argument("--wide-product", action="store_true",
                        help="preserve the Split-KV rescale product through MXM preload and snapshot")
    args = parser.parse_args()
    if args.wide_product and set(args.suites) - {"llm_longctx_bench", "llm_ultralong_32k"}:
        parser.error("--wide-product is only valid for Split-KV attention suites")
    if args.fwht_vectors and "fwht_kv_commercial" not in args.suites:
        parser.error("--fwht-vectors requires fwht_kv_commercial")
    if args.native_ihp_ecc is not None:
        if not args.native_ihp or not args.native_ihp_ecc.is_file():
            parser.error("--native-ihp-ecc needs --native-ihp and a 4096x8 IHP model")
        args.native_ihp_ecc = args.native_ihp_ecc.resolve(strict=True)
    if args.native_ihp is not None:
        if set(args.suites) != {"native_layer"} or args.asap7_sram or not args.native_ihp.is_file():
            parser.error("--native-ihp needs native_layer only and an IHP SRAM model")
        args.native_ihp = args.native_ihp.resolve(strict=True)
        core = args.native_ihp.with_name("RM_IHPSG13_1P_core_behavioral_bm_bist.v")
        if not core.is_file():
            parser.error(f"missing companion IHP core {core}")
    if args.asap7_sram is not None:
        if set(args.suites) - {"chip_commercial", "prog_cluster", "native_layer", "linear_vliw"}:
            parser.error("--asap7-sram supports chip_commercial, prog_cluster, native_layer and linear_vliw")
        if not args.asap7_sram.is_file():
            parser.error("missing ASAP7 SRAM Verilog model")
        args.asap7_sram = args.asap7_sram.resolve(strict=True)
    if args.mxm_int8_only:
        # Only these fixtures use the prog_cluster_top parameter override.
        # Reject future manifest drift instead of silently testing default RTL.
        supported = {"prog_cluster", "llm_longctx_bench", "llm_ultralong_32k",
                     "llm_largemodel_vcs", "llm_largemodel_3b7b"}
        for name in args.suites:
            if (name not in supported or (HERE / name / "top.txt").read_text().strip() != "prog_cluster_top"
                    or (HERE / name / "sources.f").read_bytes() != (HERE / "prog_cluster/sources.f").read_bytes()):
                parser.error(f"--mxm-int8-only needs the prog_cluster testbench and source list, got {name}")
    dest = args.out.resolve()
    dest.mkdir(parents=True, exist_ok=False)
    (dest / "tmp").mkdir()
    for name in ("TMP", "TEMP", "TMPDIR"):
        os.environ[name] = str(dest / "tmp")
    passed = True
    with (dest / "results.tsv").open("w") as table:
        writer = csv.writer(table, delimiter="\t", lineterminator="\n")
        writer.writerow(("suite", "test", "seed", "verdict", "log"))
        for name in args.suites:
            suite, build = HERE / name, dest / name
            build.mkdir()
            top = (suite / "top.txt").read_text().strip()
            command = ["vcs", "-full64", "-sverilog", "-timescale=1ns/1ps", "-ntb_opts", "uvm-1.2",
                       "-cc", os.environ.get("VCS_CC", "gcc"), "-cpp", os.environ.get("VCS_CXX", "g++"),
                       "-top", top, "-o", str(build / "simv")]
            if args.asap7_sram is not None:
                command.extend(["+define+SYNTH_ASAP7_SRAM", str(args.asap7_sram)])
            if args.native_ihp is not None:
                command.extend(["+define+FUNCTIONAL", "+define+GROQ_NATIVE_IHP", str(core), str(args.native_ihp)])
            if args.native_ihp_ecc is not None:
                command.extend(["+define+SYNTH_SG13_SRAM", str(args.native_ihp_ecc),
                                str(suite / "ihp_census.sv")])
            if args.mxm_int8_only:
                command.append("+define+GROQ_TEST_INT8_PRODUCT_REG")
            if (suite / "compile.args").exists():
                command.extend(shlex.split((suite / "compile.args").read_text()))
            if args.coverage:
                command.extend(["-cm", METRICS, "-cm_dir", str(build / "compile.vdb")])
            command.extend(sources(suite / "sources.f"))
            runtime = []
            dpi = suite / "dpi.txt"
            if dpi.exists():
                simulator = Path(os.environ["VCS_HOME"])
                library = build / "libreference.so"
                compiler = [os.environ.get("CXX", "c++"), "-std=c++17", "-O1", "-shared", "-fPIC",
                            "-I" + str(simulator / "include"), str(REPO / dpi.read_text().strip()),
                            "-o", str(library)]
                if invoke(compiler, build, "dpi.log", 120):
                    writer.writerow((name, "dpi", "-", "FAIL", build / "dpi.log"))
                    print("DPI compile failed: " + str(build / "dpi.log"), flush=True)
                    passed = False
                    continue
                runtime = ["-sv_root", str(build), "-sv_lib", "libreference"]
            if invoke(command, build, "compile.log", 360):
                writer.writerow((name, "compile", "-", "FAIL", build / "compile.log"))
                print("Compile failed: " + str(build / "compile.log"), flush=True)
                passed = False
                continue
            prepare = suite / "prepare.args"
            if name == "fwht_kv_commercial" and args.fwht_vectors:
                subprocess.run([sys.executable, "-B", str(suite / "stage.py"),
                                str(args.fwht_vectors), str(build)], check=True)
            elif prepare.exists():
                script, *options = shlex.split(prepare.read_text())
                if args.wide_product:
                    options.append("--wide-product")
                subprocess.run([sys.executable, "-B", str(REPO / script), str(build), *options], check=True)
            with (suite / "tests.tsv").open() as manifest:
                rows = [r for r in csv.reader(manifest, delimiter="\t") if r and not r[0].startswith("#")]
            if not rows:
                raise ValueError("empty manifest: " + name)
            tag_file = suite / "pass_tag.txt"
            pass_tag = tag_file.read_text().strip() if tag_file.exists() else "NEW_UVM_PASS"
            entries = [(i, row, build, args.coverage, pass_tag, runtime) for i, row in enumerate(rows, 1)]
            with ThreadPoolExecutor(max_workers=args.jobs) as pool:
                for test, seed, verdict, log in pool.map(simulate, entries):
                    writer.writerow((name, test, seed, verdict, log))
                    table.flush()
                    print(name, test, seed, verdict, flush=True)
                    passed &= verdict != "FAIL"
            check = suite / "check.py"
            if check.exists():
                subprocess.run([sys.executable, "-B", str(check), str(build)], check=True)
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
