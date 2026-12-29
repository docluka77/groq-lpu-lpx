#!/usr/bin/env bash
# Place a full-depth repeated slot, then replay eight copies in the unmodified mapped parent.
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd -P)
source "$flow/flow_env.sh"
im=$(realpath "${1:?directory containing groq_native_imem_mapped.v}")
out=$(realpath -m "${2:?fresh output}")
export OR_CPUS=${OR_CPUS%%[,-]*} OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out"
export TMPDIR="$out" TEMP="$out" TMP="$out" MAKEFLAGS=-j1
python3 -B "$flow/native_imem_slot.py" "$im" "$out"
sha256sum "$flow"/{native_imem_slot.py,native_slot_repair.tcl,native_cfg_placement.tcl,native_bank_grt.py,asap7_literal_ties.tcl,openroad_pr.tcl} \
  "$im/groq_native_imem_mapped.v" groq_native_slot_mapped.v >inputs.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=10g --memory-swap=10g \
  --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$REPO:/repo:ro" \
  -v "$ASAP7_PDK:/asap7:ro" -v "$out:/work" -e HOME=/work -e TMPDIR=/work \
  -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 -e OR_THREADS=1 -e OR_TECH=asap7 \
  -e OR_ASAP7_PDK=/asap7 -e OR_TOP=groq_native_slot -e OR_NETLIST=/work/groq_native_slot_mapped.v \
  -e OR_OUT=/work -e OR_PERIOD_NS=2.00 -e OR_UTIL=0.40 -e OR_SRAM_MACROS=1 \
  ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/openroad_pr.tcl' >openroad.log 2>&1
sha256sum --quiet -c inputs.sha256
python3 -B "$flow/native_imem_slot.py" "$im" "$out" --finish "$ASAP7_PDK" >slot.json
echo IMEM_SLOT_GRT_PASS
cells="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
models=("${cells}"_{AO,INVBUF,OA,SIMPLE}_RVT_TT_201020.v "${cells}_SEQ_RVT_TT_220101.v" "$ASAP7_PDK/verilog/fakeram7_2048x39.v")
bench="$REPO/uvm_tb/vcs/native_sram/tb_gate_imem.sv"
sha256sum routed_netlist.v slot.json "$bench" "${models[@]}" composed.v >>inputs.sha256
vcs -full64 -sverilog -timescale=1ns/1ps -top tb_gate_imem -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" +define+SYNTH_ASAP7_SRAM "${models[@]}" composed.v "$bench" >compile.log 2>&1
./simv >sim.log 2>&1
grep -F 'IMEM_GATE_PASS rows=32768 slots=262144 delays=15 stalls=128' sim.log
rc=0;./simv +FLIP_WRITE >negative.log 2>&1 || rc=$?
test $rc -le 1
test "$(grep -c '^Fatal:' negative.log)" = 1
grep -F 'IMEM mismatch row=0 slot=0' negative.log
if grep -F 'IMEM_GATE_PASS' negative.log;then exit 3;fi
sha256sum --quiet -c inputs.sha256
echo IMEM_SLOT_REPLAY_OK
