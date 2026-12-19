#!/usr/bin/env bash
# Commercial Physical & Formal Equivalence Signoff for Upgraded KV-Quant & New FWHT-16 RTL:
#   1. groq_fwht16_bf16_rotator                (Zero-Multiplier 2-Stage 16-Lane Walsh-Hadamard IP)
#   2. groq_c2c_kv_quant_rx_engine P_PIPE=0    (Legacy 1-Cycle MXFP8 + MXINT8 + AutoPromote)
#   3. groq_c2c_kv_quant_rx_engine P_PIPE=1    (Commercial 2-Stage High-Fmax >400 MHz Tapeout Mode)
set -euo pipefail

source /home/heyiran/docluka77-chip-verification/runs/groq_eng_20261218/env_groq.sh
OUT_ROOT="${1:-/home/heyiran/docluka77-chip-verification/runs/groq_eng_20261218/kv_fwht_signoff_v2}"
mkdir -p "$OUT_ROOT/dc" "$OUT_ROOT/fm" "$OUT_ROOT/nangate45"
cd "$REPO"

PD_ROOT="/home/heyiran/docluka77-chip-verification/runs/scale64/pd"

run_dc_fm() {
  local tag="$1" top="$2" files="$3" period="$4" params="$5"
  echo "=== [DC+FM] $tag ($top, params='$params', DC_T=${period}ns) ==="
  DC_TOP="$top" DC_FILES="$files" DC_OUT="$OUT_ROOT/dc/$tag" DC_PERIOD_NS="$period" \
    DC_PARAMS="$params" DC_KEEP_HIER="" DC_FAST_MAP="1" \
    taskset -c 20-23 dc_shell -no_gui -f synth/dc_fm_openroad/dc_synth.tcl \
    > "$OUT_ROOT/dc/${tag}.log" 2>&1
  FM_TOP="$top" FM_RTL_FILES="$files" FM_GATE_NETLIST="$OUT_ROOT/dc/$tag/${top}_dc.v" \
    FM_OUT="$OUT_ROOT/fm/$tag" FM_LIB_MODE="dc_db" FM_PARAMS="$params" FM_HIER_LEAF="" \
    taskset -c 20-23 fm_shell -overwrite -work_path "$OUT_ROOT/fm/${tag}_work" -f synth/dc_fm_openroad/fm_equiv.tcl \
    > "$OUT_ROOT/fm/${tag}.log" 2>&1
  grep -E 'FM_EQUIV_|Verification |Passing' "$OUT_ROOT/fm/${tag}.log" | tail -n 8 || true
}

run_yosys_or_n45() {
  local tag="$1" top="$2" slang_args="$3" period="$4" util="$5"
  local work="$OUT_ROOT/nangate45/$tag"
  mkdir -p "$work"
  echo "=== [Yosys+OpenROAD Nangate45] $tag ($top, T=${period}ns) ==="
  local lib_path="$PD_ROOT/platform/NangateOpenCellLibrary_typical.lib"
  taskset -c 20-23 yosys -m slang -q -l "$work/yosys.log" -p "
    read_slang --single-unit -DSYNTHESIS -Irtl --top $top $slang_args;
    hierarchy -check -top $top;
    proc; opt; fsm; opt; memory; opt; flatten; opt;
    techmap; opt;
    dfflibmap -liberty $lib_path;
    abc -liberty $lib_path -D $(awk "BEGIN{printf \"%d\", $period*1000}");
    setundef -zero; clean -purge;
    stat -liberty $lib_path;
    write_verilog -noattr $work/${top}_mapped.v
  "
  docker run --rm --network none --cpuset-cpus=20-23 --memory="4g" --memory-swap="4g" \
    --user "$(id -u):$(id -g)" \
    -v "$PD_ROOT:/pd:ro" \
    -v "$REPO:/repo:ro" \
    -v "$VIEWS:/views:ro" \
    -v "$CORNERS:/corners:ro" \
    -v "$work:/work" \
    -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    -e OR_TECH="nangate45" \
    -e OR_TOP="$top" \
    -e OR_NETLIST="/work/${top}_mapped.v" \
    -e OR_OUT="/work" \
    -e OR_VIEWS="/views" \
    -e OR_CORNERS="/corners" \
    -e OR_PLATFORM="/pd/platform" \
    -e OR_PERIOD_NS="$period" \
    -e OR_UTIL="$util" \
    -e OR_REPAIR_TNS="25" \
    -e OR_REPAIR_HOLD="1" \
    ubuntu:22.04 bash -lc "source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:\$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/openroad_pr.tcl" \
    > "$work/openroad.log" 2>&1
  awk '/OR_METRICS_BEGIN/,/OR_METRICS_END/' "$work/openroad.log" | grep -E 'OR_METRICS|Design area|worst slack|tns|Total|OPENROAD_DONE' || true
}

# Use relaxed class.db target (10.0ns) for fast DC->Formality LEC, and tight 2.2ns-2.5ns on real 45nm Nangate45 OpenROAD!
run_dc_fm "kv_quant_rx_pipe2" "groq_c2c_kv_quant_rx_engine" "rtl/groq_c2c_kv_quant_rx_engine.sv" "10.0" "P_PIPE_STAGE=1"
run_yosys_or_n45 "kv_quant_rx_pipe2" "groq_c2c_kv_quant_rx_engine" "-G P_PIPE_STAGE=1 rtl/groq_c2c_kv_quant_rx_engine.sv" "2.2" "0.45"

echo "ALL_KV_PIPE2_SIGNOFF_DONE"
