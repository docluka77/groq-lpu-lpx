#!/usr/bin/env bash
# Default-delay functional gate replay, no SDF.
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
net=$(realpath "$1")
out=$(realpath -m "$2")
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD" OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
cells="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
models=("${cells}"_{AO,INVBUF,OA,SIMPLE}_RVT_TT_201020.v "${cells}_SEQ_RVT_TT_220101.v")
inputs=("${models[@]}" "$REPO/rtl/groq_pkg.sv" "$REPO/rtl/groq_mxm_slice.sv" "$net" "$F/tb_native_mxm.sv")
sha256sum "${inputs[@]}" >inputs.sha256
vcs -full64 -notice -sverilog "+incdir+$REPO/rtl" -timescale=1ns/1ps -top tb_native_mxm -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" -j1 "${inputs[@]}" >compile.log 2>&1
./simv >sim.log 2>&1
grep -E '^NATIVE_MXM_PASS checks=320 valid=[1-9][0-9]+ bits=212160$' sim.log
rc=0;./simv +FLIP_ACT >negative.log 2>&1 || rc=$?
test "$rc" -le 1
test "$(grep -c '^Fatal:' negative.log)" = 1
grep -F 'MXM_MISMATCH mode=0 n=18' negative.log|cut -c1-92
sha256sum --quiet -c inputs.sha256
if grep -Ei 'Fatal:|Error-|timing violation' sim.log;then exit 1;fi
