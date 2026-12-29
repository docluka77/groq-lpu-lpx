#!/usr/bin/env bash
# Single-core DC and Formality. All SRAM macros must survive hierarchical map.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
out=$(realpath -m "${1:?new output directory}")
top=${2:?select groq_native_params, groq_native_imem, groq_native_kv or groq_native_cluster}
cd "$REPO"
case "$top" in
    groq_native_params) files="rtl/groq_native_params.sv"; expected=80 ;;
    groq_native_imem) files="rtl/groq_pkg.sv rtl/groq_icu_slice.sv rtl/groq_native_imem.sv"; expected=$((8*16*4)) ;;
    groq_native_kv)
        files="rtl/groq_pkg.sv sram_ip/groq_sram_macro_sp.sv sram_ip/groq_sram_ecc_secded.sv sram_ip/groq_mem_agu.sv sram_ip/groq_mem_slice.sv rtl/groq_native_kv.sv"
        expected=64 ;;
    groq_native_cluster) files="$(grep -v '^+' uvm_tb/vcs/native_layer/dut.f|xargs)"; expected=$((8*16*4+8*4+80+20*4*2*2)) ;;
    *) exit 2 ;;
esac
export OR_CPUS=${OR_CPUS%%,*} OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
mkdir "$out"
mkdir "$out/rtl" "$out/sram_ip"
for f in $files rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv; do cp "$f" "$out/$f"; done
cp "$flow/native_fakeram_bb.sv" "$out"
cd "$out"
export DC_FILES="native_fakeram_bb.sv $files" DC_OUT="$out/dc" DC_TOP="$top"
export DC_KEEP_HIER="" DC_PARAMS="" DC_PERIOD_NS=100 DC_FAST_MAP=1 DC_SVF=1 DC_NATIVE_SRAM=1
sha256sum $DC_FILES rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv "$flow"/{dc_synth,native_banked_fm}.tcl >inputs.sha256
dc_script="$flow/dc_synth.tcl"
if [[ -n ${NATIVE_DDC:-} ]]; then
    test "$top" = groq_native_cluster
    export NATIVE_DDC="$(realpath "$NATIVE_DDC")"
    base=$(dirname "$(dirname "$NATIVE_DDC")")
    test "$NATIVE_DDC" = "$base/dc/elaborated.ddc"
    grep -qx 'NATIVE_MACROS_PRE 944' "$base/dc.log"
    (cd "$base" && sha256sum --quiet -c inputs.sha256)
    for f in $DC_FILES rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv; do
        cmp "$base/$f" "$f"
    done
    dc_script="$flow/native_bottom_up.tcl"
    sha256sum "$NATIVE_DDC" "$dc_script" >>inputs.sha256
fi
taskset -c "$OR_CPUS" dc_shell -no_gui -f "$dc_script" >dc.log 2>&1
if grep '^Error:' dc.log; then exit 1; fi
grep "^DC_SYNTH_DONE top=$top" dc.log
pre=$(awk '/^NATIVE_MACROS_PRE /{print $2}' dc.log)
post=$(awk '/^NATIVE_MACROS_POST /{print $2}' dc.log)
test "$pre" -eq "$post"
test "$post" -eq "$expected"
export FM_SCRIPT="$flow/native_banked_fm.tcl" FM_TOP="$top" FM_RTL_FILES="$DC_FILES"
export FM_GATE_NETLIST="$DC_OUT/${top}_dc.v" FM_SVF="$DC_OUT/$top.svf"
test -s "$FM_SVF"
sha256sum "$FM_GATE_NETLIST" "$FM_SVF" >>inputs.sha256
source "$flow/fm_local.sh"
if grep '^Error:' fm.log; then exit 1; fi
grep "^FM_EQUIV_PASS top=$top" fm.log
grep '^Verification SUCCEEDED' fm.log
grep 'Passing compare points' fm.log
grep '^No unmatched points' unmatched.rpt
sha256sum -c --quiet inputs.sha256
