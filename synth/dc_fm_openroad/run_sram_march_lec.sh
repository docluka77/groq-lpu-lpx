#!/usr/bin/env bash
# Use the exact gate-level image from run_sram_march_probe.sh, with no remap.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
probe=$(realpath -e "${1:?completed SRAM probe directory}")
out=$(realpath -m "${2:?fresh LEC output directory}")
check_probe() (
  cd "$probe"
  sha256sum --quiet -c inputs.sha256
  cmp candidate/groq_sram_macro_sp.sv "$REPO/sram_ip/groq_sram_macro_sp.sv"
  cd candidate
  sha256sum --quiet -c mapped.sha256
)
check_probe
mkdir "$out"
cd "$out"
ln -s "$REPO/rtl" rtl
ln -s "$REPO/sram_ip" sram_ip
export FM_TOP=groq_sram_macro_sp FM_RTL_FILES="rtl/groq_pkg.sv sram_ip/groq_sram_macro_sp.sv"
export FM_LIB_MODE=asap7_v FM_PARAMS="ADDR_W=3,DEPTH=8" FM_HIER_LEAF="" FM_SVF="" FM_MERGE_DUP_REGS=0
v="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
models=("${v}_AO_RVT_TT_201020.v" "${v}_INVBUF_RVT_TT_201020.v" "${v}_OA_RVT_TT_201020.v"
        "$flow/asap7_seq_true.v" "${v}_SIMPLE_RVT_TT_201020.v")
export FM_ASAP7_STD_V="${models[*]}" FM_OUT="$out/fm"
export FM_GATE_NETLIST="$probe/candidate/mapped.v" FM_SCRIPT="$flow/fm_equiv.tcl"
hostname
date -u
echo "PID $$ CPUs $OR_CPUS"
sha256sum "${models[@]}" "$FM_GATE_NETLIST" "$FM_SCRIPT" rtl/groq_pkg.sv \
    sram_ip/groq_sram_macro_sp.sv "$flow"/{sram_fm_pairs.py,fm_local.sh,run_sram_march_lec.sh} >inputs.sha256
# Only the VCS name-discovery run needs two distinct module names.
sed 's/groq_sram_macro_sp/reference_sram/g' sram_ip/groq_sram_macro_sp.sv >ref.sv
python3 -B "$flow/sram_fm_pairs.py" "$FM_GATE_NETLIST" >trace.sv
taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps "${models[@]}" \
    "$FM_GATE_NETLIST" ref.sv trace.sv -top find_pairs -o simv >build.log 2>&1
taskset -c "$OR_CPUS" ./simv >trace.log 2>&1
grep -x SRAM_GATE_TRACE_PASS trace.log
python3 -B "$flow/sram_fm_pairs.py" "$FM_GATE_NETLIST" --log trace.log >pairs.tcl
sha256sum pairs.tcl pairs.json >> inputs.sha256
source "$flow/fm_local.sh"
if grep -E '^[[:space:]]*Error:|^Verification (FAILED|NOT RUN)' fm.log; then exit 1; fi
grep '^Verification SUCCEEDED' fm.log
grep '^No unmatched points' fm/unmatched.rpt
grep -E '^ +729 Compare points matched by user' fm.log
grep -E '^ +96 Matched primary inputs, black-box outputs' fm.log
grep -E '^ +814 Passing compare points' fm.log
grep -Fx 'FM_EQUIV_PASS top=groq_sram_macro_sp mode=asap7_v' fm.log
sha256sum --quiet -c inputs.sha256
check_probe
echo SRAM_MARCH_LEC_PASS
