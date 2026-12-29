#!/usr/bin/env bash
# Extract a native MXM and its 256 child multipliers from the assembled cluster.
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
src=$(realpath "$1")
out=$(realpath -m "$2")
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TMP="$PWD" TEMP="$PWD" OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
python3 -B - "$src" "$REPO/docs/native_cluster_rebind.json" "$F/openroad_pr.tcl" <<'PY'
from pathlib import Path
import json,re,sys,mmap
from hashlib import sha256
src,receipt,tcl=map(Path,sys.argv[1:])
with src.open("rb") as fp, mmap.mmap(fp.fileno(),0,access=mmap.ACCESS_READ) as data:
    if sha256(data).hexdigest()!=json.loads(receipt.read_text())["netlist_sha256"]:
        raise ValueError("unexpected cluster")
    def body(label):
        original=b"module "+label+b" "
        base=data.find(original)
        end=data.find(b"\nendmodule\n",base)
        if base<0 or end<=base or data.find(original,base+1)!=-1:
            raise ValueError(label)
        return data[base:end+11].replace(original,b"module groq_native_mxm ",1)
    prefix=br"\groq_mxm_slice$groq_native_cluster.mac.engine.cluster.gen_chip"
    labels=[prefix+name for name in (b"[0].u_lpu.u_mxm_w",b"[6].u_lpu.u_mxm_e",b"[0].u_lpu.u_mxm_e")]
    a,b,c=map(body,labels)
    if a!=b or a==c:raise ValueError("unexpected MXM sharing")
    counts=[len(re.findall(br"^  "+re.escape(label)+rb" +\S+ +\(",data,re.M)) for label in labels]
    if counts!=[14,1,1]:raise ValueError(counts)
    child,=set(re.findall(br"^  (\\\S+) +\S+ +\(",a,re.M))
    mul=body(child).replace(b"module groq_native_mxm ",b"module groq_native_mul ",1)
    mapped=a.replace(b"  "+child+b" ",b"  groq_native_mul ")
    def count_cells(data):
        return len(re.findall(br"^  \w+_ASAP7_75t_R +\S+ +\(",data,re.M))
    if mapped.count(b"  groq_native_mul ")!=256 or count_cells(mul)!=388 or count_cells(mapped)!=345928:
        raise ValueError((count_cells(mul),count_cells(mapped)))
    Path("mxm.v").write_bytes(mul+mapped)
    print("MXM_DEFINITION",counts,sha256(a).hexdigest(),sha256(c).hexdigest())
s=tcl.read_text()
key='if {[string match groq_native_* $top]} {\n        if {!$has_sram}'
if s.count(key)!=1 or not s.endswith("exit\n"):raise ValueError("flow drift")
s=s.replace(key,'if {[string match groq_native_* $top] && $top ne "groq_native_mxm"} {\n        if {!$has_sram}')
s=s[:-5]+'''write_abstract_lef $work/mxm.lef
foreach c {tt ss} {
    write_timing_model -corner $c -cell_name groq_native_mxm -library_name mxm_$c $work/mxm_$c.lib
}
puts "MXM_VIEWS_DONE"
exit
'''
Path("mxm.tcl").write_text(s)
PY
sha256sum "$src" mxm.v mxm.tcl "$F"/{openroad_pr.tcl,run_native_mxm.sh} >sources.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=11g --memory-swap=11g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$REPO:/repo:ro" \
    -v "$ASAP7_PDK:/asap7:ro" -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work \
    -e OR_THREADS=2 -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    -e OR_TECH=asap7 -e OR_ASAP7_PDK=/asap7 -e OR_TOP=groq_native_mxm \
    -e OR_NETLIST=/work/mxm.v -e OR_OUT=/work -e OR_PERIOD_NS=2.00 -e OR_UTIL=0.40 \
    -e OR_HOLD_MARGIN_PS=60 ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /work/mxm.tcl' >openroad.log 2>&1
sha256sum --quiet -c sources.sha256
grep '^MXM_VIEWS_DONE' openroad.log
grep 'slack (' openroad.log
test ! -s setup_coverage.rpt
