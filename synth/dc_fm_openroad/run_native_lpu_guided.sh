#!/usr/bin/env bash
# Use only the SVF for the twenty-design LPU prefix.
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd -P)
source "$flow/flow_env.sh"
out=$(realpath -m "${1:?fresh output}")
src=$(realpath "${2:?prepared LPU}")
prefix=$(realpath "${3:?completed DC prefix}")
export OR_CPUS=${OR_CPUS%%[,-]*} OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
(cd "$src";sha256sum --quiet -c inputs.sha256)
(cd "$prefix";sha256sum --quiet -c inputs.sha256;sha256sum --quiet -c prefix.sha256)
grep -Fxq PREFIX_COMPLETE "$prefix/dc.log"
test "$(grep -c '^NATIVE_MAP_DONE ' "$prefix/dc.log")" = 20
mkdir "$out";cd "$out"
cp -r "$src"/{sub.v,rtl,sram_ip,native_fakeram_bb.sv,adapter.sv} .
export FM_TOP=groq_native_lpu_link FM_GATE_NETLIST="$out/sub.v" FM_SCRIPT="$out/guided.tcl"
export FM_SVF="$prefix/dc/groq_native_cluster.svf"
files=$(grep -v '^+' "$REPO/uvm_tb/vcs/native_layer/dut.f"|sed '/^rtl\/groq_lpu_top.sv$/q'|xargs)
[[ $files == *rtl/groq_lpu_top.sv ]]
includes="rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv"
for f in native_fakeram_bb.sv $files $includes;do cmp "$prefix/$f" "$f";done
export FM_RTL_FILES="native_fakeram_bb.sv $files adapter.sv"
sed -e 's/^if {\$mat} {set_svf .*$/set_svf [split $::env(FM_SVF)]/' -e '/^set ok \[verify\]/,$d' "$flow/native_matrix_fm.tcl" >guided.tcl
cat >>guided.tcl <<'TCL'
report_dont_verify_points > final_exclusions.rpt
report_verify_points > final_selection.rpt
report_cutpoints > cutpoints.rpt
set verification_timeout_limit 2:20:00
set verification_effort_level High
set verification_datapath_effort_level high
set ok [verify]
report_unmatched_points > after.rpt
report_failing_points > failing.rpt
report_aborted_points > aborted.rpt
report_unverified_points > remaining.rpt
report_passing_points > passing.rpt
report_status > complete_status.rpt
if {$ok != 1} {exit 1}
puts "FM_EQUIV_PASS top=$top"
exit 0
TCL
grep -Fx 'set_svf [split $::env(FM_SVF)]' guided.tcl
sha256sum "$FM_GATE_NETLIST" "$FM_SCRIPT" "$FM_SVF" $FM_RTL_FILES $includes >inputs.sha256
if [[ ${NATIVE_PREPARE_ONLY:-0} == 1 ]];then echo PREPARED_ONLY;exit 0;fi
rc=0
source "$flow/fm_local.sh" || rc=$?
sha256sum --quiet -c inputs.sha256
if grep '^Error:' fm.log;then exit 2;fi
python3 -B "$flow/native_lpu_guided.py" >checked.json
test "$rc" = 0
echo GUIDED_LPU_PASS
