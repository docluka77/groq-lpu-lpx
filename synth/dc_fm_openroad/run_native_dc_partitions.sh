#!/usr/bin/env bash
# Split only the mapping contexts. The final output uses actual implementations.
set -euo pipefail
flow=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$flow/flow_env.sh"
out=$(realpath -m "${1:?new output directory}")
elab=$(realpath "${2:?full elaboration directory}")
prior=$(realpath "${3:?bottom-up checkpoint directory}")
test ! -e "$out"
mode=${4:-memory}
[[ "$mode" == memory || "$mode" == cluster ]] || exit 2
export OR_CPUS=${OR_CPUS%%,*} OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
export NATIVE_DDC="$elab/dc/elaborated.ddc" NATIVE_BLOCKS="$prior/dc/blocks"
test -s "$NATIVE_DDC"
(cd "$elab"; sha256sum --quiet -c inputs.sha256)
(cd "$prior"; sha256sum --quiet -c inputs.sha256)
grep -qx "NATIVE_MACROS_PRE 944" "$elab/dc.log"
grep -qx "NATIVE_MACROS_PRE 944" "$prior/dc.log"
grep -Fxq "$(sha256sum "$NATIVE_DDC")" "$prior/inputs.sha256"
cd "$REPO"
for f in $(grep -v '^+' uvm_tb/vcs/native_layer/dut.f) rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv; do
    cmp "$f" "$elab/$f"
    cmp "$f" "$prior/$f"
done
mkdir "$out"
cd "$out"
mkdir work orig
python3 -B "$flow/native_dc_blocks.py" "$prior" --first 20 > source.json
awk '/^NATIVE_PLAN 42 / {for(i=3;i<=NF;i++) print $i}' "$prior/dc.log" > plan.txt
test "$(wc -l < plan.txt)" = 42
test "$(tail -1 plan.txt)" = groq_native_cluster
sha256sum "$flow"/native_dc_{split,interfaces,map_partitions}.tcl plan.txt "$NATIVE_DDC" "$NATIVE_BLOCKS"/*.ddc > sources.sha256
run_dc_stage() {
    local stage=$1 logfile=$2
    taskset -c "$OR_CPUS" dc_shell -no_gui -f "$flow/native_dc_$stage.tcl" >"$logfile" 2>&1
    if grep '^Error:' "$logfile"; then return 1; fi
}
run_dc_stage split split.log
grep '^DC_SPLIT_DONE' split.log
test "$(grep -c '^EXTRACT ' split.log)" = 43
sha256sum orig/*.ddc > orig.sha256
export SHARD_OUT=ports SHARD_IF=ports
mkdir "$SHARD_OUT"
run_dc_stage interfaces ports/interfaces.log
grep '^INTERFACES_COMPLETE' ports/interfaces.log
test "$(grep -c '^INTERFACE_READY ' ports/interfaces.log)" = 41
sha256sum ports/interfaces/*.ddc > ports/if.sha256
run_partition() {
    export SHARD_OUT=$1 FIRST=$2 LAST=$3
    mkdir "$SHARD_OUT"
    run_dc_stage map_partitions "$SHARD_OUT/dc.log"
    grep '^SHARDS_COMPLETE' "$SHARD_OUT/dc.log"
    test "$(grep -c '^SHARD_DONE ' "$SHARD_OUT/dc.log")" = "$((LAST-FIRST+1))"
    sha256sum --quiet -c sources.sha256
    sha256sum --quiet -c orig.sha256
    sha256sum --quiet -c ports/if.sha256
}
run_partition mapped0 0 19
if [[ "$mode" == cluster ]]; then
    export SHARD_OUT=mapped1 NATIVE_SRC="$elab"
    mkdir "$SHARD_OUT" tap
    python3 -B "$flow/native_dc_link.py" "$NATIVE_SRC" tap
    sha256sum "$flow"/native_dc_{link.py,interconnect.tcl,link_audit.py,assemble.py} tap/*.sv >> sources.sha256
    run_partition mapped2 21 41
    export SHARD_OUT=mapped1
    run_dc_stage interconnect mapped1/dc.log
    grep '^SHARDS_COMPLETE' mapped1/dc.log
    grep -q '^SHARD_DONE groq_dragonfly_8chip_cluster_0_0_0$' mapped1/dc.log
    sha256sum --quiet -c sources.sha256
    sha256sum --quiet -c orig.sha256
    sha256sum --quiet -c ports/if.sha256
    python3 -B "$flow/native_dc_assemble.py" groq_native_cluster_dc.v mapped0 mapped1 mapped2 > assembled.json
    echo NATIVE_CLUSTER_EXPORTED
else
    run_partition mapped2 21 33
fi
for top in groq_native_kv groq_native_params groq_native_imem; do
    python3 -B "$flow/native_dc_assemble.py" --subtree "$top" "$top.v" mapped0 mapped2 > "$top.json"
done
sha256sum groq_native_*.v mapped*/verilog/*.v mapped*/guidance/*.svf > outputs.sha256
echo "NATIVE_MEMORY_PARTITIONS_EXPORTED"
