#!/usr/bin/env bash
# Differential simulation plus a matched class.db comparison and SVF-guided LEC.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
export OR_CPUS
out=$(realpath -m "${1:-$GROQ_RUNS/sampler-$(date +%Y%m%d-%H%M%S)}")
mkdir -p "$(dirname "$out")"
mkdir "$out" "$out/sim"
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
legacy=groq_spec_decode_tree_sampler
pipe=groq_spec_sampler_pipe
flow="$REPO/synth/dc_fm_openroad"
cd "$out/sim"
taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps -top tb_spec_sampler_pipe \
  "$REPO/rtl/$legacy.sv" "$REPO/rtl/$pipe.sv" "$REPO/formal/tb_spec_sampler_pipe.sv" > compile.log 2>&1
for seed in 9504 77121 17; do
  taskset -c "$OR_CPUS" ./simv "+ntb_random_seed=$seed" > "sim-$seed.log" 2>&1
  grep '^SAMPLER_PIPE_PASS ' "sim-$seed.log"
done
tops=("$legacy" "$pipe")
if [[ ${SAMPLER_PIPE_ONLY:-0} == 1 ]]; then tops=("$pipe"); fi
for top in "${tops[@]}"; do
  mkdir "$out/$top"
  cd "$out/$top"
  files="$REPO/rtl/$legacy.sv"
  if [[ $top == "$pipe" ]]; then files+=" $REPO/rtl/$pipe.sv"; fi
  DC_TOP="$top" DC_FILES="$files" DC_OUT="$PWD/dc" DC_PERIOD_NS=120.0 \
    DC_PARAMS="" DC_KEEP_HIER="" DC_SVF=1 DC_FAST_MAP=1 \
    taskset -c "$OR_CPUS" dc_shell -no_gui -f "$flow/dc_synth.tcl" > dc.log 2>&1
  if grep -q '^Error:' dc.log || ! grep -q "^DC_SYNTH_DONE top=$top" dc.log; then
    echo "DC failed, see $PWD/dc.log" >&2
    exit 1
  fi
  echo "$top class.db"
  grep 'Total cell area:' dc/area.rpt
  grep -m1 'data arrival time' dc/timing.rpt
  grep -m1 'slack (' dc/timing.rpt
done
# The original single-cycle core also has a hierarchical proof in the v2 flow.
if [[ -n ${GROQ_FM_LOCAL_IPV4:-} ]]; then
  bash "$flow/run_sampler_lec.sh" "$PWD/dc" "$PWD/lec"
  exit 0
fi
FM_TOP="$pipe" FM_RTL_FILES="$files" FM_GATE_NETLIST="$PWD/dc/${pipe}_dc.v" \
  FM_OUT="$PWD/fm" FM_PARAMS="" FM_HIER_LEAF="" FM_LIB_MODE=dc_db FM_SVF="$PWD/dc/$pipe.svf" \
  taskset -c "$OR_CPUS" fm_shell -overwrite -work_path "$PWD/fmwork" \
    -f "$flow/fm_equiv.tcl" > fm.log 2>&1
grep '^Verification SUCCEEDED' fm.log
grep 'Passing compare points' fm.log
grep '^No unmatched points' fm/unmatched.rpt
