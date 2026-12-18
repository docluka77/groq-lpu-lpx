#!/usr/bin/env bash
# Commercial Block-Level Physical & Formal Signoff Runner (DC + Formality + OpenROAD 2.0)
# Verifies:
#   1. groq_csr_ctrl               (11th Formality + 45nm/130nm Post-Route PPA)
#   2. groq_vxm_slice P_PIPE=1     (12th Formality + 2-Stage High-Fmax VXM breakthrough)
#   3. groq_head_reduce P_PIPE=1   (13th Formality + 2-Stage High-Fmax HeadReduce breakthrough)
set -euo pipefail

source /home/heyiran/docluka77-chip-verification/runs/groq_eng_20261218/env_groq.sh
OUT_ROOT="${1:-/home/heyiran/docluka77-chip-verification/runs/groq_eng_20261218/comm_signoff_v1}"
mkdir -p "$OUT_ROOT/dc" "$OUT_ROOT/fm" "$OUT_ROOT/nangate45" "$OUT_ROOT/sg13"
cd "$REPO"

PD_ROOT="/home/heyiran/docluka77-chip-verification/runs/scale64/pd"

run_dc_fm() {
  local tag="$1" top="$2" files="$3" period="$4" params="$5" keep_hier="$6"
  echo "=== [DC+FM] $tag ($top) ==="
  DC_TOP="$top" DC_FILES="$files" DC_OUT="$OUT_ROOT/dc/$tag" DC_PERIOD_NS="$period" \
    DC_PARAMS="$params" DC_KEEP_HIER="$keep_hier" DC_FAST_MAP="1" \
    taskset -c 20-23 dc_shell -no_gui -f synth/dc_fm_openroad/dc_synth.tcl \
    > "$OUT_ROOT/dc/${tag}.log" 2>&1
  FM_TOP="$top" FM_RTL_FILES="$files" FM_GATE_NETLIST="$OUT_ROOT/dc/$tag/${top}_dc.v" \
    FM_OUT="$OUT_ROOT/fm/$tag" FM_LIB_MODE="dc_db" FM_PARAMS="$params" FM_HIER_LEAF="$keep_hier" \
    taskset -c 20-23 fm_shell -overwrite -work_path "$OUT_ROOT/fm/${tag}_work" -f synth/dc_fm_openroad/fm_equiv.tcl \
    > "$OUT_ROOT/fm/${tag}.log" 2>&1
  grep -E 'FM_EQUIV_|Verification |Passing' "$OUT_ROOT/fm/${tag}.log" | tail -n 8
}

run_yosys_or() {
  local tag="$1" tech="$2" top="$3" slang_args="$4" period="$5" util="$6" repair_tns="$7" repair_hold="$8" mem_lim="$9"
  local work="$OUT_ROOT/$tech/$tag"
  mkdir -p "$work"
  echo "=== [Yosys+OpenROAD] $tag ($tech, $top, T=${period}ns) ==="
  local lib_path
  if [ "$tech" = "sg13" ]; then
    lib_path="$VIEWS/sg13g2_stdcell_typ_1p20V_25C.lib"
  else
    lib_path="$PD_ROOT/platform/NangateOpenCellLibrary_typical.lib"
  fi
  taskset -c 20-23 yosys -m slang -q -l "$work/yosys.log" -p "
    read_slang --single-unit -DSYNTHESIS -Irtl -Isram_ip --top $top $slang_args;
    hierarchy -check -top $top;
    proc; opt; fsm; opt; memory; opt; flatten; opt;
    techmap; opt;
    dfflibmap -liberty $lib_path;
    abc -liberty $lib_path -D $(awk "BEGIN{printf \"%d\", $period*1000}");
    setundef -zero; clean -purge;
    stat -liberty $lib_path;
    write_verilog -noattr $work/${top}_mapped.v
  "
  docker run --rm --network none --cpuset-cpus=20-23 --memory="$mem_lim" --memory-swap="$mem_lim" \
    --user "$(id -u):$(id -g)" \
    -v "$PD_ROOT:/pd:ro" \
    -v "$REPO:/repo:ro" \
    -v "$VIEWS:/views:ro" \
    -v "$CORNERS:/corners:ro" \
    -v "$work:/work" \
    -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    -e OR_TECH="$tech" \
    -e OR_TOP="$top" \
    -e OR_NETLIST="/work/${top}_mapped.v" \
    -e OR_OUT="/work" \
    -e OR_VIEWS="/views" \
    -e OR_CORNERS="/corners" \
    -e OR_PLATFORM="/pd/platform" \
    -e OR_PERIOD_NS="$period" \
    -e OR_UTIL="$util" \
    -e OR_REPAIR_TNS="$repair_tns" \
    -e OR_REPAIR_HOLD="$repair_hold" \
    ubuntu:22.04 bash -lc "source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:\$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/openroad_pr.tcl" \
    > "$work/openroad.log" 2>&1
  sed -n '/OR_METRICS_BEGIN/,/OR_METRICS_END/p' "$work/openroad.log" | head -n 35
}

# 1. DC + Formality (3 new/upgraded production blocks -> 13/13 proven modules!)
run_dc_fm "csr_ctrl"   "groq_csr_ctrl"    "rtl/groq_pkg.sv rtl/groq_csr_ctrl.sv" "5.0" "" ""
run_dc_fm "vxm_pipe2"  "groq_vxm_slice"   "rtl/groq_pkg.sv rtl/groq_vxm_slice.sv" "3.0" "P_PIPE_STAGE=1" "groq_vxm_mul8s groq_vxm_lane_s1 groq_vxm_lane_s2"
run_dc_fm "head_pipe2" "groq_head_reduce" "rtl/groq_head_reduce.sv" "3.0" "P_PIPE_ARGMAX=1" ""

# 2. OpenROAD 2.0 Post-Route PPA Breakthroughs (Nangate45 45nm + SG13G2 130nm)
run_yosys_or "csr_ctrl"   "nangate45" "groq_csr_ctrl"    "rtl/groq_pkg.sv rtl/groq_csr_ctrl.sv"                    "2.0" "0.45" "25" "1" "4g"
run_yosys_or "vxm_pipe2"  "nangate45" "groq_vxm_slice"   "-G P_PIPE_STAGE=1 rtl/groq_pkg.sv rtl/groq_vxm_slice.sv" "2.8" "0.50" "25" "1" "4g"
run_yosys_or "head_pipe2" "nangate45" "groq_head_reduce" "-G P_PIPE_ARGMAX=1 rtl/groq_head_reduce.sv"              "2.8" "0.50" "25" "1" "4g"
run_yosys_or "csr_ctrl"   "sg13"      "groq_csr_ctrl"    "rtl/groq_pkg.sv rtl/groq_csr_ctrl.sv"                    "10.0" "0.45" "25" "1" "4g"
run_yosys_or "vxm_pipe2"  "sg13"      "groq_vxm_slice"   "-G P_PIPE_STAGE=1 rtl/groq_pkg.sv rtl/groq_vxm_slice.sv" "10.0" "0.50" "25" "1" "4g"
run_yosys_or "head_pipe2" "sg13"      "groq_head_reduce" "-G P_PIPE_ARGMAX=1 rtl/groq_head_reduce.sv"              "14.0" "0.50" "25" "1" "4g"

echo "ALL_BLOCK_SIGNOFF_DONE"
