#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
export SAMPLER_MAPPED SAMPLER_ROUTED FM_ASAP7_STD_V
SAMPLER_MAPPED=$(realpath "${1:?mapped netlist}")
SAMPLER_ROUTED=$(realpath "${2:?routed netlist}")
out=$(realpath -m "${3:?fresh output directory}")
lib="$ASAP7_PDK/verilog/stdcell"
flow="$REPO/synth/dc_fm_openroad"
FM_ASAP7_STD_V="$flow/asap7_seq_true.v"
for family in AO INVBUF OA SIMPLE; do
  FM_ASAP7_STD_V+=" $lib/asap7sc7p5t_${family}_RVT_TT_201020.v"
done
mkdir -p "$(dirname "$out")"
mkdir "$out"
cd "$out"
sha256sum "$SAMPLER_MAPPED" "$SAMPLER_ROUTED" > inputs.sha256
taskset -c "$OR_CPUS" fm_shell -work_path fmwork -f "$flow/sampler_eco_fm.tcl" > fm.log 2>&1
if grep -E '^Error:|FM-399' fm.log; then exit 1; fi
grep '^Verification SUCCEEDED' fm.log
grep 'Passing compare points' fm.log
grep -F '0(0) Unmatched reference(implementation) compare points' fm.log
grep '^No unmatched points' unmatched.rpt
