#!/usr/bin/env bash
# Close the SVF after the first twenty designs. The partition flow maps the rest.
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd -P)
source "$flow/flow_env.sh"
out=$(realpath -m "${1:?fresh output}")
elab=$(realpath "${2:?original elaboration directory}")
export OR_CPUS=${OR_CPUS%%[,-]*} OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
export NATIVE_DDC="$elab/dc/elaborated.ddc" DC_OUT="$out/dc"
(cd "$elab";sha256sum --quiet -c inputs.sha256)
grep -qx 'NATIVE_MACROS_PRE 944' "$elab/dc.log"
mkdir "$out";cd "$out"
cp -r "$elab"/{rtl,sram_ip,native_fakeram_bb.sv} .
files=$(grep -v '^+' "$REPO/uvm_tb/vcs/native_layer/dut.f"|xargs)
includes="rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv"
for f in $files $includes;do cmp "$REPO/$f" "$f";done
cmp "$flow/native_fakeram_bb.sv" native_fakeram_bb.sv
sed '/^foreach design \$done {/s/\$done/[lrange $done 0 19]/; /^    puts "NATIVE_MAP_DONE /q' "$flow/native_bottom_up.tcl" >prefix.tcl
grep -Fx 'foreach design [lrange $done 0 19] {' prefix.tcl
grep -Fx '    puts "NATIVE_MAP_DONE $design"' prefix.tcl
cat >>prefix.tcl <<'TCL'
}
set_svf -off
puts "PREFIX_COMPLETE"
quit
TCL
sha256sum native_fakeram_bb.sv $files $includes "$NATIVE_DDC" "$flow/native_bottom_up.tcl" prefix.tcl > inputs.sha256
if [[ ${NATIVE_PREPARE_ONLY:-0} == 1 ]];then echo PREPARED_ONLY;exit 0;fi
dc_shell -no_gui -f prefix.tcl >dc.log 2>&1
if grep '^Error:' dc.log;then exit 2;fi
grep -qx 'PREFIX_COMPLETE' dc.log
grep -qx 'NATIVE_MACROS_PRE 944' dc.log
test "$(grep -c '^NATIVE_MAP_DONE ' dc.log)" = 20
test -s dc/groq_native_cluster.svf
sha256sum --quiet -c inputs.sha256
sha256sum dc/groq_native_cluster.svf dc/blocks/*.ddc > prefix.sha256
echo DC_PREFIX_COMPLETE
