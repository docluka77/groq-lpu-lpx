#!/usr/bin/env bash
# Functional simulation of OpenROAD exports with the original ASAP7 UDPs.
# No SDF. Require a public route receipt and a fresh simulation directory.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
flow=$(cd "$here/../../../synth/dc_fm_openroad" && pwd -P)
source "$flow/flow_env.sh"
part=${1:?kv, params or imem}
src=$(realpath "${2:?OpenROAD workspace}")
out=$(realpath -m "${3:?fresh run directory}")
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
taskset -pc "${OR_CPUS%%[,-]*}" "$$"
mkdir "$out"
cd "$out"
export TMPDIR=$out TEMP=$out TMP=$out
net="$src/routed_netlist.v"
cells="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
models=("${cells}"_{AO,INVBUF,OA,SIMPLE}_RVT_TT_201020.v "${cells}_SEQ_RVT_TT_220101.v" "$ASAP7_PDK/verilog/fakeram7_2048x39.v")
top="tb_gate_$part"
inputs=("$here/$top.sv")
case "$part" in
    kv) pass="KV_GATE_PASS rows=512 writes=1536 reads=1536 bits=786432"; fail="KV mismatch pass=0 addr=0" ;;
    imem) pass="IMEM_GATE_PASS rows=32768 slots=262144 delays=15 stalls=128"; fail="IMEM mismatch row=0 slot=0" ;;
    params)
        top=tb_native_sram
        inputs=("$REPO/rtl/groq_banked_sram.sv" "$here/tb.sv")
        pass="BANK_PASS imem=32768 lines=3072 lut=16400 dma=17480"
        ;;
    *) exit 2 ;;
esac
python3 -B - "$src" "$part" <<'PY'
from hashlib import sha256
import json
from pathlib import Path
import sys
root,part=Path(sys.argv[1]),sys.argv[2]
d=json.loads((root/"route.json").read_text())
if d["top"]!="groq_native_"+part or d["macros"]!={"kv":64, "imem":512, "params":80}[part]:
    raise ValueError("wrong physical configuration")
for name in ("routed_netlist.v","openroad.log","global.odb","global.sdc"):
    if d["sha256"][name]!=sha256((root/name).read_bytes()).hexdigest():
        raise ValueError(name)
PY
sha256sum "$src/route.json" "$net" "${inputs[@]}" "${models[@]}" "$here/run_gate.sh" > inputs.sha256
# Keep the original default-delay failure reproducible on the same CTS gates.
delay=""
if [[ $part == imem ]]; then
    case "${NATIVE_IMEM_DELAY:-unit}" in
        unit) delay=+delay_mode_unit ;;
        default) ;;
        *) exit 2 ;;
    esac
fi
echo "VCS_DELAY=${delay:-default}" > simulation_mode.txt
vcs $delay -full64 -sverilog -timescale=1ns/1ps -top "$top" -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" \
    +define+SYNTH_ASAP7_SRAM "${models[@]}" "$net" "${inputs[@]}" > compile.log 2>&1
./simv > sim.log 2>&1
grep -Fx "$pass" sim.log
if grep -Ei '^(Fatal:|Error-|Error:|Assertion .*failed)|timing violation' sim.log; then exit 1; fi
if [[ $part != params ]]; then
    rc=0
    ./simv +FLIP_WRITE > negative.log 2>&1 || rc=$?
    (( rc == 0 || rc == 1 ))
    test "$(grep -c '^Fatal:' negative.log)" = 1
    grep -F "$fail" negative.log
    if grep -F "$pass" negative.log; then exit 1; fi
fi
sha256sum --quiet -c inputs.sha256
echo STORAGE_GATE_DONE "$part"
