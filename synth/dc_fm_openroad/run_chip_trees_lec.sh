#!/usr/bin/env bash
# Collapse the complete buffer ECO and independently prove its extracted cone.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
ref=$(realpath -e "${1:?original mapped chip}")
impl=$(realpath -e "${2:?buffered mapped chip}")
out=$(realpath -m "${3:?new verification directory}")
export FM_TOP=groq_chip_tree_cut FM_RTL_FILES=reference.sv FM_LIB_MODE=asap7_v
export FM_ASAP7_STD_V="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t_INVBUF_RVT_TT_201020.v"
export FM_PARAMS="" FM_HIER_LEAF="" FM_SVF="" FM_MERGE_DUP_REGS=0
export FM_GATE_NETLIST="$out/implementation.v" FM_OUT="$out/fm" FM_SCRIPT="$flow/fm_equiv.tcl"
hostname
date -u
echo "PID $$ CPUs $OR_CPUS"
taskset -c "$OR_CPUS" python3 -B "$flow/check_chip_trees.py" "$ref" "$impl" "$out"
cd "$out"
ln -s "$REPO/rtl" rtl
ln -s "$REPO/sram_ip" sram_ip
sha256sum "$ref" "$impl" "$FM_ASAP7_STD_V" reference.sv implementation.v verified.json \
    "$flow"/{fm_equiv.tcl,fm_local.sh,check_chip_trees.py,run_chip_trees_lec.sh} >inputs.sha256
source "$flow/fm_local.sh"
if grep -E '^[[:space:]]*Error:|^Verification (FAILED|NOT RUN)' fm.log; then exit 1; fi
grep -Fx 'FM_EQUIV_PASS top=groq_chip_tree_cut mode=asap7_v' fm.log
grep '^Verification SUCCEEDED' fm.log
grep '^No unmatched points' fm/unmatched.rpt
python3 -B - <<'PY'
from pathlib import Path
import json,re
info = json.loads(Path("verified.json").read_text())
log = Path("fm.log").read_text()
paths = Path("inputs.sha256").read_text().splitlines()
if [r.split()[0] for r in paths[:2]] != [info["sha256_before"],info["sha256_after"]]:
    raise ValueError("Input files changed during structural check")
for key, report in (("inputs", "Matched primary inputs, black-box outputs"), ("outputs", "Passing compare points")):
    counts = re.findall(r"^ +([0-9]+) " + report, log, re.M)
    if not counts or set(counts) != {str(info[key])}:
        raise ValueError(f"Unexpected {key} {counts}")
    print(key, info[key])
PY
sha256sum --quiet -c inputs.sha256
echo CHIP_TREE_LEC_PASS
