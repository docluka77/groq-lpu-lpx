#!/usr/bin/env bash
# class.db structural equivalence only. Physical timing uses the ASAP7 flow.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
root=$(realpath -m "${1:?pass a fresh output directory}")
shift
mkdir "$root"
export OR_CPUS OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
if (($# == 0)); then set -- groq_csr_ctrl groq_icu_slice groq_mxm_slice; fi
for top in "$@"; do (
  params= leaves= svf=0
  srcdir=rtl
  case "$top" in
    groq_kv_commit)
      width=${KV_WIDTH:-140}
      [[ $width =~ ^[1-9][0-9]*$ ]] || { echo "Invalid KV_WIDTH: $width" >&2; exit 2; }
      params="P_WIDTH=$width"
      svf=1 ;;
    groq_sram_macro_sp)
      srcdir=sram_ip; params=ADDR_W=3,DEPTH=8
      svf=1 ;;
    groq_lpu_imem) params=P_DEPTH=8; svf=1 ;;
    groq_csr_ctrl|groq_icu_slice) ;;
    groq_mxm_zero_select|groq_mem_bank_claim|groq_nim_realsync) svf=1 ;;
    groq_mxm_slice)
      params=P_ENABLE_FP8=0,P_ENABLE_FP16=0
      leaves='groq_mxm_mul8s groq_mxm_col_int8' ;;
    *) echo "Unsupported top $top" >&2; exit 2 ;;
  esac
  if [[ $top == groq_icu_slice && ${GROQ_PC_ROW:-0} == 1 ]]; then
    params=P_PC_ROW=1; svf=1
  fi
  out="$root/$top"
  mkdir "$out"
  cd "$out"
  ln -s "$REPO/rtl" rtl
  if [[ $srcdir == sram_ip ]]; then ln -s "$REPO/sram_ip" sram_ip; fi
  export DC_FILES="rtl/groq_pkg.sv $srcdir/$top.sv" DC_OUT="$out/dc" DC_TOP="$top"
  export DC_KEEP_HIER="$leaves" DC_PARAMS="$params" DC_PERIOD_NS=100.0 DC_FAST_MAP=1 DC_SVF="$svf"
  sha256sum rtl/groq_pkg.sv "$srcdir/$top.sv" "$flow"/{dc_synth,fm_equiv}.tcl > inputs.sha256
  echo "Synthesizing $top $params"
  taskset -c "$OR_CPUS" dc_shell -no_gui -f "$flow/dc_synth.tcl" > dc.log 2>&1
  if grep '^Error:' dc.log; then exit 1; fi
  grep "^DC_SYNTH_DONE top=$top" dc.log
  export FM_TOP="$top" FM_RTL_FILES="$DC_FILES" FM_GATE_NETLIST="$DC_OUT/${top}_dc.v"
  export FM_OUT="$out/fm" FM_LIB_MODE=dc_db FM_PARAMS="$params" FM_HIER_LEAF="$leaves" FM_SVF=""
  sha256sum "$FM_GATE_NETLIST" >> inputs.sha256
  if [[ $svf == 1 ]]; then
    export FM_SVF="$DC_OUT/$top.svf"
    test -s "$FM_SVF"
    sha256sum "$FM_SVF" >> inputs.sha256
  fi
  source "$flow/fm_local.sh"
  if grep '^Error:' fm.log; then exit 1; fi
  for leaf in $leaves; do grep "^FM_EQUIV_LEAF_PASS leaf=$leaf" fm.log; done
  grep "^FM_EQUIV_PASS top=$top" fm.log
  grep '^Verification SUCCEEDED' fm.log
  grep 'Passing compare points' fm.log
  grep '^No unmatched points' fm/unmatched.rpt
  grep -F '0(0) Unmatched reference(implementation) compare points' fm.log
  sha256sum -c inputs.sha256
); done
