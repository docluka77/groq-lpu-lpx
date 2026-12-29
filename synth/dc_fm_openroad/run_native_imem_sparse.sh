#!/usr/bin/env bash
# Recover the compact IMEM macro layout in a separate workspace per phase.
set -euo pipefail
flow=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$flow/flow_env.sh"
start=$(realpath "${1:?compact native_imem directory with sized.odb}")
out=$(realpath -m "${2:?new run directory}")
cpu=${OR_CPUS%%,*}
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MKL_NUM_THREADS=1
taskset -pc "$cpu" "$$"
cd "$REPO"
test ! -e "$out"
mode=()
rows=5340
parent=${OR_IMEM_PARENT:-0}
if [[ $parent == 1 ]]; then
    (cd "$start"; sha256sum --quiet -c view.sha256)
    grep -F 'ASAP7_SRAM_FLOORPLAN macros=8 die_w=1890.0 die_h=1782.0' "$start/openroad.log"
    mode=(--slot-parent)
    if [[ ${OR_IMEM_PREFETCH:-0} == 1 ]]; then
        test "$(grep -c '^  DFF' "$start/parent.v")" = 1217
        test "$(grep -c '^  groq_native_slot ' "$start/parent.v")" = 8
        mode=(--prefetch-parent)
    fi
    rows=6560
else
    sha256sum --quiet -c "$start/inputs.sha256"
    (cd "$start"; sha256sum --quiet -c copied.sha256)
    grep -F 'ASAP7_SRAM_FLOORPLAN macros=512 die_w=1720.44 die_h=1452.6' "$start/openroad.log"
fi
grep 'IMEM_SIZED_CHECKPOINT' "$start/openroad.log"
grep '^create_clock -name core -period 2000.0000 ' "$start/sized.sdc"
mkdir -p "$out"
sha256sum "$flow"/{openroad_pr.tcl,native_sparse_imem.py,native_sparse_imem.tcl,native_bank_grt.py} \
    "$ASAP7_PDK"/lib_unpacked/fakeram7_2048x39{,_ss}.lib > "$out/flow.sha256"
stage() {
    local step=$1 base=$2 snapshot=$3 mem=$4 before=${5:-}
    local work="$out/$step"
    mkdir "$work"
    sha256sum "$base/$snapshot.odb" "$base/$snapshot.sdc" > "$work/base.sha256"
    if [[ -n "$before" ]]; then
        python3 -B "$flow/native_sparse_imem.py" "${mode[@]}" place "$before" "$work" | tee "$work/displacement.json"
    fi
    if [[ $step == route ]]; then
        if [[ $parent == 1 ]]; then
            cp "$start"/{parent.v,slot_tt.lib,slot_ss.lib,slot.lef} "$work/"
        else
            cp "$start"/{groq_native_imem_mapped.v,extraction.json,copied.sha256} "$work/"
            (cd "$work"; sha256sum --quiet -c copied.sha256)
        fi
        sed -n '/^puts "=== OR_METRICS_BEGIN/,$p' "$flow/openroad_pr.tcl" > "$work/metrics.tcl"
    fi
    docker run --rm --network none --cpuset-cpus="$cpu" --memory="$mem" --memory-swap="$mem" \
        --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$ASAP7_PDK:/asap7:ro" \
        -v "$REPO:/repo:ro" -v "$base:/base:ro" -v "$work:/work" -e HOME=/work -e TMPDIR=/work \
        -e OR_IMEM_PARENT="$parent" -v "$start:/views:ro" -e STEP="$step" -e SNAPSHOT="$snapshot" -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
        ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/native_sparse_imem.tcl' \
        > "$work/openroad.log" 2>&1
    sha256sum --quiet -c "$work/base.sha256" "$out/flow.sha256"
    if [[ -n "$before" ]]; then
        python3 -B "$flow/native_sparse_imem.py" "${mode[@]}" verify "$before" "$work" | tee "$work/geometry.log"
    fi
    if [[ $step == route ]]; then
        grep '^OPENROAD_DONE top=groq_native_imem tech=asap7' "$work/openroad.log"
        if [[ $parent == 1 ]]; then
            (cd "$start"; sha256sum --quiet -c view.sha256)
            return
        fi
        python3 -B "$flow/native_bank_grt.py" "$work" "$ASAP7_PDK" > "$work/route.json"
        python3 -B "$flow/native_imem_pins.py" "$work" > "$work/pins.json"
    else
        grep "^IMEM_DUMP $rows " "$work/openroad.log"
    fi
}
stage dump "$start" sized 3g
stage legal "$start" sized 4g "$out/dump"
if [[ $parent == 1 ]]; then
    stage repair "$out/legal" legal 4g
    stage relegal "$out/repair" repair 4g "$out/repair"
    stage clock "$out/relegal" relegal 7g
else
    stage clock "$out/legal" legal 7g
fi
stage post_cts "$out/clock" clock 4g "$out/clock"
if [[ ${IMEM_STOP_AFTER_CTS:-0} == 1 ]]; then exit 0; fi
stage route "$out/post_cts" post_cts "${OR_NATIVE_MEMORY:-14g}"
