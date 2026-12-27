#!/usr/bin/env bash
# Supply ASAP7_PDK and VIEWS. Do not copy PDK sources to the checkout.
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../.." && pwd -P)
out=$(realpath -m "${1:?new directory}")
mkdir "$out"
cd "$out"
export TMPDIR=$out TMP=$out TEMP=$out OMP_NUM_THREADS=1 MAKEFLAGS=-j1
for mode in asap7 ihp; do
  if [[ $mode == asap7 ]]; then
    models=("$ASAP7_PDK/verilog/fakeram7_2048x39.v")
    defs=(+define+SYNTH_ASAP7_SRAM)
  else
    models=("$VIEWS"/RM_IHPSG13_1P_{core_behavioral,2048x64_c2}_bm_bist.v)
    defs=(+define+GROQ_NATIVE_IHP +define+FUNCTIONAL)
  fi
  mkdir "$mode"
  cd "$out/$mode"
  sha256sum "${models[@]}" "$repo"/rtl/groq_{banked_sram,native_params}.sv "$repo/uvm_tb/vcs/native_sram/tb.sv" > sources.sha256
  vcs -full64 -sverilog -timescale=1ns/1ps -top tb_native_sram -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" \
    "${defs[@]}" "${models[@]}" "+incdir+$repo/rtl" "$repo/rtl/groq_native_params.sv" \
    "$repo/uvm_tb/vcs/native_sram/tb.sv" > compile.log 2>&1
  ./simv > sim.log 2>&1
  grep '^BANK_PASS ' sim.log
  if grep -Ei '^(Warning[-:]|Error[-:]|Fatal[-:])| ERROR: ' compile.log sim.log; then exit 1; fi
  sha256sum --quiet -c sources.sha256
  cd "$out"
done
