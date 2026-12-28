#!/usr/bin/env bash
# A separate proof obligation for the native outer hierarchy. A pass
# here cannot replace the matrix, LPU or seven standalone comparisons.
set -euo pipefail
flow=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$flow/flow_env.sh"
out=$(realpath -m "${1:?fresh FM output}")
elab=$(realpath "${2:?DC elaboration}")
root=$(realpath "${3:?partition root}")
leaves=$(realpath "${4:?prior logic leaf proofs}")
sxm=$(realpath "${5:?prior SXM proof root, may be the same as leaves}")
shift 5
test "$#" -gt 0
export OR_CPUS=${OR_CPUS%%,*} OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
mkdir "$out"
mkdir "$out/rtl" "$out/sram_ip"
(cd "$elab"; sha256sum --quiet -c inputs.sha256)
cd "$REPO"
files=$(grep -v '^+' uvm_tb/vcs/native_layer/dut.f | xargs)
includes="rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv"
for f in $files $includes; do
    cmp "$f" "$elab/$f"
    cp "$f" "$out/$f"
done
cmp "$flow/native_fakeram_bb.sv" "$elab/native_fakeram_bb.sv"
cp "$flow/native_fakeram_bb.sv" "$out/"
export FM_TOP=groq_native_cluster FM_GATE_NETLIST="$out/outer.v" FM_SCRIPT="$flow/native_outer_fm.tcl"
export FM_RTL_FILES="native_fakeram_bb.sv $files"
for name in groq_native_rows groq_native_rows_W8 groq_q12_exp groq_q12_div groq_q12_root groq_vxm_q12_lane groq_sxm_slice_P_ELEM_BITS32_P_STREAM_WIDTH512; do
    dir="$leaves/$name"
    if [[ $name == groq_sxm_slice_* ]]; then dir="$sxm/$name"; fi
    (cd "$dir"; sha256sum --quiet -c inputs.sha256)
    grep -Fxq "FM_LEAF_PASS top=$name" "$dir/fm.log"
    if grep -Eq '^Error:|Instances : [1-9]' "$dir/black_boxes.rpt" || grep -q '^Error:' "$dir/fm.log"; then exit 1; fi
    for f in $FM_RTL_FILES $includes; do cmp "$dir/$f" "$out/$f"; done
done
cd "$root"
python3 -B "$flow/native_dc_assemble.py" "$out/full.v" "$@" > "$out/assembled.json"
cd "$out"
python3 -B "$flow/native_outer_cut.py" "$root" "$out/full.v" "$leaves" "$sxm" "$@"
blocks=(groq_banked_sram_W144_AW15 groq_icu_slice groq_native_imem groq_mem_agu_00000007_00000007
    groq_sram_macro_sp_00000007_00000080_64_8_1 groq_mem_slice_7_128_1 groq_native_kv
    groq_banked_sram_W128_AW12 groq_banked_sram_W32_AW11 groq_native_params)
case "${NATIVE_OUTER_SVF:-top}" in
    top) blocks+=(groq_native_cluster) ;;
    storage) ;;
    *) exit 2 ;;
esac
guidance=()
for name in "${blocks[@]}"; do
    matches=()
    for stage in "$@"; do
        file="$root/$stage/guidance/$name.svf"
        if test -s "$file"; then matches+=("$file"); fi
    done
    test "${#matches[@]}" -eq 1
    guidance+=("${matches[0]}")
done
export FM_SVF="${guidance[*]}"
# The bounded diagnostic preserves a complete point inventory on timeout.
# The same acceptance checks below apply, including the unmatched report.
if [[ ${NATIVE_OUTER_PROFILE:-default} == writeback ]]; then
    [[ ${NATIVE_OUTER_BASE:-} == /* ]] || { echo "Set an absolute NATIVE_OUTER_BASE" >&2; exit 2; }
    base=$(realpath "${NATIVE_OUTER_BASE:?absolute path to diagnostic directory}")
    (cd "$base"; sha256sum --quiet -c inputs.sha256)
    python3 -B "$flow/native_writeback.py" "$out" --base "$base" --variant "${NATIVE_OUTER_SVF:-top}"
    export FM_SCRIPT="$out/proof.tcl"
fi
case "${NATIVE_OUTER_PROFILE:-default}" in
    arithmetic)
        [[ ${NATIVE_OUTER_SVF:-top} == top && ${NATIVE_OUTER_BASE:-} == /* ]] || exit 2
        base=$(realpath "$NATIVE_OUTER_BASE")
        (cd "$base"; sha256sum --quiet -c inputs.sha256)
        cmp "$base/outer.v" "$out/outer.v"
        python3 -B "$flow/native_arithmetic.py" "$out" --prepare
        export FM_SCRIPT="$out/proof.tcl"
        ;;
    default|writeback) ;;
    diagnostic)
        sed -e '/^set verification_failing_point_limit/a set verification_datapath_effort_level low\nset verification_effort_level Super_Low\nset verification_timeout_limit 1:00:00' \
            -e '/^set ok \[verify\]/a report_aborted_points > all_aborted.rpt\nreport_unverified_points > remaining.rpt\nreport_passing_points > passing.rpt' \
            "$FM_SCRIPT" > proof.tcl
        export FM_SCRIPT="$out/proof.tcl"
        ;;
    *) exit 2 ;;
esac
sha256sum $FM_RTL_FILES $includes "$FM_GATE_NETLIST" "$FM_SCRIPT" "${guidance[@]}" \
    full.v assembled.json live.json "$flow/native_outer_cut.py" "$flow/native_outer_boxes.py" > inputs.sha256
if [[ ${NATIVE_OUTER_PROFILE:-default} == writeback ]]; then
    sha256sum *.names "$flow"/native_writeback.{py,tcl} "$flow/native_fm_inventory.py" >> inputs.sha256
fi
if [[ ${NATIVE_OUTER_PROFILE:-default} == arithmetic ]]; then
    sha256sum ops.names "$flow"/native_arithmetic.{py,tcl} "$flow/native_fm_inventory.py" >> inputs.sha256
fi
if [[ "${NATIVE_PREPARE_ONLY:-0}" == 1 ]]; then
    echo PREPARED_ONLY outer
    exit 0
fi
source "$flow/fm_local.sh"
sha256sum --quiet -c inputs.sha256
if grep '^Error:' fm.log; then exit 1; fi
grep -Fx 'OUTER_BOUNDARY_OK' fm.log
grep -Fx 'Verification SUCCEEDED' fm.log
if [[ ${NATIVE_OUTER_PROFILE:-default} == writeback ]]; then
    python3 -B "$flow/native_writeback.py" "$out" > writeback.json
elif [[ ${NATIVE_OUTER_PROFILE:-default} == arithmetic ]]; then
    python3 -B "$flow/native_arithmetic.py" "$out" --base "$base" > arithmetic.json
else
    grep -Fx "FM_OUTER_VERIFY top=$FM_TOP" fm.log
fi
grep 'Passing compare points' fm.log
grep -Fx 'No unmatched points.' unmatched.rpt
python3 -B "$flow/native_outer_boxes.py" pre_match_boxes.rpt black_boxes.rpt
echo NATIVE_OUTER_PROOF_PASS
