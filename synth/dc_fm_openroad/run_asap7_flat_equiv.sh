#!/usr/bin/env bash
# Verify the netlists from a published mapping run. Defaults to the generic
# synth -noabc boundary. A fourth argument selects mapped vs routed instead.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
export FM_TOP=${1:?top} OR_CPUS
mapped=$(realpath "${2:?mapped netlist}")
out=$(realpath -m "${3:?fresh output directory}")
if [[ $# == 4 ]]; then routed=$(realpath "$4"); fi
mkdir "$out"
cd "$out"
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
lib="$ASAP7_PDK/verilog/stdcell"
export FM_ASAP7_STD_V="$flow/asap7_seq_true.v"
for family in AO INVBUF OA SIMPLE; do
  FM_ASAP7_STD_V+=" $lib/asap7sc7p5t_${family}_RVT_TT_201020.v"
done
export FM_SCRIPT="$flow/asap7_flat_equiv.tcl"
if [[ $# == 4 ]]; then
  export FM_REF_MAPPED=1 FM_REFERENCE="$mapped" FM_IMPLEMENTATION="$routed"
else
  case "$FM_TOP" in
    groq_mxm_col_int8) params="" ;;
    groq_mxm_slice) params="-G P_ENABLE_FP8=0 -G P_ENABLE_FP16=0" ;;
    *) exit 2 ;;
  esac
  ln -s "$REPO/rtl" rtl
  taskset -c "$OR_CPUS" yosys -q -l generic.log -m slang -p "
    read_slang --single-unit --keep-hierarchy -DSYNTHESIS -Irtl --top $FM_TOP $params rtl/groq_pkg.sv rtl/groq_mxm_slice.sv;
    hierarchy -check -top $FM_TOP;
    synth -top $FM_TOP -noabc;
    flatten; setundef -zero; clean -purge;
    write_verilog -noattr generic.v
  "
  export FM_REF_MAPPED=0 FM_REFERENCE="$out/generic.v" FM_IMPLEMENTATION="$mapped"
fi
sha256sum "$FM_SCRIPT" "$FM_REFERENCE" "$FM_IMPLEMENTATION" $FM_ASAP7_STD_V > inputs.sha256
source "$flow/fm_local.sh"
if grep -E '^Error:|FM-399|FM-182' fm.log; then exit 1; fi
grep '^Verification SUCCEEDED' fm.log
grep 'Passing compare points' fm.log
grep '^No unmatched points' unmatched.rpt
grep '^No failing compare points' failing.rpt
grep "^ASAP7_NET_EQUIV_PASS $FM_TOP" fm.log
sha256sum --quiet -c inputs.sha256
