#!/usr/bin/env bash
# Release the physical block only after checking data and exposed ECC syndrome bits.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
source "$here/flow_env.sh"
src=$(realpath "${1:?native matrix route directory}")
out=$(realpath -m "${2:?new output directory}")
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
taskset -pc "${OR_CPUS%%[,-]*}" "$$"
top=$(basename "$src")
flags=()
case "$top" in
    native_kernel) flags+=(+define+KERNEL); pass="KERNEL_PASS words=2048 bits=294912";;
    native_lmem|native_lmem7w) pass="LMEM_PASS words=4096 bits=524288 secded=144";;
    *) exit 2;;
esac
python3 -B "$here/native_bank_grt.py" "$src" "$ASAP7_PDK" | cmp - "$src/route.json"
mkdir "$out"
cd "$out"
export TMPDIR="$out" TMP="$out" TEMP="$out"
cell="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
models=("${cell}"_{AO,INVBUF,OA,SIMPLE}_RVT_TT_201020.v "${cell}_SEQ_RVT_TT_220101.v" "$ASAP7_PDK/verilog/fakeram7_2048x39.v")
net="$src/routed_netlist.v"
tb="$here/tb_matrix_memory.sv"
sha256sum "$src/route.json" "$net" "$tb" "${models[@]}" "$here/run_matrix_gate.sh" > inputs.sha256
vcs -full64 -sverilog -timescale=1ns/1ps -top tb_matrix_memory -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" \
    "+define+DUT=groq_$top" ${flags[@]+"${flags[@]}"} "${models[@]}" "$net" "$tb" > compile.log 2>&1
./simv > sim.log 2>&1
grep -Fx "$pass" sim.log
if grep -Ei '^(Fatal:|Error-|Error:|Assertion .*failed)|timing violation' sim.log; then exit 1;fi
rc=0
./simv +FLIP_WRITE > negative.log 2>&1 || rc=$?
((rc==0 || rc==1))
test "$(grep -c '^Fatal:' negative.log)" = 1
grep -F "Data mismatch row=0 " negative.log
if grep -Fq "$pass" negative.log;then exit 1;fi
sha256sum --quiet -c inputs.sha256
echo MATRIX_GATE_DONE "$top"
