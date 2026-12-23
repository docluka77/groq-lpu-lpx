#!/usr/bin/env bash
# Compose the 20-bit SAT identity with exact term accounting and a flat
# Formality check. Do not rebuild or alter the implementation netlist.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
export FM_TOP=${1:?top} OR_CPUS
export FM_GATE_NETLIST FM_SCRIPT="$flow/fm_equiv.tcl"
FM_GATE_NETLIST=$(realpath "${2:?ASAP7 mapped implementation}")
out=$(realpath -m "${3:?fresh verification directory}")
case "$FM_TOP" in
  groq_mxm_col_int8) params= ;;
  groq_mxm_slice) params=P_ENABLE_FP8=0,P_ENABLE_FP16=0 ;;
  *) exit 2 ;;
esac
mkdir "$out"
cd "$out"
ln -s "$REPO/rtl" rtl
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
lib="$ASAP7_PDK/verilog/stdcell"
export FM_ASAP7_STD_V="$flow/asap7_seq_true.v"
for family in AO INVBUF OA SIMPLE; do
  FM_ASAP7_STD_V+=" $lib/asap7sc7p5t_${family}_RVT_TT_201020.v"
done
python3 -B "$flow/normalize_mxm.py" rtl/groq_mxm_slice.sv "$FM_TOP"
taskset -c "$OR_CPUS" yosys -p 'read_verilog -sv csa_check.sv; prep -top csa_check; sat -verify -prove mismatch 0' > csa.log 2>&1
grep 'SAT proof finished - no model found: SUCCESS' csa.log
export FM_RTL_FILES="rtl/groq_pkg.sv ref_mxm.sv" FM_OUT="$out/fm" FM_LIB_MODE=asap7_v
export FM_PARAMS="$params" FM_HIER_LEAF="" FM_SVF="" FM_MERGE_DUP_REGS=0
sha256sum "$flow/normalize_mxm.py" "$FM_SCRIPT" rtl/groq_mxm_slice.sv rtl/groq_pkg.sv \
  csa_check.sv ref_mxm.sv "$FM_GATE_NETLIST" $FM_ASAP7_STD_V > inputs.sha256
source "$flow/fm_local.sh"
if grep -E '^Error:|FM-399|FM-182' fm.log; then exit 1; fi
grep "^FM_EQUIV_PASS top=$FM_TOP" fm.log
grep '^Verification SUCCEEDED' fm.log
grep 'Passing compare points' fm.log
grep '^No unmatched points' fm/unmatched.rpt
grep '^No failing compare points' fm/failing.rpt
sha256sum --quiet -c inputs.sha256
