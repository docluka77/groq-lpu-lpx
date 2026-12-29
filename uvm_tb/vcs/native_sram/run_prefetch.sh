#!/usr/bin/env bash
# One worker. Validate reset, stall and delay semantics with the actual 512-macro model.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
source "$here/../../../synth/dc_fm_openroad/flow_env.sh"
out=$(realpath -m "${1:?new run directory}")
taskset -pc "${OR_CPUS%%[,-]*}" "$$"
mkdir "$out"
cd "$out"
export TMPDIR="$out" TMP="$out" TEMP="$out" MAKEFLAGS=-j1
for top in tb_native_prefetch tb_gate_imem; do
    mkdir "$top"; cd "$top"
    inputs=("$REPO/rtl/groq_pkg.sv" "$REPO/rtl/groq_native_imem.sv"
            "$ASAP7_PDK/verilog/fakeram7_2048x39.v" "$here/$top.sv")
    sha256sum "${inputs[@]}" "$REPO/rtl/groq_banked_sram.sv" >inputs.sha256
    vcs -full64 -sverilog -timescale=1ns/1ps -top "$top" -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" \
        "+incdir+$REPO/rtl" +define+SYNTH_ASAP7_SRAM +define+NATIVE_ISSUE_PIPE "${inputs[@]}" >compile.log 2>&1
    ./simv >sim.log 2>&1
    if grep -E '^Warning-|^Error-|warning: ce_in=1' compile.log sim.log; then exit 1; fi
    sha256sum --quiet -c inputs.sha256
    cd "$out"
done
grep '^PREFETCH_PASS ' tb_native_prefetch/sim.log
grep '^IMEM_GATE_PASS rows=32768 slots=262144 delays=15 stalls=128' tb_gate_imem/sim.log
