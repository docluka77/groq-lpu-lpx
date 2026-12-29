#!/usr/bin/env bash
# Load all 2 ns abstracts in a clean database. No parent timing follows from this check.
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
mem=$(realpath "$1")
kv=$(realpath "$2")
rows=$(realpath "$3")
out=$(realpath -m "$4")
export OR_CPUS=${OR_CPUS%%[,-]*} OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD"
for d in "$mem" "$kv";do
    (cd "$d";sha256sum --quiet -c views.sha256)
    python3 -B "$F/native_memory_view.py" "$d" |cmp - "$d/views.json"
    python3 -B - "$d/route.json" <<'PY'
import json,sys
if json.load(open(sys.argv[1]))['period_ns']!=2:raise ValueError('expected 2 ns')
PY
done
# The archived rows receipt adds a separate structural and resource audit.
python3 -B "$F/native_rows_receipt.py" "$rows" >rows.json
python3 -B - "$REPO/docs/native_rows_repair.json" <<'PY'
import sys,json
expected=json.load(open(sys.argv[1]))
for k,v in json.load(open("rows.json")).items():
    if v!=expected[k]:raise ValueError("different row view "+k)
PY
cat >check.tcl <<'TCL'
set_thread_count 1
define_corners tt ss
read_lef /asap7/lef/asap7_tech_1x_201209.lef
foreach {path master pins} {
    /rows/rows groq_native_rows 1051
    /lmem/groq_native_lmem groq_native_lmem 748
    /kv/groq_native_kv groq_native_kv 1041
} {
    read_lef $path.lef
    set cell [[ord::get_db] findMaster $master]
    if {$cell eq "NULL" || [llength [$cell getMTerms]]!=$pins} {error "pin mismatch $master"}
    foreach corner {tt ss} {
        read_liberty -corner $corner ${path}_$corner.lib
        puts "LOADED $master $corner"
    }
}
puts ABSTRACT_LOAD_PASS
exit
TCL
sha256sum "$mem"/groq_native_lmem{.lef,_tt.lib,_ss.lib} "$kv"/groq_native_kv{.lef,_tt.lib,_ss.lib} "$rows"/rows{.lef,_tt.lib,_ss.lib} check.tcl >inputs.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=2g --memory-swap=2g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$mem:/lmem:ro" -v "$kv:/kv:ro" \
    -v "$rows:/rows:ro" -v "$ASAP7_PDK:/asap7:ro" -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work \
    -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /work/check.tcl' >openroad.log 2>&1
sha256sum --quiet -c inputs.sha256
if grep -E '^\[(WARNING|ERROR)' openroad.log;then exit 1;fi
test "$(grep -c '^LOADED ' openroad.log)" = 6
grep -Fx ABSTRACT_LOAD_PASS openroad.log
