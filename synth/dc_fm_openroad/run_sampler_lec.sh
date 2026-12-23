#!/usr/bin/env bash
# Resume the RTL-to-DC check from a mapped sampler and its original SVF.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
dc=$(realpath "${1:?pass the sampler dc directory}")
out=$(realpath -m "${2:?pass a fresh verification directory}")
mkdir -p "$(dirname "$out")"
mkdir "$out"
cd "$out"
export FM_TOP=groq_spec_sampler_pipe
export FM_RTL_FILES="$REPO/rtl/groq_spec_decode_tree_sampler.sv $REPO/rtl/$FM_TOP.sv"
export FM_GATE_NETLIST="$dc/${FM_TOP}_dc.v" FM_SVF="$dc/$FM_TOP.svf"
export FM_OUT="$out/fm" FM_PARAMS="" FM_HIER_LEAF="" FM_LIB_MODE=dc_db OR_CPUS
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
flow="$REPO/synth/dc_fm_openroad"
sha256sum "$REPO/rtl/groq_spec_decode_tree_sampler.sv" "$REPO/rtl/$FM_TOP.sv" \
  "$FM_GATE_NETLIST" "$FM_SVF" "$flow/fm_equiv.tcl" > inputs.sha256
source "$flow/fm_local.sh"
if grep '^Error:' fm.log; then exit 1; fi
grep '^Verification SUCCEEDED' fm.log
grep 'Passing compare points' fm.log
grep '^No unmatched points' fm/unmatched.rpt
grep -F '0(0) Unmatched reference(implementation) compare points' fm.log
