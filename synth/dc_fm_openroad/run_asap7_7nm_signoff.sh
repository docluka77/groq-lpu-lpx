#!/usr/bin/env bash
# Predictive ASAP7 7nm FinFET Physical Implementation (OpenROAD 2.0 TT 0.70V/25C + SS 0.63V/100C),
# 7nm Hard-SRAM Macro P&R (fakeram7_2048x39), and Cross-Tool Synopsys Formality 7nm LEC.
# Uses synth/dc_fm_openroad/asap7_dff_map_R.v to avoid Yosys 0.53+81 dfflibmap RESETN/SETN inversion bug.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
OUT_ROOT=$(realpath -m "${1:-$GROQ_RUNS/asap7_signoff_true}")
MODE="${2:-slices}"
native_checkpoint=0
paired=${OR_CFG_PAIRED:-0}
if [[ $paired == 1 ]]; then
  [[ $MODE == native_storage_mapped && ${4:-} == params && ${OR_NATIVE_PERIOD_NS:-2.00} == 2.00 ]] || exit 2
fi
if [[ ${IMEM_STOP_AT_SIZED:-0} == 1 ]]; then
  [[ $MODE == native_storage_mapped && ${4:-} == imem && ${OR_NATIVE_PERIOD_NS:-2.00} == 2.00 ]] || exit 2
  OR_STABLE_GPL=1
fi
if [[ $MODE == native_params_cts ]]; then
  MODE=native_params
  native_checkpoint=1
  OR_NATIVE_PERIOD_NS=2.00
fi
SEQ_LIB="$ASAP7_PDK/lib_unpacked/asap7sc7p5t_SEQ_RVT_TT_nldm_220123.lib"
COMB_LIB="$ASAP7_PDK/lib_unpacked/asap7_rvt_tt_comb.lib"
SRAM_LIB="$ASAP7_PDK/lib_unpacked/fakeram7_2048x39.lib"
DFF_MAP="$REPO/synth/dc_fm_openroad/asap7_dff_map_R.v"
STD_V="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t_AO_RVT_TT_201020.v $ASAP7_PDK/verilog/stdcell/asap7sc7p5t_INVBUF_RVT_TT_201020.v $ASAP7_PDK/verilog/stdcell/asap7sc7p5t_OA_RVT_TT_201020.v $REPO/synth/dc_fm_openroad/asap7_seq_true.v $ASAP7_PDK/verilog/stdcell/asap7sc7p5t_SIMPLE_RVT_TT_201020.v"

mkdir -p "$OUT_ROOT" "$OUT_ROOT/fm_asap7"
cd "$REPO"

run_asap7_block() {
  local tag="$1" top="$2" slang_args="$3" period_ns="$4" util="$5" rep_tns="$6" rep_hold="$7" sram_mac="${8:-0}" mem_gb="${9:-8g}"
  local work="$OUT_ROOT/$tag"
  mkdir -p "$work"
  local period_ps
  period_ps=$(awk "BEGIN{printf \"%d\", $period_ns * 1000}")
  echo ""
  echo "=== [ASAP7 7nm Predictive Yosys+OpenROAD] $tag ($top, T=${period_ns}ns=${period_ps}ps, sram=$sram_mac) ==="
  local extra_read=""
  local extra_def="-DSYNTHESIS"
  local bb_arg=""
  if [ "$sram_mac" = "1" ]; then
    extra_def="-DSYNTHESIS -DSYNTH_ASAP7_SRAM"
    extra_read="read_liberty -lib $SRAM_LIB;"
    cat > "$work/fakeram7_bb.sv" << 'BBEOF'
(* blackbox *)
module fakeram7_2048x39 (
  output logic [38:0] rd_out,
  input  logic [10:0] addr_in,
  input  logic        we_in,
  input  logic [38:0] wd_in,
  input  logic        clk,
  input  logic        ce_in
);
endmodule
BBEOF
    bb_arg="$work/fakeram7_bb.sv"
  fi
  local checkpoint="" check_macros=""
  if [[ $MODE == native_cluster ]]; then
    checkpoint="tee -o $work/initial.stat stat -top $top; write_rtlil $work/initial.il;"
  fi
  if [[ $MODE == native_* ]]; then
    check_macros="select -assert-count $expected t:fakeram7_2048x39; select -clear;"
  fi
  taskset -c "$OR_CPUS" yosys -m slang -q -l "$work/yosys.log" -p "
    $extra_read
    read_slang --single-unit --keep-hierarchy ${native_opts:-} $extra_def -Irtl -Isram_ip --top $top $bb_arg $slang_args;
    hierarchy -check -top $top;
    $checkpoint
    synth -top $top -noabc;
    dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01;
    techmap -map $DFF_MAP;
    opt;
    abc -liberty $COMB_LIB -D $period_ps;
    flatten; setundef -zero; clean -purge;
    $check_macros
    stat -liberty $SEQ_LIB -liberty $COMB_LIB;
    write_verilog -noattr $work/${top}_mapped.v
  "
  grep -E 'Chip area|Number of cells' "$work/yosys.log" | tail -n 3 || true
  # Reuse the full-chip mapping with native STA or an external backend.
  # Stop before any physical checks. Never report GRT on a netlist-only run.
  if [[ $MODE == chip_map ]]; then
    test -s "$work/${top}_mapped.v"
    sha256sum "$SEQ_LIB" "$COMB_LIB" "$DFF_MAP" "$work/${top}_mapped.v" > "$work/map.sha256"
    return 0
  fi
  run_asap7_physical "$tag" "$top" "$period_ns" "$util" "$rep_tns" "$rep_hold" "$sram_mac" "$mem_gb"
}

run_asap7_physical() {
  local tag="$1" top="$2" period_ns="$3" util="$4" rep_tns="$5" rep_hold="$6" sram_mac="$7" mem_gb="$8"
  local work="$OUT_ROOT/$tag"
  docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory="$mem_gb" --memory-swap="$mem_gb" \
    --user "$(id -u):$(id -g)" \
    -v "$PD_ROOT:/pd:ro" -v "$REPO:/repo:ro" -v "$ASAP7_PDK:/asap7:ro" -v "$work:/work" \
    -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    -e IMEM_STOP_AT_SIZED="${IMEM_STOP_AT_SIZED:-0}" -e OR_CFG_PAIRED="$paired" -e OR_NATIVE_CHECKPOINT="$native_checkpoint" -e OR_STABLE_GPL="${OR_STABLE_GPL:-0}" \
    -e OR_HOLD_MARGIN_PS="${OR_HOLD_MARGIN_PS:-0}" -e OR_THREADS="${OR_THREADS:-2}" -e OR_TECH="asap7" -e OR_ASAP7_PDK="/asap7" -e OR_TOP="$top" \
    -e OR_NETLIST="/work/${top}_mapped.v" -e OR_OUT="/work" \
    -e OR_PERIOD_NS="$period_ns" -e OR_UTIL="$util" -e OR_REPAIR_TNS="$rep_tns" \
    -e OR_REPAIR_HOLD="$rep_hold" -e OR_SRAM_MACROS="$sram_mac" \
    ubuntu:22.04 bash -lc "source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:\$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/openroad_pr.tcl" \
    > "$work/openroad.log" 2>&1 || { echo "OR_FAIL tag=$tag rc=$?" >&2; return 1; }
  if [[ $top == groq_native_imem && ${IMEM_STOP_AT_SIZED:-0} == 1 ]]; then
    grep -q '^IMEM_SIZED_CHECKPOINT$' "$work/openroad.log"
    test -s "$work/sized.sdc" && test -s "$work/sized.odb"
    return
  fi
  if [[ $native_checkpoint == 1 || $paired == 1 ]]; then
    grep -q '^NATIVE_POST_CTS_DONE top=groq_native_params$' "$work/openroad.log"
    test -s "$work/post_cts.sdc" && test -s "$work/post_cts.odb"
    return
  fi
  grep -q "^OPENROAD_DONE top=$top tech=asap7" "$work/openroad.log" || return 1
  awk '/OR_METRICS_BEGIN/,/OPENROAD_DONE/' "$work/openroad.log" \
    | grep -E 'OR_METRICS|Design area|Corner |slack \(|Total |OPENROAD_DONE' | head -n 30 || tail -n 20 "$work/openroad.log"
  grep -E 'Total .* overflow|Total wirelength' "$work/openroad.log" | tail -n 3 || true
}

run_fm_asap7() {
  local tag="$1" top="$2" rtl="$3" params="$4" merge_dup="${5:-0}"
  if [ ! -f "$OUT_ROOT/$tag/${top}_mapped.v" ]; then return 0; fi
  echo "=== [Formality Cross-Tool 7nm LEC] $tag ($top vs Predictive ASAP7 7nm Netlist, merge_dup=$merge_dup) ==="
  rm -rf "$OUT_ROOT/fm_asap7/${tag}_work" "$OUT_ROOT/fm_asap7/$tag"
  FM_TOP="$top" FM_RTL_FILES="$rtl" \
    FM_GATE_NETLIST="$OUT_ROOT/$tag/${top}_mapped.v" \
    FM_OUT="$OUT_ROOT/fm_asap7/$tag" FM_LIB_MODE="asap7_v" FM_ASAP7_STD_V="$STD_V" \
    FM_PARAMS="$params" FM_SVF="" FM_MERGE_DUP_REGS="$merge_dup" \
    timeout --kill-after=15s 300s taskset -c "$OR_CPUS" fm_shell -overwrite \
    -work_path "$OUT_ROOT/fm_asap7/${tag}_work" -f synth/dc_fm_openroad/fm_equiv.tcl \
    > "$OUT_ROOT/fm_asap7/${tag}.log" 2>&1 || echo "FM_ASAP7_RC=$?"
  grep -E 'FM_EQUIV_PASS|FM_EQUIV_FAIL|Verification |Passing compare|Failing compare' "$OUT_ROOT/fm_asap7/${tag}.log" | tail -n 6 || true
}

if [[ $MODE == native_matrix_mapped ]]; then
  src=$(realpath "${3:?full map}")
  prepared=$(realpath "${4:?checked native_cluster_import output}")
  OR_CPUS=${OR_CPUS%%,*}
  OR_THREADS=1
  export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
  taskset -pc "$OR_CPUS" "$$"
  (cd "$src"; sha256sum --quiet -c map.sha256)
  sha256sum --quiet -c "$src/inputs.sha256"
  (cd "$prepared"; sha256sum --quiet -c copied.sha256)
  flow="$REPO/synth/dc_fm_openroad"
  python3 -B "$flow/native_matrix_storage.py" "$src" "$prepared" "$OUT_ROOT"
  shift 4
  if [[ $# == 0 ]]; then set -- lmem lmem7w kernel; fi
  for part in "$@"; do
    case "$part" in
      kernel) expected=4 ;;
      lmem|lmem7w) expected=16 ;;
      *) exit 2 ;;
    esac
    tag=native_$part
    n="$OUT_ROOT/$tag"
    test ! -e "$n/openroad.log"
    if [[ $part == kernel && ${OR_NATIVE_KERNEL_BUFFERS:-0} == 1 ]]; then
      python3 -B "$flow/native_kernel_buffers.py" "$n"
    fi
    sha256sum "$flow"/{native_matrix_storage.py,native_kernel_buffers.py,openroad_pr.tcl,asap7_literal_ties.tcl,native_bank_grt.py,native_cluster_import.py,native_gate_storage.py,native_output_alias.py} \
      "$ASAP7_PDK"/lib_unpacked/fakeram7_2048x39{,_ss}.lib "$ASAP7_PDK"/lef/fakeram7_2048x39.lef \
      "$n/extraction.json" "$prepared/feedthrough.json" > "$n/flow.sha256"
    (cd "$n"; sha256sum --quiet -c copied.sha256)
    OR_HOLD_MARGIN_PS=${OR_HOLD_MARGIN_PS:-35}
    run_asap7_physical "$tag" "groq_$tag" "${OR_NATIVE_PERIOD_NS:-2.00}" 0.40 25 1 1 "${OR_NATIVE_MEMORY:-6g}"
    grep -F "ASAP7_SRAM_FLOORPLAN macros=$expected " "$n/openroad.log"
    sha256sum --quiet -c "$src/inputs.sha256" "$n/flow.sha256"
    (cd "$n"; sha256sum --quiet -c copied.sha256)
    python3 -B "$flow/native_bank_grt.py" "$n" "$ASAP7_PDK" >"$n/route.json"
    echo ASAP7_NATIVE_GRT_DONE "$tag"
  done
  exit 0
fi

if [[ $MODE == native_cluster_import || $MODE == native_cluster_mapped || $MODE == native_storage_mapped ]]; then
  # Enter P&R only after the full hierarchical map has been checked.
  src=$(realpath "${3:?native_cluster map directory}")
  OR_CPUS=${OR_CPUS%%,*}
  OR_THREADS=1
  export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
  taskset -pc "$OR_CPUS" "$$"
  (cd "$src"; sha256sum --quiet -c map.sha256)
  sha256sum --quiet -c "$src/inputs.sha256"
  test -s "$src/groq_native_cluster_mapped.v"
  if [[ $MODE != native_storage_mapped ]]; then
    tag=native_cluster
    expected=944
    n="$OUT_ROOT/$tag"
    mkdir "$n"
    python3 -B synth/dc_fm_openroad/native_cluster_import.py "$src" "$n"
    (cd "$n"; sha256sum *.pins ecc.v dma.v pcs0.v pcs1.v alias_*.v feedthrough.json >>copied.sha256)
  else
    case "${4:?imem, kv or params}" in
      imem) expected=512 ;;
      kv) expected=64 ;;
      params) expected=80 ;;
      *) exit 2 ;;
    esac
    tag=native_$4
    n="$OUT_ROOT/$tag"
    python3 -B synth/dc_fm_openroad/native_gate_storage.py "$src" "$OUT_ROOT"
    python3 -B - "$n/extraction.json" "groq_${tag}_mapped.v" > "$n/copied.sha256" <<'PYMETA'
import json, sys
print(json.load(open(sys.argv[1]))["sha256"], " "+sys.argv[2])
PYMETA
  fi
  cp "$src/inputs.sha256" "$n/"
  (cd "$n"; sha256sum --quiet -c copied.sha256)
  if [[ $tag == native_kv ]]; then
    python3 -B synth/dc_fm_openroad/native_kv_import.py "$n"
    (cd "$n"; sha256sum --quiet -c copied.sha256)
  fi
  python3 -B - "$REPO/synth/dc_fm_openroad" "$n" "groq_$tag" "$expected" <<'PYCOUNT'
from pathlib import Path
import sys
sys.path.insert(0,sys.argv[1])
from native_bank_grt import mapped_sram_count
count=mapped_sram_count(Path(sys.argv[2])/(sys.argv[3]+'_mapped.v'), sys.argv[3])
if count!=int(sys.argv[4]):
    raise ValueError("hierarchy count: "+str(count))
print("MAPPED_SRAM_COUNT",count)
PYCOUNT
  cd "$REPO"
  sha256sum "$REPO"/synth/dc_fm_openroad/{openroad_pr.tcl,asap7_literal_ties.tcl,native_bank_grt.py} \
    "$ASAP7_PDK"/lib_unpacked/fakeram7_2048x39{,_ss}.lib \
    "$ASAP7_PDK"/lef/fakeram7_2048x39.lef >"$n/flow.sha256"
  if [[ $tag == native_kv ]]; then
    sha256sum "$REPO/synth/dc_fm_openroad/native_kv_import.py" >>"$n/flow.sha256"
  fi
  if [[ $paired == 1 ]];then
    sha256sum "$REPO"/synth/dc_fm_openroad/native_cfg_placement.tcl >>"$n/flow.sha256"
  fi
  if [[ $tag == native_cluster ]]; then
    sha256sum "$REPO"/synth/dc_fm_openroad/{native_cluster_import.py,native_cluster_pins.tcl,native_gate_storage.py,native_output_alias.py} >>"$n/flow.sha256"
    for unit in ecc dma pcs0 pcs1 alias_ecc0 alias_div0 alias_dma0 alias_head0 alias_mxm{0,1,2} alias_pcs{0,1}; do
      docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=1g --memory-swap=1g \
        --user "$(id -u):$(id -g)" \
        -v "$PD_ROOT:/pd:ro" -v "$REPO:/repo:ro" -v "$ASAP7_PDK:/asap7:ro" -v "$n:/work" \
        -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
        -e FEED_TOP="$unit" ubuntu:22.04 bash -lc \
        'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/native_cluster_pins.tcl' \
        >"$n/$unit.import.log" 2>&1
      grep "^NATIVE_FEED_PASS $unit " "$n/$unit.import.log"
    done
    sha256sum --quiet -c "$n/inputs.sha256" "$n/flow.sha256"
    (cd "$n"; sha256sum --quiet -c copied.sha256)
    if [[ $MODE == native_cluster_import ]]; then
      echo NATIVE_CLUSTER_LEAF_IMPORT_DONE
      exit 0
    fi
  fi
  OR_HOLD_MARGIN_PS=${OR_HOLD_MARGIN_PS:-35}
  run_asap7_physical "$tag" "groq_$tag" "${OR_NATIVE_PERIOD_NS:-2.00}" 0.40 25 1 1 "${OR_NATIVE_MEMORY:-14g}"
  grep -F "ASAP7_SRAM_FLOORPLAN macros=$expected " "$n/openroad.log"
  sha256sum --quiet -c "$n/inputs.sha256" "$n/flow.sha256"
  (cd "$n"; sha256sum --quiet -c copied.sha256)
  if [[ $paired == 1 ]];then
    grep -qx NATIVE_CFG_PAIRED "$n/openroad.log"
    echo ASAP7_NATIVE_CFG_CTS
    exit 0
  fi
  if [[ $tag == native_imem && ${IMEM_STOP_AT_SIZED:-0} == 1 ]]; then
    echo ASAP7_NATIVE_IMEM_SIZED
    exit 0
  fi
  python3 -B synth/dc_fm_openroad/native_bank_grt.py "$n" "$ASAP7_PDK" >"$n/route.json"
  if [[ $tag == native_kv ]]; then
    python3 -B synth/dc_fm_openroad/native_kv_pins.py "$n" >"$n/pins.json"
  fi
  echo ASAP7_NATIVE_GRT_DONE "$tag"
  exit 0
fi

if [[ $MODE == native_params || $MODE == native_imem || $MODE == native_cluster ]]; then
  # No reduced-depth overrides. Everything below is single-threaded.
  OR_CPUS=${OR_CPUS%%,*}
  OR_THREADS=1
  export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
  native_opts="-j 1 --unroll-limit=100000"
  case "$MODE" in
    native_params) rtl="rtl/groq_native_params.sv"; expected=80 ;;
    native_imem) rtl="rtl/groq_pkg.sv rtl/groq_icu_slice.sv rtl/groq_native_imem.sv"; expected=$((8*16*4)) ;;
    native_cluster) rtl=$(grep -v '^+' uvm_tb/vcs/native_layer/dut.f | xargs); expected=$((8*16*4+8*4+80+20*4*2*2)) ;;
  esac
  n="$OUT_ROOT/$MODE"
  mkdir "$n"
  sha256sum $rtl rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv "$SRAM_LIB" "$COMB_LIB" "$SEQ_LIB" "$DFF_MAP" >"$n/inputs.sha256"
  OR_HOLD_MARGIN_PS=${OR_HOLD_MARGIN_PS:-35}
  run_asap7_block "$MODE" "groq_$MODE" "$rtl" "${OR_NATIVE_PERIOD_NS:-2.00}" 0.40 25 1 1 "${OR_NATIVE_MEMORY:-14g}"
  grep -F "ASAP7_SRAM_FLOORPLAN macros=$expected " "$n/openroad.log"
  sha256sum --quiet -c "$n/inputs.sha256"
  if [[ $native_checkpoint == 1 ]]; then
    echo "ASAP7_NATIVE_CTS_DONE $MODE"
    exit 0
  fi
  test -s "$n/global.odb"
  echo "ASAP7_NATIVE_GRT_DONE $MODE"
  exit 0
fi

if [[ $MODE == sampler_pipe ]]; then
  # Keep the 1200 ps setup constraint. Reserve margin during placement to
  # absorb the min-delay change after clock and data nets are routed.
  OR_HOLD_MARGIN_PS=${OR_HOLD_MARGIN_PS:-35}
  run_asap7_block "sampler_pipe" "groq_spec_sampler_pipe" \
    "rtl/groq_spec_decode_tree_sampler.sv rtl/groq_spec_sampler_pipe.sv" "1.20" "0.45" "25" "1" "0" "4g"
fi

if [[ $MODE == sampler ]]; then
  # Standalone, identical constraints. Avoid reusing the historical full-chip tag.
  run_asap7_block "sampler_legacy" "groq_spec_decode_tree_sampler" \
    "rtl/groq_spec_decode_tree_sampler.sv" "1.20" "0.45" "25" "1" "0" "4g"
  run_asap7_block "sampler_pipe" "groq_spec_sampler_pipe" \
    "rtl/groq_spec_decode_tree_sampler.sv rtl/groq_spec_sampler_pipe.sv" "1.20" "0.45" "25" "1" "0" "4g"
fi

if [ "$MODE" = "slices" ] || [ "$MODE" = "all" ]; then
  run_asap7_block "csr_ctrl_v2"        "groq_csr_ctrl"               "rtl/groq_pkg.sv rtl/groq_csr_ctrl.sv"                                                                "1.00" "0.45" "25" "1"
  run_asap7_block "axis_dma_bridge"    "groq_axis_dma_bridge"        "-G P_ASYNC_CDC=1 -G P_FIFO_ADDR_W=3 rtl/groq_rst_sync.sv rtl/groq_async_fifo_cdc.sv rtl/groq_axis_dma_bridge.sv" "0.80" "0.45" "25" "1"
  run_asap7_block "retire_port"        "groq_retire_port"            "-G WIDTH=35 -G LG_DEPTH=5 rtl/groq_retire_port.sv"                                                    "0.80" "0.45" "25" "1"
  run_asap7_block "icu_slice"          "groq_icu_slice"              "rtl/groq_pkg.sv rtl/groq_icu_slice.sv"                                                               "1.00" "0.45" "25" "1"
  run_asap7_block "sxm_slice"          "groq_sxm_slice"              "rtl/groq_pkg.sv rtl/groq_sxm_slice.sv"                                                               "0.80" "0.45" "25" "1"
  run_asap7_block "c2c_serdes_pcs"     "groq_c2c_serdes_pcs"         "rtl/groq_pkg.sv rtl/groq_c2c_serdes_pcs.sv"                                                          "0.80" "0.45" "25" "1"
  run_asap7_block "nim_realsync"       "groq_nim_realsync"           "rtl/groq_pkg.sv rtl/groq_nim_realsync.sv"                                                            "1.00" "0.45" "25" "1"
  run_asap7_block "fwht16_rotator"     "groq_fwht16_bf16_rotator"    "rtl/groq_fwht16_bf16_rotator.sv"                                                                     "1.00" "0.45" "25" "1"
  run_asap7_block "kv_quant_pipe2"     "groq_c2c_kv_quant_rx_engine" "-G P_PIPE_STAGE=1 rtl/groq_c2c_kv_quant_rx_engine.sv"                                                "1.00" "0.45" "25" "1"
  run_asap7_block "vxm_slice_pipe2"    "groq_vxm_slice"              "-G P_PIPE_STAGE=1 rtl/groq_pkg.sv rtl/groq_vxm_slice.sv"                                             "1.10" "0.45" "25" "1"
  run_asap7_block "head_reduce_pipe2"  "groq_head_reduce"            "-G P_PIPE_ARGMAX=1 rtl/groq_head_reduce.sv"                                                          "1.10" "0.45" "25" "1"
  run_asap7_block "mem_slice_7nm_sram" "groq_mem_slice"              "-G NUM_BANKS=4 -G BANK_ID_W=2 -G BANK_ADDR_W=11 -G BANK_DEPTH=2048 -G ASAP7_FULL_WORD_ONLY=1 sram_ip/groq_sram_ecc_secded.sv sram_ip/groq_mem_agu.sv sram_ip/groq_sram_macro_sp.sv sram_ip/groq_mem_slice.sv" "1.40" "0.45" "25" "1" "1"
fi

if [ "$MODE" = "sram" ]; then
  run_asap7_block "mem_slice_7nm_sram" "groq_mem_slice"              "-G NUM_BANKS=4 -G BANK_ID_W=2 -G BANK_ADDR_W=11 -G BANK_DEPTH=2048 -G ASAP7_FULL_WORD_ONLY=1 sram_ip/groq_sram_ecc_secded.sv sram_ip/groq_mem_agu.sv sram_ip/groq_sram_macro_sp.sv sram_ip/groq_mem_slice.sv" "1.40" "0.45" "25" "1" "1"
fi

if [ "$MODE" = "mxm" ] || [ "$MODE" = "all" ]; then
  run_asap7_block "mxm_slice_16x16"    "groq_mxm_slice"              "-G P_ENABLE_FP8=0 -G P_ENABLE_FP16=0 rtl/groq_pkg.sv rtl/groq_mxm_slice.sv"                          "1.20" "0.50" "25" "1" "0" "10g"
fi

if [ "$MODE" = "fm" ] || [ "$MODE" = "all" ]; then
  run_fm_asap7 "csr_ctrl_v2"       "groq_csr_ctrl"               "rtl/groq_pkg.sv rtl/groq_csr_ctrl.sv" "" "0"
  run_fm_asap7 "axis_dma_bridge"   "groq_axis_dma_bridge"        "rtl/groq_rst_sync.sv rtl/groq_async_fifo_cdc.sv rtl/groq_axis_dma_bridge.sv" "P_ASYNC_CDC=1,P_FIFO_ADDR_W=3" "1"
  run_fm_asap7 "retire_port"       "groq_retire_port"            "rtl/groq_retire_port.sv" "WIDTH=35,LG_DEPTH=5" "0"
  run_fm_asap7 "icu_slice"         "groq_icu_slice"              "rtl/groq_pkg.sv rtl/groq_icu_slice.sv" "" "0"
  run_fm_asap7 "sxm_slice"         "groq_sxm_slice"              "rtl/groq_pkg.sv rtl/groq_sxm_slice.sv" "" "0"
  run_fm_asap7 "c2c_serdes_pcs"    "groq_c2c_serdes_pcs"         "rtl/groq_pkg.sv rtl/groq_c2c_serdes_pcs.sv" "" "0"
  run_fm_asap7 "nim_realsync"      "groq_nim_realsync"           "rtl/groq_pkg.sv rtl/groq_nim_realsync.sv" "" "0"
  run_fm_asap7 "fwht16_rotator"    "groq_fwht16_bf16_rotator"    "rtl/groq_fwht16_bf16_rotator.sv" "" "0"
  run_fm_asap7 "kv_quant_pipe2"    "groq_c2c_kv_quant_rx_engine" "rtl/groq_c2c_kv_quant_rx_engine.sv" "P_PIPE_STAGE=1" "1"
  run_fm_asap7 "vxm_slice_pipe2"   "groq_vxm_slice"              "rtl/groq_pkg.sv rtl/groq_vxm_slice.sv" "P_PIPE_STAGE=1" "0"
fi

if [ "$MODE" = "chip_map" ] || [ "$MODE" = "fullchip" ] || [ "$MODE" = "all" ]; then
  CHIP_FILES="rtl/groq_pkg.sv sram_ip/groq_sram_ecc_secded.sv sram_ip/groq_mem_agu.sv sram_ip/groq_sram_macro_sp.sv sram_ip/groq_mem_slice.sv rtl/groq_icu_slice.sv rtl/groq_stream_fabric.sv rtl/groq_nim_realsync.sv rtl/groq_sxm_slice.sv rtl/groq_vxm_slice.sv rtl/groq_mxm_slice.sv rtl/groq_lpu_top.sv rtl/groq_lpu_imem.sv rtl/groq_rst_sync.sv rtl/groq_async_fifo_cdc.sv rtl/groq_axis_dma_bridge.sv rtl/groq_pcie_c2c_dma.sv rtl/groq_power_droop_controller.sv rtl/groq_c2c_serdes_pcs.sv rtl/groq_fwht16_bf16_rotator.sv rtl/groq_c2c_kv_quant_rx_engine.sv rtl/groq_mxfp8_nvfp4_dot_engine.sv rtl/groq_spec_decode_tree_sampler.sv rtl/groq_spec_sampler_pipe.sv rtl/groq_csr_ctrl.sv rtl/groq_lpu_chip_top.sv"
  run_asap7_block "chip_top_v2_lpx_7nm" "groq_lpu_chip_top" \
    "-G P_NUM_SUPERLANES=1 -G P_MEM_BANKS=4 -G P_MEM_BANK_ID_W=2 -G P_MEM_ADDR_W=3 -G P_IMEM_DEPTH=8 -G P_MXM_ENABLE_FP8=0 -G P_MXM_ENABLE_FP16=0 -G P_VXM_PIPE_STAGE=1 -G P_ENABLE_LPX_ENGINES=1 -G P_ENABLE_AXIS_CDC=1 -G P_SPEC_PIPELINE=1 $CHIP_FILES" \
    "1.20" "0.45" "0" "0" "0" "${OR_CHIP_MEMORY:-12g}"
  chip="$OUT_ROOT/chip_top_v2_lpx_7nm"
  if [[ $MODE == chip_map ]]; then
    echo "ASAP7_CHIP_MAP_DONE $chip"
    exit 0
  fi
  timing_rc=0
  python3 -B "$REPO/synth/dc_fm_openroad/check_chip_grt.py" "$chip/openroad.log" "$chip/global.sdc" \
    > "$chip/metrics.json" || timing_rc=$?
  echo "$timing_rc" > "$chip/timing.rc"
  if [[ $timing_rc == 2 ]]; then
    echo "ASAP7 full-chip GRT completed with open timing or electrical checks. Inspect $chip/metrics.json" >&2
  elif [[ $timing_rc != 0 ]]; then
    exit "$timing_rc"
  fi
fi

echo "ASAP7_7NM_SILICON_TRUE_${MODE}_DONE"
