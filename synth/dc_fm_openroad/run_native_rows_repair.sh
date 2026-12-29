#!/usr/bin/env bash
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
base=$(realpath "$1")
out=$(realpath -m "$2")
taskset -pc "$OR_CPUS" "$$"
mkdir "$out"; cd "$out"
export TMPDIR="$PWD" TMP="$PWD" TEMP="$PWD" OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
(cd "$base";sha256sum --quiet -c sources.sha256;sha256sum --quiet -c inputs.sha256)
cp "$base/rows.v" .
cp "$F/native_rows_repair.tcl" rows.tcl
sed -n '/^puts "=== OR_METRICS_BEGIN /,$p' "$base/rows.tcl" >metrics.tcl
sha256sum "$base"/{global.sdc,global.odb,rows.v,rows.tcl} rows.v rows.tcl metrics.tcl "$F"/{tb_native_rows.sv,run_native_rows_repair.sh} >sources.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=6g --memory-swap=6g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$base:/base:ro" \
    -v "$ASAP7_PDK:/asap7:ro" -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work \
    -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /work/rows.tcl' >openroad.log 2>&1
sha256sum --quiet -c sources.sha256
grep '^ROWS_VIEWS_DONE' openroad.log
grep 'slack (' openroad.log
python3 -B "$F/native_memory_clocks.py" routed_netlist.v 8192 0 >clock.json
test ! -s setup_coverage.rpt
cells="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
models=("${cells}"_{AO,INVBUF,OA,SIMPLE}_RVT_TT_201020.v "${cells}"_SEQ_RVT_TT_220101.v)
sha256sum routed_netlist.v "${models[@]}" "$F/tb_native_rows.sv" >inputs.sha256
vcs -full64 -sverilog -timescale=1ns/1ps -top tb_native_rows -cc gcc -cpp g++ "${models[@]}" routed_netlist.v "$F/tb_native_rows.sv" >compile.log 2>&1
./simv >sim.log 2>&1
grep -Fx 'ROWS_PASS checks=544 bits=278528' sim.log
rc=0;./simv +FLIP_WRITE >negative.log 2>&1 || rc=$?
test "$rc" -le 1
test "$(grep -c '^Fatal:' negative.log)" = 1
grep -F 'ROW_MISMATCH step=0 row=0' negative.log
sha256sum --quiet -c inputs.sha256
