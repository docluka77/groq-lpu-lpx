#!/usr/bin/env bash
# Run one native memory experiment using a frozen input and functional gate replay.
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
part=${1:?lmem, lmem7w or kv}
src=$(realpath "${2:?mapped Verilog from the checked extraction or specialized KV}")
out=$(realpath -m "${3:?new run root}")
mode=${4:-tree}
pipe=0
case "$part:$mode" in
    kv:pipe) pipe=1;mode=specialized ;;
    lmem:tree|lmem7w:tree|kv:specialized|lmem:replicas|kv:replicas|lmem:wrapper) ;;
    *) echo "unsupported map or mode" >&2; exit 2 ;;
esac
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out";export TMPDIR="$out" TMP="$out" TEMP="$out"
top=groq_native_$part
u="$out/native_$part"
mkdir "$u"
sha256sum "$src" "$F"/{openroad_pr.tcl,native_cfg_placement.tcl,native_ecc_tree.py,native_select_replicas.py,native_memory_ties.py,native_bank_grt.py,run_native_memory_grt.sh} >sources.sha256
base="$src"
if [[ $part != kv ]]; then
    base="$out/tree.v"
    python3 -B "$F/native_ecc_tree.py" "$src" "$base" >tree.json
else
    test "$(grep -c '^  fakeram7_2048x39 ' "$src")" = 64
    test "$(grep -c '^module .*groq_sram_ecc_secded' "$src")" = 8
fi
if [[ $mode == wrapper ]]; then
    python3 -B "$F/native_select_replicas.py" "$base" local.v 8 >replicas.json
    python3 -B "$F/native_select_replicas.py" local.v "$u/${top}_mapped.v" 4 --wrapper >wrapper.json
    mode=replicas
elif [[ $mode == replicas ]]; then
    python3 -B "$F/native_select_replicas.py" "$base" "$u/${top}_mapped.v" 8 >replicas.json
else
    cp "$base" "$u/${top}_mapped.v"
fi
sha256sum "$u/${top}_mapped.v" >>sources.sha256
mem=${OR_NATIVE_MEMORY:-12g}
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory="$mem" --memory-swap="$mem" \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$REPO:/repo:ro" \
    -v "$ASAP7_PDK:/asap7:ro" -v "$u:/work" -e HOME=/work -e TMPDIR=/work \
    -e OR_THREADS="${OR_THREADS:-1}" -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    -e OR_TECH=asap7 -e OR_ASAP7_PDK=/asap7 -e OR_TOP="$top" -e OR_LOCAL_ECC="$mode" \
    -e OR_NETLIST="/work/${top}_mapped.v" -e OR_OUT=/work -e OR_PERIOD_NS=2.00 -e OR_UTIL=0.40 \
    -e OR_SRAM_MACROS=1 ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/openroad_pr.tcl' >"$u/openroad.log" 2>&1
python3 -B "$F/native_bank_grt.py" "$u" "$ASAP7_PDK" >"$u/route.json"
if ((pipe)); then
    if grep -q '^Warning: There are 4 unclocked register/latch pins.$' "$u/setup_coverage.rpt"; then
        # Keep the incomplete first route for diagnosis. Accept only the second
        # netlist after all clock, pin coverage and VCS checks have passed.
        bash "$F/kv_pipe/repair.sh" "$u" "$out/repaired"
        sha256sum --quiet -c sources.sha256
        echo "Use repaired/native_kv/route.json. Initial clock coverage failed."
        exit 0
    fi
    python3 -B "$F/native_memory_clocks.py" "$u/routed_netlist.v" 584 64 >clock.json
fi
python3 -B "$F/native_memory_ties.py" "$u" >ties.json
if [[ $part == kv ]]; then
    bash "$REPO/uvm_tb/vcs/native_sram/run_gate.sh" kv "$u" "$out/gate"
else
    bash "$F/run_matrix_gate.sh" "$u" "$out/gate"
fi
sha256sum --quiet -c sources.sha256
echo "GRT and functional replay complete. Inspect route.json for timing and electrical violations."
