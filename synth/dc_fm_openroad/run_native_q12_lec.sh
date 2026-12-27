#!/usr/bin/env bash
# class.db structural equivalence only. Physical timing uses the ASAP7 flow.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
root=$(realpath -m "${1:?pass a fresh output directory}")
shift
mkdir "$root"
export OR_CPUS="${OR_CPUS%%,*}" OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
if (($# == 0)); then set -- groq_q12_div groq_q12_root groq_q12_exp groq_vxm_q12_lane groq_sxm_slice groq_icu_slice groq_retire_port groq_head_reduce groq_mem_slice; fi
status=0
for top in "$@"; do
set +e
(
  set -e
  params= leaves= svf=0
  files="rtl/groq_pkg.sv rtl/$top.sv"
  case "$top" in
    groq_q12_div|groq_q12_root|groq_q12_exp|groq_vxm_q12_lane|groq_icu_slice|groq_retire_port|groq_head_reduce)
      svf=1 ;;
    groq_sxm_slice) params=P_ELEM_BITS=32,P_STREAM_WIDTH=512; svf=1 ;;
    groq_mem_slice)
      files="sram_ip/groq_sram_macro_sp.sv sram_ip/groq_sram_ecc_secded.sv sram_ip/groq_mem_agu.sv sram_ip/groq_mem_slice.sv"
      params=BANK_ADDR_W=7,BANK_DEPTH=128
      svf=1 ;;
    *) echo "Unsupported top $top" >&2; exit 2 ;;
  esac
  out="$root/$top"
  mkdir "$out"
  cd "$out"
  # Frozen, self-contained RTL inputs. Both tools read the exact same bytes.
  mkdir rtl sram_ip
  for f in $files; do cp "$REPO/$f" "$f"; done
  export DC_FILES="$files" DC_OUT="$out/dc" DC_TOP="$top"
  export DC_KEEP_HIER="$leaves" DC_PARAMS="$params" DC_PERIOD_NS=100.0 DC_FAST_MAP=1 DC_SVF="$svf"
  sha256sum $files "$flow"/{dc_synth,fm_equiv}.tcl > inputs.sha256
  echo "Synthesizing $top $params"
  timeout -k 15s 1200s taskset -c "$OR_CPUS" dc_shell -no_gui -f "$flow/dc_synth.tcl" > dc.log 2>&1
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
)
rc=$?
set -e
echo "$top $rc" | tee -a "$root/status"
if [[ $rc != 0 ]]; then status=1; fi
done
exit "$status"
