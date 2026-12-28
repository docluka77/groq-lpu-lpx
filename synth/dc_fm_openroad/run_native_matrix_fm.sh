#!/usr/bin/env bash
# Rebuild checked DC partitions and compare either side of the eight-LPU boundary.
set -euo pipefail
flow=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$flow/flow_env.sh"
out=$(realpath -m "${1:?fresh FM output}")
elab=$(realpath "${2:?DC elaboration}")
root=$(realpath "${3:?partition root}")
mode=${4:?mat or lpu}
shift 4
test "$#" -gt 0
case "$mode" in
    mat) export FM_TOP=groq_linear32; last=rtl/groq_linear32.sv ;;
    lpu) export FM_TOP=groq_native_lpu_link; last=rtl/groq_lpu_top.sv ;;
    *) exit 2 ;;
esac
export OR_CPUS=${OR_CPUS%%,*} OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
mkdir "$out"
mkdir "$out/rtl" "$out/sram_ip"
(cd "$elab"; sha256sum --quiet -c inputs.sha256)
cd "$REPO"
files=$(awk -v last="$last" '/^\+/ {next} {print} $0==last {found=1;exit} END {if (!found) exit 1}' uvm_tb/vcs/native_layer/dut.f | xargs)
includes="rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv"
for f in $files $includes rtl/groq_dragonfly_8chip_cluster.sv; do
    cmp "$f" "$elab/$f"
    cp "$f" "$out/$f"
done
cmp "$flow/native_fakeram_bb.sv" "$elab/native_fakeram_bb.sv"
cp "$flow/native_fakeram_bb.sv" "$out/"
cd "$root"
python3 -B "$flow/native_dc_assemble.py" "$out/full.v" "$@" > "$out/assembled.json"
python3 -B "$flow/native_dc_assemble.py" --subtree groq_linear32_P_PROGRAM1 "$out/mac_dc.v" "$@" > "$out/mac.json"
cd "$out"
python3 -B "$flow/native_dc_link.py" . .
python3 -B "$flow/native_matrix_cut.py" "$root" "$mode" "$@"
guidance=()
if [[ "$mode" == mat ]]; then
    for block in groq_dragonfly_8chip_cluster_0_0_0 groq_retire_port_LG_DEPTH3 groq_matvec_cluster_1_1 groq_linear32_P_PROGRAM1; do
        svfs=()
        for stage in "$@"; do
            path="$root/$stage/guidance/$block.svf"
            if test -s "$path"; then svfs+=("$path"); fi
        done
        test "${#svfs[@]}" -eq 1
        guidance+=("${svfs[0]}")
    done
fi
export FM_GATE_NETLIST="$out/sub.v" FM_SCRIPT="$flow/native_matrix_fm.tcl"
export FM_RTL_FILES="native_fakeram_bb.sv $files adapter.sv" FM_SVF="${guidance[*]-}"
sha256sum "$FM_GATE_NETLIST" "$FM_SCRIPT" $FM_RTL_FILES $includes ${guidance[@]+"${guidance[@]}"} \
    full.v mac_dc.v assembled.json mac.json "$flow"/native_matrix_{cut,report}.py > inputs.sha256
if [[ "${NATIVE_PREPARE_ONLY:-0}" == 1 ]]; then
    echo "PREPARED_ONLY mode=$mode"
    exit 0
fi
source "$flow/fm_local.sh"
sha256sum --quiet -c inputs.sha256
python3 -B "$flow/native_matrix_report.py" "$mode"
