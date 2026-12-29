#!/usr/bin/env bash
# Rebuild a full-depth slot, export at GRT and place all eight copies with ICU.
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd -P)
source "$flow/flow_env.sh"
im=$(realpath "${1:?directory containing groq_native_imem_mapped.v}")
out=$(realpath -m "${2:?new output directory}")
export OR_CPUS=${OR_CPUS%%[,-]*} OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
mkdir "$out"; cd "$out"
export TMPDIR="$out" TMP="$out" TEMP="$out" MAKEFLAGS=-j1
sha256sum "$flow"/{native_imem_parent.py,native_imem_slot.py,native_bank_grt.py,native_sparse_imem.py,native_sparse_imem.tcl,openroad_pr.tcl,run_native_imem_sparse.sh,run_native_imem_slot.sh,run_native_imem_parent.sh,replay_native_imem.sh} \
    "$im/groq_native_imem_mapped.v" >source.sha256
args=()
slot="$out/slot"
if [[ ${OR_IMEM_PREFETCH:-0} == 1 ]]; then
    bash "$flow/map_native_prefetch.sh" "$out/mapped"
    args=(--prefetch-map "$out/mapped")
    sha256sum "$flow/map_native_prefetch.sh" >>source.sha256
    if [[ -n ${OR_CLOSED_SLOT:-} ]]; then slot=$(realpath "$OR_CLOSED_SLOT"); fi
fi
if [[ $slot == "$out/slot" ]]; then
    OR_SLOT_VIEWS=1 bash "$flow/run_native_imem_slot.sh" "$im" "$slot"
fi
sha256sum "$slot"/{slot.lef,slot_tt.lib,slot_ss.lib,routed_netlist.v} >>source.sha256
mkdir sized; cd sized
cp "$slot"/{slot.lef,slot_tt.lib,slot_ss.lib} .
python3 -B "$flow/native_imem_parent.py" "$im" "$slot" "$ASAP7_PDK" "$PWD" "${args[@]}"
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=4g --memory-swap=4g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$REPO:/repo:ro" \
    -v "$ASAP7_PDK:/asap7:ro" -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work \
    -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 -e OR_THREADS=1 -e OR_TECH=asap7 \
    -e OR_ASAP7_PDK=/asap7 -e OR_TOP=groq_native_imem -e OR_NETLIST=/work/parent.v \
    -e OR_OUT=/work -e OR_PERIOD_NS=2.00 -e OR_UTIL=0.40 -e OR_SRAM_MACROS=1 \
    -e OR_IMEM_PARENT=1 -e IMEM_STOP_AT_SIZED=1 \
    ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/openroad_pr.tcl' >openroad.log 2>&1
sha256sum slot.lef slot_tt.lib slot_ss.lib parent.v sized.odb sized.sdc >view.sha256
OR_IMEM_PARENT=1 IMEM_STOP_AFTER_CTS=0 bash "$flow/run_native_imem_sparse.sh" "$PWD" "$out/parent"
cd "$out/parent/route"
python3 -B "$flow/native_imem_parent.py" "$im" "$slot" "$ASAP7_PDK" "$PWD" "${args[@]}" --finish >parent.json
sha256sum parent.json "$slot/routed_netlist.v" >inputs.sha256
if [[ -d $out/mapped ]]; then
    (cd "$out/mapped"; sha256sum --quiet -c map.sha256)
fi
source "$flow/replay_native_imem.sh"
sha256sum --quiet -c "$out/source.sha256"
echo IMEM_PARENT_REPLAY_OK
