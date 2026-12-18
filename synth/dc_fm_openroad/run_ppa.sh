#!/usr/bin/env bash
# End-to-End Real PPA + Equivalence Flow:
#   1. Synopsys DC (X-2025.06-SP4) synthesis of upgraded Groq LPU modules
#   2. Synopsys Formality (X-2025.06) RTL vs DC gate netlist formal equivalence
#   3. Yosys + OpenROAD 2.0 P&R/CTS/Global-Route/Post-Route STA & Power on:
#      - IHP SG13G2 130nm (TT + SS slow-corner STA)
#      - Nangate45 45nm (TT technology-scaling reference)
#   4. Synopsys Formality RTL vs Yosys SG13G2 netlist equivalence check
#
# Usage: bash synth/dc_fm_openroad/run_ppa.sh <OUT_DIR> [CPUS]
set -euo pipefail
REPO=$(cd "$(dirname "$0")/../.." && pwd)
OUT=$(realpath -m "${1:?need OUT_DIR}")
CPUS="${2:-20,21}"
mkdir -p "$OUT"/{dc,fm,sg13,n45}

PD_ROOT="/home/heyiran/docluka77-chip-verification/runs/scale64/pd"
VIEWS="${VIEWS:-/home/heyiran/docluka77-chip-verification/runs/kv_sg13/public_views}"
CORNERS="${CORNERS:-/home/heyiran/docluka77-chip-verification/runs/kv_sg13_close/views}"
SG13_TT="$VIEWS/sg13g2_stdcell_typ_1p20V_25C.lib"
SG13_SS="$CORNERS/sg13g2_stdcell_slow_1p08V_125C.lib"
N45_LIB="$PD_ROOT/platform/NangateOpenCellLibrary_typical.lib"

run_dc_fm() {
  local mod="$1"
  local files="$2"
  local period="$3"
  local params="${4:-}"
  if [ -s "$OUT/dc/$mod/${mod}_dc.v" ] && grep -q "DC_SYNTH_DONE" "$OUT/dc/${mod}_dc.log" 2>/dev/null; then
    echo "=== [DC] $mod (CACHED) ==="
  else
    echo "=== [DC] $mod (period=${period}ns params='${params}') ==="
    (
      cd "$REPO"
      DC_TOP="$mod" DC_FILES="$files" DC_OUT="$OUT/dc/$mod" DC_PERIOD_NS="$period" DC_PARAMS="$params" \
        timeout -k 15 900 taskset -c "$CPUS" dc_shell -no_gui -f synth/dc_fm_openroad/dc_synth.tcl \
        > "$OUT/dc/${mod}_dc.log" 2>&1
    )
  fi
  grep -E "DC_SYNTH_DONE|Total cell area|slack \(|Total Dynamic Power" "$OUT/dc/${mod}_dc.log" "$OUT/dc/$mod"/*.rpt 2>/dev/null | head -n 8 || true

  if grep -q "^FM_EQUIV_PASS " "$OUT/fm/${mod}_dc_fm.log" 2>/dev/null; then
    echo "=== [Formality DC] $mod (CACHED PASS) ==="
  else
    echo "=== [Formality DC] $mod ==="
    (
      cd "$REPO"
      FM_TOP="$mod" FM_RTL_FILES="$files" FM_GATE_NETLIST="$OUT/dc/$mod/${mod}_dc.v" \
        FM_OUT="$OUT/fm/${mod}_dc" FM_LIB_MODE="dc_db" FM_PARAMS="$params" \
        timeout -k 15 240 taskset -c "$CPUS" fm_shell -f synth/dc_fm_openroad/fm_equiv.tcl \
        > "$OUT/fm/${mod}_dc_fm.log" 2>&1
    )
  fi
  grep -E "FM_EQUIV_|Verification SUCCEEDED|Verification FAILED" "$OUT/fm/${mod}_dc_fm.log" | tail -n 4 || true
}

run_yosys_openroad() {
  local tech="$1"
  local mod="$2"
  local files="$3"
  local period="$4"
  local gflags="${5:-}"
  local lib="$SG13_TT"
  local sub="sg13"
  if [ "$tech" = "nangate45" ]; then
    lib="$N45_LIB"
    sub="n45"
  fi
  local work="$OUT/$sub/$mod"
  mkdir -p "$work"

  if grep -q "OPENROAD_DONE" "$work/openroad.log" 2>/dev/null; then
    echo "=== [OpenROAD $tech] $mod (CACHED DONE) ==="
    return 0
  fi

  echo "=== [Yosys $tech] $mod ==="
  (
    cd "$REPO"
    taskset -c "$CPUS" yosys -m slang -p "
      read_slang -DSYNTHESIS -Irtl -Isram_ip ${gflags} --top ${mod} ${files};
      chformal -remove;
      synth -top ${mod} -flatten -noabc -noshare;
      dfflibmap -liberty ${lib};
      abc -fast -D $(awk "BEGIN{printf \"%d\", ${period}*1000}") -liberty ${lib};
      opt_clean -purge;
      hilomap -hicell $([ "$tech" = "sg13" ] && echo "sg13g2_tiehi L_HI" || echo "LOGIC1_X1 Z") -locell $([ "$tech" = "sg13" ] && echo "sg13g2_tielo L_LO" || echo "LOGIC0_X1 Z");
      stat -liberty ${lib};
      write_verilog -noattr ${work}/mapped.v
    " > "$work/yosys.log" 2>&1
  )
  grep -E "Chip area for module|Number of cells:" "$work/yosys.log" | tail -n 4 || true

  echo "=== [OpenROAD $tech] $mod (period=${period}ns) ==="
  docker run --rm --network none --cpuset-cpus="$CPUS" --memory 4g --memory-swap 4g \
    --user "$(id -u):$(id -g)" \
    -e HOME=/tmp -e TMPDIR=/tmp -e OMP_NUM_THREADS=2 -e OPENBLAS_NUM_THREADS=1 \
    -e OR_TECH="$tech" -e OR_TOP="$mod" -e OR_NETLIST="/work/mapped.v" \
    -e OR_OUT="/work" -e OR_PERIOD_NS="$period" -e OR_UTIL="0.45" \
    -e OR_VIEWS="/views" -e OR_CORNERS="/corners" -e OR_PLATFORM="/pd/platform" \
    -v "$PD_ROOT:/pd:ro" \
    -v "$VIEWS:/views:ro" \
    -v "$CORNERS:/corners:ro" \
    -v "$REPO/synth/dc_fm_openroad:/scripts:ro" \
    -v "$work:/work" \
    ubuntu:22.04 bash -c "source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:\$LD_LIBRARY_PATH && openroad -no_init -exit /scripts/openroad_pr.tcl" \
    > "$work/openroad.log" 2>&1
  grep -E "Design area|worst slack|tns|Total|OPENROAD_DONE" "$work/openroad.log" | tail -n 12 || true

  # If SG13, also run slow-corner (SS 1.08V 125C) post-route OpenSTA on routed_netlist + global.sdc!
  if [ "$tech" = "sg13" ]; then
    cat > "$work/sta_ss.tcl" << 'STAE'
read_liberty /corners/sg13g2_stdcell_slow_1p08V_125C.lib
read_verilog /work/routed_netlist.v
link_design $::env(OR_TOP)
read_sdc /work/global.sdc
puts "=== SG13_SS_CORNER ==="
report_worst_slack -max -digits 4
report_checks -path_delay max -digits 4
exit
STAE
    docker run --rm --network none --cpuset-cpus="$CPUS" --memory 2g --memory-swap 2g \
      --user "$(id -u):$(id -g)" \
      -e OR_TOP="$mod" \
      -v "$PD_ROOT:/pd:ro" -v "$CORNERS:/corners:ro" -v "$work:/work" \
      ubuntu:22.04 bash -c "source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:\$LD_LIBRARY_PATH && sta -no_init -exit /work/sta_ss.tcl" \
      > "$work/sta_ss.log" 2>&1
    grep -E "worst slack max|data arrival time" "$work/sta_ss.log" | tail -n 4 || true
  fi
}

# 1. Synopsys DC + Formality on upgraded Groq LPU modules (class.db reference periods)
run_dc_fm groq_retire_port  "rtl/groq_retire_port.sv"                                   "20.0" "WIDTH=35,LG_DEPTH=5"
run_dc_fm groq_nim_realsync "rtl/groq_pkg.sv rtl/groq_nim_realsync.sv"                  "25.0" ""
run_dc_fm groq_sxm_slice    "rtl/groq_pkg.sv rtl/groq_sxm_slice.sv"                     "20.0" ""
run_dc_fm groq_icu_slice    "rtl/groq_pkg.sv rtl/groq_icu_slice.sv"                     "25.0" ""
run_dc_fm groq_mxm_slice    "rtl/groq_pkg.sv rtl/groq_mxm_slice.sv"                     "100.0" ""
run_dc_fm groq_vxm_slice    "rtl/groq_pkg.sv rtl/groq_vxm_slice.sv"                     "100.0" ""

# 2. Yosys + OpenROAD 2.0 Real Silicon P&R + CTS + Global Route + Post-Route STA/Power on SG13G2 (130nm)
run_yosys_openroad sg13 groq_retire_port  "rtl/groq_retire_port.sv"  "10.0" "-G WIDTH=35 -G LG_DEPTH=5"
run_yosys_openroad sg13 groq_nim_realsync "rtl/groq_nim_realsync.sv" "12.0" ""
run_yosys_openroad sg13 groq_sxm_slice    "rtl/groq_sxm_slice.sv"    "10.0" ""
run_yosys_openroad sg13 groq_icu_slice    "rtl/groq_icu_slice.sv"    "12.0" ""
run_yosys_openroad sg13 groq_mxm_slice    "rtl/groq_mxm_slice.sv"    "20.0" ""
run_yosys_openroad sg13 groq_vxm_slice    "rtl/groq_vxm_slice.sv"    "20.0" ""

# 3. Formality RTL vs Yosys SG13G2 Netlist equivalence check (proves cross-tool Silicon Equivalence!)
for spec in \
  "groq_retire_port|rtl/groq_retire_port.sv|WIDTH=35,LG_DEPTH=5" \
  "groq_nim_realsync|rtl/groq_pkg.sv rtl/groq_nim_realsync.sv|" \
  "groq_sxm_slice|rtl/groq_pkg.sv rtl/groq_sxm_slice.sv|" \
  "groq_mxm_slice|rtl/groq_pkg.sv rtl/groq_mxm_slice.sv|"
do
  IFS="|" read -r mod files params <<< "$spec"
  echo "=== [Formality SG13G2] $mod ==="
  (
    cd "$REPO"
    VIEWS="$VIEWS" FM_TOP="$mod" FM_RTL_FILES="$files" FM_GATE_NETLIST="$OUT/sg13/$mod/mapped.v" \
      FM_OUT="$OUT/fm/${mod}_sg13" FM_LIB_MODE="sg13_v" FM_PARAMS="$params" \
      timeout -k 15 180 taskset -c "$CPUS" fm_shell -f synth/dc_fm_openroad/fm_equiv.tcl \
      > "$OUT/fm/${mod}_sg13_fm.log" 2>&1
  )
  grep -E "FM_EQUIV_|Verification SUCCEEDED|Verification FAILED" "$OUT/fm/${mod}_sg13_fm.log" | tail -n 5 || true
done

# 4. Yosys + OpenROAD 2.0 on Nangate45 (45nm) for real 130nm -> 45nm silicon scaling calibration!
run_yosys_openroad nangate45 groq_nim_realsync "rtl/groq_nim_realsync.sv" "3.0" ""
run_yosys_openroad nangate45 groq_mxm_slice    "rtl/groq_mxm_slice.sv"    "5.0" ""
run_yosys_openroad nangate45 groq_vxm_slice    "rtl/groq_vxm_slice.sv"    "5.0" ""

echo "ALL_PPA_FLOW_DONE out=$OUT"
