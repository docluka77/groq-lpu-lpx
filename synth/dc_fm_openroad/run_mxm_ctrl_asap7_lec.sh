#!/usr/bin/env bash
# Cross-check the same ASAP7 mapping and sequential pin model as the LPX run.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
root=$(realpath -m "${1:?pass a fresh output directory}")
shift
mkdir "$root"
export OR_CPUS OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
v="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
lib="$ASAP7_PDK/lib_unpacked/asap7_rvt_tt_comb.lib"
export FM_ASAP7_STD_V="${v}_AO_RVT_TT_201020.v ${v}_INVBUF_RVT_TT_201020.v ${v}_OA_RVT_TT_201020.v $flow/asap7_seq_true.v ${v}_SIMPLE_RVT_TT_201020.v"
if (($# == 0)); then set -- groq_csr_ctrl groq_icu_slice groq_mxm_mul8s groq_mxm_col_int8 groq_mxm_slice; fi
for top in "$@"; do (
  params= slang=
  case "$top" in
    groq_kv_commit)
      width=${KV_WIDTH:-140}
      [[ $width =~ ^[1-9][0-9]*$ ]] || { echo "Invalid KV_WIDTH: $width" >&2; exit 2; }
      params="P_WIDTH=$width"
      file=$top; slang="-G P_WIDTH=$width" ;;
    groq_lpu_imem) file=$top; params=P_DEPTH=8; slang='-G P_DEPTH=8' ;;
    groq_csr_ctrl|groq_icu_slice|groq_mxm_zero_select|groq_mem_bank_claim|groq_nim_realsync) file=$top ;;
    groq_mxm_mul8s|groq_mxm_col_int8) file=groq_mxm_slice ;;
    groq_mxm_slice)
      file=groq_mxm_slice
      params=P_ENABLE_FP8=0,P_ENABLE_FP16=0
      slang='-G P_ENABLE_FP8=0 -G P_ENABLE_FP16=0' ;;
    *) echo "Unsupported top $top" >&2; exit 2 ;;
  esac
  if [[ $top == groq_icu_slice && ${GROQ_PC_ROW:-0} == 1 ]]; then
    params=P_PC_ROW=1; slang='-G P_PC_ROW=1'
  fi
  out="$root/$top"
  mkdir "$out"
  cd "$out"
  ln -s "$REPO/rtl" rtl
  export FM_TOP="$top" FM_RTL_FILES="rtl/groq_pkg.sv rtl/$file.sv" FM_GATE_NETLIST="$out/${top}_mapped.v"
  export FM_OUT="$out/fm" FM_LIB_MODE=asap7_v FM_PARAMS="$params" FM_HIER_LEAF="" FM_SVF="" FM_MERGE_DUP_REGS=0
  sha256sum rtl/groq_pkg.sv "rtl/$file.sv" "$flow/asap7_dff_map_R.v" "$flow/fm_equiv.tcl" "$lib" $FM_ASAP7_STD_V > inputs.sha256
  if [[ $top == groq_lpu_imem ]]; then
    bash "$flow/prove_imem_rows.sh" "$out/row_proof"
    sha256sum "$flow/prove_imem_rows.sh" "$REPO/formal/imem_row_check.sv" >> inputs.sha256
  fi
  before_map= after_map=
  if [[ $top == groq_nim_realsync ]]; then
    before_map='write_json pre.json;'
    after_map='write_verilog -noattr -norename names.v;'
  fi
  echo "Mapping $top $params"
  taskset -c "$OR_CPUS" yosys -m slang -q -l yosys.log -p "
    read_slang --single-unit --keep-hierarchy -DSYNTHESIS -Irtl --top $top $slang $FM_RTL_FILES;
    hierarchy -check -top $top;
    synth -top $top -noabc;
    dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01;
    $before_map
    techmap -map $flow/asap7_dff_map_R.v;
    opt;
    abc -liberty $lib -D 1200;
    flatten; setundef -zero; clean -purge;
    $after_map
    write_verilog -noattr $FM_GATE_NETLIST
  "
  sha256sum "$FM_GATE_NETLIST" >> inputs.sha256
  if [[ $top == groq_nim_realsync ]]; then
    python3 -B "$flow/nim_fm_pairs.py" pre.json names.v "$FM_GATE_NETLIST" >pairs.tcl
    sha256sum "$flow/nim_fm_pairs.py" pre.json names.v pairs.tcl >> inputs.sha256
  fi
  # Use one verified arithmetic identity instead of an unbounded
  # monolithic Boolean proof of differently associated adder trees.
  if [[ $top == groq_mxm_col_int8 || $top == groq_mxm_slice ]] && [[ ${MXM_DIRECT_LEC:-0} != 1 ]]; then
    bash "$flow/run_mxm_normalized_lec.sh" "$top" "$FM_GATE_NETLIST" "$out/normalized"
    sha256sum --quiet -c inputs.sha256
    exit 0
  fi
  export FM_SCRIPT="$flow/fm_equiv.tcl"
  source "$flow/fm_local.sh"
  if grep '^Error:' fm.log; then exit 1; fi
  grep "^FM_EQUIV_PASS top=$top" fm.log
  grep '^Verification SUCCEEDED' fm.log
  grep 'Passing compare points' fm.log
  grep '^No unmatched points' fm/unmatched.rpt
  sha256sum --quiet -c inputs.sha256
); done
