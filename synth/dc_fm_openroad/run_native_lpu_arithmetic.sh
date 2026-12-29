#!/usr/bin/env bash
# Run from a prepared, checked LPU partition. Preserve every compare point.
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd -P)
source "$flow/flow_env.sh"
out=$(realpath -m "${1:?fresh output}")
src=$(realpath "${2:?prepared LPU partition}")
mode=${3:?inventory or cuts}
OR_CPUS=${OR_CPUS%%[,-]*}
export OR_CPUS OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
(cd "$src";sha256sum --quiet -c inputs.sha256)
mkdir "$out";cd "$out"
cp -r "$src"/{rtl,sram_ip,sub.v,adapter.sv,native_fakeram_bb.sv} .
export FM_TOP=groq_native_lpu_link FM_GATE_NETLIST="$out/sub.v" FM_SCRIPT="$out/quick.tcl" FM_SVF=""
export FM_RTL_FILES="$(grep -v '^+' "$REPO/uvm_tb/vcs/native_layer/dut.f"|sed '/^rtl\/groq_lpu_top.sv$/q'|xargs)"
[[ $FM_RTL_FILES == *rtl/groq_lpu_top.sv ]] || exit 2
FM_RTL_FILES="native_fakeram_bb.sv $FM_RTL_FILES adapter.sv"
for f in $FM_RTL_FILES;do cmp "$src/$f" "$out/$f";done
case "$mode" in
 inventory)
    sed -e '/^set verification_failing_point_limit/a set verification_effort_level Super_Low\nset verification_datapath_effort_level low\nset verification_timeout_limit 0:25:00' \
        -e '/^set ok \[verify\]/a report_aborted_points > all_aborted.rpt\nreport_unverified_points > remaining.rpt\nreport_passing_points > passing.rpt' \
        "$flow/native_matrix_fm.tcl" > quick.tcl ;;
 cuts)
    python3 -B "$flow/native_lpu_arithmetic.py" --prepare ;;
 *) exit 2 ;;
esac
sha256sum $FM_RTL_FILES rtl/groq_{banked_sram,switch_elastic,mxm_zero_select}.sv "$FM_GATE_NETLIST" "$FM_SCRIPT" > inputs.sha256
if [[ $mode != inventory ]];then sha256sum ops.names >>inputs.sha256;fi
if [[ ${NATIVE_PREPARE_ONLY:-0} == 1 ]];then echo "PREPARED_ONLY $mode";exit 0;fi
rc=0
source "$flow/fm_local.sh" || rc=$?
sha256sum --quiet -c inputs.sha256
if grep -q '^Error:' fm.log;then exit 2;fi
if [[ $mode == inventory ]] && grep -Fxq 'Verification INCONCLUSIVE' fm.log;then
    python3 -B "$flow/native_fm_inventory.py" "$out" > inventory.json
    echo INVENTORY_ONLY
    exit 1
fi
test "$rc" = 0
python3 -B "$flow/native_matrix_report.py" lpu
