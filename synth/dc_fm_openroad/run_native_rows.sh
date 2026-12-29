#!/usr/bin/env bash
# Use the exact 50-instance physical register-file definition from the cluster.
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
src=$(realpath "$1")
out=$(realpath -m "$2")
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TMP="$PWD" TEMP="$PWD" OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
python3 -B - "$src" "$REPO/docs/native_memory_bind.json" "$F/openroad_pr.tcl" <<'PY'
from pathlib import Path
import json,re,sys,mmap
from hashlib import sha256
src,receipt,tcl=map(Path,sys.argv[1:])
with src.open("rb") as fp, mmap.mmap(fp.fileno(),0,access=mmap.ACCESS_READ) as data:
    assert sha256(data).hexdigest()==json.loads(receipt.read_text())["netlist_sha256"]
    label=br"\groq_native_rows$groq_native_cluster.a_rows[0].block_rf"
    original=b"module "+label+b" "
    base=data.find(original)
    assert base>=0 and data.find(original,base+1)==-1
    end=data.find(b"\nendmodule\n",base)
    assert end>base
    body=data[base:end+11]
    count=len(re.findall(br"^  "+re.escape(label)+rb" +\S+ +\(",data,re.M))
    assert count==50 and body.count(b"\n  DFF")==8192
    assert len(re.findall(rb"^  \w+_ASAP7_75t_R ",body,re.M))==42789
    mapped=body.replace(original,b"module groq_native_rows ",1)
    assert mapped.replace(b"module groq_native_rows ",original,1)==body
    Path("rows.v").write_bytes(mapped)
# Take the logic floorplan while retaining native CTS, coverage and endpoint checks.
s=tcl.read_text()
key='if {[string match groq_native_* $top]} {\n        if {!$has_sram}'
assert s.count(key)==1 and s.endswith("exit\n")
s=s.replace(key,'if {[string match groq_native_* $top] && $top ne "groq_native_rows"} {\n        if {!$has_sram}')
s=s[:-5]+'''write_abstract_lef $work/rows.lef
foreach c {tt ss} {
    write_timing_model -corner $c -cell_name groq_native_rows -library_name rows_$c $work/rows_$c.lib
}
puts "ROWS_VIEWS_DONE"
exit
'''
Path("rows.tcl").write_text(s)
PY
sha256sum "$src" rows.v rows.tcl "$F"/{openroad_pr.tcl,tb_native_rows.sv,run_native_rows.sh} >sources.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=7g --memory-swap=7g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$REPO:/repo:ro" \
    -v "$ASAP7_PDK:/asap7:ro" -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work \
    -e OR_THREADS=2 -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    -e OR_TECH=asap7 -e OR_ASAP7_PDK=/asap7 -e OR_TOP=groq_native_rows \
    -e OR_NETLIST=/work/rows.v -e OR_OUT=/work -e OR_PERIOD_NS=2.00 -e OR_UTIL=0.40 \
    -e OR_HOLD_MARGIN_PS=60 ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /work/rows.tcl' >openroad.log 2>&1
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
