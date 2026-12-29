#!/usr/bin/env bash
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd -P)
source "$flow/flow_env.sh"
base=$(realpath "${1:?directory containing checked assembly}")
ref=$(realpath "${2:?RTL snapshot of the assembly}")
part=$(realpath "${3:?new native IMEM DC and FM run}")
out=$(realpath -m "${4:?new run directory}")
taskset -pc "${OR_CPUS%%[,-]*}" "$$"
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TMP="$PWD" TEMP="$PWD"
(cd "$part";sha256sum --quiet -c inputs.sha256)
grep -x 'NATIVE_MACROS_PRE 512' "$part/dc.log"
grep -x 'NATIVE_MACROS_POST 512' "$part/dc.log"
grep '^FM_EQUIV_PASS top=groq_native_imem' "$part/fm.log"
grep '^Verification SUCCEEDED' "$part/fm.log"
grep '^No unmatched points' "$part/unmatched.rpt"
sha256sum "$flow"/native_prefetch_link.{py,tcl} "$part"/{dc.log,fm.log,unmatched.rpt} > inputs.sha256
python3 -B "$flow/native_prefetch_link.py" "$base" "$ref" "$part" >joined.json
# Use the identical empty SRAM interface in the structural link.
sed '/^(\* blackbox \*)/d' "$part/native_fakeram_bb.sv" >native_fakeram_bb.v
sha256sum groq_native_cluster_dc.v native_fakeram_bb.v joined.json >>inputs.sha256
sha256sum "$flow"/native_prefetch_tiers.py >>inputs.sha256
python3 -B "$flow/native_prefetch_tiers.py" "$base" >tiers.json
sha256sum tiers.json {core,array,parent}/{settings.tcl,mapped.v} >>inputs.sha256
for tier in core array parent; do
    (
        cd "$tier"
        mkdir work
        dc_shell -no_gui -f "$flow/native_prefetch_link.tcl" >dc.log 2>&1
        grep '^PREFETCH_' dc.log
        grep -q '^PREFETCH_LINK_DONE ' dc.log
        grep -qx 'PREFETCH_CHECK_DESIGN 1' dc.log
        if grep '^Error:' checks.rpt; then exit 1; fi
        if grep -E '^Error:|^Warning: .*\(LINK-' dc.log;then exit 1;fi
        test -s checks.rpt
    )
done
sha256sum --quiet -c inputs.sha256
echo PREFETCH_LINK_OK
